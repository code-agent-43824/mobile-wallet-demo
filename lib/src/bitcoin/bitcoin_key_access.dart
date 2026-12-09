import 'dart:convert';
import 'dart:typed_data';

import 'package:bip32/bip32.dart' as bip32;
import 'package:bip39/bip39.dart' as bip39;
import 'package:bitcoin_base/bitcoin_base.dart' as btc;
import 'package:convert/convert.dart';
import 'package:pointycastle/digests/sha256.dart';
import 'package:pointycastle/ecc/curves/secp256k1.dart';
import 'package:web3dart/web3dart.dart'
    show MsgSignature, bytesToHex, ecRecover, publicKeyToAddress;

import '../auth/external_digest_signer.dart';
import '../errors/app_error.dart';
import '../key_storage/custody_backend.dart';
import '../key_storage/key_storage_backend.dart';
import 'bitcoin_hd.dart';
import 'bitcoin_transfer.dart';

/// The keys a Bitcoin operation runs with, on the phone or on a card.
///
/// The wallet is an HD wallet (owner decisions, docs/JOURNAL.md 2026-12-09):
/// accounts BIP-84 and BIP-44 under the BIP-32 master key, every input
/// signed with its own address's key. [publicKey] and [signer] are the
/// earlier single address on the Ethereum key, until the page moves to the
/// HD wallet.
sealed class BitcoinKeyAccess {
  const BitcoinKeyAccess();

  /// The compressed public key of the Ethereum-key address, hex.
  Future<String> publicKey();

  BitcoinDigestSigner signer();

  /// The account keys, BIP-84 and BIP-44 on both networks.
  Future<List<BitcoinAccountKey>> accountKeys();

  /// Signs each digest with the key at its owner's path; the signature must
  /// verify against the owner's public key.
  BitcoinInputSigner inputSigner();
}

/// A signer with a private key held for one operation; the caller drops it.
BitcoinDigestSigner privateKeySigner(String privateKeyHex) {
  final key = btc.ECPrivate.fromHex(privateKeyHex);
  return (digest, sighash) async => key.signECDSA(digest, sighash: sighash);
}

/// The phone wallet, unlocked for one operation: keys come from its phrase.
final class PhoneBitcoinAccess extends BitcoinKeyAccess {
  PhoneBitcoinAccess(this.material);

  final WalletMaterial material;

  late final bip32.BIP32 _root = bip32.BIP32.fromSeed(
    bip39.mnemonicToSeed(material.mnemonic),
  );

  @override
  Future<String> publicKey() async =>
      btc.ECPrivate.fromHex(material.privateKeyHex).getPublic().toHex();

  @override
  BitcoinDigestSigner signer() => privateKeySigner(material.privateKeyHex);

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
  const CardBitcoinAccess(this.session, {this.accounts});

  final CustodySigningSession session;

  /// The card's account keys, computed on the phone from the phrase when the
  /// card was written; null for a card written without them.
  final List<BitcoinAccountKey>? accounts;

  @override
  Future<List<BitcoinAccountKey>> accountKeys() async =>
      accounts ??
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

  /// What the card signs to reveal its public key: a fixed, labelled hash
  /// that is no transaction on any chain.
  static final Uint8List _probe = SHA256Digest().process(
    Uint8List.fromList(utf8.encode('Wallet Demo: Bitcoin public key probe')),
  );

  /// The card keeps no public key for its address, so it is recovered from
  /// one signature and checked against the card's Ethereum address.
  @override
  Future<String> publicKey() async {
    final signature = const EvmSignatureAssembler().recover(
      digest: _probe,
      rawSignature: await session.signDigest(_probe),
      expectedAddress: session.account.address,
    );
    final point = ecRecover(
      _probe,
      MsgSignature(signature.r, signature.s, signature.recoveryId + 27),
    );
    return hex.encode(<int>[
      if (point[63].isOdd) 0x03 else 0x02,
      ...point.sublist(0, 32),
    ]);
  }

  /// Signs each input digest on the card. The raw `r || s` must recover the
  /// card's address and comes back as low-s, which Bitcoin relays require;
  /// it is DER-encoded with the sighash byte.
  @override
  BitcoinDigestSigner signer() => (digest, sighash) async {
    final message = Uint8List.fromList(digest);
    final signature = const EvmSignatureAssembler().recover(
      digest: message,
      rawSignature: await session.signDigest(message),
      expectedAddress: session.account.address,
    );
    return hex.encode(<int>[..._der(signature.r, signature.s), sighash]);
  };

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
