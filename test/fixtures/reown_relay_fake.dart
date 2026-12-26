// The relay side of Reown's core, for tests that give
// ReownWalletConnectService a kit of their own.
import 'package:reown_core/heartbit/heartbeat.dart';
import 'package:reown_core/heartbit/i_heartbeat.dart';
import 'package:reown_core/relay_client/i_relay_client.dart';
import 'package:reown_walletkit/reown_walletkit.dart';

/// A relay link the test drops and lets back; connected from the start.
class FakeRelayClient implements IRelayClient {
  @override
  final Event<EventArgs> onRelayClientConnect = Event();
  @override
  final Event<EventArgs> onRelayClientDisconnect = Event();
  @override
  final Event<ErrorEvent> onRelayClientError = Event();

  @override
  bool isConnected = true;

  /// False fails every attempt to connect, as a phone without a network.
  bool reachable = true;
  int attempts = 0;

  /// The socket closes; Reown says nothing until its next heartbeat.
  void drop() => isConnected = false;

  @override
  Future<void> connect({String? relayUrl}) async {
    attempts++;
    isConnected = reachable;
    if (reachable) {
      onRelayClientConnect.broadcast();
    } else {
      onRelayClientError.broadcast(ErrorEvent('unreachable'));
    }
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class FakeReownCore implements IReownCore {
  final relay = FakeRelayClient();
  final _heartbeat = HeartBeat();

  @override
  IRelayClient get relayClient => relay;
  @override
  IHeartBeat get heartbeat => _heartbeat;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
