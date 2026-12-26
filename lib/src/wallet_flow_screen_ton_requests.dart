part of 'wallet_flow_screen.dart';

class _TonQr extends StatelessWidget {
  const _TonQr({required this.value, required this.label});

  final String value;
  final String label;

  @override
  Widget build(BuildContext context) {
    // TON addresses and Keeper links are case-sensitive.
    final matrix = Encoder.encode(value, ErrorCorrectionLevel.m).matrix!;
    return Center(
      child: Semantics(
        image: true,
        label: label,
        child: Container(
          color: Colors.white,
          padding: const EdgeInsets.all(16),
          child: SizedBox.square(
            dimension: 200,
            child: CustomPaint(
              painter: _QrPainter([
                for (var y = 0; y < matrix.height; y++)
                  [
                    for (var x = 0; x < matrix.width; x++)
                      matrix.get(x, y) == 1,
                  ],
              ]),
            ),
          ),
        ),
      ),
    );
  }
}

Future<T?> _showTonAuthorization<T>(
  BuildContext context, {
  required TonWalletController wallet,
  required TonWalletSelection selection,
  required TonAccount account,
  required String title,
  required String approveLabel,
  required List<Widget> details,
  required Future<T> Function(TonHashSigner) approve,
  bool needsSignature = true,
}) => showModalBottomSheet<T>(
  context: context,
  isScrollControlled: true,
  enableDrag: false,
  isDismissible: false,
  backgroundColor: context.nocturne.surface,
  builder: (_) => _TonAuthorizationSheet<T>(
    wallet: wallet,
    selection: selection,
    account: account,
    title: title,
    approveLabel: approveLabel,
    details: details,
    approve: approve,
    needsSignature: needsSignature,
  ),
);

class _TonAuthorizationSheet<T> extends StatefulWidget {
  const _TonAuthorizationSheet({
    required this.wallet,
    required this.selection,
    required this.account,
    required this.title,
    required this.approveLabel,
    required this.details,
    required this.approve,
    required this.needsSignature,
  });

  final TonWalletController wallet;
  final TonWalletSelection selection;
  final TonAccount account;
  final String title;
  final String approveLabel;
  final List<Widget> details;
  final Future<T> Function(TonHashSigner) approve;
  final bool needsSignature;

  @override
  State<_TonAuthorizationSheet<T>> createState() =>
      _TonAuthorizationSheetState<T>();
}

class _TonAuthorizationSheetState<T> extends State<_TonAuthorizationSheet<T>> {
  final _pin = TextEditingController();
  bool _busy = false;
  bool _waitingCard = false;
  Object? _error;

  @override
  void dispose() {
    _pin.dispose();
    super.dispose();
  }

