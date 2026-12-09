import 'dart:convert';
import 'dart:typed_data';

import 'package:convert/convert.dart';
import 'package:pointycastle/digests/sha256.dart';
import 'package:web3dart/web3dart.dart' show MsgSignature, ecRecover;

import '../errors/app_error.dart';
import '../transactions/transaction_service.dart';
import 'bitcoin_hd.dart';
import 'bitcoin_psbt.dart';
import 'bitcoin_transfer.dart';
import 'bitcoin_wallet_reader.dart';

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

/// The wallet's addresses as `getAccountAddresses` lists them, each with
/// its public key and path: the session's address, the receive address,
/// then every address holding coins. Without [wallet] (not read yet) only
/// the session's address.
List<Map<String, Object>> bitcoinAccountAddresses(
  BitcoinOwnedAddress session,
  BitcoinWalletState? wallet,
) {
  final listed = <String>{};
  return [
    for (final owned in [
      session,
      if (wallet != null) ...[
        wallet.receive,
        for (final address in wallet.addresses)
          if (address.state.utxos.isNotEmpty) address.owned,
      ],
    ])
      if (listed.add(owned.address))
        {
          'address': owned.address,
          'publicKey': owned.publicKeyHex,
          'path': owned.path,
          'intention': 'payment',
        },
  ];
}

TransactionFailure _invalid(String detail) => TransactionFailure.coded(
  AppErrorCode.bitcoinRequestInvalid,
  {'detail': detail},
);

/// A dApp request read and checked against the wallet: the session's
/// [session] address and the wallet read on its network. Anything the
/// wallet would not do as asked is refused here, before review, with an
/// English detail that also goes back to the dApp.
sealed class BitcoinDappRequest {
  const BitcoinDappRequest(this.session);

  final BitcoinOwnedAddress session;

  /// Reads a request. Only `getAccountAddresses` goes without a [wallet]
  /// read; the others then fail as Bitcoin being unavailable, which leaves
  /// the request open.
  static BitcoinDappRequest parse({
    required BitcoinOwnedAddress session,
    required BitcoinWalletState? wallet,
    required String method,
    required Object? params,
  }) {
    final kind = BitcoinDappMethod.byName(method);
    if (kind == null) throw _invalid('$method is not supported');
    if (params is! Map) throw _invalid('params must be an object');
    final fields = Map<String, Object?>.from(params);
    if (fields['account'] != session.address) {
      throw _invalid('account is not ${session.address}');
    }
    if (kind == BitcoinDappMethod.addresses) {
      return BitcoinAddressesRequest._(session, wallet, fields['intentions']);
    }
    final read =
        wallet ??
        (throw const TransactionFailure.coded(
          AppErrorCode.bitcoinApiUnavailable,
        ));
    return switch (kind) {
      BitcoinDappMethod.addresses => throw StateError('handled above'),
      BitcoinDappMethod.message => BitcoinMessageRequest._(
        session,
        read,
        fields,
      ),
      BitcoinDappMethod.psbt => BitcoinPsbtRequest._(session, read, fields),
      BitcoinDappMethod.transfer => BitcoinTransferRequest._(
        session,
        read,
        fields,
      ),
    };
  }

  /// The wallet's address [address], or null.
  static BitcoinOwnedAddress? _owner(
    BitcoinOwnedAddress session,
    BitcoinWalletState wallet,
    String address,
  ) => address == session.address ? session : wallet.owner(address);

  static String? _optionalString(Map<String, Object?> fields, String key) {
    final value = fields[key];
    if (value == null || value is String) return value as String?;
    throw _invalid('$key must be a string');
  }
}

/// `getAccountAddresses`: public data, answered without asking.
final class BitcoinAddressesRequest extends BitcoinDappRequest {
  BitcoinAddressesRequest._(super.session, this.wallet, Object? intentions)
    : wantsPayment = switch (intentions) {
        null => true,
        final List<Object?> list => list.contains('payment'),
        _ => throw _invalid('intentions must be an array'),
      };

  /// The last read, if any: without one only the session's address.
  final BitcoinWalletState? wallet;

  /// False when the dApp asked only for other kinds (`ordinal`), which the
  /// wallet has none of.
  final bool wantsPayment;

  List<Map<String, Object>> get result =>
      wantsPayment ? bitcoinAccountAddresses(session, wallet) : const [];
}

/// `signMessage` with `ecdsa`: the BIP-137 compact signature of one of the
/// wallet's addresses, the session's unless the dApp names another, hex (as
/// Reown's reference wallet answers).
final class BitcoinMessageRequest extends BitcoinDappRequest {
  factory BitcoinMessageRequest._(
    BitcoinOwnedAddress session,
    BitcoinWalletState wallet,
    Map<String, Object?> fields,
  ) {
    final message = fields['message'];
    if (message is! String) throw _invalid('message must be a string');
    if (utf8.encode(message).length > maxBytes) {
      throw _invalid('message is longer than $maxBytes bytes');
    }
    final address = BitcoinDappRequest._optionalString(fields, 'address');
    final signer = address == null
        ? session
        : BitcoinDappRequest._owner(session, wallet, address);
    if (signer == null) throw _invalid('address $address is not the wallet\'s');
    final protocol = BitcoinDappRequest._optionalString(fields, 'protocol');
    if (protocol != null && protocol != 'ecdsa') {
      throw _invalid('protocol $protocol is not supported; use ecdsa');
    }
    return BitcoinMessageRequest._checked(session, message, signer);
  }

