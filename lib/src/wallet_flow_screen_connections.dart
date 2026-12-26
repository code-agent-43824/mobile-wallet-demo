part of 'wallet_flow_screen.dart';

/// The Connections screen (Phase 9 chunk 9.4b): WalletConnect status, a
/// "new connection" `wc:` URI field, the incoming session-proposal approval
/// card, and the active-session list with disconnect. Driven by the
/// [WalletFlowController] WC seam (9.4a); works on the fake service until the
/// real `reown_walletkit` impl (9.2) lands.
class _ConnectionsStage extends StatefulWidget {
  const _ConnectionsStage({
    required this.controller,
    required this.walletConnect,
    required this.sessions,
    required this.pendingProposal,
    required this.pendingRequest,
    required this.pendingRequestPreview,
    required this.pendingRequestPreviewError,
    required this.isPendingRequestPreviewLoading,
    required this.airGapAccountExportPayload,
    required this.airGapRequest,
    required this.airGapRequestPreview,
    this.airGapMessagePreview,
    this.airGapTypedDataPreview,
    this.airGapRequestSignedBefore,
    required this.airGapResponsePayload,
    required this.walletAddress,
    required this.isQrCameraAvailable,
    required this.isQrFileLoadAvailable,
    required this.canUnlockWithBiometrics,
    required this.onScanQrCamera,
    required this.onLoadQrFromFile,
    required this.onPair,
    required this.onApprove,
    required this.onReject,
    required this.onApproveRequest,
    required this.onRejectRequest,
    required this.onPrepareAirGapAccountExport,
    required this.onScanAirGapRequest,
    required this.onLoadAirGapRequest,
    required this.onSignAirGapRequest,
    required this.onClearAirGapRequest,
    required this.onDisconnect,
    required this.tonWaiting,
    required this.tonWallets,
    required this.bitcoinWaiting,
    required this.onOpenTon,
    required this.onOpenBitcoin,
    required this.onBack,
  });

  /// Read by the confirmation sheet for the operation's live progress.
  final WalletFlowController controller;
  final WalletConnectService walletConnect;
  final List<WalletConnectSession> sessions;
  final WalletConnectSessionProposal? pendingProposal;
  final WalletConnectRequest? pendingRequest;
  final WalletConnectTransactionPreview? pendingRequestPreview;
  final String? pendingRequestPreviewError;
  final bool isPendingRequestPreviewLoading;
  final String? airGapAccountExportPayload;
  final EthSignRequest? airGapRequest;
  final Eip4527TransactionPreview? airGapRequestPreview;

  /// The loaded `personal_sign` request's message; null for a transaction.
  final Eip4527MessagePreview? airGapMessagePreview;

  /// The loaded EIP-712 request's preview; null for other requests.
  final Eip712Preview? airGapTypedDataPreview;

  /// When the loaded request was signed before (UTC), or null.
  final DateTime? airGapRequestSignedBefore;
  final String? airGapResponsePayload;
  final String? walletAddress;
  final bool isQrCameraAvailable;
  final bool isQrFileLoadAvailable;
  final bool canUnlockWithBiometrics;
  final Future<String?> Function({String title}) onScanQrCamera;
  final Future<String?> Function() onLoadQrFromFile;
  final Future<void> Function({required String uri}) onPair;
  final Future<void> Function() onApprove;
  final Future<void> Function() onReject;
  // Private-key operations: the credential is collected per-op in this widget
  // and threaded to the controller. Reject/clear stay auth-free. Both name the
  // request the card showed, so a late tap cannot act on the next one.
  final Future<void> Function({
    required WalletConnectRequest request,
    String? pin,
    bool useBiometrics,
  })
  onApproveRequest;
  final Future<void> Function({required WalletConnectRequest request})
  onRejectRequest;
  final Future<void> Function({String? pin, bool useBiometrics})
  onPrepareAirGapAccountExport;
  final Future<void> Function() onScanAirGapRequest;
  final Future<void> Function() onLoadAirGapRequest;
  final Future<void> Function({String? pin, bool useBiometrics})
  onSignAirGapRequest;
  final VoidCallback onClearAirGapRequest;
  final Future<void> Function(String topic) onDisconnect;

  /// TON and Bitcoin requests wait on their own pages; Связи counts them
  /// and opens those pages.
  final int tonWaiting;
  final Map<TonWalletAddress, List<WalletConnectPeer>> tonWallets;
  final int bitcoinWaiting;
  final void Function(TonWalletAddress? wallet) onOpenTon;
  final VoidCallback onOpenBitcoin;
  final VoidCallback onBack;

  @override
  State<_ConnectionsStage> createState() => _ConnectionsStageState();
}

class _ConnectionsStageState extends State<_ConnectionsStage> {
  final TextEditingController _uriController = TextEditingController();

  /// True from a tap on a request's Approve or Reject until it is answered (or
  /// its PIN sheet is dismissed): a second tap must not open a second sheet or
  /// reach the request queued behind it.
  bool _requestActionInFlight = false;

  Future<void> _actOnRequest(
    WalletConnectRequest request,
    Future<void> Function() action,
  ) async {
    if (_requestActionInFlight ||
        !widget.controller.isPendingRequest(request)) {
      return;
    }
    setState(() => _requestActionInFlight = true);
    try {
      await action();
    } finally {
      if (mounted) {
        setState(() => _requestActionInFlight = false);
      }
    }
  }

  @override
  void dispose() {
    _uriController.dispose();
    super.dispose();
  }

