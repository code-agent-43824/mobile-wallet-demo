import 'package:convert/convert.dart';
import 'package:ton_dart/ton_dart.dart' show Cell;

import 'ton_account.dart';
import 'ton_requests.dart';

final class KeeperSignRequest {
  const KeeperSignRequest._(this.transaction);

  factory KeeperSignRequest.parse(String link, TonAccount account) {
    final uri = _signUri(link.trim());
    if (uri == null ||
        uri.queryParametersAll.values.any((values) => values.length != 1)) {
      throw invalidTonRequest;
    }
    final params = uri.queryParameters;
    final key = params['pk'];
    if (key == null || !RegExp(r'^[a-fA-F0-9]{64}$').hasMatch(key)) {
      throw invalidTonRequest;
    }
    if (key.toLowerCase() != account.publicKeyHex) throw wrongTonAccount;
    final version = params['v']?.toLowerCase();
    if (version != null && version != 'v5r1' && version != 'w5') {
      throw invalidTonRequest;
    }

    for (final declaration in [params['network'], params['tn']]) {
      if (declaration == null || declaration == 'ton') continue;
      if (declaration != account.network.globalId &&
          declaration != account.network.name) {
        throw wrongTonNetwork;
      }
    }
    final body = TonWalletRequest.fromKeeperBody(account, params['body'] ?? '');
    final seqno = params['seqno'];
    if (seqno != null && int.tryParse(seqno) != body.seqno) {
      throw invalidTonRequest;
    }
    return KeeperSignRequest._(body);
  }

  final TonWalletRequest transaction;

  static Uri pairing(TonAccount account) => Uri(
    scheme: 'tonkeeper',
    host: 'signer',
    path: '/link',
    queryParameters: {
      'network': 'ton',
      'pk': account.publicKeyHex,
      'name': 'Wallet Demo',
    },
  );

  Future<Uri> approve(TonHashSigner sign, {int Function()? nowSeconds}) async {
    final now =
        nowSeconds ?? () => DateTime.now().millisecondsSinceEpoch ~/ 1000;
    transaction.checkDeadline(now());
    final signature = await signTonHash(
      transaction.account,
      transaction.hash,
      sign,
    );
    transaction.checkDeadline(now());
    return Uri(
      scheme: 'tonkeeper',
      host: 'publish',
      queryParameters: {'sign': hex.encode(signature)},
    );
  }
}

/// Keeper's animated QR starts with the scheme and then streams consecutive
/// fragments. Each new first frame restarts assembly after a missed frame.
final class KeeperQrAssembler {
  String? _partial;
  String? _last;

  String? add(String frame) {
    if (frame.startsWith('tonsign://')) {
      _partial = frame;
    } else if (_partial != null && frame != _last) {
      _partial = _partial! + frame;
    }
    _last = frame;
    final partial = _partial;
    if (partial == null) return null;
    if (partial.length > _maxLinkLength) {
      _partial = null;
      return null;
    }
    try {
      final body = _signUri(partial)?.queryParameters['body'];
      if (body == null || body.length.isOdd || body.length < 20) return null;
      final cell = Cell.fromHex(body);
      if (cell.isExotic) return null;
      return partial;
    } catch (_) {
      return null;
    }
  }
}

const _maxLinkLength = 35000;

Uri? _signUri(String link) {
  if (link.length > _maxLinkLength) return null;
  final uri = Uri.tryParse(link);
  return uri != null &&
          uri.scheme == 'tonsign' &&
          uri.host == 'v1' &&
          (uri.path.isEmpty || uri.path == '/') &&
          !uri.hasPort &&
          uri.userInfo.isEmpty
      ? uri
      : null;
}
