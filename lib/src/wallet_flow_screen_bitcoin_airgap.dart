part of 'wallet_flow_screen.dart';

/// Bitcoin AirGap: a coordinator builds a PSBT from the wallet's addresses
/// and shows it as a QR (`ur:psbt`, `ur:crypto-psbt`) or base64; the wallet
/// reviews it, signs its own inputs — those spending an address of [wallet]
/// — on the shared confirmation sheet and answers with a QR of the signed
/// PSBT. A PSBT whose every input is the wallet's can also be finalised and
/// broadcast here. A watching wallet such as Sparrow, which builds those
/// PSBTs, takes the wallet's accounts from here as `ur:crypto-account` or
/// as descriptors.
class _BitcoinAirGapPage extends StatefulWidget {
  const _BitcoinAirGapPage({
    required this.controller,
    required this.chain,
    required this.wallet,
    required this.keys,
    required this.client,
    required this.scanner,
    required this.onSent,
  });

  final WalletFlowController controller;
  final BitcoinChain chain;
  final BitcoinWalletState? wallet;

  /// The account keys used to identify addresses and export for Sparrow.
  final BitcoinWalletKeys keys;
  final BitcoinExplorerClient client;
  final QrScanner scanner;

  /// Hands a broadcast transaction to the Bitcoin page to wait for a block.
  final Future<void> Function(BitcoinPendingSend send) onSent;

  @override
  State<_BitcoinAirGapPage> createState() => _BitcoinAirGapPageState();
}

class _BitcoinAirGapPageState extends State<_BitcoinAirGapPage> {
  final _pasted = TextEditingController();
  BitcoinPsbtReview? _review;
  String? _urType;
  String? _signed;
  String? _sentTxid;
  Object? _error;
  bool _busy = false;

  @override
  void dispose() {
    _pasted.dispose();
    super.dispose();
  }