  Future<void> _pair() async {
    final uri = _uriController.text.trim();
    if (uri.isEmpty) {
      return;
    }
    await widget.onPair(uri: uri);
  }

  bool get _biometricsOffered => widget.canUnlockWithBiometrics;

  /// The network a `wallet_switchEthereumChain` request asks for, by name
  /// when the wallet carries it.
  String _switchTargetName(WalletConnectRequest request) {
    try {
      final chainId = const WalletConnectV2RequestCodec()
          .decodeSwitchEthereumChainId(request.params);
      for (final config in evmNetworkConfigs.values) {
        if (config.chainId == chainId) {
          return config.name;
        }
      }
      return 'eip155:$chainId';
    } on WalletConnectCodecException {
      return request.chainId;
    }
  }

  Future<void> _approveRequest(WalletConnectRequest request) =>
      _actOnRequest(request, () async {
        final l10n = AppLocalizations.of(context);
        const codec = WalletConnectV2RequestCodec();
        if (codec.isChainSwitchMethod(request.method)) {
          // Chain switching changes the dApp context only; it must not unlock
          // the vault or ask for a PIN. A failure shows in the error banner;
          // success would otherwise be silent, since the card just goes away.
          final network = _switchTargetName(request);
          await widget.onApproveRequest(request: request);
          if (!mounted || widget.controller.errorMessage != null) {
            return;
          }
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text(l10n.wcChainSwitched(network))),
          );
          return;
        }
        // Cancelling the sheet keeps the request shown; nothing was signed.
        await _confirmOperation(
          context,
          controller: widget.controller,
          reason: l10n.wcApproveNeedsKey,
          phoneVault: widget.controller.activePhoneVault,
          biometricsOffered: _biometricsOffered,
          run: (pin, useBiometrics) => widget.onApproveRequest(
            request: request,
            pin: pin,
            useBiometrics: useBiometrics,
          ),
          successBody: () => l10n.wcApproveSuccess,
        );
      });

  Future<void> _rejectRequest(WalletConnectRequest request) =>
      _actOnRequest(request, () => widget.onRejectRequest(request: request));

  /// Which AirGap step the user is on, derived from state that already exists:
  /// a returned signature means step 3, a scanned request means step 2, and
  /// otherwise the pairing QR is still the task.
  int _airGapStep() {
    if (widget.airGapResponsePayload != null) {
      return 3;
    }
    if (widget.airGapRequest != null) {
      return 2;
    }
    return 1;
  }

  Future<void> _prepareAirGapAccountExport() async {
    final l10n = AppLocalizations.of(context);
    await _confirmOperation(
      context,
      controller: widget.controller,
      reason: l10n.wcExportPinReason,
      phoneVault: widget.controller.activePhoneVault,
      biometricsOffered: _biometricsOffered,
      run: (pin, useBiometrics) => widget.onPrepareAirGapAccountExport(
        pin: pin,
        useBiometrics: useBiometrics,
      ),
      successBody: () => l10n.airgapExportSuccess,
    );
  }

  Future<void> _signAirGap() async {
    final l10n = AppLocalizations.of(context);
    await _confirmOperation(
      context,
      controller: widget.controller,
      reason: l10n.wcSignPinReason,
      phoneVault: widget.controller.activePhoneVault,
      biometricsOffered: _biometricsOffered,
      run: (pin, useBiometrics) =>
          widget.onSignAirGapRequest(pin: pin, useBiometrics: useBiometrics),
      successBody: () => l10n.airgapSignSuccess,
    );
  }

  Future<void> _fillFrom(
    TextEditingController controller,
    Future<String?> Function() source,
  ) async {
    final value = await source();
    if (value != null && mounted) {
      setState(() => controller.text = value);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final proposal = widget.pendingProposal;
    final request = widget.pendingRequest;
    final accountExport = widget.airGapAccountExportPayload;
    final airGapRequest = widget.airGapRequest;
    final airGapPreview = widget.airGapRequestPreview;
    final airGapMessage = widget.airGapMessagePreview;
    final airGapTypedData = widget.airGapTypedDataPreview;
    final airGapResponse = widget.airGapResponsePayload;
    final sessions = widget.sessions;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _SectionTitle(l10n.wcSectionTitle),
        const SizedBox(height: 12),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            _RelayStatus(service: widget.walletConnect),
            _StatusChip(label: l10n.wcActiveSessionsCount(sessions.length)),
          ],
        ),
        const SizedBox(height: 24),
        _SectionTitle(l10n.wcNewConnection),
        const SizedBox(height: 8),
        Text(l10n.wcPasteUri),
        const SizedBox(height: 12),
        TextField(
          controller: _uriController,
          decoration: const InputDecoration(
            labelText: 'wc: URI',
            border: OutlineInputBorder(),
          ),
        ),
        const SizedBox(height: 12),
        Wrap(
          spacing: 12,
          runSpacing: 8,
          children: [
            FilledButton.icon(
              onPressed: widget.walletConnect.isAvailable ? _pair : null,
              icon: const Icon(Icons.link),
              label: Text(l10n.wcPair),
            ),
            if (widget.isQrFileLoadAvailable)
              OutlinedButton.icon(
                onPressed: () =>
                    _fillFrom(_uriController, widget.onLoadQrFromFile),
                icon: const Icon(Icons.image_outlined),
                label: Text(l10n.wcLoadFromFile),
              ),
            if (widget.isQrCameraAvailable)
              OutlinedButton.icon(
                onPressed: () => _fillFrom(
                  _uriController,
                  () => widget.onScanQrCamera(title: 'wc: URI'),
                ),
                icon: const Icon(Icons.qr_code_scanner),
                label: Text(l10n.wcScanCamera),
              ),
          ],
        ),
        if (proposal != null) ...[
          const SizedBox(height: 24),
          _ProposalCard(
            proposal: proposal,
            onApprove: widget.walletAddress == null ? null : widget.onApprove,
            onReject: widget.onReject,
          ),
        ],
        if (request != null) ...[
          const SizedBox(height: 24),
          _RequestCard(
            // A new request gets a new card, so a tap that began on the
            // previous one is dropped instead of landing on this one.
            key: ValueKey<(String, int)>((request.topic, request.id)),
            request: request,
            preview: widget.pendingRequestPreview,
            previewError: widget.pendingRequestPreviewError,
            isPreviewLoading: widget.isPendingRequestPreviewLoading,
            isBusy: _requestActionInFlight,
            onApprove: () => _approveRequest(request),
            onReject: () => _rejectRequest(request),
          ),
        ],
        if (widget.tonWaiting > 0 || widget.bitcoinWaiting > 0) ...[
          const SizedBox(height: 24),
          _SectionTitle(l10n.wcOtherNetworks),
          if (widget.tonWaiting > 0)
            _TonWaitingTiles(
              total: widget.tonWaiting,
              wallets: widget.tonWallets,
              onOpen: widget.onOpenTon,
            ),
          if (widget.bitcoinWaiting > 0)
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.hub_outlined),
              title: const Text('Bitcoin'),
              subtitle: Text(l10n.wcWaitingCount(widget.bitcoinWaiting)),
              trailing: const Icon(Icons.chevron_right),
              onTap: widget.onOpenBitcoin,
            ),
        ],
        const SizedBox(height: 24),
        _SectionTitle(l10n.wcActiveSessions),
        const SizedBox(height: 12),
        if (sessions.isEmpty)
          Text(
            l10n.wcNoSessions,
            style: theme.textTheme.bodyMedium?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          )
        else
          ...sessions.map(
            (session) => Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: _SessionCard(
                session: session,
                onDisconnect: () => widget.onDisconnect(session.topic),
              ),
            ),
          ),
        const SizedBox(height: 24),
        _SectionTitle(l10n.airgapTitle),
        const SizedBox(height: 8),
        Text(l10n.airgapIntro),
        const SizedBox(height: 12),
        _AirGapProgress(currentStep: _airGapStep()),
        const SizedBox(height: 12),
        _AirGapStepCard(
          title: l10n.airgapStep1Title,
          stepNumber: 1,
          description: l10n.airgapStep1Body,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              FilledButton.icon(
                onPressed: _prepareAirGapAccountExport,
                icon: const Icon(Icons.qr_code_2),
                label: Text(
                  accountExport == null
                      ? l10n.airgapShowAccountQr
                      : l10n.airgapRefreshAccountQr,
                ),
              ),
              if (accountExport != null) ...[
                const SizedBox(height: 12),
                _UrQrDisplay(
                  payload: accountExport,
                  semanticsLabel: l10n.airgapAccountQr,
                ),
              ],
            ],
          ),
        ),
        const SizedBox(height: 12),
        _AirGapStepCard(
          title: l10n.airgapStep2Title,
          stepNumber: 2,
          description: l10n.airgapStep2Body,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Wrap(
                spacing: 12,
                runSpacing: 8,
                children: [
                  if (widget.isQrCameraAvailable)
                    FilledButton.icon(
                      onPressed: widget.onScanAirGapRequest,
                      icon: const Icon(Icons.qr_code_scanner),
                      label: Text(l10n.airgapScanRequest),
                    ),
                  if (widget.isQrFileLoadAvailable)
                    OutlinedButton.icon(
                      onPressed: widget.onLoadAirGapRequest,
                      icon: const Icon(Icons.image_outlined),
                      label: Text(l10n.airgapLoadQrFile),
                    ),
                ],
              ),
              if (airGapRequest != null &&
                  (airGapPreview != null ||
                      airGapMessage != null ||
                      airGapTypedData != null)) ...[
                if (widget.airGapRequestSignedBefore case final DateTime at)
                  Padding(
                    padding: const EdgeInsets.only(top: 16),
                    child: Text(
                      l10n.airgapAlreadySigned(_localDateTime(context, at)),
                      style: TextStyle(color: theme.colorScheme.error),
                    ),
                  ),
                const SizedBox(height: 16),
                if (airGapPreview != null)
                  _AirGapTransactionPreviewCard(
                    request: airGapRequest,
                    preview: airGapPreview,
                  )
                else if (airGapMessage != null)
                  _AirGapMessagePreviewCard(
                    request: airGapRequest,
                    preview: airGapMessage,
                  )
                else if (airGapTypedData != null)
                  _AirGapTypedDataPreviewCard(
                    request: airGapRequest,
                    preview: airGapTypedData,
                  ),
                const SizedBox(height: 12),
                FilledButton.icon(
                  onPressed: _signAirGap,
                  icon: const Icon(Icons.draw),
                  label: Text(
                    airGapPreview != null
                        ? l10n.airgapSignTransaction
                        : airGapTypedData != null
                        ? l10n.airgapSignTypedData
                        : l10n.airgapSignMessage,
                  ),
                ),
              ],
            ],
          ),
        ),
        if (airGapResponse != null) ...[
          const SizedBox(height: 12),
          _AirGapStepCard(
            title: l10n.airgapStep3Title,
            stepNumber: 3,
            description: l10n.airgapStep3Body,
            child: _UrQrDisplay(
              payload: airGapResponse,
              semanticsLabel: l10n.airgapSignatureQr,
            ),
          ),
          const SizedBox(height: 8),
          OutlinedButton.icon(
            onPressed: widget.onClearAirGapRequest,
            icon: const Icon(Icons.clear),
            label: Text(l10n.airgapNewTransaction),
          ),
        ],
        const SizedBox(height: 24),
        OutlinedButton.icon(
          onPressed: widget.onBack,
          icon: const Icon(Icons.arrow_back),
          label: Text(l10n.wcBackToWallet),
        ),
      ],
    );
  }
}

