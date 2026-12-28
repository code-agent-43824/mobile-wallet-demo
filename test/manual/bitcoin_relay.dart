// Manual only, via qa170/local_btc.sh. The UI, WalletKit, relay and Node
// dApp are real. No native plugins or blockchain services are needed.
import 'dart:convert';
import 'dart:io';
import 'dart:math';

// Flutter 3.50 migration is tracked in docs/PLAN.md.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mobile_wallet_demo/src/app.dart';
import 'package:mobile_wallet_demo/src/bitcoin/bitcoin_hd.dart';
import 'package:mobile_wallet_demo/src/bitcoin/bitcoin_network.dart';
import 'package:mobile_wallet_demo/src/bitcoin/bitcoin_psbt.dart';
import 'package:mobile_wallet_demo/src/blockchain/blockchain_provider.dart';
import 'package:mobile_wallet_demo/src/blockchain/network_config.dart';
import 'package:mobile_wallet_demo/src/key_storage/bitcoin_key_store.dart';
import 'package:mobile_wallet_demo/src/key_storage/phone_secure_vault.dart';
import 'package:mobile_wallet_demo/src/key_storage/secure_key_value_store.dart';
import 'package:mobile_wallet_demo/src/phrase/phrase_keys.dart';
import 'package:mobile_wallet_demo/src/walletconnect/reown_wallet_connect_service.dart';
import 'package:reown_walletkit/reown_walletkit.dart'
    show PairingMetadata, ReownWalletKit;

import '../fixtures/bitcoin_dapp_kit.dart' show BitcoinDappKit;
import '../fixtures/bitcoin_explorer_fake.dart' show FakeBitcoinExplorer;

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

