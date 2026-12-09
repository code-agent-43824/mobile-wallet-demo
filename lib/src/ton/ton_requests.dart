import 'dart:convert';
import 'dart:typed_data';

import 'package:convert/convert.dart';
import 'package:ton_dart/ton_dart.dart' hide TonAccount;

import '../errors/app_error.dart';
import '../transactions/transaction_service.dart';
import 'ton_account.dart';
import 'ton_network.dart';

typedef TonHashSigner = Future<Uint8List> Function(Uint8List hash);

enum TonDappMethod {
  transaction(TonRpcMethod.sendTransaction, 'ton_sendMessage'),
  data(TonRpcMethod.signData, 'ton_signData');

  const TonDappMethod(this.tonConnect, this.walletConnect);
  final String tonConnect;
  final String walletConnect;
}

const invalidTonRequest = TransactionFailure.coded(
  AppErrorCode.tonRequestInvalid,
);
const expiredTonRequest = TransactionFailure.coded(
  AppErrorCode.tonQuoteExpired,
);
const wrongTonNetwork = TransactionFailure.coded(AppErrorCode.tonOtherNetwork);
const wrongTonAccount = TransactionFailure.coded(AppErrorCode.txSenderMismatch);

const _maxCellBytes = 16384;
const _maxDataBytes = 4096;

/// Verifies the exact signature that will leave the application.
Future<Uint8List> signTonHash(
  TonAccount account,
  List<int> hash,
  TonHashSigner sign,
) async {
  final signature = await sign(Uint8List.fromList(hash));
  if (!await account.verify(hash, signature)) {
    throw const TransactionFailure.coded(AppErrorCode.tonSignatureInvalid);
  }
  return signature;
}

/// Assembles the account proof without extracting private key material.
Future<Map<String, Object>> buildTonProof({
  required TonAccount account,
  required String domain,
  required String payload,
  required int timestamp,
  required TonHashSigner sign,
}) async {
  final bytes = utf8.encode(payload);
  if (!TonConnectUtils.isValidProofDomain(domain) ||
      bytes.length > _maxDataBytes) {
    throw invalidTonRequest;
  }
  final message = TonConnectUtils.buildTonProofMessage(
    address: account.wallet.address,
    domain: domain,
    timestamp: timestamp,
    payload: bytes,
  );
  final signature = await signTonHash(
    account,
    TonConnectUtils.tonProofSigningHash(message),
    sign,
  );
  return {
    'timestamp': timestamp,
    'domain': {'lengthBytes': utf8.encode(domain).length, 'value': domain},
    'signature': base64Encode(signature),
    'payload': payload,
  };
}

enum TonSignDataType { text, binary, cell }

final class TonSignData {
  TonSignData._(
    this.account,
    this.domain,
    this.type,
    this.payload,
    this._bytes,
    this._cell,
  );

  factory TonSignData.parse({
    required TonAccount account,
    required String domain,
    required Map<String, Object?> payload,
  }) {
    _checkAccount(account, payload);
    if (!TonConnectUtils.isValidProofDomain(domain)) throw invalidTonRequest;
    final input = Map<String, Object?>.unmodifiable(payload);
    switch (payload['type']) {
      case 'text':
        final text = _boundedText(payload['text']);
        return TonSignData._(
          account,
          domain,
          TonSignDataType.text,
          input,
          utf8.encode(text),
          null,
        );
      case 'binary':
        final bytes = _decodeBase64(payload['bytes'], _maxDataBytes);
        return TonSignData._(
          account,
          domain,
          TonSignDataType.binary,
          input,
          bytes,
          null,
        );
      case 'cell':
        _boundedText(payload['schema'], empty: false);
        final cell = _decodeCell(_decodeBase64(payload['cell'], _maxCellBytes));
        return TonSignData._(
          account,
          domain,
          TonSignDataType.cell,
          input,
          cell.hash(),
          cell,
        );
      default:
        throw invalidTonRequest;
    }
  }

  final TonAccount account;
  final String domain;
  final TonSignDataType type;
  final Map<String, Object?> payload;
  final List<int> _bytes;
  final Cell? _cell;