class _AirGapStepCard extends StatelessWidget {
  const _AirGapStepCard({
    required this.title,
    required this.stepNumber,
    required this.description,
    required this.child,
  });

  final String title;
  final int stepNumber;
  final String description;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: colors.surfaceContainerLow,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: colors.outlineVariant),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Container(
                width: 24,
                height: 24,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: context.nocturne.accent800,
                  shape: BoxShape.circle,
                ),
                child: Text(
                  '$stepNumber',
                  style: TextStyle(
                    fontFamily: NocturneType.family,
                    fontSize: 12,
                    fontWeight: NocturneType.semibold,
                    color: context.nocturne.accent100,
                  ),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  title,
                  style: Theme.of(context).textTheme.titleMedium,
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(description),
          const SizedBox(height: 12),
          child,
        ],
      ),
    );
  }
}

class _AirGapTransactionPreviewCard extends StatelessWidget {
  const _AirGapTransactionPreviewCard({
    required this.request,
    required this.preview,
  });

  final EthSignRequest request;
  final Eip4527TransactionPreview preview;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    // loadAirGapRequest has already checked the transaction's chain.
    final symbol = evmNetworkConfigs.values
        .firstWhere((config) => config.chainId == preview.chainId)
        .nativeSymbol;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _SectionTitle(l10n.previewTitle),
        const SizedBox(height: 8),
        _SummaryTile(label: l10n.detailsNetwork, value: preview.networkLabel),
        _SummaryTile(
          label: l10n.previewType,
          value: preview.transactionTypeLabel,
        ),
        _SummaryTile(
          label: l10n.previewFrom,
          value: request.addressHex ?? request.derivationPath.toPathString(),
          copyable: request.addressHex != null,
        ),
        _SummaryTile(
          label: l10n.previewTo,
          value: preview.toAddress ?? l10n.previewContractCreation,
          copyable: preview.toAddress != null,
        ),
        _SummaryTile(
          label: l10n.previewAmount,
          value: '${preview.valueEth} $symbol',
        ),
        _SummaryTile(label: l10n.previewNonce, value: preview.nonce.toString()),
        _SummaryTile(
          label: l10n.previewGasLimit,
          value: preview.gasLimit.toString(),
        ),
        _SummaryTile(
          label: l10n.wcMaxFee,
          value: '${preview.maximumFeeEth} $symbol',
        ),
        _SummaryTile(
          label: l10n.wcContractData,
          value: preview.dataLength == 0
              ? l10n.previewNone
              : l10n.previewContractDataValue(
                  preview.dataLength,
                  preview.selector ?? l10n.wcSelectorNone,
                ),
        ),
        if (preview.erc20Call case final Erc20Call call)
          for (final (label, value) in _erc20Lines(l10n, call))
            _SummaryTile(
              label: label,
              value: value,
              copyable: value == call.counterparty,
            ),
        if (request.origin != null)
          _SummaryTile(label: l10n.previewSource, value: request.origin!),
      ],
    );
  }
}

