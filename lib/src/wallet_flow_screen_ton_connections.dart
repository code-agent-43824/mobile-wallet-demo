part of 'wallet_flow_screen.dart';

class _TonConnectionsSheet extends StatefulWidget {
  const _TonConnectionsSheet({
    required this.wallet,
    required this.selection,
    required this.scanner,
    required this.service,
    required this.walletConnect,
  });

  final TonWalletController wallet;
  final TonWalletSelection selection;
  final QrScanner scanner;
  final TonConnectService service;
  final TonWalletConnectService? walletConnect;

  @override
  State<_TonConnectionsSheet> createState() => _TonConnectionsSheetState();
}

class _TonConnectionsSheetState extends State<_TonConnectionsSheet> {
  final _link = TextEditingController();
  late final TonAccount _account = widget.wallet.accountFor(widget.selection);
  Object? _error;
  bool _busy = false;
  StreamSubscription<void>? _wcSubscription;
  TonWalletConnectService? get _wc => widget.walletConnect;
  bool get _wcAvailable => _wc?.isAvailable == true;

  @override
  void initState() {
    super.initState();
    _wcSubscription = _wc?.tonChanges.listen((_) {
      if (mounted) setState(() {});
    });
    unawaited(_run(widget.service.init));
  }

  @override
  void dispose() {
    unawaited(_wcSubscription?.cancel());
    _link.dispose();
    super.dispose();
  }

