part of 'wallet_flow_screen.dart';

/// WalletConnect `bip122` for the wallet on the network chosen on the
/// Bitcoin page (docs/PLAN.md). A `wc:` link pasted or scanned here, or a
/// proposal that names only Bitcoin, is approved for the [session] address,
/// the wallet's first BIP-84 one; `getAccountAddresses` is answered at once
/// with the wallet's addresses, and every signature — by whichever of its
/// addresses owns what is signed — is reviewed here and confirmed on the
/// shared sheet (PIN, or a card's PIN and tap). Formats follow
/// docs/JOURNAL.md (2026-12-08).
class _BitcoinConnectionsPage extends StatefulWidget {
  const _BitcoinConnectionsPage({
    required this.controller,
    required this.chain,
    required this.session,
    required this.wallet,
    required this.lastRead,
    required this.client,
    required this.scanner,
    required this.walletConnect,
    required this.onSent,
  });

  final WalletFlowController controller;
  final BitcoinChain chain;
  final BitcoinOwnedAddress session;

  /// The wallet read on [chain], for a request that needs it.
  final Future<BitcoinWalletState> Function() wallet;

  /// The page's last read, if any, for the addresses a dApp is told.
  final BitcoinWalletState? Function() lastRead;
  final BitcoinExplorerClient client;
  final QrScanner scanner;
  final BitcoinWalletConnectService walletConnect;

  /// A dApp's `sendTransfer` went out: the Bitcoin page tracks it like its
  /// own sends.
  final Future<void> Function(BitcoinPendingSend send) onSent;

  @override
  State<_BitcoinConnectionsPage> createState() =>
      _BitcoinConnectionsPageState();
}

/// A request open for review, with the transfer the wallet planned for a
/// `sendTransfer`.
typedef _BitcoinReview = ({
  WalletConnectRequest request,
  WalletConnectSession session,
  BitcoinDappRequest parsed,
  BitcoinTransferPlan? plan,
});

class _BitcoinConnectionsPageState extends State<_BitcoinConnectionsPage> {
  final _link = TextEditingController();
  final _answering = <WalletConnectRequest>{};
  StreamSubscription<void>? _subscription;
  _BitcoinReview? _review;
  Object? _error;
  bool _busy = false;

  BitcoinWalletConnectService get _wc => widget.walletConnect;
  BitcoinChain get _chain => widget.chain;
  BitcoinOwnedAddress get _session => widget.session;
  String get _caipAccount => '${_chain.caipId}:${_session.address}';
  List<Map<String, Object>> get _addresses =>
      bitcoinAccountAddresses(_session, widget.lastRead());

  @override
  void initState() {
    super.initState();
    _subscription = _wc.bitcoinChanges.listen((_) => _changed());
    unawaited(_wc.init().then((_) => _changed()));
  }

  @override
  void dispose() {
    unawaited(_subscription?.cancel());
    _link.dispose();
    super.dispose();
  }

  void _changed() {
    if (!mounted) return;
    setState(() {
      final review = _review;
      if (review != null && !_wc.bitcoinRequests.contains(review.request)) {
        _review = null;
      }
    });
    _answerAddressRequests();
  }

  WalletConnectSession? _sessionFor(WalletConnectRequest request) => _wc
      .bitcoinSessions
      .where(
        (session) =>
            request.chainId == _chain.caipId &&
            session.topic == request.topic &&
            session.accounts.contains(_caipAccount),
      )
      .firstOrNull;

  /// The addresses are public and already in the session's properties, so
  /// `getAccountAddresses` is answered without asking.
  void _answerAddressRequests() {
    for (final request in _wc.bitcoinRequests) {
      if (request.method != BitcoinDappMethod.addresses.walletConnect ||
          _sessionFor(request) == null ||
          !_answering.add(request)) {
        continue;
      }
      unawaited(() async {
        try {
          final parsed = BitcoinDappRequest.parse(
            session: _session,
            wallet: widget.lastRead(),
            method: request.method,
            params: request.params.singleOrNull,
          );
          await _wc.respondResult(
            request: request,
            result: (parsed as BitcoinAddressesRequest).result,
          );
        } on Object catch (failure) {
          await _refuse(request, failure).catchError((Object _) {});
        } finally {
          _answering.remove(request);
        }
      }());
    }
  }