/// A `personal_sign` request from MetaMask: the message comes first and in
/// full, since it is all the user signs; bytes that are not readable text are
/// shown as hex under a warning.
class _AirGapMessagePreviewCard extends StatelessWidget {
  const _AirGapMessagePreviewCard({
    required this.request,
    required this.preview,
  });

  final EthSignRequest request;
  final Eip4527MessagePreview preview;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _SectionTitle(l10n.airgapMessageTitle),
        const SizedBox(height: 8),
        Container(
          width: double.infinity,
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            color: theme.colorScheme.surfaceContainerHigh,
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: theme.colorScheme.primary, width: 2),
          ),
          child: SelectableText(
            preview.text ?? preview.hex,
            style: preview.isText
                ? theme.textTheme.titleMedium
                : theme.textTheme.bodyMedium?.copyWith(fontFamily: 'monospace'),
          ),
        ),
        if (!preview.isText) ...[
          const SizedBox(height: 8),
          Text(
            l10n.airgapMessageNotText,
            style: TextStyle(color: theme.colorScheme.error),
          ),
        ],
        const SizedBox(height: 8),
        _SummaryTile(
          label: l10n.airgapMessageSize,
          value: l10n.airgapMessageBytes(preview.bytes.length),
        ),
        _SummaryTile(
          label: l10n.previewFrom,
          value: request.addressHex ?? request.derivationPath.toPathString(),
          copyable: request.addressHex != null,
        ),
        if (request.origin != null)
          _SummaryTile(label: l10n.previewSource, value: request.origin!),
      ],
    );
  }
}

/// An EIP-712 request from MetaMask, read by the preview WalletConnect uses.
/// The request envelope may name no chain, so the domain's own network is
/// shown rather than compared.
class _AirGapTypedDataPreviewCard extends StatelessWidget {
  const _AirGapTypedDataPreviewCard({
    required this.request,
    required this.preview,
  });

