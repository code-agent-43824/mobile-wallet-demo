import 'package:convert/convert.dart';

import '../bitcoin/bitcoin_hd.dart';
import '../key_storage/bitcoin_key_store.dart';
import '../key_storage/secure_key_value_store.dart';
import '../ton/ton_account.dart';
import '../ton/ton_wallet_versions.dart';
import 'phrase_discovery.dart';
import 'phrase_keys.dart';

/// What a phrase's keys and the search for its funds tell, kept for the
/// wallet it was saved as, so the Bitcoin and TON pages open ready: the
/// Bitcoin account keys (with whether BIP-44 had history on the network
/// searched) and the older TON versions found for the chosen scheme's key.
/// Only public data is written.
final class PhraseWalletRecords {
  PhraseWalletRecords(this._store);

  final SecureKeyValueStore _store;

  /// [walletAddress] names the wallet as the Bitcoin page does: its Ethereum
  /// address. A chain [discovery] could not read keeps no result, and its
  /// page looks again on first open.
  Future<void> save({
    required String? walletAddress,
    required PhraseKeys keys,
    PhraseDiscovery? discovery,
    TonKeyScheme? tonScheme,
  }) async {
    if (walletAddress != null && keys.bitcoinAccounts.isNotEmpty) {
      var bitcoin = BitcoinWalletKeys(accounts: keys.bitcoinAccounts);
      if (discovery != null && discovery.bitcoin != null) {
        bitcoin = bitcoin.withLegacyUsed(
          discovery.bitcoinChain,
          discovery.bitcoinAccount(BitcoinPurpose.bip44)?.found ?? false,
        );
      }
      await BitcoinKeyStore(
        store: _store,
      ).remember(walletAddress: walletAddress, keys: bitcoin);
    }
    final publicKey = tonScheme == null ? null : keys.tonPublicKeys[tonScheme];
    if (discovery != null && discovery.ton != null && publicKey != null) {
      await TonWalletVersionStore(
        _store,
      ).save(discovery.tonNetwork, hex.encode(publicKey), {
        for (final wallet in discovery.tonWallets(tonScheme!))
          if (wallet.version != TonWalletVersion.v5r1) wallet.version,
      });
    }
  }
}
