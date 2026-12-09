import 'dart:convert';

import 'package:bitcoin_base/bitcoin_base.dart' as btc;
import 'package:blockchain_utils/blockchain_utils.dart'
    show StringUtils, StringEncoding;

// Flutter 3.50 migration is tracked in docs/PLAN.md.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:mobile_wallet_demo/src/app.dart';
import 'package:mobile_wallet_demo/src/bitcoin/bitcoin_chain_preference.dart';
import 'package:mobile_wallet_demo/src/bitcoin/bitcoin_explorer_client.dart';
import 'package:mobile_wallet_demo/src/bitcoin/bitcoin_network.dart';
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

/// An unsigned PSBT, as a coordinator would build it, spending one 50 000
/// sat coin of [account]: 30 000 sat away, 19 800 sat back, 200 sat fee,
/// replaceable (BIP125).
String _coordinatorPsbt(BitcoinAccount account) {
  final builder = btc.PsbtBuilderV0.create();
  final ours = account.segwitAddress;
  builder.addInput(
    btc.PsbtTransactionInput.witnessV0(
      outIndex: 0,
      txId: 'd' * 64,
      sequence: btc.BitcoinOpCodeConst.replaceByFeeSequence,
      amount: BigInt.from(50000),
      scriptPubKey: ours.toScriptPubKey(),
    ),
  );
  builder.addOutput(
    btc.PsbtTransactionOutput(
      amount: BigInt.from(30000),
      address: btc.P2wpkhAddress.fromAddress(
        address: 'tb1qw508d6qejxtdg4y5r3zarvary0c5xw7kxpjzsx',
        network: btc.BitcoinNetwork.testnet4,
      ),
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
        find.text('Комиссия: 0.00000282 tBTC (2.0 сат/vB)'),
        findsOneWidget,
      );
      expect(find.text('Сдача на ваш адрес: 0.00059718 tBTC'), findsOneWidget);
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

      // AirGap: a coordinator's PSBT for this address, reviewed, signed on
      // the shared sheet, answered by QR and — every input being the
      // wallet's — broadcast.
      await _tap(tester, find.text('Bitcoin Mainnet'));
      await _tap(tester, find.text('Bitcoin testnet4'));
      final keys =
          jsonDecode((await store.read(BitcoinKeyStore.storageKey))!)
              as Map<String, dynamic>;
      final account = BitcoinAccount(
        chain: BitcoinChain.testnet4,
        publicKeyHex: keys.values.single as String,
      );
      await _tap(tester, find.text('AirGap: подпись PSBT'));
      expect(find.text('Данные для координатора'), findsOneWidget);
      final psbt = _coordinatorPsbt(account);
      await tester.enterText(find.byType(TextField).last, psbt);
      await _tap(tester, find.text('Проверить перевод'));
      expect(find.text('С вашего адреса: 0.0005 tBTC'), findsOneWidget);
      expect(find.text('Комиссия: 0.000002 tBTC'), findsOneWidget);
      expect(find.text('0.000198 tBTC · сдача на ваш адрес'), findsOneWidget);
      await _tap(tester, find.text('Подписать'));
      await _confirmWithPin(tester, 'PSBT подписан.');
      expect(find.text('Покажите этот QR координатору.'), findsOneWidget);
      final before = explorer.broadcasts.length;
      await _tap(tester, find.text('Отправить в сеть'));
      expect(explorer.broadcasts, hasLength(before + 1));
      expect(explorer.broadcasts.last, startsWith('02000000000101'));
      expect(find.text('Отправлено: ${explorer.txid}'), findsOneWidget);
      await _tap(tester, find.byType(BackButton));

      // It waits on the page in place of the earlier send, and the wallet
      // can rebuild it: one payee, change back, the RBF signal.
      final waiting =
          jsonDecode(
                (await store.read(
                  'wallet.bitcoin.pending.v1.testnet4.${account.address}',
                ))!,
              )
              as Map<String, dynamic>;
      expect(
        waiting['recipient'],
        'tb1qw508d6qejxtdg4y5r3zarvary0c5xw7kxpjzsx',
      );
      expect((waiting['inputs'] as List).single['txid'], 'd' * 64);
      expect(
        find.text('Последний перевод ждёт подтверждения.'),
        findsOneWidget,
      );
      expect(find.text('Ускорить'), findsOneWidget);

      // Leaving the page stops its confirmation polling.
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}
