import 'dart:typed_data';

import 'package:convert/convert.dart';
import 'package:cryptography/cryptography.dart';
import 'package:ton_dart/ton_dart.dart';

import '../errors/app_error.dart';
import '../key_storage/key_storage_backend.dart';
import 'ton_network.dart';

/// The TON wallet contracts a key may hold funds in. New wallets are v5R1;
/// v3R2 and v4R2 are older contracts the same key may already use.
enum TonWalletVersion {
  v3r2('v3R2', WalletVersion.v3R2),
  v4r2('v4R2', WalletVersion.v4),
  v5r1('W5', WalletVersion.v5R1);

  const TonWalletVersion(this.label, this.contract);

  /// The name wallets show: Tonkeeper calls v5R1 "W5".
  final String label;
  final WalletVersion contract;
}

/// A key's wallet contract of one [version] on a specific network.
final class TonAccount {
  TonAccount(
    List<int> bytes, {
    this.network = TonNetwork.testnet,
    this.version = TonWalletVersion.v5r1,
  }) : publicKey = _validatePublicKey(bytes) {
    wallet = switch (version) {
      TonWalletVersion.v3r2 => WalletV3R2.create(
        publicKey: publicKey,
        chainId: network.chainId,
      ),
      TonWalletVersion.v4r2 => WalletV4.create(
        publicKey: publicKey,
        chainId: network.chainId,
      ),
      TonWalletVersion.v5r1 => WalletV5R1.create(
        publicKey: publicKey,
        context: V5R1ClientContext(
          chainId: network.chainId,
          workchain: TonWorkChain.basechain,
          subwalletNumber: 0,
        ),
      ),
    };
  }

  final Uint8List publicKey;
  final TonNetwork network;
  final TonWalletVersion version;
  late final VersionedWalletContract wallet;

  String get publicKeyHex => hex.encode(publicKey);
  String get address => wallet.address.address;
  String get rawAddress => wallet.address.toRawAddress();

  /// The contract's code and data, sent with the first transfer.
  StateInit get initialState => wallet.state!.initialState();

  Cell get stateInit => beginCell().store(initialState).endCell();

  /// The id every signed request carries: the subwallet of v3R2 and v4R2,
  /// the network-bound context of v5R1.
  int get walletId => switch (wallet.state!) {
    final SubWalletVersionedWalletState state => state.subwallet,
    final V5VersionedWalletState state =>
      beginCell().store(state.context).endCell().beginParse().loadUint32(),
    _ => throw StateError('Unexpected TON wallet state'),
  };

  /// How many messages one signed request may carry.
  int get maxMessages => version.contract.maxMessageLength;

  TonAccount onNetwork(TonNetwork target) => target == network
      ? this
      : TonAccount(publicKey, network: target, version: version);

  TonAccount withVersion(TonWalletVersion target) => target == version
      ? this
      : TonAccount(publicKey, network: network, version: target);

  void checkRecoveryAddress(String? address) {
    final expected = address?.trim();
    if (expected == null || expected.isEmpty) return;
    try {
      final candidate = TonAddress(expected);
      if (network.accepts(candidate) &&
          candidate.workchain == wallet.address.workchain &&
          hex.encode(candidate.hash) == hex.encode(wallet.address.hash)) {
        return;
      }
    } catch (_) {
      // An invalid checksum or address is also a mismatch.
    }
    throw const VaultFailure.coded(AppErrorCode.tonRestoreAddressMismatch);
  }

  Future<bool> verify(List<int> hash, List<int> signature) {
    if (hash.length != 32 || signature.length != 64) {
      return Future.value(false);
    }
    return Ed25519().verify(
      hash,
      signature: Signature(
        signature,
        publicKey: SimplePublicKey(publicKey, type: KeyPairType.ed25519),
      ),
    );
  }

  static Uint8List _validatePublicKey(List<int> bytes) {
    if (bytes.length != 32) {
      throw const FormatException('Invalid Ed25519 public key length');
    }
    return Uint8List.fromList(bytes).asUnmodifiableView();
  }
}