  Future<void> _run(Future<void> Function() operation) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await operation();
    } on Object catch (failure) {
      if (mounted) setState(() => _error = failure);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _connect(Future<String?> Function() load) => _run(() async {
    final raw = await load();
    if (raw == null || raw.trim().isEmpty || !mounted) return;
    if (!_wc.isAvailable) {
      throw const WalletConnectServiceException.coded(
        AppErrorCode.wcNotConfigured,
      );
    }
    await _wc.pairBitcoin(raw);
    if (mounted) _link.clear();
  });

  Future<void> _approve(WalletConnectSessionProposal proposal) async {
    final l10n = AppLocalizations.of(context);
    final approved = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(l10n.wcConnectionRequest),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(l10n.btcWcApproveBody(proposal.peer.name)),
              const SizedBox(height: NocturneSpacing.x3),
              SelectableText(_btcPeerSite(proposal.peer)),
              const SizedBox(height: NocturneSpacing.x3),
              Text(_btcChainLabel(l10n, _chain)),
              SelectableText(_session.address),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: Text(l10n.btcWcReject),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: Text(l10n.tonConnectAction),
          ),
        ],
      ),
    );
    if (approved == null || !mounted) return;
    await _run(
      () => approved
          ? _wc.approveBitcoinSession(
              proposal: proposal,
              account: _caipAccount,
              addresses: _addresses,
            )
          : _wc.rejectSession(proposal: proposal),
    );
  }

  /// Reads [request] for review; one the wallet would not carry out as asked
  /// (unreadable, or a transfer it cannot plan) is refused to the dApp at
  /// once, with the reason shown here too.
  Future<void> _open(WalletConnectRequest request) => _run(() async {
    final session = _sessionFor(request);
    if (session == null) return;
    try {
      final wallet = await widget.wallet();
      final parsed = BitcoinDappRequest.parse(
        session: _session,
        wallet: wallet,
        method: request.method,
        params: request.params.singleOrNull,
      );
      BitcoinTransferPlan? plan;
      if (parsed is BitcoinTransferRequest) {
        final options = await widget.client.feeOptions(_chain);
        plan = BitcoinTransferBuilder.plan(
          chain: _chain,
          recipient: parsed.recipient,
          amount: parsed.amount,
          feeRate: options.normal,
          coins: wallet.coins,
          changeAddress: parsed.changeAddress,
        );
      }
      if (!mounted) return;
      setState(
        () => _review = (
          request: request,
          session: session,
          parsed: parsed,
          plan: plan,
        ),
      );
    } on Object catch (failure) {
      // An explorer that did not answer is no fault of the request: it
      // stays open for another try.
      if (failure is CodedError &&
          failure.errorCode != AppErrorCode.bitcoinApiUnavailable) {
        await _refuse(request, failure);
      }
      rethrow;
    }
  });

  Future<void> _refuse(WalletConnectRequest request, Object failure) {
    final detail = switch (failure) {
      CodedError(:final errorArgs) when errorArgs['detail'] is String =>
        errorArgs['detail']! as String,
      CodedError(:final AppErrorCode errorCode) => errorCode.name,
      _ => 'invalid request',
    };
    return _wc.respondError(
      request: request,
      code: DappErrorCode.invalidParams,
      message: detail,
    );
  }

  Future<void> _reject(WalletConnectRequest request) => _run(() async {
    await _wc.respondError(
      request: request,
      code: DappErrorCode.userRejected,
      message: DappErrorText.userRejected,
    );
    if (mounted && _review?.request == request) {
      setState(() => _review = null);
    }
  });

  /// Signs on the shared sheet and answers the dApp; a cancelled or failed
  /// sheet leaves the request open.
  Future<void> _sign(_BitcoinReview review) async {
    final l10n = AppLocalizations.of(context);
    final client = widget.client;
    final chain = _chain;
    // What the sheet broadcast, for the Bitcoin page to wait on.
    BitcoinPendingSend? sent;
    final (
      String reason,
      String Function() done,
      Future<Object> Function(BitcoinKeyAccess) use,
    ) = switch (review.parsed) {
      final BitcoinMessageRequest message => (
        l10n.btcWcMessageReason,
        () => l10n.btcWcMessageSigned,
        (access) => message.approve(access.inputSigner()),
      ),
      final BitcoinPsbtRequest psbt => (
        l10n.btcPsbtSignReason,
        () => psbt.broadcast ? l10n.btcSent : l10n.btcPsbtSigned,
        (access) async {
          final signed = await psbt.sign(access.inputSigner());
          if (!psbt.broadcast) return {'psbt': signed};
          final transaction = BitcoinPsbt.finalize(signed);
          final txid = await client.broadcast(chain, transaction.rawHex);
          sent = BitcoinPendingSend(
            txid: txid,
            chain: chain,
            plan: psbt.review.replaceablePlan(vsize: transaction.vsize),
          );
          return {'psbt': signed, 'txid': txid};
        },
      ),
      BitcoinTransferRequest() => (
        l10n.btcSignReason,
        () => l10n.btcSent,
        (access) async {
          final plan = review.plan!;
          final signed = await BitcoinTransferBuilder.sign(
            plan,
            access.inputSigner(),
          );
          final txid = await client.broadcast(chain, signed.rawHex);
          sent = BitcoinPendingSend.planned(txid: txid, plan: plan);
          return {'txid': txid};
        },
      ),
      BitcoinAddressesRequest() => throw StateError('answered at once'),
    };
    final result = await _bitcoinConfirm<Object>(
      context,
      widget.controller,
      reason: reason,
      successBody: done,
      use: use,
    );
    if (result == null || !mounted) return;
    await _run(() async {
      if (_wc.bitcoinRequests.contains(review.request)) {
        await _wc.respondResult(request: review.request, result: result);
      }
      if (mounted) setState(() => _review = null);
      if (sent case final BitcoinPendingSend send) {
        await widget.onSent(send);
        await _wc.announceBitcoinAddresses(
          topic: review.session.topic,
          chainId: chain.caipId,
          addresses: _addresses,
        );
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final review = _review;
    final error = _error;
    return Scaffold(
      appBar: AppBar(title: Text(l10n.btcConnections)),
      body: SafeArea(
        top: false,
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 640),
            child: ListView(
              padding: const EdgeInsets.all(NocturneSpacing.gutter),
              children: [
                Text(_btcChainLabel(l10n, _chain)),
                SelectableText(_session.address),
                const SizedBox(height: NocturneSpacing.x2),
                if (_busy) const LinearProgressIndicator(),
                if (error != null) ...[
                  _ErrorBanner(message: describeError(l10n, error)),
                  const SizedBox(height: NocturneSpacing.x4),
                ],
                if (review != null)
                  ..._reviewStep(l10n, review)
                else
                  ..._listStep(l10n),
              ],
            ),
          ),
        ),
      ),
    );
  }

  List<Widget> _listStep(AppLocalizations l10n) {
    final scanner = widget.scanner;
    final proposals = _wc.bitcoinProposals;
    final requests = [
      for (final request in _wc.bitcoinRequests)
        if (request.method != BitcoinDappMethod.addresses.walletConnect)
          if (_sessionFor(request) case final WalletConnectSession session)
            (request, session),
    ];
    final sessions = _wc.bitcoinSessions
        .where((session) => session.accounts.contains(_caipAccount))
        .toList();
    return [
      _RelayStatus(service: _wc),
      const SizedBox(height: NocturneSpacing.x3),
      Text(l10n.btcWcIntro),
      const SizedBox(height: NocturneSpacing.x4),
      TextField(
        controller: _link,
        enabled: !_busy,
        autocorrect: false,
        enableSuggestions: false,
        decoration: InputDecoration(labelText: l10n.btcWcLink),
      ),
      const SizedBox(height: NocturneSpacing.x3),
      FilledButton(
        onPressed: _busy ? null : () => _connect(() async => _link.text),
        child: Text(l10n.tonConnectAction),
      ),
      if (scanner.isCameraScanAvailable || scanner.isFileLoadAvailable)
        Wrap(
          spacing: NocturneSpacing.x3,
          children: [
            if (scanner.isCameraScanAvailable)
              OutlinedButton(
                onPressed: _busy
                    ? null
                    : () => _connect(
                        () => scanner.scanWithCamera(title: 'WalletConnect'),
                      ),
                child: Text(l10n.tonScanQr),
              ),
            if (scanner.isFileLoadAvailable)
              OutlinedButton(
                onPressed: _busy ? null : () => _connect(scanner.loadFromFile),
                child: Text(l10n.tonLoadQr),
              ),
          ],
        ),
      const SizedBox(height: NocturneSpacing.x6),
      if (proposals.isEmpty && requests.isEmpty && sessions.isEmpty)
        Text(l10n.btcWcNone),
      for (final proposal in proposals)
        ListTile(
          contentPadding: EdgeInsets.zero,
          leading: const Icon(Icons.link),
          title: Text(proposal.peer.name),
          subtitle: Text(l10n.wcConnectionRequest),
          enabled: !_busy,
          onTap: () => _approve(proposal),
          trailing: IconButton(
            tooltip: l10n.tonRejectRequest,
            icon: const Icon(Icons.close),
            onPressed: _busy
                ? null
                : () => _run(() => _wc.rejectSession(proposal: proposal)),
          ),
        ),
      for (final (request, session) in requests)
        ListTile(
          contentPadding: EdgeInsets.zero,
          leading: const Icon(Icons.draw_outlined),
          title: Text(_btcRequestTitle(l10n, request.method)),
          subtitle: Text(session.peer.name),
          enabled: !_busy,
          onTap: () => _open(request),
          trailing: IconButton(
            tooltip: l10n.tonRejectRequest,
            icon: const Icon(Icons.close),
            onPressed: _busy ? null : () => _reject(request),
          ),
        ),
      if (sessions.isNotEmpty) _SectionTitle(l10n.btcWcConnected),
      for (final session in sessions)
        ListTile(
          contentPadding: EdgeInsets.zero,
          title: Text(session.peer.name),
          subtitle: Text(_btcPeerSite(session.peer)),
          trailing: IconButton(
            tooltip: l10n.tonDisconnect,
            icon: const Icon(Icons.link_off),
            onPressed: _busy
                ? null
                : () => _run(() => _wc.disconnect(topic: session.topic)),
          ),
        ),
    ];
  }

  List<Widget> _reviewStep(AppLocalizations l10n, _BitcoinReview review) {
    final symbol = _chain.symbol;
    final parsed = review.parsed;
    return [
      _SectionTitle(_btcRequestTitle(l10n, review.request.method)),
      Text(review.session.peer.name),
      SelectableText(_btcPeerSite(review.session.peer)),
      const SizedBox(height: NocturneSpacing.x4),
      ...switch (parsed) {
        BitcoinMessageRequest(:final message) => [
          SelectableText(
            message,
            style: const TextStyle(fontFamily: 'monospace'),
          ),
        ],
        BitcoinPsbtRequest(:final review, :final broadcast) => [
          ..._btcPsbtSummary(l10n, review),
          if (broadcast) ...[
            const SizedBox(height: NocturneSpacing.x2),
            Text(l10n.btcWcBroadcastNote),
          ],
        ],
        BitcoinTransferRequest() => [
          if (review.plan case final BitcoinTransferPlan plan) ...[
            _SummaryTile(label: l10n.transferRecipient, value: plan.recipient),
            const SizedBox(height: NocturneSpacing.x2),
            Text(l10n.btcWcAmount(_formatBtc(plan.amount), symbol)),
            Text(
              l10n.btcFee(
                _formatBtc(plan.fee),
                plan.feeRate.toStringAsFixed(1),
                symbol,
              ),
            ),
            if (plan.change > BigInt.zero)
              Text(l10n.btcChange(_formatBtc(plan.change), symbol)),
            if (_chain == BitcoinChain.mainnet) ...[
              const SizedBox(height: NocturneSpacing.x2),
              _ErrorBanner(message: l10n.btcMainnetWarning),
            ],
          ],
        ],
        BitcoinAddressesRequest() => const <Widget>[],
      },
      const SizedBox(height: NocturneSpacing.x4),
      FilledButton(
        onPressed: _busy ? null : () => _sign(review),
        child: Text(
          parsed is BitcoinTransferRequest ||
                  (parsed is BitcoinPsbtRequest && parsed.broadcast)
              ? l10n.btcSignAndSend
              : l10n.btcPsbtSign,
        ),
      ),
      const SizedBox(height: NocturneSpacing.x3),
      OutlinedButton(
        onPressed: _busy ? null : () => _reject(review.request),
        child: Text(l10n.btcWcReject),
      ),
      TextButton(
        onPressed: _busy ? null : () => setState(() => _review = null),
        child: Text(l10n.actionCancel),
      ),
    ];
  }
}

String _btcRequestTitle(AppLocalizations l10n, String method) =>
    switch (BitcoinDappMethod.byName(method)) {
      BitcoinDappMethod.message => l10n.btcWcMessage,
      BitcoinDappMethod.psbt => l10n.btcWcPsbt,
      BitcoinDappMethod.transfer => l10n.btcWcTransfer,
      _ => method,
    };

/// The dApp's declared site: its host when the URL reads as one. The relay
/// passes it unverified, so it is shown, never trusted.
String _btcPeerSite(WalletConnectPeer peer) {
  final url = Uri.tryParse(peer.url);
  return url != null && url.host.isNotEmpty ? url.host : peer.url;
}
