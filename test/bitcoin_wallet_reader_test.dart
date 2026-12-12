import 'dart:convert';

import 'package:bip32/bip32.dart' as bip32;
import 'package:bip39/bip39.dart' as bip39;
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:mobile_wallet_demo/src/bitcoin/bitcoin_explorer_client.dart';
import 'package:mobile_wallet_demo/src/bitcoin/bitcoin_hd.dart';
import 'package:mobile_wallet_demo/src/bitcoin/bitcoin_network.dart';
import 'package:mobile_wallet_demo/src/bitcoin/bitcoin_wallet_reader.dart';

const _mnemonic =
    'abandon abandon abandon abandon abandon abandon abandon abandon abandon '
    'abandon abandon about';

final _root = bip32.BIP32.fromSeed(bip39.mnemonicToSeed(_mnemonic));

BitcoinAccountKey _account(BitcoinPurpose purpose) =>
    BitcoinAccountKey.fromRoot(_root, purpose, BitcoinChain.testnet4);

final _segwit = _account(BitcoinPurpose.bip84);
final _legacy = _account(BitcoinPurpose.bip44);
const _elsewhere = 'tb1qw508d6qejxtdg4y5r3zarvary0c5xw7kxpjzsx';

/// One address on a fake Esplora: its history and coins.
final class _Address {
  _Address({
    this.confirmed = 0,
    this.pending = 0,
    this.txs = const [],
    this.utxos = const [],
  });

  final int confirmed;
  final int pending;
  final List<Map<String, Object?>> txs;
  final List<Map<String, Object?>> utxos;
  List<Map<String, Object?>> older = const [];
}

Map<String, Object?> _tx(
  String id, {
  int? time,
  List<(String, int)> from = const [],
  List<(String, int)> to = const [],
}) => {
  'txid': id * 64,
  'status': {'confirmed': time != null, 'block_time': ?time},
  'vin': [
    for (final (address, value) in from)
      {
        'prevout': {'scriptpubkey_address': address, 'value': value},
      },
  ],
  'vout': [
    for (final (address, value) in to)
      {'scriptpubkey_address': address, 'value': value},
  ],
};

Map<String, Object?> _utxo(String id, int vout, int value, bool confirmed) => {
  'txid': id * 64,
  'vout': vout,
  'value': value,
  'status': {'confirmed': confirmed},
};

Map<String, Object?> _stats(int sum, int count) => {
  'tx_count': count,
  'funded_txo_sum': sum > 0 ? sum : 0,
  'spent_txo_sum': sum < 0 ? -sum : 0,
};

MockClient _esplora(Map<String, _Address> addresses, List<String> asked) =>
    MockClient((request) async {
      final segments = request.url.pathSegments;
      final at = segments.indexOf('address');
      final address = segments[at + 1];
      final rest = segments.sublist(at + 2);
      asked.add([address, ...rest].join('/'));
      final known = addresses[address] ?? _Address();
      final Object body = switch (rest) {
        [] => {
          'chain_stats': _stats(
            known.confirmed,
            known.txs
                .where((tx) => (tx['status'] as Map)['confirmed'] == true)
                .length,
          ),
          'mempool_stats': _stats(
            known.pending,
            known.txs
                .where((tx) => (tx['status'] as Map)['confirmed'] != true)
                .length,
          ),
        },
        ['utxo'] => known.utxos,
        ['txs'] => known.txs,
        ['txs', 'chain', _] => known.older,
        _ => throw StateError('unexpected ${request.url}'),
      };
      return http.Response(jsonEncode(body), 200);
    });

BitcoinWalletReader _reader(MockClient client) {
  final explorer = BitcoinExplorerClient(client: client);
  return BitcoinWalletReader(
    explorer,
    scanner: BitcoinGapScanner(
      explorer,
      pause: Duration.zero,
      retryPause: Duration.zero,
    ),
  );
}

