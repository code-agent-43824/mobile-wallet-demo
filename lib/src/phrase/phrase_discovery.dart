import 'dart:async';
import 'dart:math';

import '../bitcoin/bitcoin_explorer_client.dart';
import '../bitcoin/bitcoin_hd.dart';
import '../bitcoin/bitcoin_network.dart';
import '../transactions/transaction_service.dart';
import '../ton/ton_center_client.dart';
import '../ton/ton_network.dart';
import 'phrase_keys.dart';

/// A Bitcoin address of the phrase that has seen a transaction.
final class DiscoveredBitcoinAddress {
  const DiscoveredBitcoinAddress({
    required this.change,
    required this.index,
    required this.address,
    required this.confirmed,
    required this.pending,
  });

  final bool change;
  final int index;
  final String address;
  final BigInt confirmed;
  final BigInt pending;
}

/// What one Bitcoin account holds, and where its next addresses are.
final class BitcoinAccountDiscovery {
  const BitcoinAccountDiscovery({
    required this.account,
    required this.used,
    required this.nextReceiveIndex,
    required this.nextChangeIndex,
  });

  final BitcoinAccountKey account;
  final List<DiscoveredBitcoinAddress> used;

  /// The first unused index on the receive (`/0/`) and change (`/1/`)
  /// branches (owner decision, docs/JOURNAL.md 2026-12-09).
  final int nextReceiveIndex;
  final int nextChangeIndex;

  bool get found => used.isNotEmpty;

  BigInt get confirmed =>
      used.fold(BigInt.zero, (sum, address) => sum + address.confirmed);

  BigInt get pending =>
      used.fold(BigInt.zero, (sum, address) => sum + address.pending);
}

/// What one TON wallet contract of the phrase holds.
final class TonWalletDiscovery {
  const TonWalletDiscovery({
    required this.wallet,
    required this.status,
    required this.balance,
    required this.hasJettons,
  });

  final TonWalletCandidate wallet;

  /// `active`, `uninitialized`, `frozen` or `nonexist`, as the API says.
  final String status;
  final BigInt balance;
  final bool hasJettons;

  /// A deployed or frozen contract, coins, or Jettons waiting on it. An
  /// empty `uninitialized` state does not count: TON Center reports it for
  /// addresses never touched (TonAPI says `nonexist`; docs/JOURNAL.md
  /// 2026-12-09).
  bool get found => _holdsState(status, balance) || hasJettons;

  static bool _holdsState(String status, BigInt balance) =>
      status == 'active' || status == 'frozen' || balance > BigInt.zero;
}

/// The result of looking for a phrase's funds on the networks chosen for
/// each chain. A chain whose services could not be read is `null`; the
/// wallet then keeps its main set (BIP-84, TON v5R1) and offers to search
/// again later.
final class PhraseDiscovery {
  const PhraseDiscovery({
    required this.keys,
    required this.bitcoinChain,
    required this.tonNetwork,
    required this.bitcoin,
    required this.ton,
  });

  final PhraseKeys keys;
  final BitcoinChain bitcoinChain;
  final TonNetwork tonNetwork;
  final List<BitcoinAccountDiscovery>? bitcoin;
  final List<TonWalletDiscovery>? ton;

  /// Both chains answered.
  bool get complete => bitcoin != null && ton != null;

  bool get anythingFound =>
      (bitcoin?.any((account) => account.found) ?? false) ||
      (ton?.any((wallet) => wallet.found) ?? false);

  BitcoinAccountDiscovery? bitcoinAccount(BitcoinPurpose purpose) {
    for (final account in bitcoin ?? const <BitcoinAccountDiscovery>[]) {
      if (account.account.purpose == purpose) return account;
    }
    return null;
  }

  /// The accounts the wallet keeps on [bitcoinChain]: BIP-84, where new coins
  /// arrive, and any other account that holds history.
  List<BitcoinAccountKey> get bitcoinAccounts => <BitcoinAccountKey>[
    for (final account in keys.bitcoinAccounts)
      if (account.chain == bitcoinChain &&
          (account.purpose == BitcoinPurpose.bip84 ||
              (bitcoinAccount(account.purpose)?.found ?? false)))
        account,
  ];

  /// TON schemes with traces on the chain.
  Set<TonKeyScheme> get tonSchemesFound => <TonKeyScheme>{
    for (final wallet in ton ?? const <TonWalletDiscovery>[])
      if (wallet.found) wallet.wallet.scheme,
  };

  /// The phrase allows both TON schemes and the chain does not single one
  /// out, so the user chooses.
  bool get tonSchemeQuestion =>
      keys.tonPublicKeys.length > 1 && tonSchemesFound.length != 1;

  /// The scheme to keep without asking: the one with traces, else native
  /// when the phrase allows it (owner decision, docs/JOURNAL.md 2026-12-09).
  TonKeyScheme? get tonDefaultScheme {
    if (keys.tonPublicKeys.isEmpty) return null;
    final found = tonSchemesFound;
    if (found.length == 1) return found.single;
    return keys.tonPublicKeys.containsKey(TonKeyScheme.native)
        ? TonKeyScheme.native
        : TonKeyScheme.slip10;
  }