  Future<void> _run(Future<void> Function() operation) async {
    if (_busy) return;
    setState(() {
      _error = null;
      _busy = true;
    });
    try {
      await operation();
    } catch (error) {
      if (mounted) setState(() => _error = error);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _connect(Future<String?> Function() load) => _run(() async {
    final raw = await load();
    if (raw == null || !mounted) return;
    if (raw.trimLeft().startsWith('wc:')) {
      final wc = _wc;
      if (wc == null || !wc.isAvailable) {
        throw const WalletConnectServiceException.coded(
          AppErrorCode.wcNotConfigured,
        );
      }
      await wc.pairTon(raw);
      if (mounted) _link.clear();
      return;
    }
    final proposal = await widget.service.inspect(raw);
    if (!mounted) return;
    if (proposal.requestedNetwork != null &&
        proposal.requestedNetwork != _account.network.globalId) {
      throw wrongTonNetwork;
    }
    final l10n = AppLocalizations.of(context);
    final result = await _showTonAuthorization<TonConnectSession>(
      context,
      wallet: widget.wallet,
      selection: widget.selection,
      account: _account,
      title: l10n.tonConnectApproval,
      approveLabel: l10n.tonConnectAction,
      details: [
        Text(proposal.name),
        SelectableText(proposal.domain),
        if (proposal.proof case final String proof) ...[
          Text(l10n.tonProofLabel),
          SelectableText(proof),
        ],
      ],
      needsSignature: proposal.proof != null,
      approve: (sign) => widget.service.connect(
        proposal: proposal,
        account: _account,
        sign: sign,
        platform: _tonConnectPlatform(context),
      ),
    );
    if (!mounted) return;
    if (result == null) {
      await widget.service.rejectProposal(proposal);
    } else {
      _link.clear();
    }
  });

  Future<void> _review(TonConnectInvocation invocation) => _run(() async {
    if (!invocation.session.matches(_account)) throw wrongTonAccount;
    final result = await _reviewTonRequest(
      context,
      wallet: widget.wallet,
      selection: widget.selection,
      account: _account,
      method: invocation.method,
      payload: invocation.payload,
      peer: invocation.session.name,
      domain: invocation.session.domain,
      isActive: () => widget.service.isPending(invocation),
    );
    if (!widget.service.isPending(invocation)) return;
    if (result == null) {
      await widget.service.reject(invocation);
    } else {
      await widget.service.reply(invocation, result);
    }
  });

  String get _caipAccount => '${_account.network.caipId}:${_account.address}';

  WalletConnectSession? _sessionFor(WalletConnectRequest request) =>
      switch (_wc) {
        final TonWalletConnectService wc => _tonSessionFor(
          wc,
          request,
          _account,
        ),
        null => null,
      };

  Future<void> _approveWc(WalletConnectSessionProposal proposal) =>
      _run(() async {
        final wc = _wc!;
        final l10n = AppLocalizations.of(context);
        final domain = _wcDomain(proposal.peer);
        final selected = await _showTonAuthorization<WalletConnectSession>(
          context,
          wallet: widget.wallet,
          selection: widget.selection,
          account: _account,
          title: l10n.tonConnectApproval,
          approveLabel: l10n.tonConnectAction,
          details: [
            const Text('WalletConnect v2'),
            Text(proposal.peer.name),
            SelectableText(domain),
          ],
          needsSignature: false,
          approve: (_) => wc.approveTonSession(
            proposal: proposal,
            account: _caipAccount,
            publicKey: _account.publicKeyHex,
            stateInit: _account.stateInit.toBase64(),
          ),
        );
        if (selected == null) await wc.rejectSession(proposal: proposal);
      });

  Future<void> _reviewWc(WalletConnectRequest request) => _run(() async {
    final wc = _wc!;
    final session = _sessionFor(request);
    if (session == null) throw wrongTonAccount;
    final method = TonDappMethod.values
        .where((method) => method.walletConnect == request.method)
        .firstOrNull;
    final params = request.params.singleOrNull;
    if (method == null || params is! Map<String, Object?>) {
      await wc.respondError(
        request: request,
        code: DappErrorCode.invalidParams,
        message: 'Invalid TON request',
      );
      throw invalidTonRequest;
    }
    bool active() =>
        mounted &&
        _sessionFor(request) != null &&
        wc.tonRequests.contains(request);
    final result = await _reviewTonRequest(
      context,
      wallet: widget.wallet,
      selection: widget.selection,
      account: _account,
      method: method,
      payload: params,
      peer: session.peer.name,
      domain: _wcDomain(session.peer),
      isActive: active,
    );
    if (!active()) return;
    if (result == null) {
      await _rejectWc(request);
    } else {
      await wc.respondResult(request: request, result: result);
    }
  });

  Future<void> _rejectWc(WalletConnectRequest request) => _wc!.respondError(
    request: request,
    code: DappErrorCode.userRejected,
    message: DappErrorText.userRejected,
  );

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return ListenableBuilder(
      listenable: widget.service,
      builder: (context, _) {
        return _TonSheet(
          title: l10n.tonConnections,
          busy: _busy,
          children: [
            Text(_tonNetworkLabel(l10n, _account.network)),
            if (_error case final Object failure)
              _ErrorBanner(message: _tonError(l10n, failure)),
            if (_busy) const LinearProgressIndicator(),
            TextField(
              controller: _link,
              enabled: !_busy,
              autocorrect: false,
              enableSuggestions: false,
              decoration: InputDecoration(
                labelText: _wcAvailable
                    ? l10n.tonDappLink
                    : l10n.tonConnectLink,
              ),
            ),
            FilledButton(
              onPressed: _busy ? null : () => _connect(() async => _link.text),
              child: Text(l10n.tonConnectAction),
            ),
            if (_wc case final TonWalletConnectService wc when wc.isAvailable)
              _RelayStatus(service: wc),
            Wrap(
              spacing: 12,
              children: [
                if (widget.scanner.isCameraScanAvailable)
                  OutlinedButton(
                    onPressed: _busy
                        ? null
                        : () => _connect(
                            () => widget.scanner.scanWithCamera(
                              title: 'TON Connect',
                            ),
                          ),
                    child: Text(l10n.tonScanQr),
                  ),
                if (widget.scanner.isFileLoadAvailable)
                  OutlinedButton(
                    onPressed: _busy
                        ? null
                        : () => _connect(widget.scanner.loadFromFile),
                    child: Text(l10n.tonLoadQr),
                  ),
              ],
            ),
            for (final invocation in widget.service.pending.where(
              (entry) => entry.session.matches(_account),
            ))
              ListTile(
                title: Text(
                  invocation.method == TonDappMethod.transaction
                      ? l10n.transferReview
                      : l10n.tonDataReview,
                ),
                subtitle: Text(invocation.session.name),
                enabled: !_busy,
                onTap: () => _review(invocation),
                trailing: IconButton(
                  tooltip: l10n.tonRejectRequest,
                  icon: const Icon(Icons.close),
                  onPressed: _busy
                      ? null
                      : () => _run(() => widget.service.reject(invocation)),
                ),
              ),
            for (final session in widget.service.sessions.where(
              (entry) => entry.matches(_account),
            ))
              ListTile(
                title: Text(session.name),
                subtitle: Text(session.domain),
                trailing: IconButton(
                  tooltip: l10n.tonDisconnect,
                  icon: const Icon(Icons.link_off),
                  onPressed: _busy
                      ? null
                      : () => _run(() => widget.service.disconnect(session)),
                ),
              ),
            if (_wc case final TonWalletConnectService wc) ...[
              for (final proposal in wc.tonProposals)
                ListTile(
                  title: Text(proposal.peer.name),
                  subtitle: const Text('WalletConnect v2'),
                  enabled: !_busy,
                  onTap: () => _approveWc(proposal),
                  trailing: IconButton(
                    tooltip: l10n.tonRejectRequest,
                    icon: const Icon(Icons.close),
                    onPressed: _busy
                        ? null
                        : () =>
                              _run(() => wc.rejectSession(proposal: proposal)),
                  ),
                ),
              for (final request in wc.tonRequests)
                if (_sessionFor(request)
                    case final WalletConnectSession session)
                  ListTile(
                    title: Text(request.method),
                    subtitle: Text(session.peer.name),
                    enabled: !_busy,
                    onTap: () => _reviewWc(request),
                    trailing: IconButton(
                      tooltip: l10n.tonRejectRequest,
                      icon: const Icon(Icons.close),
                      onPressed: _busy
                          ? null
                          : () => _run(() => _rejectWc(request)),
                    ),
                  ),
              for (final session in wc.tonSessions.where(
                (session) => session.accounts.contains(_caipAccount),
              ))
                ListTile(
                  title: Text(session.peer.name),
                  subtitle: const Text('WalletConnect v2'),
                  trailing: IconButton(
                    tooltip: l10n.tonDisconnect,
                    icon: const Icon(Icons.link_off),
                    onPressed: _busy
                        ? null
                        : () => _run(() => wc.disconnect(topic: session.topic)),
                  ),
                ),
            ],
          ],
        );
      },
    );
  }
}

/// The session [request] came over, when it was approved for [account].
WalletConnectSession? _tonSessionFor(
  TonWalletConnectService wc,
  WalletConnectRequest request,
  TonAccount account,
) => wc.tonSessions
    .where(
      (session) =>
          request.chainId == account.network.caipId &&
          session.topic == request.topic &&
          session.accounts.contains(
            '${account.network.caipId}:${account.address}',
          ),
    )
    .firstOrNull;

/// What waits for the user on the TON page, for Связи: a row for every
/// wallet that was asked, and one for the rest, new connections among them.
class _TonWaitingTiles extends StatelessWidget {
  const _TonWaitingTiles({
    required this.total,
    required this.wallets,
    required this.onOpen,
  });