  final EthSignRequest request;
  final Eip712Preview preview;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _SectionTitle(l10n.airgapTypedDataTitle),
        const SizedBox(height: 8),
        _TypedDataPreview(preview: preview),
        const SizedBox(height: 8),
        _SummaryTile(
          label: l10n.previewFrom,
          value: request.addressHex ?? request.derivationPath.toPathString(),
          copyable: request.addressHex != null,
        ),
        if (request.origin != null)
          _SummaryTile(label: l10n.previewSource, value: request.origin!),
      ],
    );
  }
}

/// One EIP-712 preview for WalletConnect and AirGap: a spending permission
/// first and loudly, then who asks, on which network, and every field.
class _TypedDataPreview extends StatelessWidget {
  const _TypedDataPreview({required this.preview, this.requestChainId});

  final Eip712Preview preview;

  /// The chain the request came on; null when the request names none.
  final int? requestChainId;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    String line(String label, String value) =>
        l10n.labelValueLine(label, value);
    final chainId = preview.chainId;
    final requestChain = requestChainId;
    final otherChain =
        requestChain != null && chainId != null && chainId != requestChain;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (preview.grantsSpending)
          Container(
            width: double.infinity,
            margin: const EdgeInsets.only(bottom: 8),
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: theme.colorScheme.errorContainer,
              borderRadius: BorderRadius.circular(12),
            ),
            child: DefaultTextStyle.merge(
              style: TextStyle(color: theme.colorScheme.onErrorContainer),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    l10n.typedSpendingWarning,
                    style: const TextStyle(fontWeight: FontWeight.w700),
                  ),
                  const SizedBox(height: 6),
                  Text(line(l10n.previewTokenSpender, preview.spender!)),
                  for (final allowance in preview.allowances) ...[
                    if (allowance.token case final String token)
                      Text(line(l10n.typedToken, token)),
                    Text(
                      line(
                        l10n.previewTokenAmount,
                        allowance.unlimited
                            ? l10n.previewTokenAmountUnlimited
                            : l10n.previewTokenAmountRaw('${allowance.amount}'),
                      ),
                    ),
                  ],
                  for (final deadline in preview.deadlines)
                    Text(
                      line(
                        '${l10n.typedValidUntil} (${deadline.path})',
                        Eip712Preview.formatUnixSeconds(deadline.seconds) ??
                            l10n.typedNoDate,
                      ),
                    ),
                ],
              ),
            ),
          ),
        Text(line(l10n.typedType, preview.primaryType)),
        if (preview.appName case final String name)
          Text(
            line(
              l10n.typedApp,
              <String?>[name, preview.appVersion].whereType<String>().join(' '),
            ),
          ),
        Text(
          line(
            l10n.detailsNetwork,
            chainId == null ? l10n.typedNetworkMissing : _chainName(chainId),
          ),
        ),
        if (preview.verifyingContract case final String contract)
          Text(line(l10n.typedContract, contract)),
        if (otherChain) ...[
          const SizedBox(height: 4),
          Text(
            l10n.typedOtherChain(_chainName(chainId), _chainName(requestChain)),
            style: TextStyle(color: theme.colorScheme.error),
          ),
        ],
        const SizedBox(height: 8),
        Text(l10n.typedFields, style: theme.textTheme.labelMedium),
        for (final field in preview.fields)
          SelectableText(
            line(field.path, field.value),
            style: theme.textTheme.bodySmall,
          ),
      ],
    );
  }
}

/// A chain's network name, or `chainId N` for one the wallet does not know.
String _chainName(int chainId) {
  for (final config in evmNetworkConfigs.values) {
    if (config.chainId == chainId) {
      return config.name;
    }
  }
  return 'chainId $chainId';
}

/// [utc] in the device's time zone, worded by the active locale.
String _localDateTime(BuildContext context, DateTime utc) {
  final local = utc.toLocal();
  final words = MaterialLocalizations.of(context);
  return '${words.formatMediumDate(local)}, '
      '${words.formatTimeOfDay(TimeOfDay.fromDateTime(local), alwaysUse24HourFormat: true)}';
}

/// What an ERC-20 call does, as the label/value pairs both transaction
/// previews show: the action, who receives or may spend, and how much.
List<(String, String)> _erc20Lines(AppLocalizations l10n, Erc20Call call) {
  final isTransfer = call.kind == Erc20CallKind.transfer;
  return <(String, String)>[
    (
      l10n.previewTokenCall,
      isTransfer ? l10n.previewTokenTransfer : l10n.previewTokenApprove,
    ),
    (
      isTransfer ? l10n.previewTokenRecipient : l10n.previewTokenSpender,
      call.counterparty,
    ),
    (
      l10n.previewTokenAmount,
      call.isUnlimited
          ? l10n.previewTokenAmountUnlimited
          : l10n.previewTokenAmountRaw(call.amount.toString()),
    ),
  ];
}

/// Static QR for small URs and a looping animated fountain sequence for larger
/// ones. QR contents are uppercased to use compact alphanumeric mode; BC-UR is
/// case-insensitive and camera intake normalizes it back to lowercase.
class _UrQrDisplay extends StatefulWidget {
  const _UrQrDisplay({required this.payload, required this.semanticsLabel});

  final String payload;
  final String semanticsLabel;

  @override
  State<_UrQrDisplay> createState() => _UrQrDisplayState();
}

