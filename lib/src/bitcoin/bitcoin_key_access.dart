import 'dart:convert';
import 'dart:typed_data';

import 'package:bitcoin_base/bitcoin_base.dart' as btc;
import 'package:convert/convert.dart';
import 'package:pointycastle/digests/sha256.dart';
import 'package:web3dart/web3dart.dart' show MsgSignature, ecRecover;

import '../auth/external_digest_signer.dart';
import '../key_storage/custody_backend.dart';
import '../key_storage/key_storage_backend.dart';
import 'bitcoin_transfer.dart';

/// The key a Bitcoin operation runs with. Bitcoin uses the wallet's Ethereum
/// key, `m/44'/60'/0'/0/0`, on the phone and on a card alike (owner
/// decisions, docs/JOURNAL.md 2026-12-08): one compressed public key, one
/// P2WPKH address per network.
sealed class BitcoinKeyAccess {
  const BitcoinKeyAccess();

  /// The compressed public key, hex.
  Future<String> publicKey();

  BitcoinDigestSigner signer();

  /// Signs each input with the key of its owner. Until the HD wallet, every
  /// owner is the one Ethereum-key address.
  BitcoinInputSigner inputSigner() {
    final sign = signer();
    return (owner, digest, sighash) => sign(digest, sighash);
  }
}

/// A signer with a private key held for one operation; the caller drops it.
BitcoinDigestSigner privateKeySigner(String privateKeyHex) {
  final key = btc.ECPrivate.fromHex(privateKeyHex);
  return (digest, sighash) async => key.signECDSA(digest, sighash: sighash);
}

/// The phone wallet, unlocked for one operation.
final class PhoneBitcoinAccess extends BitcoinKeyAccess {
  const PhoneBitcoinAccess(this.material);

  final WalletMaterial material;

  @override
  Future<String> publicKey() async =>
      btc.ECPrivate.fromHex(material.privateKeyHex).getPublic().toHex();

  @override
  BitcoinDigestSigner signer() => privateKeySigner(material.privateKeyHex);
}

/// A card, through one open signing session.
final class CardBitcoinAccess extends BitcoinKeyAccess {
  const CardBitcoinAccess(this.session);

  final CustodySigningSession session;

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
