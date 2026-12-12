import 'dart:async';
import 'dart:math';

import '../transactions/transaction_service.dart';
import 'bitcoin_explorer_client.dart';
import 'bitcoin_hd.dart';
import 'bitcoin_network.dart';

/// One address of a branch as the explorer saw it.
final class BitcoinScannedAddress {
  const BitcoinScannedAddress({
    required this.owned,
    required this.change,
    required this.index,
    required this.summary,
  });

  final BitcoinOwnedAddress owned;
  final bool change;
  final int index;
  final BitcoinAddressSummary summary;
}

/// Reads an account's branch the BIP-44 way: address after address until
/// [gapLimit] unused ones in a row, in batches of [batchSize] with a [pause]
/// between them for the explorers' rate limits. A failed batch is retried
/// once after [retryPause]; a second failure is the caller's.
final class BitcoinGapScanner {
  BitcoinGapScanner(
    this._client, {
    this.gapLimit = 20,
    this.batchSize = 5,
    this.pause = const Duration(milliseconds: 300),
    this.retryPause = const Duration(seconds: 3),
  });

  final BitcoinExplorerClient _client;
  final int gapLimit;
  final int batchSize;
  final Duration pause;
  final Duration retryPause;

  /// A spend from another account can return change here before this account
  /// has ever received funds on its external branch.
  Future<(List<BitcoinScannedAddress>, List<BitcoinScannedAddress>)>
  scanAccount(BitcoinAccountKey account) async =>
      (await scan(account, change: false), await scan(account, change: true));

  /// Every address read, used or not, in index order.
  Future<List<BitcoinScannedAddress>> scan(
    BitcoinAccountKey account, {
    required bool change,
  }) async {
    final scanned = <BitcoinScannedAddress>[];
    var next = 0;
    var lastUsed = -1;
    while (next < lastUsed + 1 + gapLimit) {
      if (next > 0 && pause > Duration.zero) await Future<void>.delayed(pause);
      final end = min(next + batchSize, lastUsed + 1 + gapLimit);
      final batch = <BitcoinOwnedAddress>[
        for (var index = next; index < end; index++)
          account.owned(change: change, index: index),
      ];
      final summaries = await withRetry(
        () => Future.wait([
          for (final owned in batch)
            _client.addressSummary(account.chain, owned.address),
        ]),
      );
      for (var i = 0; i < batch.length; i++) {
        final index = next + i;
        if (summaries[i].used) lastUsed = index;
        scanned.add(
          BitcoinScannedAddress(
            owned: batch[i],
            change: change,
            index: index,
            summary: summaries[i],
          ),
        );
      }
      next = end;
    }
    return scanned;
  }

  Future<T> withRetry<T>(Future<T> Function() read) async {
    try {
      return await read();
    } on TransactionFailure {
      if (retryPause > Duration.zero) await Future<void>.delayed(retryPause);
      return read();
    }
  }

  /// The lowest index on the branch with no transaction.
  static int firstUnused(List<BitcoinScannedAddress> branch) {
    final used = {
      for (final address in branch)
        if (address.summary.used) address.index,
    };
    var index = 0;
    while (used.contains(index)) {
      index++;
    }
    return index;
  }
}

/// One used address of the wallet and what the explorer holds for it.
final class BitcoinOwnedAddressState {
  const BitcoinOwnedAddressState({
    required this.owned,
    required this.change,
    required this.index,
    required this.state,
  });

  final BitcoinOwnedAddress owned;
  final bool change;
  final int index;
  final BitcoinAddressState state;
}

/// The wallet's Bitcoin on one network: the sum over its used addresses,
/// the coins it can spend with their owners, one history without repeats,
/// and where the next coins and change go — the first unused BIP-84
/// addresses (owner decision, docs/JOURNAL.md 2026-12-09).
final class BitcoinWalletState {
  BitcoinWalletState({
    required this.chain,
    required this.addresses,
    required this.receive,
    required this.change,
    required this.activity,
    required this.source,
    this.olderAfter = const {},
    this.fromCache = false,
  });

  final BitcoinChain chain;
  final List<BitcoinOwnedAddressState> addresses;
  final BitcoinOwnedAddress receive;
  final BitcoinOwnedAddress change;

  /// Newest first, the mempool before the chain; amounts are the wallet's
  /// net over all its addresses.
  final List<BitcoinActivity> activity;

  /// The explorer that answered.
  final String source;

  /// Addresses whose history page was full, with the last txid read: the
  /// explorer has older history for them.
  final Map<String, String> olderAfter;
  final bool fromCache;

  bool get hasOlder => olderAfter.isNotEmpty;

  BigInt get confirmed => addresses.fold(
    BigInt.zero,
    (sum, address) => sum + address.state.confirmed,
  );

  BigInt get pending => addresses.fold(
    BigInt.zero,
    (sum, address) => sum + address.state.pending,
  );

