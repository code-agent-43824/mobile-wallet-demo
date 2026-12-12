import 'dart:typed_data';

import 'package:bip32/bip32.dart' as bip32;
import 'package:bitcoin_base/bitcoin_base.dart' as btc;
import 'package:convert/convert.dart';

import 'bitcoin_explorer_client.dart';
import 'bitcoin_network.dart';

/// The Bitcoin account kinds the wallet keeps: Native SegWit and legacy
/// (owner decision, docs/JOURNAL.md 2026-12-09: no Taproot, no BIP-49).
enum BitcoinPurpose {
  bip84(84),
  bip44(44);

  const BitcoinPurpose(this.number);

  final int number;
}

/// An address the wallet signs for: its public key, the BIP-32 path of that
/// key, and its kind — Native SegWit (P2WPKH) or legacy (P2PKH).
final class BitcoinOwnedAddress {
  BitcoinOwnedAddress({
    required this.chain,
    required this.publicKeyHex,
    required this.path,
    this.legacy = false,
  });

  final BitcoinChain chain;

  /// 33-byte compressed public key, hex.
  final String publicKeyHex;

  /// `m/84'/1'/0'/0/3` and the like.
  final String path;
  final bool legacy;

  late final btc.BitcoinBaseAddress baseAddress = legacy
      ? btc.ECPublic.fromHex(publicKeyHex).toAddress()
      : btc.ECPublic.fromHex(publicKeyHex).toSegwitAddress();

  late final String address = baseAddress.toAddress(chain.network);

  btc.BitcoinAddressType get scriptType =>
      legacy ? btc.P2pkhAddressType.p2pkh : btc.SegwitAddressType.p2wpkh;

  /// [path] as BIP-32 indexes, hardened ones with the top bit set.
  List<int> get pathIndexes => <int>[
    for (final part in path.split('/').skip(1))
      part.endsWith("'")
          ? int.parse(part.substring(0, part.length - 1)) | 0x80000000
          : int.parse(part),
  ];

  @override
  bool operator ==(Object other) =>
      other is BitcoinOwnedAddress &&
      other.chain == chain &&
      other.path == path &&
      other.publicKeyHex == publicKeyHex &&
      other.legacy == legacy;

  @override
  int get hashCode => Object.hash(chain, path, publicKeyHex, legacy);

  Map<String, Object> toJson() => <String, Object>{
    'path': path,
    'publicKey': publicKeyHex,
    if (legacy) 'legacy': true,
  };

  factory BitcoinOwnedAddress.fromJson(
    BitcoinChain chain,
    Map<String, dynamic> json,
  ) => BitcoinOwnedAddress(
    chain: chain,
    publicKeyHex: json['publicKey'] as String,
    path: json['path'] as String,
    legacy: json['legacy'] as bool? ?? false,
  );
}

/// A coin the wallet can spend, with the address that owns it.
final class BitcoinCoin {
  const BitcoinCoin(this.utxo, this.owner);

  final BitcoinUtxo utxo;
  final BitcoinOwnedAddress owner;

  String get txid => utxo.txid;
  int get vout => utxo.vout;
  BigInt get value => utxo.value;
  bool get confirmed => utxo.confirmed;
}

/// One Bitcoin account `m/purpose'/coin'/0'` as public key and chain code:
/// enough to derive every receive and change address, never a private key.
/// With the master's and the parent's fingerprints it is the account's xpub
/// and its origin, as watching wallets take it.
final class BitcoinAccountKey {
  BitcoinAccountKey({
    required this.purpose,
    required this.chain,
    required this.publicKey,
    required this.chainCode,
    required this.masterFingerprint,
    required this.parentFingerprint,
  });

  /// The account at `m/purpose'/coin'/0'` under [root], a BIP-32 master
  /// key.
  factory BitcoinAccountKey.fromRoot(
    bip32.BIP32 root,
    BitcoinPurpose purpose,
    BitcoinChain chain,
  ) {
    final node = root.derivePath(pathOf(purpose, chain));
    return BitcoinAccountKey(
      purpose: purpose,
      chain: chain,
      publicKey: Uint8List.fromList(node.publicKey),
      chainCode: Uint8List.fromList(node.chainCode),
      masterFingerprint: root.fingerprint.buffer.asByteData().getUint32(0),
      parentFingerprint: node.parentFingerprint,
    );
  }

  /// Every account the wallet keeps: BIP-84 and BIP-44 on both networks.
  static List<BitcoinAccountKey> allFromRoot(bip32.BIP32 root) =>
      <BitcoinAccountKey>[
        for (final purpose in BitcoinPurpose.values)
          for (final chain in BitcoinChain.values)
            BitcoinAccountKey.fromRoot(root, purpose, chain),
      ];

  static String pathOf(BitcoinPurpose purpose, BitcoinChain chain) =>
      "m/${purpose.number}'/${chain.coinType}'/0'";

  final BitcoinPurpose purpose;
  final BitcoinChain chain;
  final Uint8List publicKey;
  final Uint8List chainCode;

