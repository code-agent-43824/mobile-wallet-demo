import 'dart:convert';
import 'dart:typed_data';

import 'package:convert/convert.dart';
import 'package:pointycastle/digests/sha256.dart';
import 'package:web3dart/web3dart.dart' show MsgSignature, ecRecover;

import '../errors/app_error.dart';
import '../transactions/transaction_service.dart';
import 'bitcoin_network.dart';
import 'bitcoin_psbt.dart';
import 'bitcoin_transfer.dart';

/// The Bitcoin wallet calls of WalletConnect's `bip122` namespace, as
/// Reown's Bitcoin RPC reference names them. Formats that the reference
/// leaves open follow Reown's reference wallet (docs/JOURNAL.md 2026-12-08).
enum BitcoinDappMethod {
  addresses('getAccountAddresses'),
  message('signMessage'),
  psbt('signPsbt'),
  transfer('sendTransfer');

  const BitcoinDappMethod(this.walletConnect);

  final String walletConnect;

  static BitcoinDappMethod? byName(String name) =>
      values.where((method) => method.walletConnect == name).firstOrNull;
}

/// Tells a dApp the account's addresses; sent after a session is approved
/// and after the wallet spends from it.
const bitcoinAddressesChanged = 'bip122_addressesChanged';

/// The session property Reown recommends for the `getAccountAddresses`
/// answer, so a dApp need not ask.
const bitcoinAddressesProperty = 'bip122_getAccountAddresses';

/// The wallet's addresses as `getAccountAddresses` lists them: its single
/// P2WPKH address with the public key. The derivation path is left out: it
/// is optional, and `m/44'/60'/…` would mislead a dApp that reads the purpose.
List<Map<String, Object>> bitcoinAccountAddresses(BitcoinAccount account) => [
  {
    'address': account.address,
    'publicKey': account.publicKeyHex,
    'intention': 'payment',
  },
];

TransactionFailure _invalid(String detail) => TransactionFailure.coded(
  AppErrorCode.bitcoinRequestInvalid,
  {'detail': detail},
);

/// A dApp request read and checked against the wallet's [account]. Anything
/// the wallet would not do as asked is refused here, before review, with an
/// English detail that also goes back to the dApp.
sealed class BitcoinDappRequest {
  const BitcoinDappRequest(this.account);

  final BitcoinAccount account;

  static BitcoinDappRequest parse({
    required BitcoinAccount account,
    required String method,
    required Object? params,
  }) {
    final kind = BitcoinDappMethod.byName(method);
    if (kind == null) throw _invalid('$method is not supported');
    if (params is! Map) throw _invalid('params must be an object');
    final fields = Map<String, Object?>.from(params);
    if (fields['account'] != account.address) {
      throw _invalid('account is not ${account.address}');
    }
    return switch (kind) {
      BitcoinDappMethod.addresses => BitcoinAddressesRequest._(
        account,
        fields['intentions'],
      ),
      BitcoinDappMethod.message => BitcoinMessageRequest._(account, fields),
      BitcoinDappMethod.psbt => BitcoinPsbtRequest._(account, fields),
      BitcoinDappMethod.transfer => BitcoinTransferRequest._(account, fields),
    };
  }

  static String? _optionalString(Map<String, Object?> fields, String key) {
    final value = fields[key];
    if (value == null || value is String) return value as String?;
    throw _invalid('$key must be a string');
  }
}

/// `getAccountAddresses`: public data, answered without asking.
final class BitcoinAddressesRequest extends BitcoinDappRequest {
  BitcoinAddressesRequest._(super.account, Object? intentions)
    : wantsPayment = switch (intentions) {
        null => true,
        final List<Object?> list => list.contains('payment'),
        _ => throw _invalid('intentions must be an array'),
      };

  /// False when the dApp asked only for other kinds (`ordinal`), which the
  /// wallet has none of.
  final bool wantsPayment;

  List<Map<String, Object>> get result =>
      wantsPayment ? bitcoinAccountAddresses(account) : const [];
}

