import 'dart:async';
import 'dart:convert';

import 'package:blockchain_utils/blockchain_utils.dart' show SessionCrypto;
import 'package:convert/convert.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:ton_dart/ton_dart.dart' hide TonAccount;

import '../app_version.dart';
import '../errors/app_error.dart';
import '../key_storage/secure_key_value_store.dart';
import '../transactions/transaction_service.dart';
import 'ton_account.dart';
import 'ton_network.dart';
import 'ton_requests.dart';

const tonConnectBridgeUrl = String.fromEnvironment(
  'TON_CONNECT_BRIDGE_URL',
  defaultValue: 'https://connect.ton.org/bridge',
);

bool validTonDappDomain(String host) =>
    TonConnectUtils.isValidProofDomain(host) &&
    !RegExp(r'^[0-9.]+$').hasMatch(host);

final class TonConnectProposal {
  const TonConnectProposal._({
    required this.peerId,
    required this.name,
    required this.domain,
    required this.requestedNetwork,
    required this.proof,
    required this.unsupportedItems,
  });

  final String peerId;
  final String name;
  final String domain;
  final String? requestedNetwork;
  final String? proof;
  final List<String> unsupportedItems;
}

final class TonConnectSession {
  TonConnectSession._({
    required this.peerId,
    required this.name,
    required this.domain,
    required this.rawAddress,
    required this.network,
    required SessionCrypto crypto,
    BigInt? lastRequest,
    String? lastEvent,
  }) : _crypto = crypto,
       _lastRequest = lastRequest,
       _lastEvent = lastEvent;

  final String peerId;
  final String name;
  final String domain;
  final String rawAddress;
  final TonNetwork network;
  final SessionCrypto _crypto;
  BigInt? _lastRequest;
  String? _lastEvent;
  Completer<void>? _abort;

  String get id => _crypto.sessionId;
  bool matches(TonAccount account) =>
      rawAddress == account.rawAddress && network == account.network;
}

final class TonConnectInvocation {
  const TonConnectInvocation._(
    this.session,
    this.id,
    this.method,
    this.payload,
  );

  final TonConnectSession session;
  final String id;
  final TonDappMethod method;
  final Map<String, Object?> payload;
}

/// Wallet side of the TON Connect HTTP bridge. Transport and session keys are
/// independent of the Ed25519 wallet authorization used for approved requests.
final class TonConnectService extends ChangeNotifier {
  TonConnectService({
    required SecureKeyValueStore store,
    http.Client? client,
    Uri? bridge,
    DateTime Function()? now,
  }) : _store = store,
       _client = client ?? http.Client(),
       _bridge = bridge ?? Uri.parse(tonConnectBridgeUrl),
       _now = now ?? DateTime.now;

  static const storageKey = 'wallet.ton.connect.v1';
  static const _timeout = Duration(seconds: 15);
  static const _limit = 100000;
  final SecureKeyValueStore _store;
  final http.Client _client;
  final Uri _bridge;
  final DateTime Function() _now;
  final _sessions = <TonConnectSession>[];
  final _pending = <TonConnectInvocation>[];
  Future<void> _writes = Future<void>.value();
  Future<void>? _init;
  bool _disposed = false;

  List<TonConnectSession> get sessions => List.unmodifiable(_sessions);
  List<TonConnectInvocation> get pending => List.unmodifiable(_pending);
  bool isPending(TonConnectInvocation request) =>
      !_disposed && _pending.contains(request);
  int get nowSeconds => _now().millisecondsSinceEpoch ~/ 1000;

  Future<void> init() => _init ??= _restore();

  /// Drops the stored sessions of the accounts [owned] picks, without telling
  /// their dApps: for a wallet deleted while no service runs. A dApp finds
  /// out when its next request goes unanswered.
  static Future<void> forgetStored(
    SecureKeyValueStore store,
    bool Function(TonNetwork network, String rawAddress) owned,
  ) async {
    final stored = await store.read(storageKey);
    if (stored == null) return;
    final rows = jsonDecode(stored) as List;
    final kept = [
      for (final row in rows)
        if (!owned(
          TonNetwork.values.byName(row['network'] as String),
          row['address'] as String,
        ))
          row,
    ];
    if (kept.length != rows.length) {
      await store.write(storageKey, jsonEncode(kept));
    }
  }

