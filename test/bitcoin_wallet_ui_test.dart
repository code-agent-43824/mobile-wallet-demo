import 'dart:convert';

// Flutter 3.50 migration is tracked in docs/PLAN.md.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:mobile_wallet_demo/src/app.dart';
import 'package:mobile_wallet_demo/src/bitcoin/bitcoin_chain_preference.dart';
import 'package:mobile_wallet_demo/src/bitcoin/bitcoin_explorer_client.dart';
import 'package:mobile_wallet_demo/src/blockchain/blockchain_provider.dart';
import 'package:mobile_wallet_demo/src/blockchain/network_config.dart';
import 'package:mobile_wallet_demo/src/key_storage/bitcoin_key_store.dart';
import 'package:mobile_wallet_demo/src/key_storage/phone_secure_vault.dart';
import 'package:mobile_wallet_demo/src/key_storage/secure_key_value_store.dart';

class _FakeBlockchainProvider implements BlockchainProvider {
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
    providerLabel: 'fake-rpc.local',
    fetchedAtUtc: DateTime.utc(2026, 12, 8),
    tokenBalances: const <TokenBalanceSnapshot>[],
    recentTransactions: const <RecentTransactionSnapshot>[],
  );
}

/// An explorer that holds one confirmed 100 000 sat coin for any address
/// and accepts any transaction.
class _Explorer {
  final broadcasts = <String>[];
  final txid = 'c' * 64;
  bool down = false;

  BitcoinExplorerClient client() => BitcoinExplorerClient(
    client: MockClient((request) async {
      if (down) return http.Response('down', 503);
      final path = request.url.path;
      if (request.method == 'POST' && path.endsWith('/tx')) {
        broadcasts.add(request.body);
        return http.Response(txid, 200);
      }
      if (path.endsWith('/utxo')) {
        return http.Response(
          jsonEncode([
            {
              'txid': 'a' * 64,
              'vout': 0,
              'value': 100000,
              'status': {'confirmed': true},
            },
          ]),
          200,
        );
      }
      if (path.endsWith('/txs')) return http.Response('[]', 200);
      if (path.endsWith('/fee-estimates')) {
        return http.Response('{"3": 2.0}', 200);
      }
      if (path.endsWith('/status')) {
        return http.Response('{"confirmed": false}', 200);
      }
      if (path.contains('/address/')) {
        return http.Response(
          jsonEncode({
            'chain_stats': {'funded_txo_sum': 100000, 'spent_txo_sum': 0},
            'mempool_stats': {'funded_txo_sum': 0, 'spent_txo_sum': 0},
          }),
          200,
        );
      }
      return http.Response('not found', 404);
    }),
  );
}

Future<void> _tap(WidgetTester tester, Finder finder) async {
  await tester.ensureVisible(finder.last);
  await tester.pumpAndSettle();
  await tester.tap(finder.last);
  await tester.pumpAndSettle();
}

/// The shared confirmation sheet: the PIN, then its result step.
Future<void> _confirmWithPin(WidgetTester tester, String result) async {
  for (final digit in '1234'.split('')) {
    await tester.tap(find.byKey(ValueKey<String>('pin-key-$digit')));
    await tester.pump();
  }
  await _tap(tester, find.text('Подтвердить'));
  expect(find.text(result), findsOneWidget);
  await _tap(tester, find.text('Продолжить'));
}