class _UrQrDisplayState extends State<_UrQrDisplay> {
  Timer? _timer;
  late List<String> _frames;
  var _index = 0;

  @override
  void initState() {
    super.initState();
    _configure();
  }

  @override
  void didUpdateWidget(covariant _UrQrDisplay oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.payload != widget.payload) {
      _configure();
    }
  }

  void _configure() {
    _timer?.cancel();
    _frames = const UrQrEncoder().encode(widget.payload);
    _index = 0;
    if (_frames.length > 1) {
      _timer = Timer.periodic(const Duration(milliseconds: 350), (_) {
        if (mounted) {
          setState(() => _index = (_index + 1) % _frames.length);
        }
      });
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return Semantics(
      label: widget.semanticsLabel,
      image: true,
      child: Column(
        children: [
          Center(
            child: Container(
              color: Colors.white,
              padding: const EdgeInsets.all(12),
              child: SizedBox.square(
                dimension: 280,
                child: CustomPaint(
                  painter: _QrPainter(_qrModules(_frames[_index])),
                ),
              ),
            ),
          ),
          const SizedBox(height: 8),
          Text(
            _frames.length == 1
                ? l10n.qrSingleFrame
                : l10n.qrFrameProgress(_index + 1, _frames.length),
            textAlign: TextAlign.center,
          ),
        ],
      ),
    );
  }

  List<List<bool>> _qrModules(String frame) {
    final qr = Encoder.encode(frame.toUpperCase(), ErrorCorrectionLevel.m);
    final matrix = qr.matrix!;
    return List<List<bool>>.generate(
      matrix.height,
      (y) => List<bool>.generate(matrix.width, (x) => matrix.get(x, y) == 1),
    );
  }
}

class _QrPainter extends CustomPainter {
  const _QrPainter(this.modules);

  final List<List<bool>> modules;

  @override
  void paint(Canvas canvas, Size size) {
    final dimension = modules.length;
    const quietZone = 4;
    final moduleSize = size.shortestSide / (dimension + quietZone * 2);
    final paint = Paint()..color = Colors.black;
    for (var y = 0; y < dimension; y++) {
      for (var x = 0; x < dimension; x++) {
        if (modules[y][x]) {
          canvas.drawRect(
            Rect.fromLTWH(
              (x + quietZone) * moduleSize,
              (y + quietZone) * moduleSize,
              moduleSize + 0.05,
              moduleSize + 0.05,
            ),
            paint,
          );
        }
      }
    }
  }

  @override
  bool shouldRepaint(covariant _QrPainter oldDelegate) =>
      oldDelegate.modules != modules;
}

class _ProposalCard extends StatelessWidget {
  const _ProposalCard({
    required this.proposal,
    required this.onApprove,
    required this.onReject,
  });

  final WalletConnectSessionProposal proposal;
  final Future<void> Function()? onApprove;
  final Future<void> Function() onReject;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: theme.colorScheme.primaryContainer,
        borderRadius: BorderRadius.circular(16),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            l10n.wcConnectionRequest,
            style: theme.textTheme.titleMedium?.copyWith(
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 8),
          Text(proposal.peer.name, style: theme.textTheme.bodyLarge),
          if (proposal.peer.url.isNotEmpty)
            Text(
              proposal.peer.url,
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          const SizedBox(height: 8),
          Text(l10n.wcChains(proposal.requiredChains.join(', '))),
          Text(l10n.wcMethods(proposal.requiredMethods.join(', '))),
          const SizedBox(height: 12),
          Wrap(
            spacing: 12,
            runSpacing: 8,
            children: [
              FilledButton(onPressed: onApprove, child: Text(l10n.wcApprove)),
              OutlinedButton(onPressed: onReject, child: Text(l10n.wcReject)),
            ],
          ),
        ],
      ),
    );
  }
}

class _RequestCard extends StatelessWidget {
  const _RequestCard({
    super.key,
    required this.request,
    required this.preview,
    required this.previewError,
    required this.isPreviewLoading,
    required this.isBusy,
    required this.onApprove,
    required this.onReject,
  });

  final WalletConnectRequest request;
  final WalletConnectTransactionPreview? preview;
  final String? previewError;
  final bool isPreviewLoading;

  /// The request is being answered: both buttons are off until it is done.
  final bool isBusy;
  final Future<void> Function() onApprove;
  final Future<void> Function() onReject;

  /// Best-effort decoded text for `personal_sign` / `eth_sign`; null otherwise.
  String? _messageText() {
    const codec = WalletConnectV2RequestCodec();
    if (!codec.isMessageSignMethod(request.method)) {
      return null;
    }
    try {
      return codec
          .decodeMessageRequest(request.method, request.params)
          .displayText;
    } catch (_) {
      return null;
    }
  }

  /// The EIP-712 preview of a typed-data request: null for other methods, a
  /// record without a preview when the data cannot be read.
  ({Eip712Preview? preview})? _typedData() {
    const codec = WalletConnectV2RequestCodec();
    if (!codec.isTypedDataMethod(request.method)) {
      return null;
    }
    try {
      return (
        preview: Eip712Preview.parse(
          codec.decodeTypedDataRequest(request.params).typedData,
        ),
      );
    } catch (_) {
      return (preview: null);
    }
  }