  Future<TonConnectProposal> inspect(String input) async {
    if (input.length > 16000) throw invalidTonRequest;
    final uri = Uri.tryParse(input.trim());
    if (uri == null ||
        !const {'tc', 'tonconnect', 'https'}.contains(uri.scheme) ||
        uri.userInfo.isNotEmpty ||
        uri.queryParametersAll.values.any((values) => values.length != 1)) {
      throw invalidTonRequest;
    }
    final query = uri.queryParameters;
    final peerId = query['id']?.toLowerCase();
    if (query['v'] != '2' || !_key.matches(peerId) || query.containsKey('e')) {
      throw invalidTonRequest;
    }
    final request = _json(query['r']);
    final items = request['items'];
    if (items is! List || items.length > 16) throw invalidTonRequest;
    String? requiredNetwork;
    String? proof;
    final names = <String>{};
    final unsupported = <String>[];
    for (final item in items) {
      if (item is! Map<String, Object?> || item['name'] is! String) {
        throw invalidTonRequest;
      }
      final name = item['name'] as String;
      if (name.isEmpty || name.length > 64 || !names.add(name)) {
        throw invalidTonRequest;
      }
      switch (name) {
        case 'ton_addr':
          final network = item['network'];
          if (network != null &&
              !TonNetwork.values.any((n) => n.globalId == network)) {
            throw wrongTonNetwork;
          }
          requiredNetwork = network as String?;
        case 'ton_proof':
          final payload = item['payload'];
          if (payload is! String ||
              payload.length > 4096 ||
              utf8.encode(payload).length > 4096) {
            throw invalidTonRequest;
          }
          proof = payload;
        default:
          unsupported.add(name);
      }
    }
    if (!names.contains('ton_addr')) throw invalidTonRequest;
    final manifestUrl = _https(request['manifestUrl']);
    final manifest = _json(await _getManifest(manifestUrl));
    final site = _https(manifest['url']);
    final name = manifest['name'];
    // Bind the signing domain to the HTTPS origin that supplied the manifest.
    if (site.origin != manifestUrl.origin ||
        name is! String ||
        name.trim().isEmpty ||
        name.length > 160) {
      throw invalidTonRequest;
    }
    return TonConnectProposal._(
      peerId: peerId!,
      name: name.trim(),
      domain: site.host,
      requestedNetwork: requiredNetwork,
      proof: proof,
      unsupportedItems: List.unmodifiable(unsupported),
    );
  }

  Future<TonConnectSession> connect({
    required TonConnectProposal proposal,
    required TonAccount account,
    required TonHashSigner sign,
    required String platform,
  }) async {
    await init();
    if (_disposed ||
        _sessions.any((session) => session.peerId == proposal.peerId)) {
      throw invalidTonRequest;
    }
    if (proposal.requestedNetwork != null &&
        proposal.requestedNetwork != account.network.globalId) {
      throw wrongTonNetwork;
    }
    final items = <Map<String, Object>>[
      {
        'name': 'ton_addr',
        'address': account.rawAddress,
        'network': account.network.globalId,
        'publicKey': account.publicKeyHex,
        'walletStateInit': account.stateInit.toBase64(),
      },
      if (proposal.proof case final String proof)
        {
          'name': 'ton_proof',
          'proof': await buildTonProof(
            account: account,
            domain: proposal.domain,
            payload: proof,
            timestamp: nowSeconds,
            sign: sign,
          ),
        },
      for (final name in proposal.unsupportedItems)
        {
          'name': name,
          'error': {
            'code': TonConnectErrorCode.methodNotSupported,
            'message': 'Unsupported item',
          },
        },
    ];
    if (_disposed) throw invalidTonRequest;
    final session = TonConnectSession._(
      peerId: proposal.peerId,
      name: proposal.name,
      domain: proposal.domain,
      rawAddress: account.rawAddress,
      network: account.network,
      crypto: SessionCrypto.generate(),
    );
    _sessions.add(session);
    try {
      await _save();
    } catch (_) {
      _sessions.remove(session);
      session._crypto.clean();
      rethrow;
    }
    _changed();
    unawaited(_listen(session));
    await _send(session._crypto, session.peerId, {
      'event': 'connect',
      'id': 0,
      'payload': {
        'items': items,
        'device': {
          'platform': platform,
          'appName': 'Wallet Demo',
          'appVersion': appVersion,
          'maxProtocolVersion': 2,
          'features': [
            {
              'name': 'SendTransaction',
              'maxMessages': TonTransactionRequest.maxMessages,
            },
            {
              'name': 'SignData',
              'types': TonSignDataType.values
                  .map((value) => value.name)
                  .toList(),
            },
          ],
        },
      },
    });
    return session;
  }

  Future<void> rejectProposal(TonConnectProposal proposal) async {
    final crypto = SessionCrypto.generate();
    try {
      await _send(crypto, proposal.peerId, {
        'event': 'connect_error',
        'id': 0,
        'payload': {
          'code': TonConnectErrorCode.userDeclined,
          'message': 'User rejected connection',
        },
      });
    } finally {
      crypto.clean();
    }
  }