  List<BitcoinCoin> get coins => <BitcoinCoin>[
    for (final address in addresses)
      for (final utxo in address.state.utxos) BitcoinCoin(utxo, address.owned),
  ];

  /// The wallet's address [address], if it is one it knows.
  BitcoinOwnedAddress? owner(String address) {
    if (receive.address == address) return receive;
    if (change.address == address) return change;
    for (final known in addresses) {
      if (known.owned.address == address) return known.owned;
    }
    return null;
  }

  /// [activity] of several addresses as the wallet's: one entry per
  /// transaction with the amounts summed, newest first.
  static List<BitcoinActivity> merge(Iterable<BitcoinActivity> activity) {
    final byTxid = <String, BitcoinActivity>{};
    for (final entry in activity) {
      final seen = byTxid[entry.txid];
      byTxid[entry.txid] = seen == null
          ? entry
          : BitcoinActivity(
              txid: entry.txid,
              amount: seen.amount + entry.amount,
              confirmed: seen.confirmed || entry.confirmed,
              time: seen.time ?? entry.time,
            );
    }
    final merged = byTxid.values.toList()
      ..sort((a, b) {
        if (a.confirmed != b.confirmed) return a.confirmed ? 1 : -1;
        final at = a.time;
        final bt = b.time;
        if (at == null || bt == null) return 0;
        return bt.compareTo(at);
      });
    return List.unmodifiable(merged);
  }
}

/// Reads the wallet's state on one network from its accounts: BIP-84, and
/// BIP-44 when it has history. Both branches are scanned and every used
/// address is read in full.
final class BitcoinWalletReader {
  BitcoinWalletReader(this._client, {BitcoinGapScanner? scanner})
    : _scanner = scanner ?? BitcoinGapScanner(_client);

  /// The explorer pages confirmed history 25 at a time.
  static const int historyPage = 25;

  final BitcoinExplorerClient _client;
  final BitcoinGapScanner _scanner;

  Future<BitcoinWalletState> read(List<BitcoinAccountKey> accounts) async {
    final segwit = accounts.firstWhere(
      (account) => account.purpose == BitcoinPurpose.bip84,
    );
    final chain = segwit.chain;
    final used = <BitcoinScannedAddress>[];
    late int nextReceive;
    var nextChange = 0;
    for (final account in accounts) {
      final (receive, change) = await _scanner.scanAccount(account);
      if (account == segwit) {
        nextReceive = BitcoinGapScanner.firstUnused(receive);
        nextChange = BitcoinGapScanner.firstUnused(change);
      }
      used.addAll([...receive, ...change].where((a) => a.summary.used));
    }

    final addresses = <BitcoinOwnedAddressState>[];
    String? source;
    for (var start = 0; start < used.length; start += _scanner.batchSize) {
      final batch = used.skip(start).take(_scanner.batchSize).toList();
      final states = await _scanner.withRetry(
        () => Future.wait([
          for (final address in batch)
            _client.addressStateAt(chain, address.owned.address),
        ]),
      );
      for (var i = 0; i < batch.length; i++) {
        source ??= states[i].source;
        addresses.add(
          BitcoinOwnedAddressState(
            owned: batch[i].owned,
            change: batch[i].change,
            index: batch[i].index,
            state: states[i],
          ),
        );
      }
    }

    return BitcoinWalletState(
      chain: chain,
      addresses: List.unmodifiable(addresses),
      receive: segwit.owned(index: nextReceive),
      change: segwit.owned(change: true, index: nextChange),
      activity: BitcoinWalletState.merge(
        addresses.expand((address) => address.state.activity),
      ),
      source: source ?? Uri.parse(chain.explorers.first).host,
      olderAfter: {
        for (final address in addresses)
          if (_lastFullPage(address.state.activity) case final String txid)
            address.owned.address: txid,
      },
    );
  }

  /// [state] with the next page of older history of every address that has
  /// more, merged in.
  Future<BitcoinWalletState> older(BitcoinWalletState state) async {
    final pages = <String, List<BitcoinActivity>>{};
    for (final MapEntry(key: address, value: after)
        in state.olderAfter.entries) {
      pages[address] = await _scanner.withRetry(
        () => _client.moreActivityAt(state.chain, address, after),
      );
    }
    return BitcoinWalletState(
      chain: state.chain,
      addresses: state.addresses,
      receive: state.receive,
      change: state.change,
      activity: BitcoinWalletState.merge([
        ...state.activity,
        ...pages.values.expand((page) => page),
      ]),
      source: state.source,
      olderAfter: {
        for (final MapEntry(key: address, value: page) in pages.entries)
          if (_lastFullPage(page) case final String txid) address: txid,
      },
      fromCache: state.fromCache,
    );
  }

  /// The last confirmed txid when the page of confirmed history was full.
  static String? _lastFullPage(List<BitcoinActivity> activity) {
    final confirmed = activity.where((entry) => entry.confirmed).toList();
    return confirmed.length >= historyPage ? confirmed.last.txid : null;
  }
}
