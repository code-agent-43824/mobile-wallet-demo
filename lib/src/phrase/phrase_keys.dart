import 'dart:isolate';
import 'dart:typed_data';

import 'package:bip32/bip32.dart' as bip32;
import 'package:bip39/bip39.dart' as bip39;
import 'package:bitcoin_base/bitcoin_base.dart' as btc;
import 'package:blockchain_utils/blockchain_utils.dart' hide hex;
import 'package:convert/convert.dart';
import 'package:ton_dart/ton_dart.dart';
import 'package:unorm_dart/unorm_dart.dart' as unorm;
import 'package:web3dart/web3dart.dart' show EthPrivateKey;

import '../bitcoin/bitcoin_network.dart';
import '../key_storage/key_storage_backend.dart';
import '../ton/ton_network.dart';
import 'wallet_phrase.dart';

/// How a TON key comes from a phrase.
enum TonKeyScheme {
  /// TON's own: PBKDF2 over the phrase ("TON default seed").
  native,

  /// TON's multichain path: BIP-39 seed, SLIP-10 Ed25519 `m/44'/607'/0'`.
  slip10,
}

/// The TON wallet contracts a key is looked up in.
enum TonWalletVersion { v3r2, v4r2, v5r1 }

/// The Bitcoin account kinds the wallet keeps: Native SegWit and legacy.
enum BitcoinPurpose {
  bip84(84),
  bip44(44);

  const BitcoinPurpose(this.number);

  final int number;
}

/// One Bitcoin account `m/purpose'/coin'/0'` as public key and chain code:
/// enough to derive every receive and change address, never a private key.
final class BitcoinAccountKey {
  BitcoinAccountKey({
    required this.purpose,
    required this.chain,
    required this.publicKey,
    required this.chainCode,
  });

  final BitcoinPurpose purpose;
  final BitcoinChain chain;
  final Uint8List publicKey;
  final Uint8List chainCode;

  String get path => "m/${purpose.number}'/${chain.coinType}'/0'";

  late final bip32.BIP32 _node = bip32.BIP32.fromPublicKey(
    publicKey,
    chainCode,
  );

  /// The key at `path/change/index`: branch 0 receives, branch 1 is change.
  Uint8List childPublicKey({bool change = false, required int index}) =>
      _node.derive(change ? 1 : 0).derive(index).publicKey;

  /// P2WPKH for BIP-84, P2PKH for BIP-44.
  String address({bool change = false, required int index}) {
    final key = btc.ECPublic.fromBytes(
      childPublicKey(change: change, index: index),
    );
    return switch (purpose) {
      BitcoinPurpose.bip84 => key.toSegwitAddress().toAddress(chain.network),
      BitcoinPurpose.bip44 => key.toAddress().toAddress(chain.network),
    };
  }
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

  /// The non-bounceable friendly address. v3R2 and v4R2 have one contract on
  /// both networks; v5R1 puts the network id into its state, so it differs.
  String address(TonNetwork network) => _address(network).address;

  String rawAddress(TonNetwork network) => _address(network).toRawAddress();

  TonAddress _address(TonNetwork network) => switch (version) {
    TonWalletVersion.v3r2 => WalletV3R2.create(
      publicKey: publicKey,
      chainId: network.chainId,
    ).address,
    TonWalletVersion.v4r2 => WalletV4.create(
      publicKey: publicKey,
      chainId: network.chainId,
    ).address,
    TonWalletVersion.v5r1 => WalletV5R1.create(
      publicKey: publicKey,
      context: V5R1ClientContext(
        chainId: network.chainId,
        workchain: TonWorkChain.basechain,
        subwalletNumber: 0,
      ),
    ).address,
  };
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
        for (final purpose in BitcoinPurpose.values) {
          for (final chain in BitcoinChain.values) {
            final account = root.derivePath(
              "m/${purpose.number}'/${chain.coinType}'/0'",
            );
            accounts.add(
              BitcoinAccountKey(
                purpose: purpose,
                chain: chain,
                publicKey: Uint8List.fromList(account.publicKey),
                chainCode: Uint8List.fromList(account.chainCode),
              ),
            );
          }
        }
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

  static Uint8List _tonPublicKey(List<int> privateSeed) => Uint8List.fromList(
    TonPrivateKey.fromBytes(privateSeed).toPublicKey().toBytes(),
  );
}