  Future<void> disconnect(TonConnectSession session) async {
    if (!_sessions.contains(session)) return;
    await _remove(session);
    try {
      await _send(session._crypto, session.peerId, {
        'event': 'disconnect',
        'id': 1,
        'payload': <String, Object>{},
      });
    } finally {
      session._crypto.clean();
    }
  }

  Future<void> reply(TonConnectInvocation request, Object result) =>
      _complete(request, {'result': result});

  Future<void> reject(TonConnectInvocation request) => _complete(request, {
    'error': {
      'code': TonRpcErrorCode.userDeclined,
      'message': 'User declined the request',
    },
  });

  Future<void> _complete(
    TonConnectInvocation request,
    Map<String, Object> data,
  ) async {
    if (!isPending(request)) throw invalidTonRequest;
    _pending.remove(request);
    _changed();
    await _send(request.session._crypto, request.session.peerId, {
      'id': request.id,
      ...data,
    }, topic: request.method.tonConnect);
  }

  Future<void> _restore() async {
    final stored = await _store.read(storageKey);
    if (stored == null || _disposed) return;
    final rows = jsonDecode(stored) as List;
    for (final row in rows) {
      final session = TonConnectSession._(
        peerId: row['peer'] as String,
        name: row['name'] as String,
        domain: row['domain'] as String,
        rawAddress: row['address'] as String,
        network: TonNetwork.values.byName(row['network'] as String),
        crypto: SessionCrypto.fromKeypair(
          publicKey: hex.decode(row['publicKey'] as String),
          secretKey: hex.decode(row['secretKey'] as String),
        ),
        lastRequest: BigInt.tryParse(row['lastRequest']?.toString() ?? ''),
        lastEvent: row['lastEvent'] as String?,
      );
      _sessions.add(session);
      unawaited(_listen(session));
    }
    _changed();
  }

  Future<void> _save() {
    final rows = [for (final session in _sessions) _serialize(session)];
    final next = _writes.then(
      (_) => _store.write(storageKey, jsonEncode(rows)),
    );
    _writes = next.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return next;
  }

  Map<String, Object?> _serialize(TonConnectSession session) {
    final key = session._crypto.stringifyKeypair();
    return {
      'peer': session.peerId,
      'name': session.name,
      'domain': session.domain,
      'address': session.rawAddress,
      'network': session.network.name,
      'publicKey': key.publicKey,
      'secretKey': key.secretKey,
      'lastRequest': session._lastRequest?.toString(),
      'lastEvent': session._lastEvent,
    };
  }

  Future<void> _remove(TonConnectSession session) async {
    _sessions.remove(session);
    _pending.removeWhere((request) => identical(request.session, session));
    final abort = session._abort;
    if (abort != null && !abort.isCompleted) abort.complete();
    _changed();
    await _save();
  }

  Future<void> _listen(TonConnectSession session) async {
    var backoff = 1;
    while (!_disposed && _sessions.contains(session)) {
      final abort = Completer<void>();
      session._abort = abort;
      try {
        final request =
            http.AbortableRequest(
                'GET',
                _endpoint('events', {
                  'client_id': session.id,
                  if (session._lastEvent case final String event)
                    'last_event_id': event,
                }),
                abortTrigger: abort.future,
              )
              ..headers['Accept'] = 'text/event-stream'
              ..followRedirects = false;
        final response = await _client.send(request).timeout(_timeout);
        if (response.statusCode != 200) throw _bridgeUnavailable;
        final parser = TonSseParser();
        var frameLength = 0;
        final lines = response.stream
            .transform(utf8.decoder)
            .transform(const LineSplitter())
            .timeout(const Duration(seconds: 75));
        await for (final line in lines) {
          if (_disposed || !_sessions.contains(session)) break;
          backoff = 1;
          frameLength = line.isEmpty ? 0 : frameLength + line.length;
          if (frameLength > _limit) break;
          for (final event in parser.feed('$line\n')) {
            session._lastEvent = event.id ?? session._lastEvent;
            await _receive(session, event.data);
          }
        }
      } catch (_) {
        // Reconnect with the previous event cursor after any bridge failure.
      } finally {
        if (!abort.isCompleted) abort.complete();
      }
      if (!_disposed && _sessions.contains(session)) {
        await Future<void>.delayed(Duration(seconds: backoff));
        backoff = (backoff * 2).clamp(1, 30);
      }
    }
  }

