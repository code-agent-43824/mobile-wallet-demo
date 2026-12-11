import 'dart:convert';

import '../key_storage/secure_key_value_store.dart';
import '../transactions/transaction_service.dart';
import 'ton_account.dart';
import 'ton_center_client.dart';
import 'ton_network.dart';

/// What one TON wallet contract holds: enough to tell whether it was used.
final class TonWalletUse {
  const TonWalletUse({
    required this.status,
    required this.balance,
    required this.hasJettons,
  });

  /// `active`, `uninitialized`, `frozen` or `nonexist`, as the API says.
  final String status;
  final BigInt balance;
  final bool hasJettons;

  /// A deployed or frozen contract, coins, or Jettons waiting on it. An
  /// empty `uninitialized` state does not count: TON Center reports it for
  /// addresses never touched (TonAPI says `nonexist`; docs/JOURNAL.md
  /// 2026-12-09).
  bool get found => holdsState(status, balance) || hasJettons;

  static bool holdsState(String status, BigInt balance) =>
      status == 'active' || status == 'frozen' || balance > BigInt.zero;
}

/// Reads whether a wallet contract was used: its state, and its Jettons
/// when the state alone does not tell. A failed read is retried once.
final class TonWalletScanner {
  TonWalletScanner(
    this._client, {
    this.retryPause = const Duration(seconds: 3),
  });

  final TonCenterClient _client;

  /// The wait before the one retry of a failed read.
  final Duration retryPause;

  Future<TonWalletUse> check(TonAccount account) async {
    final address = account.rawAddress;
    final network = account.network;
    final state = await _withRetry(
      () => _client.wallet(address, forSigning: false, network: network),
    );
    final hasJettons =
        !TonWalletUse.holdsState(state.status, state.balance) &&
        (await _withRetry(
          () => _client.jettonBalances(address, network: network),
        )).isNotEmpty;
    return TonWalletUse(
      status: state.status,
      balance: state.balance,
      hasJettons: hasJettons,
    );
  }

  /// The older versions ([TonWalletVersion.v3r2], [TonWalletVersion.v4r2])
  /// that [account]'s key has used on its network.
  Future<Set<TonWalletVersion>> olderVersions(TonAccount account) async => {
    for (final version in TonWalletVersion.values)
      if (version != TonWalletVersion.v5r1 &&
          (await check(account.withVersion(version))).found)
        version,
  };

  Future<T> _withRetry<T>(Future<T> Function() read) async {
    try {
      return await read();
    } on TransactionFailure {
      if (retryPause > Duration.zero) await Future<void>.delayed(retryPause);
      return read();
    }
  }
}

/// The older wallet versions found for each key on each network. v5R1 is
/// every key's wallet and is not stored; a key with no entry was never
/// looked up on that network.
final class TonWalletVersionStore {
  TonWalletVersionStore(this._store);

  static const _prefix = 'wallet.ton.versions.v1';
  final SecureKeyValueStore _store;

  String _key(TonNetwork network, String publicKeyHex) =>
      '$_prefix.${network.name}.$publicKeyHex';

  Future<Set<TonWalletVersion>?> read(
    TonNetwork network,
    String publicKeyHex,
  ) async {
    final raw = await _store.read(_key(network, publicKeyHex));
    if (raw == null) return null;
    try {
      return {
        for (final name in jsonDecode(raw) as List)
          TonWalletVersion.values.byName(name as String),
      };
    } catch (_) {
      // A damaged entry is looked up again.
      return null;
    }
  }

  Future<void> save(
    TonNetwork network,
    String publicKeyHex,
    Set<TonWalletVersion> found,
  ) => _store.write(
    _key(network, publicKeyHex),
    jsonEncode([
      for (final version in TonWalletVersion.values)
        if (found.contains(version)) version.name,
    ]),
  );

  /// Keeps contracts already discovered on this network. They can still
  /// have a history after their balance reaches zero.
  Future<Set<TonWalletVersion>> rememberFound(
    TonAccount account,
    Set<TonWalletVersion> observed,
  ) async {
    final network = account.network;
    final publicKey = account.publicKeyHex;
    final previous = await read(network, publicKey);
    final found = {...?previous, ...observed}..remove(TonWalletVersion.v5r1);
    if (previous == null || !previous.containsAll(found)) {
      await save(network, publicKey, found);
    }
    return found;
  }

  Future<void> forget(String publicKeyHex) async {
    for (final network in TonNetwork.values) {
      await _store.delete(_key(network, publicKeyHex));
    }
  }
}
