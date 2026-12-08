import 'dart:convert';
import 'dart:typed_data';

import 'package:bc_ur/bc_ur.dart';
import 'package:cbor/cbor.dart';

import '../errors/app_error.dart';
import '../qr/ur_qr.dart';
import '../transactions/transaction_service.dart';

/// A PSBT as it travels by QR.
typedef BitcoinPsbtQr = ({String base64, String? urType});

/// PSBT over BC-UR (BCR-2020-006): the current `psbt` type and the older
/// `crypto-psbt`, which many coordinators still show; both carry the PSBT as
/// one untagged CBOR byte string. Plain base64 is accepted too.
abstract final class BitcoinPsbtUr {
  static const current = 'psbt';
  static const legacy = 'crypto-psbt';

  /// Reads a completed UR (single-part form, as [UrQrAssembler] returns it)
  /// or a base64 PSBT, and remembers the UR type to answer in.
  static BitcoinPsbtQr decode(String value) {
    final text = value.trim();
    if (!text.toLowerCase().startsWith('ur:')) {
      return (base64: text, urType: null);
    }
    final BCUR ur;
    try {
      ur = BCUR.fromString(normalizeUr(text));
    } on Object catch (failure) {
      throw TransactionFailure.coded(AppErrorCode.bitcoinPsbtMalformed, {
        'detail': 'invalid UR: $failure',
      });
    }
    if (ur.type != current && ur.type != legacy) {
      throw UrQrException.coded(AppErrorCode.urWrongType, <String, Object>{
        'expected': 'ur:$current',
        'actual': 'ur:${ur.type}',
      });
    }
    final CborValue payload;
    try {
      payload = cbor.decode(ur.getCbor());
    } on Object catch (failure) {
      throw TransactionFailure.coded(AppErrorCode.bitcoinPsbtMalformed, {
        'detail': 'invalid CBOR: $failure',
      });
    }
    if (payload is! CborBytes) {
      throw const TransactionFailure.coded(AppErrorCode.bitcoinPsbtMalformed, {
        'detail': 'expected a CBOR byte string',
      });
    }
    return (base64: base64Encode(payload.bytes), urType: ur.type);
  }

  /// The single-part UR of [base64], in [type] (`crypto-psbt` unless told
  /// otherwise: the form the most coordinators read).
  static String encode(String base64, {String type = legacy}) {
    final bytes = Uint8List.fromList(
      cbor.encode(CborBytes(base64Decode(base64))),
    );
    return BCUR.fromCbor(type, bytes).toString();
  }
}
