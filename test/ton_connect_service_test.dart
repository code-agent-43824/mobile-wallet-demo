import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:blockchain_utils/blockchain_utils.dart' show SessionCrypto;
import 'package:convert/convert.dart';
import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:mobile_wallet_demo/src/phrase/phrase_keys.dart';
import 'package:mobile_wallet_demo/src/errors/app_error.dart';
import 'package:mobile_wallet_demo/src/key_storage/secure_key_value_store.dart';
import 'package:mobile_wallet_demo/src/ton/ton_account.dart';
import 'package:mobile_wallet_demo/src/ton/ton_connect_service.dart';
import 'package:mobile_wallet_demo/src/ton/ton_requests.dart';
import 'package:mobile_wallet_demo/src/transactions/transaction_service.dart';
import 'package:ton_dart/ton_dart.dart' hide TonAccount;

import 'fixtures/ton_test_vectors.dart';

final _bridge = Uri.parse('https://relay.example/bridge');
final _account = TonAccount(
  hex.decode(
    'f6c450a16bb1c514e22f1977e390a3025599aa1e7b00068a6aacf2119484c1bd',
  ),
);

void main() {
  test(
    'TON Connect proves the account, restores the encrypted session and rejects replay',
    () async {
      final peer = SessionCrypto.generate();
      addTearDown(peer.clean);
      final store = InMemorySecureKeyValueStore();
      final bus = _Bridge(peer);
      final service = TonConnectService(
        store: store,
        client: bus,
        bridge: _bridge,
      );
      final proposal = await service.inspect(_link(peer.sessionId));
      expect(proposal.domain, 'demo.example');
      expect(proposal.proof, 'challenge');
      final algorithm = Ed25519();
      final seed = PhraseKeys.tonPrivateSeed(
        tonTestMnemonic,
        TonKeyScheme.native,
      );
      final key = await algorithm.newKeyPairFromSeed(seed);
      seed.fillRange(0, seed.length, 0);
      addTearDown(key.destroy);
      Future<Uint8List> sign(Uint8List hash) async =>
          Uint8List.fromList((await algorithm.sign(hash, keyPair: key)).bytes);
      final session = await service.connect(
        proposal: proposal,
        account: _account,
        platform: 'android',
        sign: sign,
      );
      expect(session.matches(_account), isTrue);
      final connect = bus.replies.single;
      expect(connect['event'], 'connect');
      final items = (connect['payload'] as Map)['items'] as List;
      final address = items[0] as Map;
      expect(address['address'], _account.rawAddress);
      expect(address['network'], '-3');
      expect(
        Cell.fromBase64(address['walletStateInit'] as String).hash(),
        _account.wallet.address.hash,
      );
      final proof = (items[1] as Map)['proof'] as Map;
      final proofHash = TonConnectUtils.tonProofSigningHash(
        TonConnectUtils.buildTonProofMessage(
          address: _account.wallet.address,
          domain: 'demo.example',
          timestamp: proof['timestamp'] as int,
          payload: utf8.encode('challenge'),
        ),
      );
      expect(
        await _account.verify(
          proofHash,
          base64Decode(proof['signature'] as String),
        ),
        isTrue,
      );
      expect((items[2] as Map)['error'], containsPair('code', 400));

      await _until(() => bus.events != null);
      bus.deliver(session.id, '4', method: 'signData');
      await _until(() => service.pending.isNotEmpty);
      final request = service.pending.single;
      final data = TonSignData.parse(
        account: _account,
        domain: session.domain,
        payload: request.payload,
      );
      await service.reply(
        request,
        await data.approve(sign, timestamp: service.nowSeconds),
      );
      expect(bus.replies.last['id'], '4');
      expect(
        (bus.replies.last['result'] as Map)['address'],
        _account.rawAddress,
      );
      service.dispose();

      final restoredBus = _Bridge(peer);
      final restored = TonConnectService(
        store: store,
        client: restoredBus,
        bridge: _bridge,
      );
      addTearDown(restored.dispose);
      await restored.init();
      expect(restored.sessions.single.id, session.id);
      await _until(() => restoredBus.events != null);
      restoredBus.deliver(session.id, '4', method: 'signData');
      restoredBus.deliver(session.id, '5', method: 'sendTransaction');
      await _until(() => restored.pending.isNotEmpty);
      expect(restored.pending.single.id, '5');
      expect(restored.pending.single.method, TonDappMethod.transaction);
      await restored.reject(restored.pending.single);
      expect((restoredBus.replies.last['error'] as Map)['code'], 300);
      await restored.disconnect(restored.sessions.single);
      expect(restoredBus.replies.last['event'], 'disconnect');
      expect(await store.read(TonConnectService.storageKey), '[]');
    },
  );

  test(
    'does not prove a different origin or connect a mismatched network',
    () async {
      final peer = SessionCrypto.generate();
      addTearDown(peer.clean);
      final bus = _Bridge(peer)..manifestSite = 'https://other.example';
      final service = TonConnectService(
        store: InMemorySecureKeyValueStore(),
        client: bus,
        bridge: _bridge,
      );
      addTearDown(service.dispose);
      await expectLater(
        service.inspect(_link(peer.sessionId)),
        _error(AppErrorCode.tonRequestInvalid),
      );
      bus.manifestSite = 'https://demo.example';
      final proposal = await service.inspect(
        _link(peer.sessionId, network: '-239'),
      );
      await expectLater(
        service.connect(
          proposal: proposal,
          account: _account,
          platform: 'android',
          sign: (_) async => fail('Wrong network was offered to the signer'),
        ),
        _error(AppErrorCode.tonOtherNetwork),
      );
      expect(bus.replies, isEmpty);
    },
  );
}

