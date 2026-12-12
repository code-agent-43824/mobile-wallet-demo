import 'dart:typed_data';

import 'package:bip32/bip32.dart' as bip32;
import 'package:bitcoin_base/bitcoin_base.dart' as btc;
import 'package:convert/convert.dart';
import 'package:pointycastle/ecc/curves/secp256k1.dart';
import 'package:web3dart/web3dart.dart' show bytesToHex, publicKeyToAddress;

import '../auth/external_digest_signer.dart';
import '../errors/app_error.dart';
import '../key_storage/custody_backend.dart';
import '../key_storage/key_storage_backend.dart';
import '../phrase/wallet_phrase.dart';
import 'bitcoin_hd.dart';
import 'bitcoin_transfer.dart';

/// The keys a Bitcoin operation runs with, on the phone or on a card.
///
/// The wallet is an HD wallet (owner decisions, docs/JOURNAL.md 2026-12-09):
/// accounts BIP-84 and BIP-44 under the BIP-32 master key, every input
/// signed with its own address's key.
sealed class BitcoinKeyAccess {
  const BitcoinKeyAccess();

  /// The account keys, BIP-84 and BIP-44 on both networks.
  Future<List<BitcoinAccountKey>> accountKeys();

  /// Signs each digest with the key at its owner's path; the signature must
  /// verify against the owner's public key.
  BitcoinInputSigner inputSigner();
}

/// The phone wallet, unlocked for one operation: keys come from its phrase.
final class PhoneBitcoinAccess extends BitcoinKeyAccess {
  PhoneBitcoinAccess(this.material);

  final WalletMaterial material;

  late final bip32.BIP32 _root = bip32.BIP32.fromSeed(
    WalletPhrase.bip39Seed(material.mnemonic, passphrase: material.passphrase),
  );

  @override
  Future<List<BitcoinAccountKey>> accountKeys() async =>
      BitcoinAccountKey.allFromRoot(_root);

  @override
  BitcoinInputSigner inputSigner() => (owner, digest, sighash) async {
    final key = btc.ECPrivate.fromBytes(
      _root.derivePath(owner.path).privateKey!,
    );
    if (key.getPublic().toHex() != owner.publicKeyHex) {
      throw const ExternalSignatureFailure(
        'The phrase derives another key at this path.',
      );
    }
    return key.signECDSA(digest, sighash: sighash);
  };
}

/// A card, through one open signing session.
final class CardBitcoinAccess extends BitcoinKeyAccess {
  const CardBitcoinAccess(this.session, {this.accounts, this.readAccounts});

  final CustodySigningSession session;

  /// Public account keys already available to the caller, or a reader for
  /// a card provisioned outside this app.
  final List<BitcoinAccountKey>? accounts;
  final Future<List<BitcoinAccountKey>> Function()? readAccounts;

  @override
  Future<List<BitcoinAccountKey>> accountKeys() async =>
      accounts ??
      await readAccounts?.call() ??
      (throw const VaultFailure.coded(AppErrorCode.bitcoinCardNeedsPhrase));

  /// Signs on the card with the key it derives at the owner's path; the raw
  /// `r || s` must recover the owner's public key and comes back as low-s.
  @override
  BitcoinInputSigner inputSigner() => (owner, digest, sighash) async {
    final message = Uint8List.fromList(digest);
    final signature = const EvmSignatureAssembler().recover(
      digest: message,
      rawSignature: await session.signDigestAt(owner.path, message),
      expectedAddress: _keyAddress(owner.publicKeyHex),
    );
    return hex.encode(<int>[..._der(signature.r, signature.s), sighash]);
  };

  /// The Ethereum-style address of a compressed key: what
  /// [EvmSignatureAssembler] checks a recovered key against.
  static String _keyAddress(String compressedHex) {
    final point = ECCurve_secp256k1().curve.decodePoint(
      Uint8List.fromList(hex.decode(compressedHex)),
    )!;
    return bytesToHex(
      publicKeyToAddress(point.getEncoded(false).sublist(1)),
      include0x: true,
    );
  }

  static List<int> _der(BigInt r, BigInt s) {
    List<int> integer(BigInt value) {
      final bytes = <int>[];
      var rest = value;
      while (rest > BigInt.zero) {
        bytes.insert(0, (rest & BigInt.from(0xff)).toInt());
        rest >>= 8;
      }
      if (bytes.isEmpty || bytes.first >= 0x80) bytes.insert(0, 0);
      return <int>[0x02, bytes.length, ...bytes];
    }

    final body = <int>[...integer(r), ...integer(s)];
    return <int>[0x30, body.length, ...body];
  }
}