  String? get text =>
      type == TonSignDataType.text ? payload['text'] as String : null;
  String? get schema =>
      type == TonSignDataType.cell ? payload['schema'] as String : null;
  String get contentHex => hex.encode(_bytes);

  Future<Map<String, Object>> approve(
    TonHashSigner sign, {
    required int timestamp,
  }) async {
    final cell = _cell;
    final digest = cell == null
        ? _textOrBinaryDigest(timestamp)
        : TonConnectUtils.buildSignDataCell(
            schema: schema!,
            timestamp: timestamp,
            walletAddress: account.wallet.address,
            appDomain: domain,
            payload: cell,
          ).hash();
    final signature = await signTonHash(account, digest, sign);
    return {
      'signature': base64Encode(signature),
      'address': account.rawAddress,
      'timestamp': timestamp,
      'domain': domain,
      'payload': payload,
    };
  }

  List<int> _textOrBinaryDigest(int timestamp) {
    final address = account.wallet.address;
    final domainBytes = utf8.encode(domain);
    // TON's signData verifier uses big-endian lengths and timestamp.
    final message = BytesBuilder(copy: false)
      ..add(const [255, 255])
      ..add(utf8.encode('ton-connect/sign-data/'))
      ..add(
        (ByteData(4)..setInt32(0, address.workchain.id)).buffer.asUint8List(),
      )
      ..add(address.hash)
      ..add(
        (ByteData(4)..setUint32(0, domainBytes.length)).buffer.asUint8List(),
      )
      ..add(domainBytes)
      ..add((ByteData(8)..setUint64(0, timestamp)).buffer.asUint8List())
      ..add(utf8.encode(type == TonSignDataType.text ? 'txt' : 'bin'))
      ..add((ByteData(4)..setUint32(0, _bytes.length)).buffer.asUint8List())
      ..add(_bytes);
    return TonConnectUtils.signDataDigest(message.takeBytes());
  }
}

/// The value and destination are parsed from the same messages that are signed.
final class TonOutgoingMessage {
  TonOutgoingMessage(this.message, this.mode)
    : info = message.info as CommonMessageInfoRelaxedInternal;

  final MessageRelaxed message;
  final int mode;
  final CommonMessageInfoRelaxedInternal info;

  TonAddress get destination => info.dest;
  BigInt get amount => info.value.coins;
  bool get bounce => info.bounce;
  bool get paysGasSeparately => mode & SendModeConst.payGasSeparately != 0;
  bool get hasBody =>
      message.body.bits.length > 0 || message.body.refs.isNotEmpty;
  String? get bodyHash => hasBody ? hex.encode(message.body.hash()) : null;
  String? get initHash => message.init == null
      ? null
      : hex.encode(beginCell().store(message.init!).endCell().hash());

  int? get operation => message.body.bits.length >= 32
      ? message.body.beginParse().loadUint32()
      : null;

  String? get comment {
    if (operation != 0) return null;
    try {
      final body = message.body.beginParse()..loadUint32();
      return body.loadStringTail();
    } catch (_) {
      return null;
    }
  }

  JettonWalletTransfer? get jetton {
    if (operation != JettonWalletOperationType.transfer.operation) return null;
    try {
      return JettonWalletTransfer.deserialize(message.body.beginParse());
    } catch (_) {
      return null;
    }
  }
}

final class TonTransactionRequest {
  TonTransactionRequest._(this.account, this.validUntil, this.messages);

  static const maxMessages = 4;

  factory TonTransactionRequest.parse({
    required TonAccount account,
    required Map<String, Object?> payload,
  }) {
    _checkAccount(account, payload);
    final deadline = payload['valid_until'];
    final messages = payload['messages'];
    if ((deadline != null &&
            (deadline is! int || deadline < 0 || deadline > 0xffffffff)) ||
        payload.containsKey('items') ||
        messages is! List ||
        messages.isEmpty ||
        messages.length > maxMessages) {
      throw invalidTonRequest;
    }
    return TonTransactionRequest._(
      account,
      deadline as int?,
      List.unmodifiable(messages.map((value) => _parseMessage(account, value))),
    );
  }