  /// The wallets the wallet keeps under [scheme]: v5R1, where new funds go,
  /// and every older version with traces, each a wallet of its own.
  List<TonWalletCandidate> tonWallets(TonKeyScheme scheme) {
    final found = <TonWalletVersion>{
      for (final wallet in ton ?? const <TonWalletDiscovery>[])
        if (wallet.found && wallet.wallet.scheme == scheme)
          wallet.wallet.version,
    };
    return <TonWalletCandidate>[
      for (final wallet in keys.tonWallets)
        if (wallet.scheme == scheme &&
            (wallet.version == TonWalletVersion.v5r1 ||
                found.contains(wallet.version)))
          wallet,
    ];
  }
}

/// Looks for a phrase's funds. Bitcoin follows the BIP-44 gap limit: each
/// branch is read until [gapLimit] unused addresses in a row, in batches of
/// [batchSize] with a [pause] between them for the explorers' rate limits.
/// TON is read through [TonCenterClient], which paces itself.
final class PhraseDiscoverer {
  PhraseDiscoverer({
    required BitcoinExplorerClient bitcoin,
    required TonCenterClient ton,
    this.gapLimit = 20,
    this.batchSize = 5,
    this.pause = const Duration(milliseconds: 300),
    this.retryPause = const Duration(seconds: 3),
  }) : _bitcoin = bitcoin,
       _ton = ton;

  final BitcoinExplorerClient _bitcoin;
  final TonCenterClient _ton;
  final int gapLimit;
  final int batchSize;
  final Duration pause;

  /// The wait before the one retry of a failed read.
  final Duration retryPause;

  Future<PhraseDiscovery> discover(
    PhraseKeys keys, {
    required BitcoinChain bitcoinChain,
    required TonNetwork tonNetwork,
  }) async {
    final (bitcoin, ton) = await (
      _readBitcoin(keys, bitcoinChain),
      _readTon(keys, tonNetwork),
    ).wait;
    return PhraseDiscovery(
      keys: keys,
      bitcoinChain: bitcoinChain,
      tonNetwork: tonNetwork,
      bitcoin: bitcoin,
      ton: ton,
    );
  }

  Future<List<BitcoinAccountDiscovery>?> _readBitcoin(
    PhraseKeys keys,
    BitcoinChain chain,
  ) async {
    try {
      return <BitcoinAccountDiscovery>[
        for (final account in keys.bitcoinAccounts)
          if (account.chain == chain) await _readAccount(account),
      ];
    } on TransactionFailure {
      return null;
    }
  }

  Future<BitcoinAccountDiscovery> _readAccount(
    BitcoinAccountKey account,
  ) async {
    final receive = await _readBranch(account, change: false);
    // Change only appears after a spend, which needs a receive first.
    final change = receive.isEmpty
        ? const <DiscoveredBitcoinAddress>[]
        : await _readBranch(account, change: true);
    return BitcoinAccountDiscovery(
      account: account,
      used: List.unmodifiable(<DiscoveredBitcoinAddress>[
        ...receive,
        ...change,
      ]),
      nextReceiveIndex: _firstUnused(receive),
      nextChangeIndex: _firstUnused(change),
    );
  }

  Future<List<DiscoveredBitcoinAddress>> _readBranch(
    BitcoinAccountKey account, {
    required bool change,
  }) async {
    final used = <DiscoveredBitcoinAddress>[];
    var next = 0;
    var lastUsed = -1;
    while (next < lastUsed + 1 + gapLimit) {
      if (next > 0 && pause > Duration.zero) await Future<void>.delayed(pause);
      final end = min(next + batchSize, lastUsed + 1 + gapLimit);
      final indexes = <int>[for (var i = next; i < end; i++) i];
      final addresses = <String>[
        for (final index in indexes)
          account.address(change: change, index: index),
      ];
      final summaries = await _withRetry(
        () => Future.wait([
          for (final address in addresses)
            _bitcoin.addressSummary(account.chain, address),
        ]),
      );
      for (var i = 0; i < indexes.length; i++) {
        final summary = summaries[i];
        if (!summary.used) continue;
        lastUsed = indexes[i];
        used.add(
          DiscoveredBitcoinAddress(
            change: change,
            index: indexes[i],
            address: addresses[i],
            confirmed: summary.confirmed,
            pending: summary.pending,
          ),
        );
      }
      next = end;
    }
    return used;
  }

  static int _firstUnused(List<DiscoveredBitcoinAddress> used) {
    final indexes = {for (final address in used) address.index};
    var index = 0;
    while (indexes.contains(index)) {
      index++;
    }
    return index;
  }

  Future<List<TonWalletDiscovery>?> _readTon(
    PhraseKeys keys,
    TonNetwork network,
  ) async {
    try {
      final result = <TonWalletDiscovery>[];
      for (final wallet in keys.tonWallets) {
        final address = wallet.rawAddress(network);
        final state = await _withRetry(
          () => _ton.wallet(address, forSigning: false, network: network),
        );
        final hasJettons =
            !TonWalletDiscovery._holdsState(state.status, state.balance) &&
            (await _withRetry(
              () => _ton.jettonBalances(address, network: network),
            )).isNotEmpty;
        result.add(
          TonWalletDiscovery(
            wallet: wallet,
            status: state.status,
            balance: state.balance,
            hasJettons: hasJettons,
          ),
        );
      }
      return List.unmodifiable(result);
    } on TransactionFailure {
      return null;
    }
  }

  Future<T> _withRetry<T>(Future<T> Function() read) async {
    try {
      return await read();
    } on TransactionFailure {
      if (retryPause > Duration.zero) await Future<void>.delayed(retryPause);
      return read();
    }
  }
}
