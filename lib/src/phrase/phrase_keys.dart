import 'dart:isolate';
import 'dart:typed_data';

import 'package:bip32/bip32.dart' as bip32;
import 'package:bip39/bip39.dart' as bip39;
import 'package:blockchain_utils/blockchain_utils.dart' hide hex;
import 'package:convert/convert.dart';
import 'package:ton_dart/ton_dart.dart' hide TonAccount;
import 'package:unorm_dart/unorm_dart.dart' as unorm;
import 'package:web3dart/web3dart.dart' show EthPrivateKey;

import '../bitcoin/bitcoin_hd.dart';
import '../bitcoin/bitcoin_network.dart';
import '../key_storage/key_storage_backend.dart';
import '../ton/ton_account.dart';
import '../ton/ton_network.dart';
import 'wallet_phrase.dart';

/// How a TON key comes from a phrase.
enum TonKeyScheme {
  /// TON's own: PBKDF2 over the phrase ("TON default seed").
  native,

  /// TON's multichain path: BIP-39 seed, SLIP-10 Ed25519 `m/44'/607'/0'`.
  slip10,
}

/// One TON wallet contract a key may hold funds in.
final class TonWalletCandidate {
  TonWalletCandidate({
    required this.scheme,
    required this.version,
    required this.publicKey,
  });

  final TonKeyScheme scheme;
  final TonWalletVersion version;
  final Uint8List publicKey;

  TonAccount account(TonNetwork network) =>
      TonAccount(publicKey, network: network, version: version);

  /// The non-bounceable friendly address. v3R2 and v4R2 have one contract on
  /// both networks; v5R1 puts the network id into its state, so it differs.
  String address(TonNetwork network) => account(network).address;

  String rawAddress(TonNetwork network) => account(network).rawAddress;
}

/// The public side of everything a phrase can hold, for finding funds:
/// the Ethereum address, the Bitcoin accounts and the TON keys. Private keys
/// stay inside [derive]'s isolate.
final class PhraseKeys {
  PhraseKeys({
    required this.analysis,
    required this.ethereumAddress,
    required this.masterFingerprint,
    required this.bitcoinAccounts,
    required this.tonPublicKeys,
  });

  static const String ethereumPath = "m/44'/60'/0'/0/0";
  static const String tonSlip10Path = "m/44'/607'/0'";

  final PhraseAnalysis analysis;

  /// EIP-55 address at [ethereumPath]; null when the phrase is not BIP-39.
  final String? ethereumAddress;

  /// The BIP-32 master key's fingerprint, which PSBTs name it by.
  final Uint8List? masterFingerprint;
  final List<BitcoinAccountKey> bitcoinAccounts;
  final Map<TonKeyScheme, Uint8List> tonPublicKeys;

  BitcoinAccountKey? bitcoinAccount(
    BitcoinPurpose purpose,
    BitcoinChain chain,
  ) {
    for (final account in bitcoinAccounts) {
      if (account.purpose == purpose && account.chain == chain) return account;
    }
    return null;
  }

  List<TonWalletCandidate> get tonWallets => <TonWalletCandidate>[
    for (final entry in tonPublicKeys.entries)
      for (final version in TonWalletVersion.values)
        TonWalletCandidate(
          scheme: entry.key,
          version: version,
          publicKey: entry.value,
        ),
  ];

  /// [passphrase] is the optional BIP-39 password; TON's native scheme has
  /// none (phrases that need a TON password are not taken).
  static Future<PhraseKeys> derive(String phrase, {String passphrase = ''}) =>
      Isolate.run(() => deriveSync(phrase, passphrase: passphrase));

