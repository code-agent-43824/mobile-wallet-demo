// The Bitcoin page and its sheets in every iPhone Duo pose, at the default
// and at double text size. Sizes and insets are the same Somnio measurements
// as in adaptive_layout_test.dart (docs/JOURNAL.md, 2026-11-25). A RenderFlex
// overflow anywhere fails the test, so walking the screens is the check.
// Flutter 3.50 migration is tracked in docs/PLAN.md.
import 'dart:convert';

import 'package:bitcoin_base/bitcoin_base.dart' as btc;
import 'package:blockchain_utils/blockchain_utils.dart'
    show StringUtils, StringEncoding;
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:mobile_wallet_demo/src/app.dart';
import 'package:mobile_wallet_demo/src/bitcoin/bitcoin_explorer_client.dart';
import 'package:mobile_wallet_demo/src/bitcoin/bitcoin_network.dart';
import 'package:mobile_wallet_demo/src/blockchain/blockchain_provider.dart';
import 'package:mobile_wallet_demo/src/blockchain/network_config.dart';
import 'package:mobile_wallet_demo/src/key_storage/bitcoin_key_store.dart';
import 'package:mobile_wallet_demo/src/key_storage/phone_secure_vault.dart';
import 'package:mobile_wallet_demo/src/key_storage/secure_key_value_store.dart';
import 'package:mobile_wallet_demo/src/walletconnect/reown_wallet_connect_service.dart';

import 'fixtures/bitcoin_dapp_kit.dart';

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

/// The screen's main list: the tallest scrollable in view (text rows such as
/// SelectableText hold small scrollables of their own).
Finder _mainList(WidgetTester tester) {
  final lists = find.byType(Scrollable).evaluate().toList()
    ..sort((a, b) => (b.size?.height ?? 0).compareTo(a.size?.height ?? 0));
  // By element: the list's widget is rebuilt while it scrolls.
  final list = lists.first;
  return find.byElementPredicate((element) => identical(element, list));
}

Future<void> _tapShown(
  WidgetTester tester,
  Finder finder, {
  double scrollBy = 120,
}) async {
  await _show(tester, finder, scrollBy: scrollBy);
  await tester.tap(finder.last);
  await tester.pumpAndSettle();
}

/// Scrolls [finder] into view; it must be reachable without overflow.
Future<void> _show(
  WidgetTester tester,
  Finder finder, {
  double scrollBy = 120,
}) async {
  // A list builds only what is on screen; scroll it until the target is.
  // Programmatically: a drag could land on a multi-line field and scroll
  // that instead.
  if (finder.evaluate().isEmpty) {
    final position = tester.state<ScrollableState>(_mainList(tester)).position;
    while (finder.evaluate().isEmpty) {
      final next = (position.pixels + scrollBy).clamp(
        position.minScrollExtent,
        position.maxScrollExtent,
      );
      if (next == position.pixels) break;
      position.jumpTo(next);
      await tester.pumpAndSettle();
    }
  }
  await tester.ensureVisible(finder.last);
  await tester.pumpAndSettle();
}

/// A coordinator's unsigned PSBT spending one coin of [account].
String _coordinatorPsbt(BitcoinAccount account) {
  final builder = btc.PsbtBuilderV0.create();
  final ours = account.segwitAddress;
  builder.addInput(
    btc.PsbtTransactionInput.witnessV0(
      outIndex: 0,
      txId: 'd' * 64,
      amount: BigInt.from(50000),
      scriptPubKey: ours.toScriptPubKey(),
    ),
  );
  builder.addOutput(
    btc.PsbtTransactionOutput(
      amount: BigInt.from(30000),
      scriptPubKey: btc.P2wpkhAddress.fromAddress(
        address: 'tb1qw508d6qejxtdg4y5r3zarvary0c5xw7kxpjzsx',
        network: btc.BitcoinNetwork.testnet4,
      ).toScriptPubKey(),
    ),
  );
  builder.addOutput(
    btc.PsbtTransactionOutput(amount: BigInt.from(19800), address: ours),
  );
  return StringUtils.decode(builder.toBytes(), encoding: StringEncoding.base64);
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
          final store = InMemorySecureKeyValueStore();
          final kit = BitcoinDappKit();
          final relay = ReownWalletConnectService.withKit(kit, listen: true);
          await tester.pumpWidget(
            MobileWalletDemoApp(
              store: store,
              blockchainProvider: _Chain(),
              bitcoinClient: _explorer(),
              walletConnectService: relay,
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

          // AirGap: the coordinator's data, then a PSBT's review.
          await _tapShown(tester, find.text('AirGap: подпись PSBT'));
          await _tapShown(tester, find.text('Данные для координатора'));
          final keys =
              jsonDecode((await store.read(BitcoinKeyStore.storageKey))!)
                  as Map<String, dynamic>;
          // The paste field sits below the opened data: scroll to it.
          final pasteField = find.byType(TextField);
          final airGapList = _mainList(tester);
          await tester.scrollUntilVisible(
            pasteField,
            120,
            scrollable: airGapList,
          );
          await tester.enterText(
            pasteField.last,
            _coordinatorPsbt(
              BitcoinAccount(
                chain: BitcoinChain.mainnet,
                publicKeyHex: keys.values.single as String,
              ),
            ),
          );
          // Without a keyboard to close, the focused field would keep
          // scrolling itself back into view.
          FocusManager.instance.primaryFocus?.unfocus();
          await tester.pumpAndSettle();
          await _tapShown(tester, find.text('Проверить перевод'));
          await _show(tester, find.text('Подписать'));
          await _tapShown(tester, find.byType(BackButton));

          // WalletConnect: pairing, the approval dialog, then a transfer's
          // and a message's review and the PIN sheet over them.
          final mainnet = BitcoinAccount(
            chain: BitcoinChain.mainnet,
            publicKeyHex: keys.values.single as String,
          );
          await _tapShown(tester, find.text('Подключения WalletConnect'));
          await _show(tester, find.byType(TextField));
          await tester.enterText(
            find.byType(TextField),
            'wc:pairing-topic@2?relay-protocol=irn&symKey=demo',
          );
          FocusManager.instance.primaryFocus?.unfocus();
          await tester.pumpAndSettle();
          await _tapShown(tester, find.text('Подключить dApp'));
          await _tapShown(tester, find.text('Bitcoin dApp'));
          await _tapShown(tester, find.text('Подключить dApp'));
          expect(find.text('Подключено'), findsOneWidget);
          kit.ask('sendTransfer', {
            'account': mainnet.address,
            'recipientAddress': 'bc1qw508d6qejxtdg4y5r3zarvary0c5xw7kv8f3t4',
            'amount': '40000',
          }, chainId: BitcoinDappKit.mainnet);
          await tester.pumpAndSettle();
          await _tapShown(tester, find.text('Перевод по запросу dApp'));
          await _show(tester, find.text('Подписать и отправить'));
          await _tapShown(tester, find.text('Отмена'));
          kit.ask('signMessage', {
            'account': mainnet.address,
            'message': 'Войти в Bitcoin dApp: ${'длинное сообщение ' * 12}',
          }, chainId: BitcoinDappKit.mainnet);
          await tester.pumpAndSettle();
          await _tapShown(tester, find.text('Подпись сообщения'));
          await _tapShown(tester, find.text('Подписать'));
          expect(
            find.byKey(const ValueKey<String>('pin-key-1')),
            findsOneWidget,
          );
          await tester.pumpWidget(const SizedBox.shrink());
          await relay.dispose();
        },
        variant: TargetPlatformVariant.only(TargetPlatform.iOS),
      );
    }
  }
}