  String? _chainSwitchTarget(AppLocalizations l10n) {
    const codec = WalletConnectV2RequestCodec();
    if (!codec.isChainSwitchMethod(request.method)) {
      return null;
    }
    try {
      final chainId = codec.decodeSwitchEthereumChainId(request.params);
      return chainId == 11155111
          ? 'Sepolia (eip155:11155111)'
          : chainId == 1
          ? 'Ethereum Mainnet (eip155:1)'
          : 'eip155:$chainId';
    } catch (_) {
      return l10n.wcInvalidChain;
    }
  }

  /// Human name of the chain the request targets; falls back to the numeric id
  /// for a chain the wallet does not carry a config for.
  /// Chain ids arrive CAIP-2 style ("eip155:11155111") or bare ("11155111").
  int? _numericChainId(String chainId) {
    final tail = chainId.contains(':') ? chainId.split(':').last : chainId;
    return int.tryParse(tail.trim());
  }

  EvmNetworkConfig? _configForChain(String chainId) {
    final numeric = _numericChainId(chainId);
    if (numeric == null) {
      return null;
    }
    for (final config in evmNetworkConfigs.values) {
      if (config.chainId == numeric) {
        return config;
      }
    }
    return null;
  }

  String _networkName(String chainId) =>
      _configForChain(chainId)?.name ?? chainId;

  String _nativeSymbol(String chainId) =>
      _configForChain(chainId)?.nativeSymbol ?? '';

  /// Wei arrives as a hex or decimal string depending on the dApp.
  BigInt _parseWei(String raw) {
    final trimmed = raw.trim();
    if (trimmed.startsWith('0x') || trimmed.startsWith('0X')) {
      return BigInt.tryParse(trimmed.substring(2), radix: 16) ?? BigInt.zero;
    }
    return BigInt.tryParse(trimmed) ?? BigInt.zero;
  }

  String _shortAddress(String address) {
    if (address.length <= 14) {
      return address;
    }
    return '${address.substring(0, 8)}…${address.substring(address.length - 6)}';
  }

  /// One line saying what the dApp is asking for, in the user's terms.
  String _requestSummary(AppLocalizations l10n) {
    const codec = WalletConnectV2RequestCodec();
    if (codec.isTransactionMethod(request.method)) {
      return l10n.wcAskSignTransfer;
    }
    if (codec.isMessageSignMethod(request.method)) {
      return l10n.wcAskSignMessage;
    }
    if (codec.isTypedDataMethod(request.method)) {
      return l10n.wcAskSignTypedData;
    }
    return l10n.wcAskConfirm;
  }

