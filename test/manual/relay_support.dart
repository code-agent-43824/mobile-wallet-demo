import 'dart:convert';
import 'dart:io';

// Flutter 3.50 migration is tracked in docs/PLAN.md.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mobile_wallet_demo/src/blockchain/blockchain_provider.dart';
import 'package:mobile_wallet_demo/src/blockchain/network_config.dart';
import 'package:mobile_wallet_demo/src/key_storage/phone_secure_vault.dart';
import 'package:mobile_wallet_demo/src/walletconnect/reown_wallet_connect_service.dart';
import 'package:reown_walletkit/reown_walletkit.dart'
    show PairingMetadata, ReownWalletKit;

// Widget tests normally block HTTP. Use the system proxy and trusted CAs
// for the relay. The peer's status endpoint is loopback-only.
class _RelayHttp extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) {
    final client = super.createHttpClient(context);
    client.findProxy = (url) => url.host == '127.0.0.1'
        ? 'DIRECT'
        : HttpClient.findProxyFromEnvironment(url);
    client.connectionTimeout = const Duration(seconds: 15);
    return client;
  }
}

class OfflineEth implements BlockchainProvider {
  @override
  Future<WalletChainSnapshot> loadSnapshot({
    required EvmNetwork network,
    required String address,
  }) async => WalletChainSnapshot(
    network: network,
    address: address,
    nativeBalanceWei: BigInt.zero,
    nativeBalanceFormatted: '0',
    baseFeeGwei: 1,
    providerLabel: 'fixture',
    fetchedAtUtc: DateTime.now().toUtc(),
    tokenBalances: const [],
    recentTransactions: const [],
  );
}

void _plugins(WidgetTester t) {
  final messenger = t.binding.defaultBinaryMessenger;
  FlutterSecureStorage.setMockInitialValues({});
  messenger.setMockMethodCallHandler(
    const MethodChannel('walletconnect_pay'),
    (c) async => true,
  );
  messenger.setMockMethodCallHandler(
    const MethodChannel('dev.fluttercommunity.plus/connectivity'),
    (c) async => ['ethernet'],
  );
  messenger.setMockMethodCallHandler(
    const MethodChannel('dev.fluttercommunity.plus/connectivity_status'),
    (c) async => null,
  );
  messenger.setMockMethodCallHandler(
    const MethodChannel('dev.fluttercommunity.plus/package_info'),
    (c) async => {
      'appName': 'Wallet Demo QA',
      'packageName': 'com.example.mobile_wallet_demo',
      'version': '0.0.0',
      'buildNumber': '0',
    },
  );
}

void checkRelay(bool ok) {
  if (!ok) throw StateError('Unexpected local relay state');
}

// Do not pass the recovery phrase, PIN, pairing URI or message on the command line.
({String words, String address}) relayFixture(RegExp address) {
  final index = int.parse(Platform.environment['WALLET']!) - 1;
  final source = File('testwallets-sepolia.md').readAsStringSync();
  String pick(RegExp pattern) {
    final matches = pattern.allMatches(source).toList();
    checkRelay(matches.length == 2 && (index == 0 || index == 1));
    return matches[index].group(1)!;
  }

  return (
    words: pick(RegExp(r'^```\n([a-z]+(?: [a-z]+){11})\n```', multiLine: true)),
    address: pick(address),
  );
}

// The UI uses a fake clock. Give the live relay time to deliver events too.
Future<void> pumpRelay(WidgetTester t) async {
  if (t.binding is LiveTestWidgetsFlutterBinding) {
    await t.pump(const Duration(milliseconds: 300));
    return;
  }
  await t.runAsync(() async {
    await Future<void>.delayed(const Duration(milliseconds: 150));
  });
  await t.pump(const Duration(milliseconds: 150));
}

Future<Map> relayPeer(WidgetTester t, String stage, {int port = 18374}) async {
  for (int i = 0; i < 240; i++) {
    final data = await t.runAsync(() async {
      final client = _RelayHttp().createHttpClient(null);
      try {
        final request = await client.getUrl(
          Uri.parse('http://127.0.0.1:$port/check'),
        );
        final response = await request.close();
        return jsonDecode(await utf8.decodeStream(response)) as Map;
      } finally {
        client.close(force: true);
      }
    });
    if (data == null || data['state'] == 'failed') {
      throw StateError('dApp failed');
    }
    if (data['state'] == stage ||
        (stage == 'reply' && data['state'] == 'done')) {
      return data;
    }
    await pumpRelay(t);
  }
  throw StateError('dApp timeout');
}

class RelayUi {
  RelayUi(this.t);
  final WidgetTester t;

  Future<void> waitFor(bool Function() ready) async {
    final attempts = t.binding is LiveTestWidgetsFlutterBinding ? 1500 : 240;
    for (int i = 0; i < attempts; i++) {
      if (ready()) return;
      await pumpRelay(t);
    }
    throw StateError('UI timeout');
  }

  Future<void> tap(Finder f) async {
    await waitFor(() => f.evaluate().isNotEmpty);
    await t.ensureVisible(f.last);
    await pumpRelay(t);
    await waitFor(() => f.last.hitTestable().evaluate().isNotEmpty);
    await t.tap(f.last);
    await pumpRelay(t);
    await pumpRelay(t);
  }

  Future<void> press(String text) => tap(find.text(text));
}

void runRelayTest(
  String name,
  String id,
  Future<void> Function(WidgetTester, ReownWalletConnectService) check,
) {
  testWidgets(name, (t) async {
    _plugins(t);
    await t.binding.setSurfaceSize(const Size(410, 850));
    addTearDown(() => t.binding.setSurfaceSize(null));
    PhoneSecureVault.debugIterationsOverride = 2;
    addTearDown(() => PhoneSecureVault.debugIterationsOverride = null);
    debugPrint('LOCAL_${id}_RELAY');
    final projectId =
        jsonDecode(
              File('dart_defines.json').readAsStringSync(),
            )['WC_PROJECT_ID']
            as String;
    final kit = await t.runAsync(
      () => HttpOverrides.runWithHttpOverrides(() async {
        final kit = await ReownWalletKit.createInstance(
          projectId: projectId,
          memoryStore: true,
          metadata: const PairingMetadata(
            name: 'Wallet Demo QA',
            description: 'Wallet testnet QA',
            url: 'https://github.com/code-agent-43824/mobile-wallet-demo',
            icons: [],
          ),
        );
        if (!kit.core.relayClient.isConnected) {
          await kit.core.relayClient.connect();
        }
        checkRelay(kit.core.relayClient.isConnected);
        return kit;
      }, _RelayHttp()),
    );
    if (kit == null) throw StateError('Relay unavailable');
    final service = ReownWalletConnectService.withKit(kit, listen: true);
    try {
      await HttpOverrides.runWithHttpOverrides(
        () => check(t, service),
        _RelayHttp(),
      );
    } finally {
      await t.runAsync(() async {
        await kit.core.relayClient.disconnect();
        await service.dispose();
      });
    }
    debugPrint('LOCAL_${id}_DONE');
  }, timeout: const Timeout(Duration(minutes: 4)));
}