  static PhraseKeys deriveSync(String phrase, {String passphrase = ''}) {
    final analysis = WalletPhrase.analyze(phrase);
    if (!analysis.usable) throw const InvalidMnemonicFailure();
    final normalized = analysis.words.join(' ');

    String? ethereumAddress;
    Uint8List? fingerprint;
    final accounts = <BitcoinAccountKey>[];
    final tonKeys = <TonKeyScheme, Uint8List>{};

    if (analysis.ton == TonPhraseKind.basic) {
      final mnemonic = Mnemonic.fromString(normalized);
      final seed = TonSeedGenerator(mnemonic).generate();
      try {
        tonKeys[TonKeyScheme.native] = _tonPublicKey(seed.sublist(0, 32));
      } finally {
        seed.zero();
        mnemonic.dispose();
      }
    }

    if (analysis.bip39) {
      final seed = bip39.mnemonicToSeed(
        normalized,
        passphrase: unorm.nfkd(passphrase),
      );
      try {
        final root = bip32.BIP32.fromSeed(seed);
        fingerprint = Uint8List.fromList(root.fingerprint);
        ethereumAddress = EthPrivateKey.fromHex(
          hex.encode(root.derivePath(ethereumPath).privateKey!),
        ).address.eip55With0x;
        accounts.addAll(BitcoinAccountKey.allFromRoot(root));
        final ton = Bip32Slip10Ed25519.fromSeed(seed).derivePath(tonSlip10Path);
        tonKeys[TonKeyScheme.slip10] = _tonPublicKey(
          ton.privateKey.privKey.toBytes(),
        );
      } finally {
        seed.fillRange(0, seed.length, 0);
      }
    }

    return PhraseKeys(
      analysis: analysis,
      ethereumAddress: ethereumAddress,
      masterFingerprint: fingerprint,
      bitcoinAccounts: List.unmodifiable(accounts),
      tonPublicKeys: Map.unmodifiable(tonKeys),
    );
  }

  /// The scheme a phrase's TON wallet uses unless the user picks another:
  /// the native one for a TON phrase, SLIP-10 otherwise (owner decision,
  /// docs/JOURNAL.md 2026-12-09).
  static TonKeyScheme defaultTonScheme(PhraseAnalysis analysis) =>
      analysis.ton == TonPhraseKind.basic
      ? TonKeyScheme.native
      : TonKeyScheme.slip10;

  /// The 32-byte Ed25519 seed of [phrase]'s TON key under [scheme]; the
  /// caller clears it. [passphrase] is the BIP-39 password, which only
  /// SLIP-10 uses. A phrase that does not take [scheme] fails with
  /// [InvalidMnemonicFailure].
  static Uint8List tonPrivateSeed(
    String phrase,
    TonKeyScheme scheme, {
    String passphrase = '',
  }) {
    final analysis = WalletPhrase.analyze(phrase);
    final normalized = analysis.words.join(' ');
    switch (scheme) {
      case TonKeyScheme.native:
        if (analysis.ton != TonPhraseKind.basic) {
          throw const InvalidMnemonicFailure();
        }
        final mnemonic = Mnemonic.fromString(normalized);
        final seed = TonSeedGenerator(mnemonic).generate();
        try {
          return Uint8List.fromList(seed.sublist(0, 32));
        } finally {
          seed.zero();
          mnemonic.dispose();
        }
      case TonKeyScheme.slip10:
        if (!analysis.bip39) throw const InvalidMnemonicFailure();
        final seed = bip39.mnemonicToSeed(
          normalized,
          passphrase: unorm.nfkd(passphrase),
        );
        try {
          return Uint8List.fromList(
            Bip32Slip10Ed25519.fromSeed(
              seed,
            ).derivePath(tonSlip10Path).privateKey.privKey.toBytes(),
          );
        } finally {
          seed.fillRange(0, seed.length, 0);
        }
    }
  }

  /// The TON public key of a private seed from [tonPrivateSeed].
  static Uint8List tonPublicKey(List<int> privateSeed) =>
      _tonPublicKey(privateSeed);

  static Uint8List _tonPublicKey(List<int> privateSeed) => Uint8List.fromList(
    TonPrivateKey.fromBytes(privateSeed).toPublicKey().toBytes(),
  );
}