  /// BIP-32 fingerprints, big-endian: of the master key the account comes
  /// from, and of `m/purpose'/coin'`.
  final int masterFingerprint;
  final int parentFingerprint;

  String get path => pathOf(purpose, chain);

  late final bip32.BIP32 _node = bip32.BIP32.fromPublicKey(
    publicKey,
    chainCode,
  );

  /// The key at `path/change/index`: branch 0 receives, branch 1 is change.
  Uint8List childPublicKey({bool change = false, required int index}) =>
      _node.derive(change ? 1 : 0).derive(index).publicKey;

  /// P2WPKH for BIP-84, P2PKH for BIP-44.
  BitcoinOwnedAddress owned({bool change = false, required int index}) =>
      BitcoinOwnedAddress(
        chain: chain,
        publicKeyHex: hex.encode(childPublicKey(change: change, index: index)),
        path: '$path/${change ? 1 : 0}/$index',
        legacy: purpose == BitcoinPurpose.bip44,
      );

  String address({bool change = false, required int index}) =>
      owned(change: change, index: index).address;

  Map<String, Object> toJson() => <String, Object>{
    'purpose': purpose.number,
    'chain': chain.name,
    'publicKey': hex.encode(publicKey),
    'chainCode': hex.encode(chainCode),
    'masterFingerprint': masterFingerprint,
    'parentFingerprint': parentFingerprint,
  };

  factory BitcoinAccountKey.fromJson(Map<String, dynamic> json) =>
      BitcoinAccountKey(
        purpose: BitcoinPurpose.values.singleWhere(
          (purpose) => purpose.number == json['purpose'],
        ),
        chain: BitcoinChain.values.byName(json['chain'] as String),
        publicKey: Uint8List.fromList(hex.decode(json['publicKey'] as String)),
        chainCode: Uint8List.fromList(hex.decode(json['chainCode'] as String)),
        masterFingerprint: json['masterFingerprint'] as int,
        parentFingerprint: json['parentFingerprint'] as int,
      );
}

/// A wallet's Bitcoin accounts on every network, public keys only, and what
/// its first read found on the legacy ones: BIP-84 is always read, BIP-44
/// only until a first read finds it unused (owner decisions,
/// docs/JOURNAL.md 2026-12-09).
final class BitcoinWalletKeys {
  BitcoinWalletKeys({required this.accounts, this.legacyUsed = const {}});

  final List<BitcoinAccountKey> accounts;

  /// Per network, whether BIP-44 had history at its first read or when it
  /// was explicitly checked again; a network not read yet is absent.
  final Map<BitcoinChain, bool> legacyUsed;

  BitcoinAccountKey segwit(BitcoinChain chain) => accounts.singleWhere(
    (account) =>
        account.chain == chain && account.purpose == BitcoinPurpose.bip84,
  );

  /// The accounts a read of [chain] covers, BIP-84 first.
  List<BitcoinAccountKey> toRead(BitcoinChain chain) => <BitcoinAccountKey>[
    segwit(chain),
    for (final account in accounts)
      if (account.chain == chain &&
          account.purpose == BitcoinPurpose.bip44 &&
          legacyUsed[chain] != false)
        account,
  ];

  /// Keep the first result. An explicit rescan can discover new use.
  BitcoinWalletKeys withLegacyUsed(
    BitcoinChain chain,
    bool used, {
    bool rescanned = false,
  }) {
    final previous = legacyUsed[chain];
    if (previous != null && !(rescanned && used && !previous)) return this;
    return BitcoinWalletKeys(
      accounts: accounts,
      legacyUsed: {...legacyUsed, chain: used},
    );
  }

  /// Names this wallet on [chain] in what the page keeps: the BIP-84
  /// account key.
  String id(BitcoinChain chain) => hex.encode(segwit(chain).publicKey);

  /// The address WalletConnect sessions name: the first BIP-84 receive
  /// address, which does not move as coins arrive.
  BitcoinOwnedAddress sessionAddress(BitcoinChain chain) =>
      segwit(chain).owned(index: 0);

  Map<String, Object> toJson() => <String, Object>{
    'accounts': [for (final account in accounts) account.toJson()],
    'scannedChange': true,
    'legacyUsed': {
      for (final MapEntry(key: chain, value: used) in legacyUsed.entries)
        chain.name: used,
    },
  };

  factory BitcoinWalletKeys.fromJson(Map<String, dynamic> json) =>
      BitcoinWalletKeys(
        accounts: [
          for (final account in json['accounts'] as List<dynamic>)
            BitcoinAccountKey.fromJson(account as Map<String, dynamic>),
        ],
        legacyUsed: {
          for (final MapEntry(key: chain, value: used)
              in (json['legacyUsed'] as Map<String, dynamic>).entries)
            // A negative from the old reader did not prove the change branch
            // was empty. Leave that network eligible for another read.
            if (json['scannedChange'] == true || used == true)
              BitcoinChain.values.byName(chain): used as bool,
        },
      );
}