  Future<void> _open(Future<String?> Function() load) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final raw = await load();
      if (!mounted || raw == null || raw.trim().isEmpty) return;
      final qr = BitcoinPsbtUr.decode(raw);
      final wallet = widget.wallet;
      final review = wallet == null
          ? BitcoinPsbt.readOffline(
              qr.base64,
              chain: widget.chain,
              keys: widget.keys,
            )
          : BitcoinPsbt.read(qr.base64, wallet, accounts: widget.keys.accounts);
      setState(() {
        _review = review;
        _urType = qr.urType;
      });
    } on Object catch (failure) {
      if (mounted) setState(() => _error = failure);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _sign() async {
    final review = _review;
    if (review == null) return;
    final l10n = AppLocalizations.of(context);
    final signed = await _bitcoinConfirm(
      context,
      widget.controller,
      reason: l10n.btcPsbtSignReason,
      successBody: () => l10n.btcPsbtSigned,
      use: (access) => BitcoinPsbt.sign(review, access.inputSigner()),
    );
    if (signed != null && mounted) setState(() => _signed = signed);
  }

  Future<void> _broadcast() async {
    final signed = _signed;
    final review = _review;
    if (signed == null || review == null || _busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final transaction = BitcoinPsbt.finalize(signed);
      final txid = await widget.client.broadcast(
        widget.chain,
        transaction.rawHex,
      );
      if (mounted) setState(() => _sentTxid = txid);
      await widget.onSent(
        BitcoinPendingSend(
          txid: txid,
          chain: widget.chain,
          plan: review.replaceablePlan(vsize: transaction.vsize),
        ),
      );
    } on Object catch (failure) {
      if (mounted) setState(() => _error = failure);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _restart() => setState(() {
    _review = null;
    _urType = null;
    _signed = null;
    _sentTxid = null;
    _error = null;
    _pasted.clear();
  });

  Future<void> _copy(String text) async {
    await Clipboard.setData(ClipboardData(text: text));
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(AppLocalizations.of(context).btcCopied)),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final review = _review;
    final signed = _signed;
    final error = _error;
    return Scaffold(
      appBar: AppBar(title: Text(l10n.btcAirGap)),
      body: SafeArea(
        top: false,
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 640),
            child: ListView(
              padding: const EdgeInsets.all(NocturneSpacing.gutter),
              children: [
                Text(_btcChainLabel(l10n, widget.chain)),
                const SizedBox(height: NocturneSpacing.x2),
                if (_busy) const LinearProgressIndicator(),
                if (error != null) ...[
                  _ErrorBanner(message: describeError(l10n, error)),
                  const SizedBox(height: NocturneSpacing.x4),
                ],
                if (signed != null)
                  ..._signedStep(l10n, review!, signed)
                else if (review != null)
                  ..._reviewStep(l10n, review)
                else
                  ..._loadStep(l10n),
              ],
            ),
          ),
        ),
      ),
    );
  }

  List<Widget> _loadStep(AppLocalizations l10n) {
    final scanner = widget.scanner;
    final accounts = BitcoinAccountExport.accountsOf(widget.keys, widget.chain);
    return [
      Text(l10n.btcAirGapIntro),
      ExpansionTile(
        tilePadding: EdgeInsets.zero,
        title: Text(l10n.btcAirGapCoordinator),
        children: [
          if (accounts.isNotEmpty) ...[
            Text(l10n.btcWatchOnlyBody),
            const SizedBox(height: NocturneSpacing.x4),
            _UrQrDisplay(
              payload: BitcoinAccountExport.ur(accounts),
              semanticsLabel: l10n.btcWatchOnlyQr,
            ),
            const SizedBox(height: NocturneSpacing.x4),
          ],
          // Descriptors are only copied: a hundred-odd characters each,
          // they would fill screens at a large text size.
          for (final account in accounts)
            for (final change in const [false, true]) ...[
              Text(
                change
                    ? l10n.btcDescriptorChange(_btcAccountName(account))
                    : l10n.btcDescriptorReceive(_btcAccountName(account)),
              ),
              Align(
                alignment: AlignmentDirectional.centerEnd,
                child: TextButton(
                  onPressed: () => _copy(
                    BitcoinAccountExport.descriptor(account, change: change),
                  ),
                  child: Text(l10n.btcCopy),
                ),
              ),
            ],
          if (widget.wallet?.receive.address case final address?) ...[
            _SummaryTile(label: l10n.receiveTitle, value: address),
            Align(
              alignment: AlignmentDirectional.centerEnd,
              child: TextButton(
                onPressed: () => _copy(address),
                child: Text(l10n.btcCopy),
              ),
            ),
          ],
        ],
      ),
      const SizedBox(height: NocturneSpacing.x4),
      if (scanner.isCameraScanAvailable) ...[
        FilledButton(
          onPressed: _busy
              ? null
              : () => _open(() => scanner.scanUrWithCamera(title: 'PSBT')),
          child: Text(l10n.btcPsbtScan),
        ),
        const SizedBox(height: NocturneSpacing.x3),
      ],
      if (scanner.isFileLoadAvailable) ...[
        OutlinedButton(
          onPressed: _busy ? null : () => _open(scanner.loadUrFromFiles),
          child: Text(l10n.btcPsbtLoad),
        ),
        const SizedBox(height: NocturneSpacing.x3),
      ],
      TextField(
        controller: _pasted,
        enabled: !_busy,
        autocorrect: false,
        enableSuggestions: false,
        minLines: 1,
        maxLines: 4,
        decoration: InputDecoration(labelText: l10n.btcPsbtPaste),
      ),
      const SizedBox(height: NocturneSpacing.x3),
      OutlinedButton(
        onPressed: _busy ? null : () => _open(() async => _pasted.text),
        child: Text(l10n.transferPreviewAction),
      ),
    ];
  }

  List<Widget> _reviewStep(AppLocalizations l10n, BitcoinPsbtReview review) {
    return [
      _SectionTitle(l10n.transferReview),
      ..._btcPsbtSummary(l10n, review),
      const SizedBox(height: NocturneSpacing.x4),
      FilledButton(
        onPressed: _busy ? null : _sign,
        child: Text(l10n.btcPsbtSign),
      ),
      const SizedBox(height: NocturneSpacing.x3),
      OutlinedButton(
        onPressed: _busy ? null : _restart,
        child: Text(l10n.actionCancel),
      ),
    ];
  }

  List<Widget> _signedStep(
    AppLocalizations l10n,
    BitcoinPsbtReview review,
    String signed,
  ) {
    final sent = _sentTxid;
    return [
      Text(l10n.btcPsbtShowQr),
      const SizedBox(height: NocturneSpacing.x4),
      _UrQrDisplay(
        payload: BitcoinPsbtUr.encode(
          signed,
          type: _urType ?? BitcoinPsbtUr.legacy,
        ),
        semanticsLabel: l10n.btcPsbtShowQr,
      ),
      const SizedBox(height: NocturneSpacing.x4),
      OutlinedButton(
        onPressed: () => _copy(signed),
        child: Text(l10n.btcPsbtCopy),
      ),
      if (review.onlyOurs) ...[
        const SizedBox(height: NocturneSpacing.x3),
        if (sent == null)
          FilledButton(
            onPressed: _busy ? null : _broadcast,
            child: Text(l10n.btcPsbtBroadcast),
          )
        else
          SelectableText(l10n.btcPsbtSent(sent)),
      ],
      const SizedBox(height: NocturneSpacing.x3),
      TextButton(onPressed: _restart, child: Text(l10n.btcPsbtNew)),
    ];
  }
}

/// An account as watching wallets name it: the BIP and the script type
/// (Sparrow's «Native Segwit», «Legacy»).
String _btcAccountName(BitcoinAccountKey account) => switch (account.purpose) {
  BitcoinPurpose.bip84 => 'BIP-84 · Native SegWit',
  BitcoinPurpose.bip44 => 'BIP-44 · Legacy',
};

/// What a PSBT does to the wallet: what leaves its addresses, every output
/// (change marked), the fee when it can be known, and the Mainnet warning.
List<Widget> _btcPsbtSummary(AppLocalizations l10n, BitcoinPsbtReview review) {
  final symbol = review.chain.symbol;
  final fee = review.fee;
  return [
    Text(l10n.btcPsbtFromYou(_formatBtc(review.spent), symbol)),
    if (!review.onlyOurs) ...[
      const SizedBox(height: NocturneSpacing.x2),
      _ErrorBanner(message: l10n.btcPsbtForeignInputs),
    ],
    const SizedBox(height: NocturneSpacing.x4),
    for (final output in review.outputs) ...[
      _SummaryTile(
        label: output.ours
            ? '${_formatBtc(output.amount)} $symbol · ${l10n.btcPsbtChangeMark}'
            : '${_formatBtc(output.amount)} $symbol',
        value: output.address ?? l10n.btcPsbtNoAddress,
      ),
      const SizedBox(height: NocturneSpacing.x2),
    ],
    Text(
      fee == null
          ? l10n.btcPsbtFeeUnknown
          : l10n.btcPsbtFee(_formatBtc(fee), symbol),
    ),
    if (review.chain == BitcoinChain.mainnet) ...[
      const SizedBox(height: NocturneSpacing.x2),
      _ErrorBanner(message: l10n.btcMainnetWarning),
    ],
  ];
}