  Future<void> _approve(String? pin) async {
    if (_busy) return;
    setState(() {
      _error = null;
      _busy = true;
    });
    try {
      final result = await widget.approve(
        widget.wallet.signerFor(
          widget.selection,
          widget.account,
          pin: pin,
          onCardPrompt: (waiting) {
            if (mounted) setState(() => _waitingCard = waiting);
          },
        ),
      );
      if (mounted) Navigator.of(context).pop(result);
    } catch (error) {
      if (mounted) setState(() => _error = error);
    } finally {
      if (mounted) {
        _pin.clear();
        setState(() => _busy = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return _TonSheet(
      title: widget.title,
      busy: _busy,
      children: [
        Text(_tonNetworkLabel(l10n, widget.account.network)),
        SelectableText(widget.account.address),
        ...widget.details,
        if (_error case final Object error)
          _ErrorBanner(message: _tonError(l10n, error)),
        if (_busy) const LinearProgressIndicator(),
        if (_waitingCard) ...[
          Text(l10n.tonTapCard),
          TextButton(
            onPressed: widget.wallet.cancelCardOperation,
            child: Text(l10n.busyCancelNfc),
          ),
        ],
        if (!_busy) ...[
          if (widget.needsSignature)
            _TonPinEntry(
              controller: _pin,
              vault: widget.wallet.pinVaultFor(widget.selection),
              approveLabel: widget.approveLabel,
              onPin: _approve,
            )
          else
            FilledButton(
              onPressed: () => _approve(''),
              child: Text(widget.approveLabel),
            ),
          if (widget.needsSignature &&
              widget.selection.card == null &&
              widget.wallet.biometricsEnabled)
            OutlinedButton(
              onPressed: () => _approve(null),
              child: Text(l10n.unlockWithBiometrics),
            ),
        ],
      ],
    );
  }
}

List<Widget> _tonRequestMessages(
  AppLocalizations l10n,
  TonWalletRequest request,
) => [
  for (final message in request.messages) ...[
    const Divider(),
    Text(l10n.transferRecipient),
    SelectableText(request.account.network.friendly(message.destination)),
    Text(l10n.wcAmountLine(formatGram(message.amount), 'GRAM')),
    Text(message.bounce ? l10n.tonBounceOn : l10n.tonBounceOff),
    if (!message.paysGasSeparately) Text(l10n.tonGasFromAmount),
    if (message.comment case final String comment)
      SelectableText(comment)
    else if (message.jetton case final jetton?) ...[
      Text(l10n.tonJettonRecipient),
      SelectableText(request.account.network.friendly(jetton.destination)),
      Text('${jetton.amount} ${l10n.tonJettonSmallestUnits}'),
      Text(
        '${l10n.tonForwardAmount} · ${formatGram(jetton.forwardTonAmount)} GRAM',
      ),
      if (jetton.responseDestination case final address?) ...[
        Text(l10n.tonExcessRecipient),
        SelectableText(request.account.network.friendly(address)),
      ],
    ] else if (message.hasBody)
      Text(l10n.tonUnknownBody),
    if (message.bodyHash case final String hash)
      ExpansionTile(
        title: Text(l10n.tonMessageBody),
        children: [
          SelectableText(hash),
          SelectableText(message.message.body.toBase64()),
        ],
      ),
    if (message.initHash case final String hash) ...[
      Text(l10n.tonDeployContract),
      SelectableText(hash),
    ],
  ],
];

class _TonAirGapSheet extends StatefulWidget {
  const _TonAirGapSheet({
    required this.wallet,
    required this.selection,
    required this.scanner,
  });

  final TonWalletController wallet;
  final TonWalletSelection selection;
  final QrScanner scanner;

  @override
  State<_TonAirGapSheet> createState() => _TonAirGapSheetState();
}

class _TonAirGapSheetState extends State<_TonAirGapSheet> {
  final _link = TextEditingController();
  late final _account = widget.wallet.accountFor(widget.selection);
  Uri? _signed;
  Object? _error;
  bool _busy = false;

  @override
  void dispose() {
    _link.dispose();
    super.dispose();
  }

  Future<String?> _scan({required bool camera}) {
    final scanner = widget.scanner;
    if (scanner is FramedQrScanner) {
      final framed = scanner as FramedQrScanner;
      final assembler = KeeperQrAssembler();
      return camera
          ? framed.scanFramesWithCamera(
              accept: assembler.add,
              title: 'Keeper Signer',
            )
          : framed.loadFramesFromFiles(assembler.add);
    }
    return camera
        ? scanner.scanWithCamera(title: 'Keeper Signer')
        : scanner.loadFromFile();
  }

  Future<void> _open(Future<String?> Function() load) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
      _signed = null;
    });
    try {
      final raw = await load();
      if (!mounted || raw == null) return;
      final request = KeeperSignRequest.parse(raw, _account);
      request.transaction.checkDeadline(
        DateTime.now().millisecondsSinceEpoch ~/ 1000,
      );
      final l10n = AppLocalizations.of(context);
      final result = await _showTonAuthorization<Uri>(
        context,
        wallet: widget.wallet,
        selection: widget.selection,
        account: _account,
        title: l10n.tonOfflineReview,
        approveLabel: l10n.tonOfflineSign,
        details: _tonRequestMessages(l10n, request.transaction),
        approve: (sign) => request.approve(sign),
      );
      if (mounted && result != null) setState(() => _signed = result);
    } catch (error) {
      if (mounted) setState(() => _error = error);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return _TonSheet(
      title: l10n.tonAirGap,
      busy: _busy,
      children: [
        Text(_tonNetworkLabel(l10n, _account.network)),
        if (_error case final Object error)
          _ErrorBanner(message: _tonError(l10n, error)),
        // Tonkeeper's signer pairs with a key's W5 wallet only.
        if (_account.version != TonWalletVersion.v5r1)
          _ErrorBanner(message: l10n.errTonAirGapW5Only)
        else if (_signed case final Uri response) ...[
          Text(l10n.tonKeeperSignature),
          _TonQr(value: response.toString(), label: l10n.tonKeeperSignature),
          TextButton(
            onPressed: () => setState(() => _signed = null),
            child: Text(l10n.tonNewRequest),
          ),
        ] else ...[
          ExpansionTile(
            title: Text(l10n.tonKeeperPair),
            children: [
              _TonQr(
                value: KeeperSignRequest.pairing(_account).toString(),
                label: l10n.tonKeeperPair,
              ),
            ],
          ),
          if (widget.scanner.isCameraScanAvailable)
            OutlinedButton(
              onPressed: _busy ? null : () => _open(() => _scan(camera: true)),
              child: Text(l10n.tonScanQr),
            ),
          if (widget.scanner.isFileLoadAvailable)
            OutlinedButton(
              onPressed: _busy ? null : () => _open(() => _scan(camera: false)),
              child: Text(l10n.tonLoadQr),
            ),
          TextField(
            controller: _link,
            enabled: !_busy,
            autocorrect: false,
            enableSuggestions: false,
            decoration: InputDecoration(labelText: l10n.tonKeeperLink),
          ),
          FilledButton(
            onPressed: _busy ? null : () => _open(() async => _link.text),
            child: Text(l10n.transferPreviewAction),
          ),
        ],
      ],
    );
  }
}
