import 'dart:async';

import '../bitcoin/bitcoin_explorer_client.dart';
import '../bitcoin/bitcoin_hd.dart';
import '../bitcoin/bitcoin_network.dart';
import '../bitcoin/bitcoin_wallet_reader.dart';
import '../blockchain/blockchain_provider.dart';
import '../blockchain/network_config.dart';
import '../transactions/transaction_service.dart';
import '../ton/ton_account.dart';
import '../ton/ton_center_client.dart';
import '../ton/ton_network.dart';
import '../ton/ton_wallet_versions.dart';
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

  /// See [TonWalletUse.found].
  bool get found => TonWalletUse.holdsState(status, balance) || hasJettons;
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
    this.ethereumNetwork,
    this.ethereum,
  });

  final PhraseKeys keys;
  final BitcoinChain bitcoinChain;
  final TonNetwork tonNetwork;
  final List<BitcoinAccountDiscovery>? bitcoin;
  final List<TonWalletDiscovery>? ton;
  final EvmNetwork? ethereumNetwork;
  final WalletChainSnapshot? ethereum;

  /// Each chain that was queried returned fresh data.
  bool get complete =>
      bitcoin != null &&
      ton != null &&
      (ethereumNetwork == null || ethereum?.loadedFromCache == false);

  bool get anythingFound {
    final eth = ethereum;
    return (eth != null &&
            (eth.nativeBalanceWei > BigInt.zero ||
                eth.tokenBalances.any(
                  (token) => token.rawBalance > BigInt.zero,
                ))) ||
        (bitcoin?.any((account) => account.found) ?? false) ||
        (ton?.any((wallet) => wallet.found) ?? false);
  }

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

/// Looks for a phrase's funds. Bitcoin follows the BIP-44 gap limit through
/// [BitcoinGapScanner]; TON is read through [TonCenterClient], which paces
/// itself.
final class PhraseDiscoverer {
  PhraseDiscoverer({
    required BitcoinExplorerClient bitcoin,
    required TonCenterClient ton,
    BlockchainProvider? ethereum,
    int gapLimit = 20,
    int batchSize = 5,
    Duration pause = const Duration(milliseconds: 300),
    this.retryPause = const Duration(seconds: 3),
  }) : _scanner = BitcoinGapScanner(
         bitcoin,
         gapLimit: gapLimit,
         batchSize: batchSize,
         pause: pause,
         retryPause: retryPause,
       ),
       _ton = TonWalletScanner(ton, retryPause: retryPause),
       _ethereum = ethereum;

  final BitcoinGapScanner _scanner;
  final TonWalletScanner _ton;
  final BlockchainProvider? _ethereum;

  /// The wait before the one retry of a failed read.
  final Duration retryPause;

  Future<PhraseDiscovery> discover(
    PhraseKeys keys, {
    required BitcoinChain bitcoinChain,
    required TonNetwork tonNetwork,
    EvmNetwork ethereumNetwork = EvmNetwork.ethereumMainnet,
  }) async {
    final ethNetwork = _ethereum != null && keys.ethereumAddress != null
        ? ethereumNetwork
        : null;
    final (bitcoin, ton, ethereum) = await (
      scanBitcoinAccounts(keys.bitcoinAccounts, bitcoinChain),
      _readTon(keys, tonNetwork),
      _readEthereum(keys.ethereumAddress, ethNetwork),
    ).wait;
    return PhraseDiscovery(
      keys: keys,
      bitcoinChain: bitcoinChain,
      tonNetwork: tonNetwork,
      bitcoin: bitcoin,
      ton: ton,
      ethereumNetwork: ethNetwork,
      ethereum: ethereum,
    );
  }

  Future<WalletChainSnapshot?> _readEthereum(
    String? address,
    EvmNetwork? network,
  ) async {
    if (address == null || network == null) return null;
    try {
      return await _ethereum!.loadSnapshot(network: network, address: address);
    } on Object {
      return null;
    }
  }

  /// Scans every supplied account on [chain], even a BIP-44 account that
  /// was empty on a previous read. Only account public keys are needed.
  Future<List<BitcoinAccountDiscovery>?> scanBitcoinAccounts(
    Iterable<BitcoinAccountKey> accounts,
    BitcoinChain chain,
  ) async {
    try {
      return <BitcoinAccountDiscovery>[
        for (final account in accounts)
          if (account.chain == chain) await _readAccount(account),
      ];
    } on TransactionFailure {
      return null;
    }
  }

  /// Checks every contract of an already saved TON key on its network.
  Future<Set<TonWalletVersion>> scanTonVersions(TonAccount account) async => {
    for (final version in TonWalletVersion.values)
      if ((await _ton.check(account.withVersion(version))).found) version,
  };

  Future<BitcoinAccountDiscovery> _readAccount(
    BitcoinAccountKey account,
  ) async {
    final (receive, change) = await _scanner.scanAccount(account);
    return BitcoinAccountDiscovery(
      account: account,
      used: List.unmodifiable(<DiscoveredBitcoinAddress>[
        for (final address in [...receive, ...change])
          if (address.summary.used)
            DiscoveredBitcoinAddress(
              change: address.change,
              index: address.index,
              address: address.owned.address,
              confirmed: address.summary.confirmed,
              pending: address.summary.pending,
            ),
      ]),
      nextReceiveIndex: BitcoinGapScanner.firstUnused(receive),
      nextChangeIndex: BitcoinGapScanner.firstUnused(change),
    );
  }

  Future<List<TonWalletDiscovery>?> _readTon(
    PhraseKeys keys,
    TonNetwork network,
  ) async {
    try {
      final result = <TonWalletDiscovery>[];
      for (final wallet in keys.tonWallets) {
        final use = await _ton.check(wallet.account(network));
        result.add(
          TonWalletDiscovery(
            wallet: wallet,
            status: use.status,
            balance: use.balance,
            hasJettons: use.hasJettons,
          ),
        );
      }
      return List.unmodifiable(result);
    } on TransactionFailure {
      return null;
    }
  }
}