/// `signMessage` with `ecdsa`: the BIP-137 compact signature of the
/// wallet's P2WPKH address, hex (as Reown's reference wallet answers).
final class BitcoinMessageRequest extends BitcoinDappRequest {
  factory BitcoinMessageRequest._(
    BitcoinAccount account,
    Map<String, Object?> fields,
  ) {
    final message = fields['message'];
    if (message is! String) throw _invalid('message must be a string');
    if (utf8.encode(message).length > maxBytes) {
      throw _invalid('message is longer than $maxBytes bytes');
    }
    final address = BitcoinDappRequest._optionalString(fields, 'address');
    if (address != null && address != account.address) {
      throw _invalid('address is not ${account.address}');
    }
    final protocol = BitcoinDappRequest._optionalString(fields, 'protocol');
    if (protocol != null && protocol != 'ecdsa') {
      throw _invalid('protocol $protocol is not supported; use ecdsa');
    }
    return BitcoinMessageRequest._checked(account, message);
  }

  const BitcoinMessageRequest._checked(super.account, this.message);

  static const int maxBytes = 4096;

  final String message;

  Future<Map<String, Object>> approve(BitcoinDigestSigner signer) async => {
    'address': account.address,
    'signature': await BitcoinMessage.sign(account, message, signer),
  };
}

/// `signPsbt`: only the wallet's own inputs, only SIGHASH_ALL, and a
/// broadcast only when that signs the whole transaction.
final class BitcoinPsbtRequest extends BitcoinDappRequest {
  factory BitcoinPsbtRequest._(
    BitcoinAccount account,
    Map<String, Object?> fields,
  ) {
    final psbt = fields['psbt'];
    if (psbt is! String) throw _invalid('psbt must be a base64 string');
    final review = BitcoinPsbt.read(psbt, account);
    final ours = {
      for (final input in review.inputs)
        if (input.ours) input.index,
    };
    final only = <int>{};
    final signInputs = fields['signInputs'];
    if (signInputs != null && signInputs is! List) {
      throw _invalid('signInputs must be an array');
    }
    for (final entry in (signInputs as List?) ?? const []) {
      if (entry is! Map) throw _invalid('signInputs entries must be objects');
      final index = entry['index'];
      final sighashTypes = entry['sighashTypes'];
      if (entry['address'] != account.address) {
        throw _invalid('signInputs address is not ${account.address}');
      }
      if (index is! int || !ours.contains(index)) {
        throw _invalid('input $index is not the wallet\'s');
      }
      if (sighashTypes != null &&
          (sighashTypes is! List ||
              sighashTypes.any((type) => type != btcSighashAll))) {
        throw _invalid('only SIGHASH_ALL (1) is supported');
      }
      only.add(index);
    }
    final signing = only.isEmpty ? ours : only;
    final broadcast = fields['broadcast'] ?? false;
    if (broadcast is! bool) throw _invalid('broadcast must be a boolean');
    if (broadcast && signing.length != review.inputs.length) {
      throw _invalid('broadcast needs every input signed by this wallet');
    }
    return BitcoinPsbtRequest._checked(
      account,
      review: review,
      signing: Set.unmodifiable(signing),
      broadcast: broadcast,
    );
  }

  const BitcoinPsbtRequest._checked(
    super.account, {
    required this.review,
    required this.signing,
    required this.broadcast,
  });

  static const int btcSighashAll = 1;

  final BitcoinPsbtReview review;

  /// The input indexes the wallet will sign.
  final Set<int> signing;
  final bool broadcast;

  Future<String> sign(BitcoinDigestSigner signer) =>
      BitcoinPsbt.sign(review, signer, only: signing);
}

