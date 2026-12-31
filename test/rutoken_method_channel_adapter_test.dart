import 'dart:async';

import 'package:bip32/bip32.dart' as bip32;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mobile_wallet_demo/src/bitcoin/bitcoin_hd.dart';
import 'package:mobile_wallet_demo/src/bitcoin/bitcoin_key_access.dart';
import 'package:mobile_wallet_demo/src/errors/app_error.dart';
import 'package:mobile_wallet_demo/src/key_storage/custody_backend.dart';
import 'package:mobile_wallet_demo/src/key_storage/rutoken_method_channel_adapter.dart';
import 'package:web3dart/web3dart.dart'
    show bytesToHex, hexToBytes, publicKeyToAddress;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const channel = MethodChannel('wallet_demo/rutoken');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  tearDown(() {
    messenger.setMockMethodCallHandler(channel, null);
  });

  test('normalizes uncompressed DER EC point and hardened BIP32 path', () {
    final raw = _generatorPoint();
    final point = RutokenEcPoint.decode(
      Uint8List.fromList(<int>[0x04, raw.length, ...raw]),
    );

    expect(point.compressed.length, 33);
    expect(point.compressed.first, 0x02);
    expect(point.uncompressedXY, raw.sublist(1));
    expect(RutokenDerivationPath.parse("m/44'/60'/0'/0/0"), <int>[
      0x8000002c,
      0x8000003c,
      0x80000000,
      0,
      0,
    ]);
  });

  test('normalizes raw and DER-wrapped compressed secp256k1 points', () {
    final uncompressed = _generatorPoint();
    final compressed = Uint8List.fromList(<int>[
      0x02,
      ...uncompressed.sublist(1, 33),
    ]);

    for (final encoded in <Uint8List>[
      compressed,
      Uint8List.fromList(<int>[0x04, compressed.length, ...compressed]),
    ]) {
      final point = RutokenEcPoint.decode(encoded);
      expect(point.compressed, compressed);
      expect(point.uncompressedXY, uncompressed.sublist(1));
    }
  });

  test('rejects compressed bytes that are not a secp256k1 point', () {
    final invalid = Uint8List.fromList(<int>[
      0x02,
      ...List<int>.filled(32, 0xff),
    ]);

    expect(
      () => RutokenEcPoint.decode(invalid),
      throwsA(
        isA<RutokenNativeException>().having(
          (error) => error.message,
          'message',
          contains('not a valid secp256k1 public key'),
        ),
      ),
    );
  });

  test(
    'reads Bitcoin xpub data from an adopted card in its PIN session',
    () async {
      final root = bip32.BIP32.fromSeed(
        Uint8List.fromList(List<int>.generate(32, (i) => i)),
      );
      const ethPath = MethodChannelRutokenNativeAdapter.addressPath;
      final ethPoint = root.derivePath(ethPath).publicKey;
      final address = bytesToHex(
        publicKeyToAddress(RutokenEcPoint.decode(ethPoint).uncompressedXY),
        include0x: true,
      );
      final known = WalletAccountDescriptor(
        backendId: 'rutoken_nfc',
        address: address,
        derivationPath: ethPath,
      );
      final expected = BitcoinAccountKey.allFromRoot(root);
      final methods = <String>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        methods.add(call.method);
        switch (call.method) {
          case 'openSession':
            return {'sessionId': 'registered-card'};
          case 'readAccountDescriptor':
            return {'addressPublicKey': ethPoint};
          case 'readBitcoinAccountKeys':
            expect(call.arguments['sessionId'], 'registered-card');
            expect(call.arguments['readMasterPoint'], isTrue);
            expect(call.arguments['accountPaths'], [
              for (final account in expected)
                RutokenDerivationPath.parse(account.path),
            ]);
            return {
              'masterPublicKey': root.publicKey,
              'accounts': [
                for (final account in expected)
                  {
                    'publicKey': account.publicKey,
                    'firstPublicKey': root
                        .derivePath('${account.path}/0/0')
                        .publicKey,
                    'accountChainCode': account.chainCode,
                    'parentPublicKey': root
                        .derivePath(
                          account.path.substring(
                            0,
                            account.path.lastIndexOf('/'),
                          ),
                        )
                        .publicKey,
                  },
              ],
            };
          case 'closeSession':
            return null;
        }
        throw MissingPluginException(call.method);
      });
      final backend = RutokenCustodyBackend(
        adapter: MethodChannelRutokenNativeAdapter(channel: channel),
        accountLoader: () async => known,
      );
      final session = await backend.openSigningSession(pin: '12345678');
      final access = CardBitcoinAccess(
        session,
        readAccounts: session.readBitcoinAccountKeys,
      );
      try {
        final actual = await access.accountKeys();
        expect(
          actual.map((account) => account.toJson()),
          expected.map((account) => account.toJson()),
        );
      } finally {
        await session.close();
      }
      expect(methods, [
        'openSession',
        'readAccountDescriptor',
        'readBitcoinAccountKeys',
        'closeSession',
      ]);
    },
  );

  test(
    'platform adapter keeps session opaque and requests raw EVM digest',
    () async {
      final calls = <MethodCall>[];
      final raw = _generatorPoint();
      final derPoint = Uint8List.fromList(<int>[0x04, raw.length, ...raw]);
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call);
        switch (call.method) {
          case 'openSession':
            return <String, Object?>{'sessionId': 'native-1'};
          case 'readAccountDescriptor':
            return <String, Object?>{'addressPublicKey': derPoint};
          case 'signDigest':
            return Uint8List.fromList(List<int>.generate(64, (index) => index));
          case 'closeSession':
            return null;
        }
        throw MissingPluginException(call.method);
      });

      final adapter = MethodChannelRutokenNativeAdapter(channel: channel);
      final session = await adapter.openSession(pin: '12345678');
      final account = await adapter.readAccountDescriptor(session);
      final signature = await adapter.signDigest(
        session: session,
        derivationPath: MethodChannelRutokenNativeAdapter.addressPath,
        digest: Uint8List.fromList(List<int>.generate(32, (index) => index)),
      );
      await adapter.closeSession(session);

      expect(session.id, 'native-1');
      expect(account?.address, hasLength(42));
      expect(signature.toBytes(), List<int>.generate(64, (index) => index));
      expect(calls.map((call) => call.method), <String>[
        'openSession',
        'readAccountDescriptor',
        'signDigest',
        'closeSession',
      ]);
      final signArguments = calls[2].arguments as Map<Object?, Object?>;
      expect(signArguments['derivationPath'], <int>[
        0x8000002c,
        0x8000003c,
        0x80000000,
        0,
        0,
      ]);
      expect(signArguments['digest'], hasLength(32));

      expect(calls, hasLength(4));
    },
  );

  test('platform adapter imports only raw BIP32 master material', () async {
    final calls = <MethodCall>[];
    final raw = _generatorPoint();
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      switch (call.method) {
        case 'openSession':
          return <String, Object?>{'sessionId': 'provision-1'};
        case 'importWallet':
          return <String, Object?>{'addressPublicKey': raw};
        case 'closeSession':
          return null;
      }
      throw MissingPluginException(call.method);
    });

    final adapter = MethodChannelRutokenNativeAdapter(channel: channel);
    final session = await adapter.openSession(pin: '12345678');
    final account = await adapter.importWallet(
      session: session,
      masterPrivateKey: Uint8List(32),
      chainCode: Uint8List.fromList(List<int>.filled(32, 1)),
    );
    await adapter.closeSession(session);

    expect(
      account.derivationPath,
      MethodChannelRutokenNativeAdapter.addressPath,
    );
    expect(calls.map((call) => call.method), <String>[
      'openSession',
      'importWallet',
      'closeSession',
    ]);
    final arguments = calls[1].arguments as Map<Object?, Object?>;
    expect(arguments['masterPrivateKey'], hasLength(32));
    expect(arguments['chainCode'], hasLength(32));
    expect(arguments, isNot(contains('mnemonic')));
    expect(arguments, isNot(contains('passphrase')));
  });

  test('the saved PIN uses only the serial-checked channel method', () async {
    final adapter = MethodChannelRutokenNativeAdapter(channel: channel);
    final calls = <String>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call.method);
      expect((call.arguments as Map)['expectedSerial'], 'A');
      throw PlatformException(code: 'rutoken_wrong_card');
    });
    await expectLater(
      adapter.openBoundSession(pin: '123', expectedSerial: 'A'),
      throwsA(
        isA<RutokenNativeException>().having(
          (e) => e.errorCode,
          'code',
          AppErrorCode.cardWrongCard,
        ),
      ),
    );
    expect(calls, ['openBoundSession']);
  });

  test('cancels the exact pending NFC session operation', () async {
    final calls = <MethodCall>[];
    final openCompleter = Completer<Object?>();
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      switch (call.method) {
        case 'openSession':
          return openCompleter.future;
        case 'cancelOperation':
          return null;
      }
      throw MissingPluginException(call.method);
    });

    final adapter = MethodChannelRutokenNativeAdapter(channel: channel);
    final open = adapter.openSession(pin: 'not-recorded');
    await Future<void>.delayed(Duration.zero);
    await adapter.cancelPendingOperation();
    openCompleter.completeError(PlatformException(code: 'rutoken_cancelled'));

    await expectLater(
      open,
      throwsA(
        isA<RutokenNativeException>()
            .having((error) => error.code, 'code', 'rutoken_cancelled')
            .having(
              (error) => error.errorCode,
              'errorCode',
              AppErrorCode.cardCancelled,
            ),
      ),
    );
    expect(calls.map((call) => call.method), <String>[
      'openSession',
      'cancelOperation',
    ]);
    final openArguments = calls.first.arguments as Map<Object?, Object?>;
    final cancelArguments = calls.last.arguments as Map<Object?, Object?>;
    expect(cancelArguments['operationId'], openArguments['operationId']);
    expect(cancelArguments, isNot(contains('pin')));
  });

  test(
    'maps stable native failure codes without leaking diagnostics or retrying',
    () async {
      const cases = <String, AppErrorCode>{
        'rutoken_timeout': AppErrorCode.cardTimeout,
        'rutoken_operation_state': AppErrorCode.cardOperationState,
        'rutoken_session_expired': AppErrorCode.cardSessionExpired,
        'rutoken_device_error': AppErrorCode.cardDeviceError,
        'rutoken_storage_full': AppErrorCode.cardStorageFull,
        'rutoken_pin_invalid': AppErrorCode.cardPinInvalid,
        'rutoken_pin_locked': AppErrorCode.cardPinLocked,
        'rutoken_nfc_lost': AppErrorCode.cardNfcLost,
      };

      for (final entry in cases.entries) {
        var attempts = 0;
        messenger.setMockMethodCallHandler(channel, (call) async {
          attempts++;
          throw PlatformException(
            code: entry.key,
            message: 'raw native detail',
          );
        });
        final adapter = MethodChannelRutokenNativeAdapter(channel: channel);

        await expectLater(
          adapter.openSession(pin: 'not-recorded'),
          throwsA(
            isA<RutokenNativeException>()
                .having((error) => error.code, 'code', entry.key)
                .having((error) => error.errorCode, 'errorCode', entry.value)
                .having(
                  (error) => error.message,
                  'message',
                  isNot(contains('raw native detail')),
                ),
          ),
        );
        expect(attempts, 1);
      }
    },
  );

  test('does not surface an unknown raw native diagnostic', () async {
    messenger.setMockMethodCallHandler(channel, (call) async {
      throw PlatformException(
        code: 'rutoken_native',
        message: 'vendor diagnostic containing sensitive runtime context',
        details: <String, Object?>{
          'type': 'VendorException',
          'pin': 'must-never-cross',
        },
      );
    });
    final adapter = MethodChannelRutokenNativeAdapter(channel: channel);

    await expectLater(
      adapter.openSession(pin: 'not-recorded'),
      throwsA(
        isA<RutokenNativeException>()
            .having((error) => error.code, 'code', 'rutoken_native')
            .having(
              (error) => error.errorCode,
              'errorCode',
              AppErrorCode.cardNativeFailure,
            )
            .having(
              (error) => error.toString(),
              'string form',
              isNot(contains('vendor diagnostic')),
            )
            .having(
              (error) => error.toString(),
              'details',
              isNot(contains('must-never-cross')),
            ),
      ),
    );
  });
}

Uint8List _generatorPoint() => Uint8List.fromList(
  hexToBytes(
    '0479be667ef9dcbbac55a06295ce870b07029bfcdb2dce28d959f2815b16f81798'
    '483ada7726a3c4655da4fbfc0e1108a8fd17b448a68554199c47d08ffb10d4b8',
  ),
);
