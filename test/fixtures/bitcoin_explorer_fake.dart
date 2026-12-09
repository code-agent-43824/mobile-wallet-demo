// An Esplora explorer in memory for Bitcoin widget tests: coins on chosen
// addresses, every other address unused, so the HD wallet's gap scan ends.
import 'dart:convert';

import 'package:bip32/bip32.dart' as bip32;
import 'package:bip39/bip39.dart' as bip39;
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:mobile_wallet_demo/src/bitcoin/bitcoin_explorer_client.dart';
import 'package:mobile_wallet_demo/src/bitcoin/bitcoin_hd.dart';
import 'package:mobile_wallet_demo/src/bitcoin/bitcoin_network.dart';
import 'package:mobile_wallet_demo/src/bitcoin/bitcoin_wallet_reader.dart';

/// The phrase every Bitcoin widget test's phone wallet holds.
const bitcoinTestMnemonic =
    'abandon abandon abandon abandon abandon abandon abandon abandon abandon '
    'abandon abandon about';

/// The HD accounts of [bitcoinTestMnemonic].
final List<BitcoinAccountKey> bitcoinTestAccounts =
    BitcoinAccountKey.allFromRoot(
      bip32.BIP32.fromSeed(bip39.mnemonicToSeed(bitcoinTestMnemonic)),
    );

/// The account of [bitcoinTestMnemonic] of [purpose] on [chain].
BitcoinAccountKey bitcoinTestAccount(
  BitcoinPurpose purpose, [
  BitcoinChain chain = BitcoinChain.testnet4,
]) => bitcoinTestAccounts.singleWhere(
  (account) => account.purpose == purpose && account.chain == chain,
);

/// Imports [bitcoinTestMnemonic] with PIN 1234 from the welcome screen,
/// without biometrics, and lands on the wallet.
Future<void> importBitcoinTestWallet(WidgetTester tester) async {
  Future<void> tap(Finder finder) async {
    await tester.ensureVisible(finder.last);
    await tester.pumpAndSettle();
    await tester.tap(finder.last);
    await tester.pumpAndSettle();
  }

  await tap(find.text('Импортировать seed-фразу'));
  await tester.enterText(find.byType(EditableText).first, bitcoinTestMnemonic);
  await tester.pump();
  final search = find.text('Найти средства');
  await tester.ensureVisible(search);
  await tester.pump();
  await tester.tap(search);
  // The search runs on the test's explorer and an unreachable TON service;
  // its pauses pass on the fake clock.
  final save = find.text('Сохранить на этом телефоне');
  for (var step = 0; step < 600 && save.evaluate().isEmpty; step++) {
    await tester.pump(const Duration(milliseconds: 200));
  }
  await tap(save);
  final fields = find.byType(EditableText);
  await tester.enterText(fields.at(0), '1234');
  await tester.enterText(fields.at(1), '1234');
  await tap(find.text('Импортировать кошелёк'));
  await tap(find.text('Пока без биометрии'));
}

/// One confirmed coin the explorer holds.
typedef FakeBitcoinCoin = ({String txid, int vout, int value});

class FakeBitcoinExplorer {
  /// Coins by address; an address with coins has one receiving
  /// transaction per coin.
  final coins = <String, List<FakeBitcoinCoin>>{};
  final broadcasts = <String>[];
  final requests = <Uri>[];
  String txid = 'c' * 64;
  bool down = false;
  bool confirmed = false;

  /// The next-block rate; the others are lower.
  double fastRate = 2.0;

  BitcoinExplorerClient client() => BitcoinExplorerClient(
    client: MockClient((request) async => _answer(request)),
  );

  /// A reader over [client] without the pauses meant for live explorers.
  static BitcoinWalletReader reader(BitcoinExplorerClient client) =>
      BitcoinWalletReader(
        client,
        scanner: BitcoinGapScanner(
          client,
          pause: Duration.zero,
          retryPause: Duration.zero,
        ),
      );

  http.Response _answer(http.Request request) {
    requests.add(request.url);
    if (down) return http.Response('down', 503);
    final path = request.url.path;
    if (request.method == 'POST' && path.endsWith('/tx')) {
      broadcasts.add(request.body);
      return http.Response(txid, 200);
    }
    if (path.endsWith('/fee-estimates')) {
      return _json({'1': fastRate, '3': fastRate, '6': fastRate / 2});
    }
    if (path.endsWith('/status')) return _json({'confirmed': confirmed});
    final match = RegExp(r'/address/([^/]+)(/.*)?$').firstMatch(path);
    if (match == null) return http.Response('not found', 404);
    final address = match.group(1)!;
    final rest = match.group(2) ?? '';
    final held = coins[address] ?? const <FakeBitcoinCoin>[];
    final total = held.fold(0, (sum, coin) => sum + coin.value);
    return switch (rest) {
      '' => _json({
        'chain_stats': {
          'tx_count': held.length,
          'funded_txo_sum': total,
          'spent_txo_sum': 0,
        },
        'mempool_stats': {
          'tx_count': 0,
          'funded_txo_sum': 0,
          'spent_txo_sum': 0,
        },
      }),
      '/utxo' => _json([
        for (final coin in held)
          {
            'txid': coin.txid,
            'vout': coin.vout,
            'value': coin.value,
            'status': {'confirmed': true},
          },
      ]),
      '/txs' => _json([
        for (final coin in held)
          {
            'txid': coin.txid,
            'vin': const <Object>[],
            'vout': [
              for (var i = 0; i <= coin.vout; i++)
                {
                  'scriptpubkey_address': i == coin.vout ? address : 'other',
                  'value': i == coin.vout ? coin.value : 1,
                },
            ],
            'status': {'confirmed': true, 'block_time': 1765170000},
          },
      ]),
      _ => _json(const <Object>[]),
    };
  }

  static http.Response _json(Object body) =>
      http.Response(jsonEncode(body), 200);
}
