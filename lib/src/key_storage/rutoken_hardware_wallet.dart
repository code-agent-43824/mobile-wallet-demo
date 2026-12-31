import 'package:bip32/bip32.dart' as bip32;
import 'package:flutter/foundation.dart' show listEquals;
import 'package:web3dart/web3dart.dart' show bytesToHex, publicKeyToAddress;

import '../bitcoin/bitcoin_hd.dart';
import '../bitcoin/bitcoin_network.dart';
import '../errors/app_error.dart';
import 'custody_backend.dart';
import 'rutoken_method_channel_adapter.dart';
import 'rutoken_ton_vault.dart';

/// Public data read in one authenticated session. No phrase, private key or
/// import operation is needed, including on a phone that has never seen the card.
final class RutokenHardwareWallet {
  const RutokenHardwareWallet._({
    required this.account,
    required this.serial,
    required this.finalized,
    required this.label,
    required this.ethereum,
    required this.bitcoin,
    required this.ton,
  });

  final WalletAccountDescriptor account;
  final String? serial;
  final bool finalized;
  final String? label;
  final WalletAccountPublicKey? ethereum;
  final List<BitcoinAccountKey>? bitcoin;
  final List<RutokenTonKey>? ton;

  static Future<RutokenHardwareWallet> read(
    RutokenNativeAdapter adapter,
    RutokenNativeSession session,
  ) async {
    final status = await adapter.checkCardAccess(session);
    final account = await adapter.readAccountDescriptor(session);
    if (account == null) {
      throw const RutokenNativeException.coded(
        AppErrorCode.cardNoCompatibleWallet,
      );
    }
    if (account.backendId != 'rutoken_nfc' ||
        account.derivationPath != RutokenEthereumAdapter.addressPath ||
        !RegExp(r'^0x[0-9a-fA-F]{40}$').hasMatch(account.address)) {
      throw const RutokenNativeException.coded(
        AppErrorCode.cardProfileUnsupported,
      );
    }
    final ethereum = adapter is RutokenEthereumAdapter
        ? await _optional(
            () => adapter.readEthereumAccountKey(session, account),
          )
        : null;
    if (ethereum != null) {
      _verifyEthereum(ethereum, account);
    }
    final bitcoin = adapter is RutokenBitcoinAdapter
        ? await _optional(
            () => adapter.readBitcoinAccountKeys(
              session,
              masterFingerprint: ethereum?.sourceFingerprint,
            ),
          )
        : null;
    if (bitcoin != null) {
      final expected = {
        for (final chain in BitcoinChain.values)
          for (final purpose in BitcoinPurpose.values)
            BitcoinAccountKey.pathOf(purpose, chain),
      };
      final origin =
          ethereum?.sourceFingerprint ?? bitcoin.firstOrNull?.masterFingerprint;
      for (final key in bitcoin) {
        if (!expected.remove(key.path) ||
            key.masterFingerprint != origin ||
            key.chainCode.length != 32 ||
            key.publicKey.length != 33) {
          throw _mismatch;
        }
      }
      if (expected.isNotEmpty) throw _mismatch;
    }
    final serial = session.serial?.trim();
    final ton =
        adapter is RutokenTonAdapter && serial != null && serial.isNotEmpty
        ? await _optional(() => adapter.readTonKeys(session))
        : null;
    if (ton != null &&
        ton.map((key) => key.idHex).toSet().length != ton.length) {
      throw _mismatch;
    }
    if (status == RutokenSetState.finalized &&
        (ethereum == null || bitcoin == null || ton == null || ton.isEmpty)) {
      throw const RutokenNativeException.coded(
        AppErrorCode.cardProfileUnsupported,
      );
    }
    return RutokenHardwareWallet._(
      account: account,
      serial: serial,
      finalized: status == RutokenSetState.finalized,
      label: session.label,
      ethereum: ethereum,
      bitcoin: bitcoin,
      ton: ton,
    );
  }

  static const _mismatch = RutokenNativeException.coded(
    AppErrorCode.cardAddressMismatch,
  );

  /// Older hardware can still connect by address. A lost session, malformed
  /// response, or inconsistent key is never a capability fallback.
  static Future<T?> _optional<T>(Future<T> Function() read) async {
    try {
      return await read();
    } on RutokenNativeException catch (error) {
      if (error.code == 'rutoken_unsupported') return null;
      rethrow;
    }
  }

  static void _verifyEthereum(
    WalletAccountPublicKey key,
    WalletAccountDescriptor account,
  ) {
    if (key.accountPath != RutokenEthereumAdapter.accountPath ||
        key.accountDepth != 3 ||
        key.account.backendId != account.backendId ||
        key.account.derivationPath != account.derivationPath ||
        key.account.address.toLowerCase() != account.address.toLowerCase()) {
      throw _mismatch;
    }
    final child = bip32.BIP32
        .fromPublicKey(key.compressedPublicKey, key.chainCode)
        .derive(0)
        .derive(0);
    final point = RutokenEcPoint.decode(child.publicKey);
    final derived = bytesToHex(
      publicKeyToAddress(point.uncompressedXY),
      include0x: true,
    );
    if (derived.toLowerCase() != account.address.toLowerCase()) throw _mismatch;
  }

  /// With a completed set, agreement on Ethereum alone cannot establish
  /// that the second master made it to this card. Compare the public keys,
  /// never CKA_ID, across the two reads.
  void verifyTonKeys(List<RutokenTonProfile> previous) {
    if (previous.isEmpty) return;
    final known = {
      for (final profile in previous) profile.key.account.publicKeyHex,
    };
    final actual = {for (final key in ton!) key.account.publicKeyHex};
    if (actual.length != known.length || !actual.containsAll(known)) {
      throw _mismatch;
    }
  }

  /// Refuse conflicting data before touching any of the wallet's stores.
  void verifyAgainst(WalletAccountPublicKey? saved, BitcoinWalletKeys? btc) {
    final eth = ethereum;
    if (saved != null &&
        eth != null &&
        (eth.sourceFingerprint != saved.sourceFingerprint ||
            eth.parentFingerprint != saved.parentFingerprint ||
            !listEquals(eth.compressedPublicKey, saved.compressedPublicKey) ||
            !listEquals(eth.chainCode, saved.chainCode))) {
      throw _mismatch;
    }
    final master = eth?.sourceFingerprint ?? saved?.sourceFingerprint;
    for (final key in bitcoin ?? const <BitcoinAccountKey>[]) {
      if (master != null && key.masterFingerprint != master) throw _mismatch;
      if (btc == null) continue;
      final old = btc.accounts
          .where((item) => item.path == key.path)
          .singleOrNull;
      if (old == null ||
          key.masterFingerprint != old.masterFingerprint ||
          key.parentFingerprint != old.parentFingerprint ||
          !listEquals(key.publicKey, old.publicKey) ||
          !listEquals(key.chainCode, old.chainCode)) {
        throw _mismatch;
      }
    }
  }
}
