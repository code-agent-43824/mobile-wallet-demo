// Run via qa170/local_metamask.sh. No browser, camera or network required.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:bc_ur/bc_ur.dart';
import 'package:convert/convert.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mobile_wallet_demo/src/airgap/eip4527.dart';
import 'package:mobile_wallet_demo/src/auth/biometric_auth.dart';
import 'package:mobile_wallet_demo/src/key_storage/phone_secure_vault.dart';
import 'package:mobile_wallet_demo/src/key_storage/secure_key_value_store.dart';
import 'package:mobile_wallet_demo/src/qr/file_qr_scanner.dart';
import 'package:mobile_wallet_demo/src/qr/ur_qr.dart';
import 'package:mobile_wallet_demo/src/wallet_flow_screen.dart';

import '../fixtures/qr_png.dart';

Future<String> _scan(String ur, String type, {bool multipart = false}) async {
  final frames = const UrQrEncoder().encode(ur);
  if (multipart) expect(frames.length, greaterThan(1));
  final scanner = FileQrScanner(
    pickManyImageBytes: () async => frames.reversed
        .map((frame) => monochromeQrPng(frame.toUpperCase()))
        .toList(),
  );
  return (await scanner.loadUrFromFiles(expectedType: type))!;
}

Future<void> _roundTrip(String words, String address) async {
  final store = InMemorySecureKeyValueStore();
  final pin = (100000 + Random.secure().nextInt(900000)).toString();
  final vault = PhoneSecureVault(store: store);
  await vault.importWallet(mnemonic: words, pin: pin);
  vault.lock();
  final controller = WalletFlowController(
    store: store,
    biometricAuthGateway: const SimulatedBiometricAuthGateway(),
  );
  addTearDown(controller.dispose);
  await controller.loadInitialState();
  expect(controller.summary!.address?.toLowerCase(), address.toLowerCase());
  await controller.prepareAirGapAccountExport(pin: pin);
  final export = await _scan(
    controller.airGapAccountExportPayload!,
    Eip4527Codec.hdKeyType,
  );
  final peer = await Process.start('node', [
    Platform.environment['METAMASK_QR_PEER']!,
  ]);
  final lines = StreamIterator(
    peer.stdout.transform(utf8.decoder).transform(const LineSplitter()),
  );
  final errors = peer.stderr.drain<void>();
  Future<Map> receive() async {
    if (!await lines.moveNext().timeout(const Duration(seconds: 30))) {
      throw StateError('QR bridge exited');
    }
    return jsonDecode(lines.current) as Map;
  }

  try {
    peer.stdin.writeln(jsonEncode({'account': export, 'address': address}));
    final ids = <String>{};
    for (final kind in [
      EthSignDataType.rawBytes,
      EthSignDataType.typedData,
      EthSignDataType.typedTransaction,
    ]) {
      final payload = await receive();
      expect(payload['type'], Eip4527Codec.signRequestType);
      final ur = BCUR
          .fromCbor(
            Eip4527Codec.signRequestType,
            Uint8List.fromList(hex.decode(payload['cbor'] as String)),
          )
          .toString();
      final scanned = await _scan(
        ur,
        Eip4527Codec.signRequestType,
        multipart: kind != EthSignDataType.typedTransaction,
      );
      await controller.loadAirGapRequest(scanned);
      expect(controller.errorMessage, isNull);
      final request = controller.airGapRequest!;
      expect(request.dataType, kind);
      expect(ids.add(request.requestId), isTrue);
      expect(request.derivationPath.toPathString(), "M/44'/60'/0'/0/0");
      if (kind != EthSignDataType.typedTransaction) {
        expect(request.addressHex?.toLowerCase(), address.toLowerCase());
      }
      if (kind == EthSignDataType.rawBytes) {
        expect(
          controller.airGapMessagePreview!.text,
          'Wallet QA • Sepolia ' * 30,
        );
      } else if (kind == EthSignDataType.typedData) {
        final preview = controller.airGapTypedDataPreview!;
        expect(preview.primaryType, 'Note');
        expect(preview.appName, 'Wallet QA');
        expect(preview.chainId, 11155111);
        expect(preview.fields.single.path, 'contents');
        expect(preview.fields.single.value, 'Offline QA');
      } else {
        final preview = controller.airGapRequestPreview!;
        expect(preview.chainId, 11155111);
        expect(preview.transactionType, 2);
        expect(preview.toAddress, '0x${'1' * 40}');
        expect(preview.valueWei, BigInt.zero);
        expect(preview.maxFeePerGasWei, BigInt.zero);
        expect(preview.dataLength, 0);
        expect(preview.gasLimit, BigInt.from(21000));
        expect(preview.nonce, BigInt.zero);
      }
      await controller.signPendingAirGapRequest(pin: pin);
      expect(controller.errorMessage, isNull);
      final response = await _scan(
        controller.airGapResponsePayload!,
        Eip4527Codec.signatureType,
      );
      final reply = const Eip4527Codec().decodeSignature(response);
      expect(reply.requestId, request.requestId);
      peer.stdin.writeln(
        jsonEncode({
          'type': Eip4527Codec.signatureType,
          'cbor': hex.encode(BCUR.fromString(response).getCbor()),
        }),
      );
    }
    expect((await receive())['verified'], [
      'personal_sign',
      'eth_signTypedData_v4',
      'EIP-1559',
    ]);
    await peer.stdin.close();
    expect(await peer.exitCode.timeout(const Duration(seconds: 10)), 0);
  } finally {
    peer.kill();
    await lines.cancel();
    await errors;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final source = File('testwallets-sepolia.md').readAsStringSync();
  final words = RegExp(
    r'^```\n([a-z]+(?: [a-z]+){11})\n```',
    multiLine: true,
  ).allMatches(source).toList();
  final addresses = RegExp(r'0x[0-9a-fA-F]{40}').allMatches(source).toList();
  for (final index in [0, 1]) {
    test(
      'MetaMask QR Keyring signs three requests with wallet ${index + 1}',
      () async {
        expect(words.length, 2);
        expect(addresses.length, 2);
        PhoneSecureVault.debugIterationsOverride = 2;
        addTearDown(() => PhoneSecureVault.debugIterationsOverride = null);
        await _roundTrip(words[index][1]!, addresses[index][0]!);
      },
      timeout: const Timeout(Duration(minutes: 4)),
    );
  }
}
