import 'dart:typed_data';

import 'package:bc_ur/bc_ur.dart';
import 'package:blockchain_utils/blockchain_utils.dart' show Base58Encoder;
import 'package:cbor/cbor.dart';

import 'bitcoin_hd.dart';
import 'bitcoin_network.dart';

/// What a watching wallet such as Sparrow takes to follow the wallet's
/// Bitcoin accounts on one network and build PSBTs for it to sign: the
/// accounts as `ur:crypto-account` (BCR-2020-015) and as output descriptors
/// with their BIP-380 checksums.
///
/// `crypto-account` rather than its successor `account-descriptor`
/// (BCR-2023-019): Sparrow reads both, its earlier versions only the first
/// (docs/JOURNAL.md 2026-12-09).
abstract final class BitcoinAccountExport {
  static const urType = 'crypto-account';

  // BC-UR registry tags (BCR-2020-006, -007, -010).
  static const _outputTag = 308;
  static const _hdKeyTag = 303;
  static const _keypathTag = 304;
  static const _coinInfoTag = 305;
  static const _pkhTag = 403;
  static const _wpkhTag = 404;

  /// The accounts of [chain] a watching wallet follows: BIP-84, then
  /// BIP-44, each when [keys] has it.
  static List<BitcoinAccountKey> accountsOf(
    BitcoinWalletKeys keys,
    BitcoinChain chain,
  ) => [
    for (final purpose in const [BitcoinPurpose.bip84, BitcoinPurpose.bip44])
      ...keys.accounts
          .where(
            (account) => account.chain == chain && account.purpose == purpose,
          )
          .take(1),
  ];

  /// [accounts] as one `ur:crypto-account`, single-part (the QR display
  /// splits it into frames).
  static String ur(List<BitcoinAccountKey> accounts) =>
      BCUR.fromCbor(urType, cryptoAccount(accounts)).toString();

  /// The CBOR of `crypto-account`: the master fingerprint and one output
  /// per account, `pkh` for BIP-44 and `wpkh` for BIP-84.
  static Uint8List cryptoAccount(List<BitcoinAccountKey> accounts) {
    if (accounts.isEmpty ||
        accounts.any(
          (account) =>
              account.masterFingerprint != accounts.first.masterFingerprint,
        )) {
      throw ArgumentError('Expected accounts of one master key');
    }
    final map = CborMap({
      const CborSmallInt(1): CborSmallInt(accounts.first.masterFingerprint),
      const CborSmallInt(2): CborList([
        for (final account in accounts) _output(account),
      ]),
    });
    return Uint8List.fromList(cbor.encode(map));
  }

  /// One `crypto-output`: the script tag (`pkh` for BIP-44, `wpkh` for
  /// BIP-84) around the account's `crypto-hdkey` with its origin. Tags are
  /// written outermost first.
  static CborValue _output(BitcoinAccountKey account) => CborMap(
    {
      const CborSmallInt(3): CborBytes(account.publicKey),
      const CborSmallInt(4): CborBytes(account.chainCode),
      // `use-info` is left out at its default, Bitcoin mainnet.
      if (account.chain != BitcoinChain.mainnet)
        const CborSmallInt(5): CborMap(
          {const CborSmallInt(2): const CborSmallInt(1)},
          tags: const [_coinInfoTag],
        ),
      const CborSmallInt(6): CborMap(
        {
          const CborSmallInt(1): CborList([
            for (final index in [
              account.purpose.number,
              account.chain.coinType,
              0,
            ]) ...[CborSmallInt(index), const CborBool(true)],
          ]),
          const CborSmallInt(2): CborSmallInt(account.masterFingerprint),
        },
        tags: const [_keypathTag],
      ),
      const CborSmallInt(8): CborSmallInt(account.parentFingerprint),
    },
    tags: [
      _outputTag,
      account.purpose == BitcoinPurpose.bip84 ? _wpkhTag : _pkhTag,
      _hdKeyTag,
    ],
  );

  /// The account's extended public key (BIP-32): `xpub` on Mainnet, `tpub`
  /// on the test networks, as descriptors write it.
  static String xpub(BitcoinAccountKey account) {
    final bytes = ByteData(78)
      ..setUint32(
        0,
        account.chain == BitcoinChain.mainnet ? 0x0488B21E : 0x043587CF,
      )
      ..setUint8(4, 3)
      ..setUint32(5, account.parentFingerprint)
      ..setUint32(9, 0x80000000);
    final out = bytes.buffer.asUint8List()
      ..setRange(13, 45, account.chainCode)
      ..setRange(45, 78, account.publicKey);
    return Base58Encoder.encodeWithChecksum(out);
  }

  /// The account's receive or [change] branch as an output descriptor with
  /// its key origin and checksum, e.g.
  /// `wpkh([37b5eed4/84h/0h/0h]xpub…/0/*)#…`.
  static String descriptor(BitcoinAccountKey account, {bool change = false}) {
    final function = account.purpose == BitcoinPurpose.bip84 ? 'wpkh' : 'pkh';
    final fingerprint = account.masterFingerprint
        .toRadixString(16)
        .padLeft(8, '0');
    final origin =
        '$fingerprint/${account.purpose.number}h/${account.chain.coinType}h/0h';
    final body = '$function([$origin]${xpub(account)}/${change ? 1 : 0}/*)';
    return '$body#${checksum(body)}';
  }

  static const _inputCharset =
      '0123456789()[],\'/*abcdefgh@:\$%{}'
      'IJKLMNOPQRSTUVWXYZ&+-.;<=>?!^_|~'
      'ijklmnopqrstuvwxyzABCDEFGH`#"\\ ';
  static const _checksumCharset = 'qpzry9x8gf2tvdw0s3jn54khce6mua7l';
  static const _generator = [
    0xf5dee51989,
    0xa9fdca3312,
    0x1bab10e32d,
    0x3706b1677a,
    0x644d626ffd,
  ];

  /// The BIP-380 checksum of [descriptor], the part before `#`.
  static String checksum(String descriptor) {
    int polymod(int checksum, int value) {
      final top = checksum >> 35;
      var next = ((checksum & 0x7ffffffff) << 5) ^ value;
      for (var bit = 0; bit < 5; bit++) {
        if ((top >> bit) & 1 == 1) next ^= _generator[bit];
      }
      return next;
    }

    var checksum = 1;
    var groups = 0;
    var count = 0;
    for (final char in descriptor.split('')) {
      final position = _inputCharset.indexOf(char);
      if (position < 0) {
        throw ArgumentError.value(char, 'descriptor', 'Not a descriptor char');
      }
      checksum = polymod(checksum, position & 31);
      groups = groups * 3 + (position >> 5);
      if (++count == 3) {
        checksum = polymod(checksum, groups);
        groups = 0;
        count = 0;
      }
    }
    if (count > 0) checksum = polymod(checksum, groups);
    for (var step = 0; step < 8; step++) {
      checksum = polymod(checksum, 0);
    }
    checksum ^= 1;
    return [
      for (var index = 0; index < 8; index++)
        _checksumCharset[(checksum >> (5 * (7 - index))) & 31],
    ].join();
  }
}