  const BitcoinMessageRequest._checked(
    super.session,
    this.message,
    this.signer,
  );

  static const int maxBytes = 4096;

  final String message;

  /// The address that signs.
  final BitcoinOwnedAddress signer;

  Future<Map<String, Object>> approve(BitcoinInputSigner sign) async => {
    'address': signer.address,
    'signature': await BitcoinMessage.sign(signer, message, sign),
  };
}

/// `signPsbt`: only the wallet's own inputs, only SIGHASH_ALL, and a
/// broadcast only when that signs the whole transaction.
final class BitcoinPsbtRequest extends BitcoinDappRequest {
  factory BitcoinPsbtRequest._(
    BitcoinOwnedAddress session,
    BitcoinWalletState wallet,
    Map<String, Object?> fields,
  ) {
    final psbt = fields['psbt'];
    if (psbt is! String) throw _invalid('psbt must be a base64 string');
    final review = BitcoinPsbt.read(psbt, wallet);
    final owners = <int, BitcoinOwnedAddress>{
      for (final input in review.inputs) input.index: ?input.owner,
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
      if (index is! int || !owners.containsKey(index)) {
        throw _invalid('input $index is not the wallet\'s');
      }
      if (entry['address'] != owners[index]!.address) {
        throw _invalid(
          'signInputs address of input $index is not '
          '${owners[index]!.address}',
        );
      }
      if (sighashTypes != null &&
          (sighashTypes is! List ||
              sighashTypes.any((type) => type != btcSighashAll))) {
        throw _invalid('only SIGHASH_ALL (1) is supported');
      }
      only.add(index);
    }
    final signing = only.isEmpty ? owners.keys.toSet() : only;
    final broadcast = fields['broadcast'] ?? false;
    if (broadcast is! bool) throw _invalid('broadcast must be a boolean');
    if (broadcast && signing.length != review.inputs.length) {
      throw _invalid('broadcast needs every input signed by this wallet');
    }
    return BitcoinPsbtRequest._checked(
      session,
      review: review,
      signing: Set.unmodifiable(signing),
      broadcast: broadcast,
    );
  }

  const BitcoinPsbtRequest._checked(
    super.session, {
    required this.review,
    required this.signing,
    required this.broadcast,
  });

  static const int btcSighashAll = 1;

  final BitcoinPsbtReview review;

  /// The input indexes the wallet will sign.
  final Set<int> signing;
  final bool broadcast;

  Future<String> sign(BitcoinInputSigner signer) =>
      BitcoinPsbt.sign(review, signer, only: signing);
}

/// `sendTransfer`: a send planned by the wallet itself, change to the
/// wallet's change address or to one of its addresses the dApp names.
/// `memo` is refused: the reference calls it hex, its reference wallet
/// writes UTF-8 (docs/JOURNAL.md 2026-12-08).
final class BitcoinTransferRequest extends BitcoinDappRequest {
  factory BitcoinTransferRequest._(
    BitcoinOwnedAddress session,
    BitcoinWalletState wallet,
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
    final changeAddress = change == null
        ? wallet.change
        : BitcoinDappRequest._owner(session, wallet, change);
    if (changeAddress == null) {
      throw _invalid('changeAddress $change is not the wallet\'s');
    }
    final memo = BitcoinDappRequest._optionalString(fields, 'memo');
    if (memo != null && memo.isNotEmpty) {
      throw _invalid('memo is not supported');
    }
    return BitcoinTransferRequest._checked(
      session,
      recipient: recipient.trim(),
      amount: BigInt.parse(amount),
      changeAddress: changeAddress,
    );
  }

  const BitcoinTransferRequest._checked(
    super.session, {
    required this.recipient,
    required this.amount,
    required this.changeAddress,
  });

  final String recipient;

  /// In satoshi.
  final BigInt amount;
  final BitcoinOwnedAddress changeAddress;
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

  /// The 65-byte compact signature, hex: header 39 + recovery id for
  /// P2WPKH, 31 + recovery id for a compressed P2PKH key, then r and s. The
  /// signer returns DER, so the recovery id is found by recovering the
  /// public key and matching [owner]'s.
  static Future<String> sign(
    BitcoinOwnedAddress owner,
    String message,
    BitcoinInputSigner signer,
  ) async {
    final digest = hash(message);
    final der = hex.decode(
      await signer(owner, digest, BitcoinPsbtRequest.btcSighashAll),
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
      if (compressed == owner.publicKeyHex.toLowerCase()) {
        final header = (owner.legacy ? 31 : 39) + id;
        return hex.encode([header, ..._fixed(r), ..._fixed(s)]);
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