  String _formatUnits(BigInt value, int decimals) {
    final negative = value.isNegative;
    final digits = value.abs().toString().padLeft(decimals + 1, '0');
    final whole = digits.substring(0, digits.length - decimals);
    final fraction = digits
        .substring(digits.length - decimals)
        .replaceFirst(RegExp(r'0+$'), '');
    final rendered = fraction.isEmpty ? whole : '$whole.$fraction';
    return negative ? '-$rendered' : rendered;
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final tx = request.params.isNotEmpty && request.params.first is Map
        ? (request.params.first! as Map).cast<String, Object?>()
        : const <String, Object?>{};
    final to = tx['to']?.toString();
    final value = tx['value']?.toString();
    final message = _messageText();
    final typedData = _typedData();
    final requestChainId = int.tryParse(request.chainId.split(':').last);
    // What cannot be shown, or what names another chain, is not signed.
    final typedDataBlocked =
        typedData != null &&
        (typedData.preview == null ||
            (requestChainId != null &&
                !typedData.preview!.isForChain(requestChainId)));
    final chainSwitchTarget = _chainSwitchTarget(l10n);
    const codec = WalletConnectV2RequestCodec();
    final isTransaction = codec.isTransactionMethod(request.method);
    final canApproveTransaction =
        !isTransaction ||
        (!isPreviewLoading && previewError == null && preview != null);

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: theme.colorScheme.tertiaryContainer,
        borderRadius: BorderRadius.circular(16),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            chainSwitchTarget == null
                ? l10n.wcSignRequest
                : l10n.wcChainSwitchRequest,
            style: theme.textTheme.titleMedium?.copyWith(
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 8),
          // Plain language: what is being asked, in units a person reads. The
          // raw method name, the numeric chain id and the wei value are
          // developer detail and stay out of the request card.
          Text(_requestSummary(l10n), style: theme.textTheme.bodyMedium),
          Text(
            l10n.wcNetworkLine(_networkName(request.chainId)),
            style: theme.textTheme.bodySmall,
          ),
          if (chainSwitchTarget != null)
            Text(l10n.wcSwitchTo(_networkName(chainSwitchTarget))),
          if (to != null) ...[
            const SizedBox(height: 4),
            Text('${l10n.wcRecipient}: ${_shortAddress(to)}'),
          ],
          if (value != null && isTransaction) ...[
            const SizedBox(height: 4),
            Text(
              l10n.wcAmountLine(
                _formatUnits(_parseWei(value), 18),
                _nativeSymbol(request.chainId),
              ),
              style: theme.textTheme.titleMedium,
            ),
          ],
          if (message != null) ...[
            const SizedBox(height: 4),
            Text(l10n.wcMessageLine(message)),
          ],
          if (typedData != null) ...[
            const SizedBox(height: 8),
            if (typedData.preview case final Eip712Preview preview)
              _TypedDataPreview(
                preview: preview,
                requestChainId: requestChainId,
              )
            else
              Text(
                l10n.typedUnreadable,
                style: TextStyle(color: theme.colorScheme.error),
              ),
          ],
          if (isPreviewLoading) ...[
            const SizedBox(height: 8),
            Row(
              children: [
                const SizedBox.square(
                  dimension: 16,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
                const SizedBox(width: 8),
                Expanded(child: Text(l10n.wcSimulating)),
              ],
            ),
          ],
          if (previewError != null) ...[
            const SizedBox(height: 8),
            Text(
              l10n.wcSigningBlocked(previewError!),
              style: TextStyle(color: theme.colorScheme.error),
            ),
          ],
          if (preview case final WalletConnectTransactionPreview safe) ...[
            // The request's network, not the dashboard selector, defines the
            // native unit for this WalletConnect operation.
            const SizedBox(height: 8),
            Text(
              safe.isContractCall
                  ? l10n.wcTypeContractCall
                  : l10n.wcTypePlainTransfer,
              style: const TextStyle(fontWeight: FontWeight.w600),
            ),
            Text(l10n.wcDestination(safe.toAddress)),
            Text(
              l10n.wcAmountLine(
                _formatUnits(safe.valueWei, 18),
                evmNetworkConfigs[safe.network]!.nativeSymbol,
              ),
            ),
            if (safe.isContractCall)
              Text(
                l10n.wcCalldataLine(
                  safe.data.length,
                  safe.calldataSelector ?? l10n.wcSelectorNone,
                ),
              ),
            if (safe.erc20Call case final Erc20Call call)
              for (final (label, value) in _erc20Lines(l10n, call))
                Text(l10n.labelValueLine(label, value)),
            Text(
              safe.gasWasEstimated
                  ? l10n.wcGasLimitEstimated('${safe.gasLimit}')
                  : l10n.wcGasLimitFromDapp('${safe.gasLimit}'),
            ),
            Text(
              l10n.wcGasPriceLine(
                _formatUnits(safe.maxFeePerGasWei, 9),
                _formatUnits(safe.maxPriorityFeePerGasWei, 9),
              ),
            ),
            Text(
              l10n.wcMaxFeeLine(
                _formatUnits(safe.maximumNetworkFeeWei, 18),
                evmNetworkConfigs[safe.network]!.nativeSymbol,
              ),
            ),
            Text(
              safe.wasSimulated
                  ? l10n.wcPreflightOk(safe.providerLabel)
                  : l10n.wcPreflightOffline,
            ),
          ],
          const SizedBox(height: 12),
          Wrap(
            spacing: 12,
            runSpacing: 8,
            children: [
              FilledButton(
                onPressed: canApproveTransaction && !typedDataBlocked && !isBusy
                    ? onApprove
                    : null,
                child: Text(
                  const WalletConnectV2RequestCodec().isChainSwitchMethod(
                        request.method,
                      )
                      ? l10n.wcSwitchNetwork
                      : l10n.wcApproveAndSign,
                ),
              ),
              OutlinedButton(
                onPressed: isBusy ? null : onReject,
                child: Text(l10n.wcRejectRequest),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _SessionCard extends StatelessWidget {
  const _SessionCard({required this.session, required this.onDisconnect});

  final WalletConnectSession session;
  final VoidCallback onDisconnect;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(16),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            session.peer.name,
            style: theme.textTheme.titleMedium?.copyWith(
              fontWeight: FontWeight.w600,
            ),
          ),
          if (session.peer.url.isNotEmpty)
            Text(
              session.peer.url,
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          const SizedBox(height: 6),
          Text(l10n.wcChains(session.chains.join(', '))),
          Text(l10n.wcAccounts(session.accounts.join(', '))),
          const SizedBox(height: 4),
          Text(
            l10n.wcConnectedAt(session.connectedAtUtc.toIso8601String()),
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 8),
          OutlinedButton.icon(
            onPressed: onDisconnect,
            icon: const Icon(Icons.link_off),
            label: Text(l10n.wcDisconnect),
          ),
        ],
      ),
    );
  }
}

/// Three-segment progress for the AirGap flow, so the user can see where they
/// are in a process that spans two devices.
class _AirGapProgress extends StatelessWidget {
  const _AirGapProgress({required this.currentStep});

  final int currentStep;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        for (var step = 1; step <= 3; step++)
          Expanded(
            child: Padding(
              padding: const EdgeInsets.only(right: 6),
              child: Container(
                height: 3,
                decoration: BoxDecoration(
                  color: step <= currentStep
                      ? context.nocturne.accent
                      : context.nocturne.neutral800,
                  borderRadius: NocturneRadius.smAll,
                ),
              ),
            ),
          ),
      ],
    );
  }
}

/// Whether WalletConnect can be used right now: the state of its relay link,
/// with a retry when the link is down.
class _RelayStatus extends StatelessWidget {
  const _RelayStatus({required this.service});

  final WalletConnectService service;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    if (!service.isAvailable) return _StatusChip(label: l10n.wcNotConfigured);
    return StreamBuilder<WalletConnectRelayState>(
      stream: service.relayStateChanges,
      builder: (context, _) {
        final state = service.relayState;
        return Wrap(
          spacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            _StatusChip(
              label: switch (state) {
                WalletConnectRelayState.connecting => l10n.wcConnecting,
                WalletConnectRelayState.ready => l10n.wcAvailable,
                WalletConnectRelayState.offline => l10n.wcOffline,
              },
            ),
            if (state == WalletConnectRelayState.offline)
              TextButton.icon(
                onPressed: () => unawaited(service.reconnect()),
                icon: const Icon(Icons.refresh),
                label: Text(l10n.wcReconnect),
              ),
          ],
        );
      },
    );
  }
}