/// `sendTransfer`: a send planned by the wallet itself, change to its own
/// address. `memo` is refused: the reference calls it hex, its reference
/// wallet writes UTF-8 (docs/JOURNAL.md 2026-12-08).
final class BitcoinTransferRequest extends BitcoinDappRequest {
  factory BitcoinTransferRequest._(
    BitcoinAccount account,
    Map<String, Object?> fields,
  ) {
    final recipient = fields['recipientAddress'];
    if (recipient is! String || recipient.trim().isEmpty) {
      throw _invalid('recipientAddress must be a string');
    }
    final amount = fields['amount'];
    if (amount is! String || !RegExp(r'^[0-9]{1,16}$').hasMatch(amount)) {
      throw _invalid('amount must be a whole number of satoshis as a string');
    }
    final change = BitcoinDappRequest._optionalString(fields, 'changeAddress');
    if (change != null && change != account.address) {
      throw _invalid('changeAddress is not ${account.address}');
    }
    final memo = BitcoinDappRequest._optionalString(fields, 'memo');
    if (memo != null && memo.isNotEmpty) {
      throw _invalid('memo is not supported');
    }
    return BitcoinTransferRequest._checked(
      account,
      recipient: recipient.trim(),
      amount: BigInt.parse(amount),
    );
  }

  const BitcoinTransferRequest._checked(
    super.account, {
    required this.recipient,
    required this.amount,
  });

  final String recipient;

  /// In satoshi.
  final BigInt amount;
}

/// Bitcoin signed messages (BIP-137) for a P2WPKH address.
abstract final class BitcoinMessage {
  static const String _magic = '\u0018Bitcoin Signed Message:\n';

  /// Double SHA-256 of the magic prefix, the message length and the message.
  static Uint8List hash(String message) {
    final body = utf8.encode(message);
    final bytes = <int>[
      ...utf8.encode(_magic),
      ..._varInt(body.length),
      ...body,
    ];
    final digest = SHA256Digest();
    return digest.process(digest.process(Uint8List.fromList(bytes)));
  }

  /// The 65-byte compact signature, hex: header 39 + recovery id (P2WPKH),
  /// then r and s. The signer returns DER, so the recovery id is found by
  /// recovering the public key and matching the account's.
  static Future<String> sign(
    BitcoinAccount account,
    String message,
    BitcoinDigestSigner signer,
  ) async {
    final digest = hash(message);
    final der = hex.decode(
      await signer(digest, BitcoinPsbtRequest.btcSighashAll),
    );
    final (r, s) = _readDer(der.sublist(0, der.length - 1));
    for (var id = 0; id < 4; id++) {
      final Uint8List point;
      try {
        point = ecRecover(digest, MsgSignature(r, s, id + 27));
      } on Object {
        continue;
      }
      final compressed = hex.encode([
        if (point[63].isOdd) 0x03 else 0x02,
        ...point.sublist(0, 32),
      ]);
      if (compressed == account.publicKeyHex.toLowerCase()) {
        return hex.encode([39 + id, ..._fixed(r), ..._fixed(s)]);
      }
    }
    throw _invalid('the signature does not match the wallet\'s key');
  }

  static List<int> _varInt(int length) => switch (length) {
    < 0xfd => [length],
    <= 0xffff => [0xfd, length & 0xff, length >> 8],
    _ => [
      0xfe,
      length & 0xff,
      (length >> 8) & 0xff,
      (length >> 16) & 0xff,
      (length >> 24) & 0xff,
    ],
  };

  static (BigInt, BigInt) _readDer(List<int> der) {
    if (der.length < 8 || der[0] != 0x30 || der[2] != 0x02) {
      throw _invalid('the signer returned no DER signature');
    }
    final rLength = der[3];
    final r = der.sublist(4, 4 + rLength);
    if (der[4 + rLength] != 0x02) {
      throw _invalid('the signer returned no DER signature');
    }
    final s = der.sublist(6 + rLength, 6 + rLength + der[5 + rLength]);
    BigInt read(List<int> bytes) => bytes.fold(
      BigInt.zero,
      (value, byte) => (value << 8) | BigInt.from(byte),
    );
    return (read(r), read(s));
  }

  static List<int> _fixed(BigInt value) => [
    for (var shift = 248; shift >= 0; shift -= 8)
      ((value >> shift) & BigInt.from(0xff)).toInt(),
  ];
}
