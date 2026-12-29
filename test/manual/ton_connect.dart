// Run via qa170/local_ton_connect.sh. There is no TON RPC or transaction signer.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:mobile_wallet_demo/src/key_storage/phone_secure_vault.dart';
import 'package:mobile_wallet_demo/src/key_storage/phone_ton_vault.dart';
import 'package:mobile_wallet_demo/src/key_storage/secure_key_value_store.dart';
import 'package:mobile_wallet_demo/src/phrase/phrase_keys.dart';
import 'package:mobile_wallet_demo/src/ton/ton_connect_service.dart';
import 'package:mobile_wallet_demo/src/ton/ton_requests.dart';

// Serve the fixed HTTPS manifest in memory. All encrypted events go over
// actual HTTP on loopback. Reject any other destination.
class _LocalClient extends http.BaseClient {
  _LocalClient(this.bridge);

  final Uri bridge;
  final _client = http.Client();

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    if (request.method == 'GET' &&
        request.url.toString() ==
            'https://demo.example/tonconnect-manifest.json') {
      return http.StreamedResponse(
        Stream.value(
          utf8.encode('{"url":"https://demo.example","name":"TON QA"}'),
        ),
        200,
      );
    }
    if (request.url.origin != bridge.origin) {
      throw StateError('Unexpected TON Connect origin');
    }
    return _client.send(request);
  }

  @override
  void close() => _client.close();
}

Future<void> _roundTrip(String words, String address) async {
  final store = InMemorySecureKeyValueStore();
  final pin = (100000 + Random.secure().nextInt(900000)).toString();
  final phone = PhoneSecureVault(store: store);
  await phone.importWallet(mnemonic: words, pin: pin);
  phone.lock();
  final vault = PhoneTonVault(vault: phone, store: store);
  final keys = await PhraseKeys.derive(words);
  const scheme = TonKeyScheme.slip10;
  final account = await vault.remember(
    scheme: scheme,
    publicKey: keys.tonPublicKeys[scheme]!,
  );
  expect(account.address, address);
  final peer = await Process.start('node', [
    Platform.environment['TON_CONNECT_PEER']!,
  ]);
  final lines = StreamIterator(
    peer.stdout
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .where((line) => line.startsWith('TON_QA ')),
  );
  final errors = peer.stderr.drain<void>();
  addTearDown(() async {
    peer.kill();
    await lines.cancel();
    await errors;
    await peer.exitCode;
  });
  Future<Map> receive() async {
    if (!await lines.moveNext().timeout(const Duration(seconds: 15))) {
      throw StateError('TON dApp exited');
    }
    final result = jsonDecode(lines.current.substring('TON_QA '.length)) as Map;
    if (result.containsKey('failed')) {
      throw StateError('TON dApp failed at ${result['failed']}');
    }
    return result;
  }

  peer.stdin.writeln(
    jsonEncode({'address': address, 'publicKey': account.publicKeyHex}),
  );
  final start = await receive();
  final bridge = Uri(
    scheme: 'http',
    host: '127.0.0.1',
    port: start['port'] as int,
    path: '/bridge',
  );
  final service = TonConnectService(
    store: store,
    client: _LocalClient(bridge),
    bridge: bridge,
  );
  addTearDown(service.dispose);
  final proposal = await service.inspect(start['link'] as String);
  expect(proposal.domain, 'demo.example');
  expect(proposal.requestedNetwork, '-3');
  final session = await service.connect(
    proposal: proposal,
    account: account,
    platform: 'linux',
    sign: (_) async => fail('Unexpected signing request at connect'),
  );
  Future<void> until(bool Function() ready) async {
    if (ready()) return;
    final event = Completer<void>();
    void check() {
      if (!event.isCompleted && ready()) event.complete();
    }

    service.addListener(check);
    try {
      final arrived = await Future.any([
        event.future.then((_) => true),
        peer.exitCode.then((_) => false),
      ]).timeout(const Duration(seconds: 15));
      if (!arrived) {
        await receive();
        fail('TON dApp exited before disconnect');
      }
    } finally {
      service.removeListener(check);
    }
  }

  Future<TonConnectInvocation> next(TonDappMethod method) async {
    await until(() => service.pending.isNotEmpty);
    final request = service.pending.single;
    expect(request.method, method);
    expect(request.session, same(session));
    expect(request.payload['network'], '-3');
    expect(request.payload['from'], account.rawAddress);
    return request;
  }

  final first = await next(TonDappMethod.data);
  expect(first.payload['text'], start['text']);
  await service.reject(first);
  await expectLater(service.reject(first), throwsA(same(invalidTonRequest)));
  final retry = await next(TonDappMethod.data);
  expect(BigInt.parse(retry.id) > BigInt.parse(first.id), isTrue);
  expect(retry.payload, first.payload);
  final data = TonSignData.parse(
    account: account,
    domain: session.domain,
    payload: retry.payload,
  );
  expect(data.text, start['text']);
  final result = await data.approve(
    (hash) => vault.sign(account: account, hash: hash, pin: pin),
    timestamp: service.nowSeconds,
  );
  await service.reply(retry, result);
  await expectLater(
    service.reply(retry, result),
    throwsA(same(invalidTonRequest)),
  );

  final tx = await next(TonDappMethod.transaction);
  final transfer = TonTransactionRequest.parse(
    account: account,
    payload: tx.payload,
  );
  expect(
    transfer.messages.single.destination.toRawAddress(),
    account.rawAddress,
  );
  expect(transfer.messages.single.amount, BigInt.one);
  expect(transfer.validUntil, greaterThan(service.nowSeconds));
  await service.reject(tx);
  expect((await receive())['verified'], isTrue);
  await until(() => service.sessions.isEmpty);
  expect(service.pending, isEmpty);
  expect(await store.read(TonConnectService.storageKey), '[]');
  await peer.stdin.close();
  expect(await peer.exitCode.timeout(const Duration(seconds: 10)), 0);
}

void main() {
  setUpAll(() => PhoneSecureVault.debugIterationsOverride = 2);
  tearDownAll(() => PhoneSecureVault.debugIterationsOverride = null);
  final source = File('testwallets-sepolia.md').readAsStringSync();
  final phrases = RegExp(
    r'^```\n([a-z]+(?: [a-z]+){11})\n```',
    multiLine: true,
  ).allMatches(source).toList();
  final addresses = RegExp(
    r'`(0Q[A-Za-z0-9_-]{46})`',
  ).allMatches(source).toList();
  if (phrases.length != 2 || addresses.length != 2) {
    throw StateError('Expected two test wallets');
  }
  for (var i = 0; i < 2; i++) {
    test(
      'TON SDK rejects, retries, verifies and disconnects wallet ${i + 1}',
      () async {
        await _roundTrip(phrases[i].group(1)!, addresses[i].group(1)!);
      },
      timeout: const Timeout(Duration(minutes: 2)),
    );
  }
}