  final int total;
  final Map<TonWalletAddress, List<WalletConnectPeer>> wallets;

  /// Opens the TON connections, of the given wallet if there is one.
  final void Function(TonWalletAddress? wallet) onOpen;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    Widget tile(String title, int count, String? peers, TonWalletAddress? to) =>
        ListTile(
          contentPadding: EdgeInsets.zero,
          leading: const Icon(Icons.hub_outlined),
          title: Text(title),
          subtitle: Text([?peers, l10n.wcWaitingCount(count)].join('\n')),
          trailing: const Icon(Icons.chevron_right),
          onTap: () => onOpen(to),
        );

    final rest =
        total - wallets.values.fold<int>(0, (sum, peers) => sum + peers.length);
    return Column(
      children: [
        for (final MapEntry(key: wallet, value: peers) in wallets.entries)
          tile(
            '${_tonNetworkLabel(l10n, wallet.network)} · '
            '${_tonAddressEnds(wallet.address)}',
            peers.length,
            {for (final peer in peers) peer.name}.join(', '),
            wallet,
          ),
        if (rest > 0) tile('TON', rest, null, null),
      ],
    );
  }
}

String _wcDomain(WalletConnectPeer peer) {
  final url = Uri.tryParse(peer.url);
  if (url == null ||
      url.scheme != 'https' ||
      url.userInfo.isNotEmpty ||
      !validTonDappDomain(url.host)) {
    throw invalidTonRequest;
  }
  return url.host;
}