  Future<void> _receive(TonConnectSession session, String envelope) async {
    if (envelope.isEmpty || envelope.length > _limit) return;
    final Map<String, Object?> request;
    try {
      final message = _json(envelope);
      final sealed = message['message'];
      if (message['from'] != session.peerId || sealed is! String) return;
      request = _json(
        session._crypto.decryptFromBase64(hex.decode(session.peerId), sealed),
      );
    } on TransactionFailure {
      return;
    }
    final id = request['id'];
    if (id is! String || !RegExp(r'^[0-9]{1,32}$').hasMatch(id)) return;
    final counter = BigInt.parse(id);
    if (session._lastRequest != null && counter <= session._lastRequest!) {
      return;
    }
    session._lastRequest = counter;
    await _save();
    if (_disposed || !_sessions.contains(session)) return;
    final method = request['method'];
    if (method == TonRpcMethod.disconnect) {
      await _remove(session);
      session._crypto.clean();
      return;
    }
    final type = TonDappMethod.values
        .where((value) => value.tonConnect == method)
        .firstOrNull;
    if (type == null) {
      await _replyError(
        session,
        id,
        TonRpcErrorCode.methodNotSupported,
        'Unsupported TON method',
      );
      return;
    }
    final params = request['params'];
    Map<String, Object?> payload;
    try {
      if (params is! List || params.length != 1 || _pending.length >= 16) {
        throw invalidTonRequest;
      }
      payload = _json(params.single);
    } on TransactionFailure {
      await _replyError(
        session,
        id,
        TonRpcErrorCode.badRequest,
        'Invalid TON request',
      );
      return;
    }
    _pending.add(
      TonConnectInvocation._(session, id, type, Map.unmodifiable(payload)),
    );
    _changed();
  }

  Future<void> _replyError(
    TonConnectSession session,
    String id,
    int code,
    String message,
  ) => _send(session._crypto, session.peerId, {
    'id': id,
    'error': {'code': code, 'message': message},
  });

  Uri _endpoint(String path, Map<String, String> query) => _bridge.replace(
    path: '${_bridge.path.replaceFirst(RegExp(r'/+$'), '')}/$path',
    queryParameters: query,
  );

  Future<void> _send(
    SessionCrypto crypto,
    String peer,
    Map<String, Object> message, {
    String? topic,
  }) async {
    try {
      final sealed = crypto.encryptToBase64(
        hex.decode(peer),
        jsonEncode(message),
      );
      final post =
          http.Request(
              'POST',
              _endpoint('message', {
                'client_id': crypto.sessionId,
                'to': peer,
                'ttl': '300',
                'topic': ?topic,
              }),
            )
            ..followRedirects = false
            ..body = sealed;
      final response = await _client.send(post).timeout(_timeout);
      unawaited(response.stream.drain<void>().catchError((Object _) {}));
      if (response.statusCode != 200 && response.statusCode != 202) {
        throw _bridgeUnavailable;
      }
    } catch (_) {
      throw _bridgeUnavailable;
    }
  }

  Future<String> _getManifest(Uri url) async {
    try {
      final request = http.Request('GET', url)..followRedirects = false;
      final response = await _client.send(request).timeout(_timeout);
      if (response.statusCode != 200) throw invalidTonRequest;
      final bytes = <int>[];
      await for (final chunk in response.stream.timeout(_timeout)) {
        if (bytes.length + chunk.length > 16000) throw invalidTonRequest;
        bytes.addAll(chunk);
      }
      return utf8.decode(bytes);
    } catch (_) {
      throw invalidTonRequest;
    }
  }

  void _changed() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    for (final session in _sessions) {
      final abort = session._abort;
      if (abort != null && !abort.isCompleted) abort.complete();
      session._crypto.clean();
    }
    _client.close();
    super.dispose();
  }
}

const _bridgeUnavailable = TransactionFailure.coded(
  AppErrorCode.tonApiUnavailable,
);

final _key = RegExp(r'^[a-f0-9]{64}$');

extension on RegExp {
  bool matches(String? value) => value != null && hasMatch(value);
}

Map<String, Object?> _json(Object? value) {
  if (value is! String || value.length > TonConnectService._limit) {
    throw invalidTonRequest;
  }
  try {
    final json = jsonDecode(value);
    if (json is Map<String, Object?>) return json;
  } catch (_) {
    throw invalidTonRequest;
  }
  throw invalidTonRequest;
}

Uri _https(Object? value) {
  final uri = value is String && value.length <= 2048
      ? Uri.tryParse(value)
      : null;
  if (uri == null ||
      uri.scheme != 'https' ||
      uri.userInfo.isNotEmpty ||
      !validTonDappDomain(uri.host)) {
    throw invalidTonRequest;
  }
  return uri;
}