void main() {
  test('sums the addresses, keeps coins with owners, merges history', () async {
    final receive0 = _segwit.address(index: 0);
    final receive2 = _segwit.address(index: 2);
    final change0 = _segwit.address(change: true, index: 0);
    final legacy0 = _legacy.address(index: 0);
    // T1 and T2 arrive; T3 spends T1's coin with change back, unconfirmed;
    // T4 arrived on the legacy account long ago.
    final t3 = _tx(
      'c',
      from: [(receive0, 1000)],
      to: [(_elsewhere, 650), (change0, 300)],
    );
    final addresses = {
      receive0: _Address(
        confirmed: 1000,
        pending: -1000,
        txs: [
          t3,
          _tx('a', time: 100, to: [(receive0, 1000)]),
        ],
      ),
      change0: _Address(
        pending: 300,
        txs: [t3],
        utxos: [_utxo('c', 1, 300, false)],
      ),
      receive2: _Address(
        confirmed: 500,
        txs: [
          _tx('b', time: 200, to: [(receive2, 500)]),
        ],
        utxos: [_utxo('b', 0, 500, true)],
      ),
      legacy0: _Address(
        confirmed: 700,
        txs: [
          _tx('d', time: 50, to: [(legacy0, 700)]),
        ],
        utxos: [_utxo('d', 0, 700, true)],
      ),
    };
    final asked = <String>[];
    final state = await _reader(
      _esplora(addresses, asked),
    ).read([_segwit, _legacy]);

    expect(state.confirmed, BigInt.from(2200));
    expect(state.pending, BigInt.from(-700));
    expect(state.coins.map((coin) => (coin.owner.path, coin.value.toInt())), [
      ("m/84'/1'/0'/0/2", 500),
      ("m/84'/1'/0'/1/0", 300),
      ("m/44'/1'/0'/0/0", 700),
    ]);
    expect(
      state.activity.map((entry) => (entry.txid[0], entry.amount.toInt())),
      [('c', -700), ('b', 500), ('a', 1000), ('d', 700)],
    );
    // The first unused BIP-84 addresses, even with a used one after.
    expect(state.receive.path, "m/84'/1'/0'/0/1");
    expect(state.change.path, "m/84'/1'/0'/1/1");
    expect(state.owner(change0)!.path, "m/84'/1'/0'/1/0");
    expect(state.owner(_elsewhere), isNull);
    expect(state.hasOlder, isFalse);

    // BIP-84: receive 0..22, change 0..20; BIP-44: receive 0..20, change
    // 0..19; then the four used addresses in full (summary, coins, history).
    final summaries = asked.where((path) => !path.contains('/')).toList();
    expect(summaries, hasLength(23 + 21 + 21 + 20 + 4));
    expect(asked.where((path) => path.endsWith('/utxo')), hasLength(4));
  });

  test('an empty account searches both branches to the gap limit', () async {
    final asked = <String>[];
    final state = await _reader(_esplora(const {}, asked)).read([_segwit]);
    expect(asked, hasLength(40));
    expect(state.addresses, isEmpty);
    expect(state.confirmed, BigInt.zero);
    expect(state.receive.path, "m/84'/1'/0'/0/0");
    expect(state.change.path, "m/84'/1'/0'/1/0");
  });

  test(
    'keeps BIP-84 change from a BIP-44 spend before a BIP-84 receipt',
    () async {
      final legacy = _legacy.address(index: 0);
      final change = _segwit.owned(change: true, index: 0);
      final spend = _tx(
        'b',
        time: 200,
        from: [(legacy, 50000)],
        to: [(_elsewhere, 30000), (change.address, 19560)],
      );
      final reader = _reader(
        _esplora({
          legacy: _Address(
            txs: [
              spend,
              _tx('a', time: 100, to: [(legacy, 50000)]),
            ],
          ),
          change.address: _Address(
            confirmed: 19560,
            txs: [spend],
            utxos: [_utxo('b', 1, 19560, true)],
          ),
        }, []),
      );
      final state = await reader.read([_segwit, _legacy]);
      expect(state.confirmed, BigInt.from(19560));
      expect(state.coins.single.owner, change);
      expect(state.activity.first.amount, BigInt.from(-30440));
      expect(state.receive.path, "m/84'/1'/0'/0/0");
      expect(state.change.path, "m/84'/1'/0'/1/1");
    },
  );

  test('older history is paged per address and merged', () async {
    final receive0 = _segwit.address(index: 0);
    final page = [
      for (var i = 0; i < BitcoinWalletReader.historyPage; i++)
        _tx(
          i.toRadixString(16).padLeft(2, '0'),
          time: 1000 - i,
          to: [(receive0, 1)],
        )..['txid'] = i.toRadixString(16).padLeft(64, '0'),
    ];
    final address = _Address(confirmed: 26, txs: page)
      ..older = [
        _tx('f', time: 1, to: [(receive0, 1)]),
      ];
    final asked = <String>[];
    final reader = _reader(_esplora({receive0: address}, asked));
    final state = await reader.read([_segwit]);
    expect(state.activity, hasLength(25));
    expect(state.olderAfter, {receive0: page.last['txid']});

    final more = await reader.older(state);
    expect(more.activity, hasLength(26));
    expect(more.activity.last.txid, 'f' * 64);
    expect(more.hasOlder, isFalse);
    expect(asked.last, '$receive0/txs/chain/${page.last['txid']}');
  });

  test('merge sums one transaction over several addresses', () {
    final merged = BitcoinWalletState.merge([
      BitcoinActivity(txid: 'a', amount: BigInt.from(-1000), confirmed: false),
      BitcoinActivity(txid: 'a', amount: BigInt.from(300), confirmed: false),
      BitcoinActivity(
        txid: 'b',
        amount: BigInt.from(5),
        confirmed: true,
        time: DateTime.utc(2026),
      ),
    ]);
    expect(merged.map((entry) => (entry.txid, entry.amount.toInt())), [
      ('a', -700),
      ('b', 5),
    ]);
  });
}
