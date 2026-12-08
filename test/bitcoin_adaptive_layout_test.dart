// The Bitcoin page and its sheets in every iPhone Duo pose, at the default
// and at double text size. Sizes and insets are the same Somnio measurements
// as in adaptive_layout_test.dart (docs/JOURNAL.md, 2026-11-25). A RenderFlex
// overflow anywhere fails the test, so walking the screens is the check.
// Flutter 3.50 migration is tracked in docs/PLAN.md.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:mobile_wallet_demo/src/app.dart';
import 'package:mobile_wallet_demo/src/bitcoin/bitcoin_explorer_client.dart';
import 'package:mobile_wallet_demo/src/blockchain/blockchain_provider.dart';
import 'package:mobile_wallet_demo/src/blockchain/network_config.dart';
import 'package:mobile_wallet_demo/src/key_storage/phone_secure_vault.dart';
import 'package:mobile_wallet_demo/src/key_storage/secure_key_value_store.dart';

const List<(String, Size, EdgeInsets)> _duoPoses = [
  ('closed, portrait', Size(466, 678), EdgeInsets.only(right: 84, bottom: 34)),
  ('closed, landscape', Size(678, 466), EdgeInsets.only(left: 84, bottom: 34)),
  ('open, portrait', Size(669, 951), EdgeInsets.only(top: 82, bottom: 34)),
  ('open, landscape', Size(951, 669), EdgeInsets.only(right: 84, bottom: 34)),
  ('open, Split View', Size(469, 669), EdgeInsets.only(bottom: 34)),
];

void _setPose(WidgetTester tester, Size size, EdgeInsets padding) {
  const ratio = 3.0;
  tester.view.devicePixelRatio = ratio;
  tester.view.physicalSize = size * ratio;
  final insets = FakeViewPadding(
    left: padding.left * ratio,
    top: padding.top * ratio,
    right: padding.right * ratio,
    bottom: padding.bottom * ratio,
  );
  tester.view.padding = insets;
  tester.view.viewPadding = insets;
  addTearDown(tester.view.reset);
}

class _Chain implements BlockchainProvider {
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

BitcoinExplorerClient _explorer() => BitcoinExplorerClient(
  client: MockClient((request) async {
    final path = request.url.path;
    if (path.endsWith('/utxo')) {
      return http.Response(
        '[{"txid":"${'a' * 64}","vout":0,"value":100000,'
        '"status":{"confirmed":true}}]',
        200,
      );
    }
    if (path.endsWith('/txs')) return http.Response('[]', 200);
    if (path.endsWith('/fee-estimates')) {
      return http.Response('{"3": 2.0}', 200);
    }
    return http.Response(
      '{"chain_stats":{"funded_txo_sum":100000,"spent_txo_sum":0},'
      '"mempool_stats":{"funded_txo_sum":0,"spent_txo_sum":0}}',
      200,
    );
  }),
);

Future<void> _tapShown(
  WidgetTester tester,
  Finder finder, {
  double scrollBy = 120,
}) async {
  // A list builds only what is on screen; scroll it until the target is.
  if (finder.evaluate().isEmpty) {
    await tester.scrollUntilVisible(
      finder,
      scrollBy,
      scrollable: find.byType(Scrollable).last,
    );
  }
  final target = finder.last;
  await tester.ensureVisible(target);
  await tester.pumpAndSettle();
  await tester.tap(target);
  await tester.pumpAndSettle();
}

void main() {
  setUp(() => PhoneSecureVault.debugIterationsOverride = 2);
  tearDown(() => PhoneSecureVault.debugIterationsOverride = null);

  for (final textScale in <double>[1, 2]) {
    for (final (name, size, padding) in _duoPoses) {
      testWidgets(
        'iPhone Duo $name, text ×$textScale: the Bitcoin page and sheets fit',
        (tester) async {
          _setPose(tester, size, padding);
          tester.platformDispatcher.textScaleFactorTestValue = textScale;
          addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
          await tester.pumpWidget(
            MobileWalletDemoApp(
              store: InMemorySecureKeyValueStore(),
              blockchainProvider: _Chain(),
              bitcoinClient: _explorer(),
              locale: const Locale('ru'),
            ),
          );
          await tester.pumpAndSettle();
          await _tapShown(tester, find.text('Создать кошелёк'));
          final fields = find.byType(TextField);
          await tester.enterText(fields.at(0), '1234');
          await tester.enterText(fields.at(1), '1234');
          await _tapShown(tester, find.text('Создать кошелёк'));
          await _tapShown(tester, find.text('Я сохранил seed-фразу'));
          await _tapShown(tester, find.text('Пока без биометрии'));
          await _tapShown(tester, find.text('Ethereum Mainnet'));
          await _tapShown(tester, find.text('Bitcoin'));

          // Turning Bitcoin on: the shared confirmation sheet.
          await _tapShown(tester, find.text('Включить Bitcoin'));
          // At large text the keypad scrolls; each key is brought into view.
          for (final digit in '1234'.split('')) {
            await _tapShown(
              tester,
              find.byKey(ValueKey<String>('pin-key-$digit')),
            );
          }
          await _tapShown(tester, find.text('Подтвердить'));
          await _tapShown(tester, find.text('Продолжить'));

          await _tapShown(tester, find.text('Получить'));
          await _tapShown(tester, find.text('Закрыть'));

          // The send form with its speeds, and its review.
          await _tapShown(tester, find.text('Отправить'));
          await tester.enterText(
            find.byType(TextField).at(0),
            'tb1qw508d6qejxtdg4y5r3zarvary0c5xw7kxpjzsx',
          );
          await tester.enterText(find.byType(TextField).at(1), '0.0004');
          await _tapShown(tester, find.text('Проверить перевод'));
          expect(find.text('Подписать и отправить'), findsOneWidget);
          await _tapShown(tester, find.text('Закрыть'));

          // Mainnet adds its warning to the page and to the review.
          // The network choice tops the page: scroll back up to it.
          await _tapShown(
            tester,
            find.text('Bitcoin testnet4'),
            scrollBy: -120,
          );
          await _tapShown(tester, find.text('Bitcoin Mainnet'));
          await _tapShown(tester, find.text('Отправить'));
          await tester.enterText(
            find.byType(TextField).at(0),
            'bc1qw508d6qejxtdg4y5r3zarvary0c5xw7kv8f3t4',
          );
          await tester.enterText(find.byType(TextField).at(1), '0.0004');
          await _tapShown(tester, find.text('Проверить перевод'));
          expect(find.text('Подписать и отправить'), findsOneWidget);
          final warning = find.textContaining('Mainnet — настоящие');
          if (warning.evaluate().isEmpty) {
            // The review's own list: SelectableText rows hold scrollables too.
            await tester.scrollUntilVisible(
              warning,
              120,
              scrollable: find
                  .ancestor(
                    of: find.text('Сумма, BTC'),
                    matching: find.byType(Scrollable),
                  )
                  .first,
            );
          }
          expect(warning, findsWidgets);
          await _tapShown(tester, find.text('Закрыть'));
          await tester.pumpWidget(const SizedBox.shrink());
        },
        variant: TargetPlatformVariant.only(TargetPlatform.iOS),
      );
    }
  }
}