  final TonAccount account;
  final int? validUntil;
  final List<TonOutgoingMessage> messages;

  static TonOutgoingMessage _parseMessage(TonAccount account, Object? value) {
    if (value is! Map<String, Object?> || value.containsKey('extra_currency')) {
      throw invalidTonRequest;
    }
    final address = parseTonAddress(value['address']);
    final amount = value['amount'];
    if (address == null ||
        !address.isFriendly ||
        amount is! String ||
        !RegExp(r'^[0-9]{1,37}$').hasMatch(amount)) {
      throw invalidTonRequest;
    }
    if (!account.network.accepts(address)) throw wrongTonNetwork;
    final coins = BigInt.parse(amount);
    if (coins.bitLength > 120) throw invalidTonRequest;
    final payload = value['payload'];
    final initialState = value['stateInit'];
    final init = initialState == null
        ? null
        : _parseInit(initialState, address);
    return TonOutgoingMessage(
      MessageRelaxed(
        info: CommonMessageInfoRelaxedInternal(
          ihrDisabled: true,
          bounce: address.isBounceable,
          bounced: false,
          dest: address,
          value: CurrencyCollection(coins: coins),
          ihrFee: BigInt.zero,
          forwardFee: BigInt.zero,
          createdLt: BigInt.zero,
          createdAt: 0,
        ),
        body: payload == null
            ? beginCell().endCell()
            : _decodeCell(_decodeBase64(payload, _maxCellBytes)),
        init: init,
      ),
      SendModeConst.payGasSeparately | SendModeConst.ignoreErrors,
    );
  }

  static StateInit _parseInit(Object value, TonAddress address) {
    try {
      final cell = _decodeCell(_decodeBase64(value, _maxCellBytes));
      final slice = cell.beginParse();
      final init = StateInit.deserialize(slice);
      slice.endParse();
      if (hex.encode(cell.hash()) != hex.encode(address.hash)) {
        throw invalidTonRequest;
      }
      return init;
    } catch (_) {
      throw invalidTonRequest;
    }
  }
}

/// A wallet's signing cell in its version's format, kept byte-for-byte for
/// offline approval.
final class TonWalletRequest {
  TonWalletRequest._({
    required this.account,
    required this.body,
    required this.seqno,
    required this.validUntil,
    required this.messages,
  });

  factory TonWalletRequest.create({
    required TonAccount account,
    required int seqno,
    required int validUntil,
    required List<TonOutgoingMessage> messages,
  }) {
    if (messages.isEmpty || messages.length > account.maxMessages) {
      throw invalidTonRequest;
    }
    final Cell body;
    if (account.version == TonWalletVersion.v5r1) {
      body = beginCell()
          .storeUint32(WalletV5AuthType.external.tag)
          .storeUint32(account.walletId)
          .storeUint32(validUntil)
          .storeUint32(seqno)
          .store(
            OutActionsV5(
              actions: [
                // ton_dart's V5 writer reverses the list before packing it.
                for (final entry in messages.reversed)
                  OutActionSendMsg(mode: entry.mode, outMessage: entry.message),
              ],
            ),
          )
          .endCell();
    } else {
      // wallet-v3r2 and wallet-v4r2: subwallet, deadline, seqno, v4's
      // "simple send" op, then each message's mode and a reference to it.
      final builder = beginCell()
          .storeUint32(account.walletId)
          .storeUint32(validUntil)
          .storeUint32(seqno);
      if (account.version == TonWalletVersion.v4r2) builder.storeUint(0, 8);
      for (final entry in messages) {
        builder
          ..storeUint(entry.mode, 8)
          ..storeRef(beginCell().store(entry.message).endCell());
      }
      body = builder.endCell();
    }
    return TonWalletRequest._(
      account: account,
      body: body,
      seqno: seqno,
      validUntil: validUntil,
      messages: List.unmodifiable(messages),
    );
  }

