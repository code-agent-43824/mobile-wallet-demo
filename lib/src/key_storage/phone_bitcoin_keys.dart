import 'dart:convert';
import 'dart:typed_data';

import 'package:bip32/bip32.dart' as bip32;
import 'package:bip39/bip39.dart' as bip39;
import 'package:bitcoin_base/bitcoin_base.dart' as btc;
import 'package:convert/convert.dart';

import '../bitcoin/bitcoin_network.dart';
import '../bitcoin/bitcoin_transfer.dart';
import 'key_storage_backend.dart';
import 'secure_key_value_store.dart';

/// Bitcoin keys of the phone wallet. They come from the same BIP-39 phrase as
/// its Ethereum key (owner decision, docs/JOURNAL.md 2026-12-08): BIP84,
/// Native SegWit, one address per network.
///
/// Only public keys are kept, under a record of their own bound to the
/// Ethereum address of the vault, so a deleted or replaced wallet never shows
/// a stale Bitcoin address. A private key is derived from the unlocked phrase
/// for one signature and dropped; nothing here caches it.
final class PhoneBitcoinKeys {
  PhoneBitcoinKeys({required SecureKeyValueStore store}) : _store = store;

  static const String storageKey = 'wallet.bitcoin.phone.v1';

  final SecureKeyValueStore _store;

  /// The phone wallet's Bitcoin accounts, or null until they were derived for
  /// the wallet at [walletAddress] (its Ethereum address).
  Future<Map<BitcoinChain, BitcoinAccount>?> read({
    required String walletAddress,
  }) async {
    final raw = await _store.read(storageKey);
    if (raw == null) return null;
    try {
      final data = jsonDecode(raw) as Map<String, dynamic>;
      if ((data['wallet'] as String).toLowerCase() !=
          walletAddress.toLowerCase()) {
        return null;
      }
      final keys = data['publicKeys'] as Map<String, dynamic>;
      return <BitcoinChain, BitcoinAccount>{
        for (final chain in BitcoinChain.values)
          if (keys[chain.name] case final String publicKeyHex)
            chain: BitcoinAccount(chain: chain, publicKeyHex: publicKeyHex),
      };
    } on Object {
      return null;
    }
  }

  /// Derives the public keys from an unlocked wallet and keeps them, so the
  /// addresses and balances show without the PIN from now on.
  Future<Map<BitcoinChain, BitcoinAccount>> remember(
    WalletMaterial material,
  ) async {
    final accounts = <BitcoinChain, BitcoinAccount>{
      for (final chain in BitcoinChain.values)
        chain: BitcoinAccount(
          chain: chain,
          publicKeyHex: hex.encode(derive(material.mnemonic, chain).publicKey),
        ),
    };
    await _store.write(
      storageKey,
      jsonEncode(<String, Object>{
        'wallet': material.address,
        'publicKeys': <String, String>{
          for (final MapEntry(key: chain, value: account) in accounts.entries)
            chain.name: account.publicKeyHex,
        },
      }),
    );
    return accounts;
  }

  Future<void> delete() => _store.delete(storageKey);

  /// A signer for one send from the unlocked [mnemonic]: the private key
  /// lives as long as the returned closure, which the caller drops after it.
  static BitcoinDigestSigner signer(String mnemonic, BitcoinChain chain) {
    final key = btc.ECPrivate.fromBytes(derive(mnemonic, chain).privateKey);
    return (digest, sighash) async => key.signECDSA(digest, sighash: sighash);
  }

  /// The key pair at [chain]'s BIP84 path. The caller signs with the private
  /// key and lets it go.
  static ({Uint8List privateKey, Uint8List publicKey}) derive(
    String mnemonic,
    BitcoinChain chain,
  ) {
    final node = bip32.BIP32
        .fromSeed(bip39.mnemonicToSeed(mnemonic))
        .derivePath(chain.derivationPath);
    return (privateKey: node.privateKey!, publicKey: node.publicKey);
  }
}