class _OfflineEth implements BlockchainProvider {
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

void _require(bool ok) {
  if (!ok) throw StateError('Unexpected local Bitcoin test state');
}

// Do not pass the recovery phrase, PIN, pairing URI or message on the command line.
({String words, String address}) _fixture() {
  final index = int.parse(Platform.environment['WALLET']!) - 1;
  final source = File('testwallets-sepolia.md').readAsStringSync();
  String pick(RegExp pattern) {
    final matches = pattern.allMatches(source).toList();
    _require(matches.length == 2 && (index == 0 || index == 1));
    return matches[index].group(1)!;
  }

  return (
    words: pick(RegExp(r'^```\n([a-z]+(?: [a-z]+){11})\n```', multiLine: true)),
    address: pick(RegExp(r'`(tb1q[a-z0-9]{38})`')),
  );
}

// The UI uses a fake clock. Give the live relay time to deliver events too.
Future<void> _pump(WidgetTester t) async {
  await t.runAsync(() async {
    await Future<void>.delayed(const Duration(milliseconds: 150));
  });
  await t.pump(const Duration(milliseconds: 150));
}

Future<Map> _peer(WidgetTester t, String stage) async {
  for (int i = 0; i < 240; i++) {
    final data = await t.runAsync(() async {
      final client = _RelayHttp().createHttpClient(null);
      try {
        final request = await client.getUrl(
          Uri.parse('http://127.0.0.1:18374/check'),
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
    await _pump(t);
  }
  throw StateError('dApp timeout');
}

Future<void> _check(WidgetTester t, ReownWalletConnectService service) async {
  Future<void> waitFor(bool Function() ready) async {
    for (int i = 0; i < 240; i++) {
      if (ready()) return;
      await _pump(t);
    }
    throw StateError('UI timeout');
  }

  Future<void> tap(Finder f) async {
    await waitFor(() => f.evaluate().isNotEmpty);
    await t.ensureVisible(f.last);
    await _pump(t);
    await waitFor(() => f.last.hitTestable().evaluate().isNotEmpty);
    await t.tap(f.last);
    await _pump(t);
    await _pump(t);
  }

  Future<void> press(String text) => tap(find.text(text));

  final (:words, :address) = _fixture();
  final pin = (100000 + Random.secure().nextInt(900000)).toString();
  final keys = PhraseKeys.deriveSync(words);
  final seg = keys.bitcoinAccount(BitcoinPurpose.bip84, BitcoinChain.testnet4)!;
  _require(seg.address(index: 0) == address);
  final store = InMemorySecureKeyValueStore();
  final vault = PhoneSecureVault(store: store);
  final wallet = await vault.importWallet(mnemonic: words, pin: pin);
  vault.lock();
  await BitcoinKeyStore(store: store).remember(
    walletAddress: wallet.address,
    keys: BitcoinWalletKeys(accounts: keys.bitcoinAccounts),
  );
  final explorer = FakeBitcoinExplorer()
    ..coins[address] = [(txid: 'a' * 64, vout: 0, value: 100000)];
  final client = explorer.client();
  addTearDown(client.close);
  await t.pumpWidget(
    MobileWalletDemoApp(
      locale: const Locale('ru'),
      store: store,
      blockchainProvider: _OfflineEth(),
      bitcoinClient: client,
      bitcoinReader: FakeBitcoinExplorer.reader(client),
      walletConnectService: service,
    ),
  );
  await press('Ethereum Mainnet');
  await press('Bitcoin');
  await press('Подключения WalletConnect');
  debugPrint('LOCAL_BTC_PAIR');
  final pair = await _peer(t, 'pair');
  final field = find.byType(TextField).last;
  await t.enterText(field, pair['uri'] as String);
  FocusManager.instance.primaryFocus?.unfocus();
  await _pump(t);
  _require(t.widget<TextField>(field).controller!.text == pair['uri']);
  await press('Подключить dApp');
  await waitFor(() => service.bitcoinProposals.isNotEmpty);
  final proposal = service.bitcoinProposals.single;
  _require(
    proposal.requiredChains.single == BitcoinDappKit.testnet4 &&
        proposal.requiredMethods.length == 2 &&
        proposal.requiredMethods.contains('signMessage') &&
        proposal.requiredMethods.contains('signPsbt'),
  );
  await press('QA170');
  await press('Подключить dApp');
  debugPrint('LOCAL_BTC_ACCOUNT');
  final pending = await _peer(t, 'request');
  final message = pending['message'] as String;
  _require(pending['account'] == address && message == pair['message']);
  await waitFor(() => service.bitcoinRequests.isNotEmpty);
  final request = service.bitcoinRequests.single;
  _require(
    request.chainId == BitcoinDappKit.testnet4 &&
        request.method == 'signMessage',
  );
  final params = request.params.single as Map;
  _require(params['account'] == address && params['message'] == message);
  debugPrint('LOCAL_BTC_REVIEW');
  await press('Подпись сообщения');
  await waitFor(() => find.text(message).evaluate().isNotEmpty);
  _require(service.bitcoinRequests.single.id == request.id);
  Future<void> confirm(String label) async {
    await press('Подписать');
    for (final digit in pin.split('')) {
      await tap(find.byKey(ValueKey<String>('pin-key-$digit')));
    }
    await press('Подтвердить');
    final done = find.byKey(const ValueKey<String>('confirm-done'));
    await waitFor(
      () => find
          .descendant(of: done, matching: find.text(label))
          .evaluate()
          .isNotEmpty,
    );
    await tap(find.descendant(of: done, matching: find.text('Продолжить')));
    await waitFor(() => done.evaluate().isEmpty);
  }

  debugPrint('LOCAL_BTC_SIGN');
  await confirm('Сообщение подписано.');
  debugPrint('LOCAL_BTC_REPLY');
  // The peer requests a PSBT only after verifying the BIP-137 signature.
  final next = await _peer(t, 'psbt');
  _require(next['message'] == message && next['account'] == address);
  await waitFor(
    () =>
        service.bitcoinRequests.length == 1 &&
        service.bitcoinRequests.single.id != request.id,
  );
  debugPrint('LOCAL_BTC_PSBT_REVIEW');
  final second = service.bitcoinRequests.single;
  _require(
    second.chainId == BitcoinDappKit.testnet4 &&
        second.method == 'signPsbt' &&
        second.topic == request.topic,
  );
  final fields = second.params.single as Map;
  final signing = (fields['signInputs'] as List).single as Map;
  _require(
    fields['account'] == address &&
        fields['broadcast'] == false &&
        signing['index'] == 0 &&
        signing['address'] == address &&
        (signing['sighashTypes'] as List).single == 1,
  );
  // Never approve arbitrary relay input, even in this test-only wallet.
  const payee = 'tb1qw508d6qejxtdg4y5r3zarvary0c5xw7kxpjzsx';
  final state = await FakeBitcoinExplorer.reader(client).read([seg]);
  final review = BitcoinPsbt.read(fields['psbt'] as String, state);
  final input = review.inputs.single;
  _require(
    input.txid == 'd' * 64 &&
        input.vout == 0 &&
        input.owner?.address == address &&
        input.amount == BigInt.from(50000) &&
        review.outputs.length == 2 &&
        review.outputs.first.address == payee &&
        !review.outputs.first.ours &&
        review.outputs.first.amount == BigInt.from(30000) &&
        review.outputs.last.owner?.address == address &&
        review.change == BigInt.from(19800) &&
        review.fee == BigInt.from(200),
  );
  await press('Подпись PSBT');
  for (final label in [
    'С ваших адресов: 0.0005 tBTC',
    '0.0003 tBTC',
    payee,
    '0.000198 tBTC · сдача на ваш адрес',
    address,
    'Комиссия: 0.000002 tBTC',
  ]) {
    await waitFor(() => find.text(label).evaluate().isNotEmpty);
  }
  _require(
    service.bitcoinRequests.single.id == second.id &&
        find.text('Подписать и отправить').evaluate().isEmpty,
  );
  debugPrint('LOCAL_BTC_PSBT_SIGN');
  await confirm('PSBT подписан.');
  debugPrint('LOCAL_BTC_PSBT_REPLY');
  final verified = await _peer(t, 'reply');
  _require(verified['message'] == message && verified['account'] == address);
  debugPrint('LOCAL_BTC_DISCONNECT');
  await _peer(t, 'done');
  await waitFor(
    () => service.bitcoinSessions.isEmpty && service.bitcoinRequests.isEmpty,
  );
  _require(explorer.broadcasts.isEmpty);
  await t.pumpWidget(const SizedBox.shrink());
}

void main() {
  testWidgets('testnet4 signMessage and signPsbt via the public relay', (
    t,
  ) async {
    _plugins(t);
    await t.binding.setSurfaceSize(const Size(410, 850));
    addTearDown(() => t.binding.setSurfaceSize(null));
    PhoneSecureVault.debugIterationsOverride = 2;
    addTearDown(() => PhoneSecureVault.debugIterationsOverride = null);
    debugPrint('LOCAL_BTC_RELAY');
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
            description: 'Bitcoin testnet4 QA',
            url: 'https://github.com/code-agent-43824/mobile-wallet-demo',
            icons: [],
          ),
        );
        if (!kit.core.relayClient.isConnected) {
          await kit.core.relayClient.connect();
        }
        _require(kit.core.relayClient.isConnected);
        return kit;
      }, _RelayHttp()),
    );
    if (kit == null) throw StateError('Relay unavailable');
    final service = ReownWalletConnectService.withKit(kit, listen: true);
    try {
      await HttpOverrides.runWithHttpOverrides(
        () => _check(t, service),
        _RelayHttp(),
      );
    } finally {
      await t.runAsync(() async {
        await kit.core.relayClient.disconnect();
        await service.dispose();
      });
    }
    debugPrint('LOCAL_BTC_DONE');
  }, timeout: const Timeout(Duration(minutes: 4)));
}