  factory TonWalletRequest.fromKeeperBody(TonAccount account, String bocHex) {
    if (account.version != TonWalletVersion.v5r1) {
      throw const TransactionFailure.coded(AppErrorCode.tonAirGapW5Only);
    }
    if (bocHex.isEmpty ||
        bocHex.length > _maxCellBytes * 2 ||
        !RegExp(r'^[0-9a-fA-F]+$').hasMatch(bocHex)) {
      throw invalidTonRequest;
    }
    try {
      final cell = _decodeCell(hex.decode(bocHex));
      final slice = cell.beginParse();
      final tag = slice.loadUint32();
      if (tag != WalletV5AuthType.external.tag &&
          tag != WalletV5AuthType.internal.tag) {
        throw invalidTonRequest;
      }
      if (slice.loadUint32() != account.walletId) throw wrongTonNetwork;
      final validUntil = slice.loadUint32();
      final seqno = slice.loadUint32();
      final actions = OutActionsV5.deserialize(slice).actions;
      slice.endParse();
      if (actions.isEmpty || actions.length > 255) throw invalidTonRequest;
      final messages = <TonOutgoingMessage>[];
      for (final action in actions) {
        if (action is! OutActionSendMsg ||
            action.mode &
                    ~(SendModeConst.payGasSeparately |
                        SendModeConst.ignoreErrors) !=
                0 ||
            (tag == WalletV5AuthType.external.tag &&
                action.mode & SendModeConst.ignoreErrors == 0)) {
          throw invalidTonRequest;
        }
        final info = action.outMessage.info;
        if (info is! CommonMessageInfoRelaxedInternal ||
            info.src != null ||
            info.bounced ||
            info.value.other != null) {
          throw invalidTonRequest;
        }
        messages.add(TonOutgoingMessage(action.outMessage, action.mode));
      }
      return TonWalletRequest._(
        account: account,
        body: cell,
        seqno: seqno,
        validUntil: validUntil,
        messages: List.unmodifiable(messages),
      );
    } on TransactionFailure {
      rethrow;
    } catch (_) {
      throw invalidTonRequest;
    }
  }

  final TonAccount account;
  final Cell body;
  final int seqno;
  final int validUntil;
  final List<TonOutgoingMessage> messages;

  List<int> get hash => body.hash();

  BigInt get total =>
      messages.fold(BigInt.zero, (sum, entry) => sum + entry.amount);

  /// v5R1 takes the signature after the signed fields, v3R2 and v4R2 before.
  Cell attachSignature(List<int> signature) =>
      account.version == TonWalletVersion.v5r1
      ? beginCell()
            .storeSlice(body.beginParse())
            .storeBuffer(signature)
            .endCell()
      : beginCell()
            .storeBuffer(signature)
            .storeSlice(body.beginParse())
            .endCell();

  void checkDeadline(int nowSeconds) {
    if (nowSeconds >= validUntil) throw expiredTonRequest;
  }
}

void _checkAccount(TonAccount account, Map<String, Object?> payload) {
  final network = payload['network'];
  if (network != null && network != account.network.globalId) {
    throw wrongTonNetwork;
  }
  final from = payload['from'];
  if (from == null) return;
  final address = parseTonAddress(from);
  if (address == null ||
      !account.network.accepts(address) ||
      rawTonAddress(address) != account.rawAddress) {
    throw wrongTonAccount;
  }
}

String _boundedText(Object? value, {bool empty = true}) {
  if (value is! String ||
      value.length > _maxDataBytes ||
      (!empty && value.isEmpty) ||
      utf8.encode(value).length > _maxDataBytes) {
    throw invalidTonRequest;
  }
  return value;
}

List<int> _decodeBase64(Object? value, int maxBytes) {
  if (value is! String || value.length > (maxBytes + 2) ~/ 3 * 4) {
    throw invalidTonRequest;
  }
  try {
    final bytes = base64Decode(value);
    if (bytes.length > maxBytes) throw invalidTonRequest;
    return bytes;
  } catch (_) {
    throw invalidTonRequest;
  }
}

Cell _decodeCell(List<int> bytes) {
  try {
    final cell = Cell.fromBytes(bytes);
    if (cell.isExotic) throw invalidTonRequest;
    return cell;
  } catch (_) {
    throw invalidTonRequest;
  }
}
