import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

import '../errors/app_error.dart';
import '../transactions/transaction_service.dart';
import 'bitcoin_network.dart';

/// An unspent output of the wallet's address.
class BitcoinUtxo {
  const BitcoinUtxo({
    required this.txid,
    required this.vout,
    required this.value,
    required this.confirmed,
  });

  final String txid;
  final int vout;

  /// In satoshi.
  final BigInt value;
  final bool confirmed;
}

/// One transaction as the wallet's address sees it.
class BitcoinActivity {
  const BitcoinActivity({
    required this.txid,
    required this.amount,
    required this.confirmed,
    this.time,
  });

  final String txid;

  /// Received minus spent by this address, in satoshi; negative for a send.
  final BigInt amount;
  final bool confirmed;

  /// Block time; null while in the mempool.
  final DateTime? time;
}

/// What the explorer knows about one address.
class BitcoinAddressState {
  const BitcoinAddressState({
    required this.confirmed,
    required this.pending,
    required this.utxos,
    required this.activity,
    required this.source,
    this.fromCache = false,
  });

  /// Confirmed balance, in satoshi.
  final BigInt confirmed;

  /// The mempool's change to it, in satoshi; negative while a send waits.
  final BigInt pending;
  final List<BitcoinUtxo> utxos;
  final List<BitcoinActivity> activity;

  /// The explorer that answered, for the details sheet.
  final String source;

  /// Read from the last successful answer while every explorer was down.
  final bool fromCache;
}

/// One address at a glance, for finding a phrase's used addresses.
class BitcoinAddressSummary {
  const BitcoinAddressSummary({
    required this.txCount,
    required this.confirmed,
    required this.pending,
  });

  /// Transactions touching it, confirmed and in the mempool.
  final int txCount;

  /// Confirmed balance, in satoshi.
  final BigInt confirmed;

  /// The mempool's change to it, in satoshi.
  final BigInt pending;

  bool get used => txCount > 0;
}

/// Fee rates in sat/vB for the three speeds offered: the next block, about
/// half an hour (three blocks) and about an hour (six blocks).
class BitcoinFeeOptions {
  const BitcoinFeeOptions({
    required this.fast,
    required this.normal,
    required this.slow,
  });

  final double fast;
  final double normal;
  final double slow;
}

/// Reads and broadcasts through Esplora-compatible explorers
/// ([BitcoinChain.explorers]), the first preferred: on a network failure, a
/// timeout or a server error the next one is asked. Answers are data from
/// outside the app and are checked before use.
class BitcoinExplorerClient {
  BitcoinExplorerClient({
    http.Client? client,
    this.timeout = const Duration(seconds: 15),
  }) : _client = client ?? http.Client(),
       _ownsClient = client == null;

  final http.Client _client;
  final bool _ownsClient;
  final Duration timeout;

  Future<BitcoinAddressState> addressState(BitcoinAccount account) =>
      addressStateAt(account.chain, account.address);

  /// Balance, coins and the latest history of one address.
  Future<BitcoinAddressState> addressStateAt(
    BitcoinChain chain,
    String address,
  ) {
    return _firstAnswer(chain, (base) async {
      final (summary, utxos, txs) = await (
        _getJson(Uri.parse('$base/address/$address')),
        _getJson(Uri.parse('$base/address/$address/utxo')),
        _getJson(Uri.parse('$base/address/$address/txs')),
      ).wait;
      final chainStats = (summary as Map<String, dynamic>)['chain_stats'];
      final mempoolStats = summary['mempool_stats'];
      return BitcoinAddressState(
        confirmed: _balance(chainStats),
        pending: _balance(mempoolStats),
        utxos: <BitcoinUtxo>[
          for (final utxo in utxos as List<dynamic>)
            BitcoinUtxo(
              txid: _txid((utxo as Map<String, dynamic>)['txid']),
              vout: utxo['vout'] as int,
              value: _sats(utxo['value']),
              confirmed: (utxo['status'] as Map)['confirmed'] == true,
            ),
        ],
        activity: <BitcoinActivity>[
          for (final tx in txs as List<dynamic>)
            _activity(tx as Map<String, dynamic>, address),
        ],
        source: Uri.parse(base).host,
      );
    });
  }

  /// One request per address: enough to tell used from unused.
  Future<BitcoinAddressSummary> addressSummary(
    BitcoinChain chain,
    String address,
  ) {
    return _firstAnswer(chain, (base) async {
      final summary = await _getJson(Uri.parse('$base/address/$address'));
      final chainStats = (summary as Map<String, dynamic>)['chain_stats'];
      final mempoolStats = summary['mempool_stats'];
      return BitcoinAddressSummary(
        txCount: _count(chainStats) + _count(mempoolStats),
        confirmed: _balance(chainStats),
        pending: _balance(mempoolStats),
      );
    });
  }

  /// Fee rate in sat/vB for confirmation within [targetBlocks], never below
  /// the 1 sat/vB relay minimum.
  Future<double> feeRate(BitcoinChain chain, {int targetBlocks = 3}) {
    return _firstAnswer(chain, (base) async {
      final estimates =
          await _getJson(Uri.parse('$base/fee-estimates'))
              as Map<String, dynamic>;
      return _rateFor(estimates, targetBlocks);
    });
  }