void main() {
  setUp(() => PhoneSecureVault.debugIterationsOverride = 2);
  tearDown(() => PhoneSecureVault.debugIterationsOverride = null);

  testWidgets(
    'Bitcoin: turned on with the PIN, sends, speeds up and falls back to the cache',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(430, 1400));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final store = InMemorySecureKeyValueStore();
      final explorer = _Explorer();
      await tester.pumpWidget(
        MobileWalletDemoApp(
          locale: const Locale('ru'),
          store: store,
          blockchainProvider: _FakeBlockchainProvider(),
          bitcoinClient: explorer.client(),
        ),
      );
      await tester.pumpAndSettle();
      await _tap(tester, find.text('Создать кошелёк'));
      final fields = find.byType(TextField);
      await tester.enterText(fields.at(0), '1234');
      await tester.enterText(fields.at(1), '1234');
      await _tap(tester, find.text('Создать кошелёк'));
      await _tap(tester, find.text('Я сохранил seed-фразу'));
      await _tap(tester, find.text('Пока без биометрии'));

      // Bitcoin sits next to TON in the network picker.
      await _tap(tester, find.text('Ethereum Mainnet'));
      await _tap(tester, find.text('Bitcoin'));
      expect(await store.read(BitcoinKeyStore.storageKey), isNull);

      await _tap(tester, find.text('Включить Bitcoin'));
      await _confirmWithPin(tester, 'Bitcoin включён.');
      expect(await store.read(BitcoinKeyStore.storageKey), isNotNull);
      expect(
        find.byWidgetPredicate(
          (widget) =>
              widget is SelectableText &&
              (widget.data?.startsWith('tb1q') ?? false),
        ),
        findsOneWidget,
      );
      expect(find.text('0.001'), findsOneWidget);

      await _tap(tester, find.text('Отправить'));
      await tester.enterText(
        find.byType(TextField).at(0),
        'tb1qw508d6qejxtdg4y5r3zarvary0c5xw7kxpjzsx',
      );
      await tester.enterText(find.byType(TextField).at(1), '0.0004');
      await _tap(tester, find.text('Проверить перевод'));
      expect(
        find.text('Комиссия: 0.0000028 tBTC (2.0 сат/vB)'),
        findsOneWidget,
      );
      expect(find.text('Сдача на ваш адрес: 0.0005972 tBTC'), findsOneWidget);
      expect(explorer.broadcasts, isEmpty, reason: 'nothing before the PIN');

      await _tap(tester, find.text('Подписать и отправить'));
      await _confirmWithPin(tester, 'Перевод отправлен.');
      expect(explorer.broadcasts, hasLength(1));
      expect(explorer.broadcasts.single, startsWith('02000000000101'));
      expect(
        find.text('Последний перевод ждёт подтверждения.'),
        findsOneWidget,
      );
      expect(find.text(explorer.txid), findsOneWidget);

      // A waiting send can be sped up: the same coins, a higher fee.
      await _tap(tester, find.text('Ускорить'));
      expect(
        find.textContaining('Ускорить перевод: новая комиссия'),
        findsOneWidget,
      );
      await _confirmWithPin(tester, 'Перевод ускорен.');
      expect(explorer.broadcasts, hasLength(2));

      // With every explorer down the last read stays, marked, and sending
      // waits for a fresh one.
      explorer.down = true;
      await _tap(tester, find.byTooltip('Повторить'));
      expect(find.byIcon(Icons.cloud_off), findsOneWidget);
      expect(find.text('0.001'), findsOneWidget);

      // Mainnet: the same key's bc1q address, real-money warning, BTC, and
      // the choice is remembered.
      explorer.down = false;
      await _tap(tester, find.text('Bitcoin testnet4'));
      await _tap(tester, find.text('Bitcoin Mainnet'));
      expect(await store.read(BitcoinChainPreference.storageKey), 'mainnet');
      expect(find.textContaining('Mainnet — настоящие биткоины'), findsOne);
      expect(
        find.byWidgetPredicate(
          (widget) =>
              widget is SelectableText &&
              (widget.data?.startsWith('bc1q') ?? false),
        ),
        findsOneWidget,
      );
      expect(find.text('BTC'), findsOneWidget);
      expect(
        find.text('Последний перевод ждёт подтверждения.'),
        findsNothing,
        reason: 'the testnet4 send stays with testnet4',
      );

      // Leaving the page stops its confirmation polling.
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}