String _tonConnectPlatform(BuildContext context) =>
    switch (Theme.of(context).platform) {
      TargetPlatform.android => 'android',
      TargetPlatform.iOS =>
        MediaQuery.sizeOf(context).shortestSide >= 600 ? 'ipad' : 'iphone',
      TargetPlatform.macOS => 'mac',
      TargetPlatform.windows => 'windows',
      _ => 'linux',
    };

Future<Object?> _reviewTonRequest(
  BuildContext context, {
  required TonWalletController wallet,
  required TonWalletSelection selection,
  required TonAccount account,
  required TonDappMethod method,
  required Map<String, Object?> payload,
  required String peer,
  required String domain,
  required bool Function() isActive,
}) async {
  if (!isActive()) throw invalidTonRequest;
  final l10n = AppLocalizations.of(context);
  final origin = [Text(peer), SelectableText(domain)];
  switch (method) {
    case TonDappMethod.transaction:
      final request = TonTransactionRequest.parse(
        account: account,
        payload: payload,
      );
      final quote = await wallet.prepareDapp(request);
      if (!context.mounted || !isActive()) return null;
      return _showTonAuthorization<String>(
        context,
        wallet: wallet,
        selection: selection,
        account: account,
        title: l10n.transferReview,
        approveLabel: l10n.transferSignAndSend,
        details: [
          ...origin,
          ..._tonRequestMessages(l10n, quote.request),
          Text('${l10n.tonWalletFee} · ${formatGram(quote.fee)} GRAM'),
        ],
        approve: (sign) =>
            wallet.submitDapp(quote, _requireActiveSigner(sign, isActive)),
      );
    case TonDappMethod.data:
      final request = TonSignData.parse(
        account: account,
        domain: domain,
        payload: payload,
      );
      return _showTonAuthorization<Map<String, Object>>(
        context,
        wallet: wallet,
        selection: selection,
        account: account,
        title: l10n.tonDataReview,
        approveLabel: l10n.tonSignDataAction,
        details: [
          ...origin,
          if (request.text case final String text)
            SelectableText(
              text,
              style: const TextStyle(fontFamily: 'monospace'),
            )
          else ...[
            Text(l10n.tonUnknownData),
            if (request.schema case final String schema) SelectableText(schema),
            SelectableText(request.contentHex),
          ],
        ],
        approve: (sign) => request.approve(
          _requireActiveSigner(sign, isActive),
          timestamp: DateTime.now().millisecondsSinceEpoch ~/ 1000,
        ),
      );
  }
}

TonHashSigner _requireActiveSigner(
  TonHashSigner sign,
  bool Function() isActive,
) => (hash) async {
  if (!isActive()) throw invalidTonRequest;
  final signature = await sign(hash);
  if (!isActive()) throw invalidTonRequest;
  return signature;
};