  /// The three speeds from one answer.
  Future<BitcoinFeeOptions> feeOptions(BitcoinChain chain) {
    return _firstAnswer(chain, (base) async {
      final estimates =
          await _getJson(Uri.parse('$base/fee-estimates'))
              as Map<String, dynamic>;
      return BitcoinFeeOptions(
        fast: _rateFor(estimates, 1),
        normal: _rateFor(estimates, 3),
        slow: _rateFor(estimates, 6),
      );
    });
  }

  /// Older history than [afterTxid], the last one shown: the explorer pages
  /// confirmed transactions 25 at a time.
  Future<List<BitcoinActivity>> moreActivity(
    BitcoinAccount account,
    String afterTxid,
  ) => moreActivityAt(account.chain, account.address, afterTxid);

  Future<List<BitcoinActivity>> moreActivityAt(
    BitcoinChain chain,
    String address,
    String afterTxid,
  ) {
    return _firstAnswer(chain, (base) async {
      final txs = await _getJson(
        Uri.parse('$base/address/$address/txs/chain/${_txid(afterTxid)}'),
      );
      return <BitcoinActivity>[
        for (final tx in txs as List<dynamic>)
          _activity(tx as Map<String, dynamic>, address),
      ];
    });
  }

  static double _rateFor(Map<String, dynamic> estimates, int targetBlocks) {
    final targets =
        estimates.keys.map(int.parse).where((target) => target >= 1).toList()
          ..sort();
    final target = targets.firstWhere(
      (value) => value >= targetBlocks,
      orElse: () => targets.isEmpty ? targetBlocks : targets.last,
    );
    final rate = (estimates['$target'] as num?)?.toDouble() ?? 1;
    return rate < 1 ? 1.0 : rate;
  }

  /// Sends a signed transaction; returns its id as the explorer reports it.
  /// Sending the same bytes again through the next explorer is harmless.
  Future<String> broadcast(BitcoinChain chain, String rawHex) {
    return _firstAnswer(chain, (base) async {
      final response = await _client
          .post(Uri.parse('$base/tx'), body: rawHex)
          .timeout(timeout);
      if (response.statusCode >= 500) throw const _ExplorerDown();
      if (response.statusCode != 200) {
        // The node refused the transaction; its words go to the user as is.
        throw TransactionFailure(response.body.trim());
      }
      return _txid(response.body.trim());
    });
  }

  /// Whether [txid] is in a block: true, false while in the mempool, null if
  /// the explorer does not know it (dropped, or not yet propagated).
  Future<bool?> isConfirmed(BitcoinChain chain, String txid) {
    return _firstAnswer(chain, (base) async {
      final response = await _client
          .get(Uri.parse('$base/tx/$txid/status'))
          .timeout(timeout);
      if (response.statusCode == 404) return null;
      if (response.statusCode < 200 || response.statusCode > 299) {
        throw const _ExplorerDown();
      }
      final status = jsonDecode(response.body) as Map<String, dynamic>;
      return status['confirmed'] == true;
    });
  }

  void close() {
    if (_ownsClient) _client.close();
  }

  Future<T> _firstAnswer<T>(
    BitcoinChain chain,
    Future<T> Function(String base) ask,
  ) async {
    for (final base in chain.explorers) {
      try {
        return await ask(base);
      } on TransactionFailure {
        rethrow;
      } on Object {
        // Down, slow or garbled: the next explorer.
      }
    }
    throw const TransactionFailure.coded(AppErrorCode.bitcoinApiUnavailable);
  }

  Future<Object?> _getJson(Uri uri) async {
    final response = await _client.get(uri).timeout(timeout);
    // mempool.space answers fee estimates with 203 on Mainnet.
    if (response.statusCode < 200 || response.statusCode > 299) {
      throw const _ExplorerDown();
    }
    return jsonDecode(response.body);
  }

  static BigInt _balance(Object? stats) {
    final map = stats as Map<String, dynamic>;
    return _sats(map['funded_txo_sum']) - _sats(map['spent_txo_sum']);
  }

  static int _count(Object? stats) {
    final count = (stats as Map<String, dynamic>)['tx_count'];
    if (count is int && count >= 0) return count;
    throw const FormatException('tx_count');
  }

  static BitcoinActivity _activity(Map<String, dynamic> tx, String address) {
    var amount = BigInt.zero;
    for (final output in tx['vout'] as List<dynamic>) {
      final out = output as Map<String, dynamic>;
      if (out['scriptpubkey_address'] == address) amount += _sats(out['value']);
    }
    for (final input in tx['vin'] as List<dynamic>) {
      final prevout = (input as Map<String, dynamic>)['prevout'];
      if (prevout is Map<String, dynamic> &&
          prevout['scriptpubkey_address'] == address) {
        amount -= _sats(prevout['value']);
      }
    }
    final status = tx['status'] as Map<String, dynamic>;
    final blockTime = status['block_time'];
    return BitcoinActivity(
      txid: _txid(tx['txid']),
      amount: amount,
      confirmed: status['confirmed'] == true,
      time: blockTime is int
          ? DateTime.fromMillisecondsSinceEpoch(blockTime * 1000, isUtc: true)
          : null,
    );
  }

  static BigInt _sats(Object? value) {
    if (value is int && value >= 0) return BigInt.from(value);
    throw const FormatException('amount');
  }

  static final RegExp _txidPattern = RegExp(r'^[0-9a-f]{64}$');

  static String _txid(Object? value) {
    if (value is String && _txidPattern.hasMatch(value)) return value;
    throw const FormatException('txid');
  }
}

class _ExplorerDown implements Exception {
  const _ExplorerDown();
}
