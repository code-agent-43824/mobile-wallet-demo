// The relay link of the real Reown client, against a WebSocket server on this
// machine that the test stops and starts.
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mobile_wallet_demo/src/errors/app_error.dart';
import 'package:mobile_wallet_demo/src/walletconnect/reown_wallet_connect_service.dart';
import 'package:mobile_wallet_demo/src/walletconnect/wallet_connect_service.dart';

/// Answers every relay call and remembers the topics it was asked to follow.
class _Relay {
  _Relay(this.port);

  int port;
  HttpServer? _server;
  final _sockets = <WebSocket>[];
  final subscribed = <String>[];

  /// The sockets open now never answer again; new ones do.
  void silence() => _silent.addAll(_sockets);
  final _silent = <WebSocket>{};

  Future<void> start() async {
    final server = _server = await HttpServer.bind(
      InternetAddress.loopbackIPv4,
      port,
    );
    port = server.port;
    server.transform(WebSocketTransformer()).listen((socket) {
      _sockets.add(socket);
      socket.listen((message) {
        if (_silent.contains(socket)) return;
        final call = jsonDecode(message as String) as Map<String, dynamic>;
        final params = call['params'];
        if (params is Map) {
          subscribed.addAll([
            if (params['topic'] case final String topic) topic,
            if (params['topics'] case final List<dynamic> topics)
              ...topics.cast<String>(),
          ]);
        }
        socket.add(
          jsonEncode({'id': call['id'], 'jsonrpc': '2.0', 'result': 'ok'}),
        );
      });
    });
  }

  /// Closes the sockets with [code] and, unless [listening], the port too.
  Future<void> drop(int code, {bool listening = false}) async {
    if (!listening) {
      await _server?.close();
      _server = null;
    }
    for (final socket in _sockets) {
      await socket.close(code);
    }
    _sockets.clear();
  }
}

const _uriTail =
    '@2?relay-protocol=irn&symKey='
    '587d5484ce2a2a6ee3ba1962fdd7e8588e06200c46823bd18fbd67def96ad303';

void main() {
  final messenger =
      TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;

  setUp(() {
    // The test binding answers every HTTP request itself; the relay is real.
    HttpOverrides.global = null;
    for (final (name, answer) in <(String, Object?)>[
      ('dev.fluttercommunity.plus/connectivity', ['wifi']),
      ('dev.fluttercommunity.plus/connectivity_status', null),
      (
        'dev.fluttercommunity.plus/package_info',
        {
          'appName': 'Wallet Demo',
          'packageName': 'demo',
          'version': '1',
          'buildNumber': '1',
        },
      ),
      ('walletconnect_pay', true),
    ]) {
      messenger.setMockMethodCallHandler(
        MethodChannel(name),
        (call) async => answer,
      );
    }
    messenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/shared_preferences'),
      (call) async =>
          call.method.startsWith('getAll') ? <String, Object>{} : true,
    );
  });

  Future<void> until(
    ReownWalletConnectService service,
    WalletConnectRelayState state,
  ) async {
    if (service.relayState == state) return;
    await service.relayStateChanges
        .firstWhere((value) => value == state)
        .timeout(const Duration(seconds: 20));
  }

  test('offline at start, connects on retry, reports a drop and pairs with a '
      'new URI after recovery', () async {
    final relay = _Relay(0);
    await relay.start();
    await relay.drop(1000);
    final service = ReownWalletConnectService(
      projectId: 'test',
      relayUrl: 'ws://127.0.0.1:${relay.port}',
    );
    addTearDown(service.dispose);
    addTearDown(() => relay.drop(1000));
    final states = <WalletConnectRelayState>[];
    service.relayStateChanges.listen(states.add);

    // Cold start without a connection.
    await service.init();
    await pumpEventQueue();
    expect(states, [
      WalletConnectRelayState.connecting,
      WalletConnectRelayState.offline,
    ]);
    await expectLater(
      service.pair(uri: 'wc:${'a' * 64}$_uriTail'),
      throwsA(
        isA<WalletConnectServiceException>().having(
          (failure) => failure.errorCode,
          'errorCode',
          AppErrorCode.wcNotInitialized,
        ),
      ),
    );

    // The network is back: a retry connects.
    await relay.start();
    await service.reconnect();
    expect(service.relayState, WalletConnectRelayState.ready);

    // A close Reown does not recover from by itself.
    await relay.drop(4001, listening: true);
    await until(service, WalletConnectRelayState.offline);

    // Pairing brings the link back first.
    final topic = 'b' * 64;
    await service.pair(uri: 'wc:$topic$_uriTail');
    expect(service.relayState, WalletConnectRelayState.ready);
    expect(relay.subscribed, contains(topic));
  }, timeout: const Timeout(Duration(minutes: 1)));

  // What a phone is left with when it moves from mobile data to Wi-Fi.
  test('pairs over a new link when the open one no longer answers', () async {
    final relay = _Relay(0);
    await relay.start();
    final service = ReownWalletConnectService(
      projectId: 'test',
      relayUrl: 'ws://127.0.0.1:${relay.port}',
    );
    addTearDown(service.dispose);
    addTearDown(() => relay.drop(1000));
    await service.init();
    expect(service.relayState, WalletConnectRelayState.ready);

    relay.silence();
    final topic = 'c' * 64;
    await service.pair(uri: 'wc:$topic$_uriTail');
    expect(service.relayState, WalletConnectRelayState.ready);
    while (!relay.subscribed.contains(topic)) {
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
  }, timeout: const Timeout(Duration(seconds: 40)));
}