Matcher _error(AppErrorCode code) => throwsA(
  isA<TransactionFailure>().having((value) => value.errorCode, 'code', code),
);

String _link(String id, {String network = '-3'}) => Uri(
  scheme: 'tc',
  queryParameters: {
    'v': '2',
    'id': id,
    'r': jsonEncode({
      'manifestUrl': 'https://demo.example/tonconnect-manifest.json',
      'items': [
        {'name': 'ton_addr', 'network': network},
        {'name': 'ton_proof', 'payload': 'challenge'},
        {'name': 'future_item'},
      ],
    }),
  },
).toString();

Future<void> _until(bool Function() ready) async {
  final deadline = DateTime.now().add(const Duration(seconds: 2));
  while (!ready()) {
    if (DateTime.now().isAfter(deadline)) fail('Bridge event did not arrive');
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
}

class _Bridge extends http.BaseClient {
  _Bridge(this.peer);

  final SessionCrypto peer;
  final replies = <Map<String, dynamic>>[];
  String manifestSite = 'https://demo.example';
  StreamController<List<int>>? events;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    if (request.url.host == 'demo.example') {
      return http.StreamedResponse(
        Stream.value(
          utf8.encode(jsonEncode({'url': manifestSite, 'name': 'Demo dApp'})),
        ),
        200,
      );
    }
    expect(request.url.host, _bridge.host);
    if (request.method == 'GET') {
      expect(request.url.path, '/bridge/events');
      events = StreamController<List<int>>();
      return http.StreamedResponse(events!.stream, 200);
    }
    expect(request.url.path, '/bridge/message');
    expect(request.url.queryParameters['to'], peer.sessionId);
    final raw = await request.finalize().bytesToString();
    final plaintext = peer.decryptFromBase64(
      hex.decode(request.url.queryParameters['client_id']!),
      raw,
    )!;
    replies.add(jsonDecode(plaintext) as Map<String, dynamic>);
    return http.StreamedResponse(const Stream.empty(), 200);
  }

  void deliver(String walletId, String id, {required String method}) {
    final plaintext = jsonEncode({
      'id': id,
      'method': method,
      'params': [
        jsonEncode({'type': 'text', 'text': 'hello'}),
      ],
    });
    final sealed = peer.encryptToBase64(hex.decode(walletId), plaintext);
    events!.add(
      utf8.encode(
        'id: $id\r\ndata: ${jsonEncode({'from': peer.sessionId, 'message': sealed})}\r\n\r\n',
      ),
    );
  }

  @override
  void close() => unawaited(events?.close());
}
