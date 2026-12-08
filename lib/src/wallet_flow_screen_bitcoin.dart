part of 'wallet_flow_screen.dart';

/// The Bitcoin testnet4 pilot (docs/PLAN.md): the phone wallet's own address,
/// from the same seed phrase as its Ethereum key (owner decision,
/// docs/JOURNAL.md 2026-12-08). The address is derived once with the PIN and
/// kept as a public key; every send asks for the PIN again.
class _BitcoinWalletPage extends StatefulWidget {
  const _BitcoinWalletPage({
    required this.controller,
    required this.store,
    required this.client,
  });

  final WalletFlowController controller;
  final SecureKeyValueStore store;
  final BitcoinExplorerClient? client;

  @override
  State<_BitcoinWalletPage> createState() => _BitcoinWalletPageState();
}

class _BitcoinWalletPageState extends State<_BitcoinWalletPage> {
  /// The pilot runs on testnet4 only; Mainnet waits for the owner's word.
  static const BitcoinChain _chain = BitcoinChain.testnet4;
  static const Duration _pollEvery = Duration(seconds: 15);

  late final BitcoinExplorerClient _client =
      widget.client ?? BitcoinExplorerClient();
  late final PhoneBitcoinKeys _keys = PhoneBitcoinKeys(store: widget.store);

  BitcoinAccount? _account;
  BitcoinAddressState? _state;
  Object? _error;
  bool _loading = true;
  bool _refreshing = false;
  String? _lastTxid;
  bool _lastConfirmed = false;
  Timer? _poll;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  @override
  void dispose() {
    _poll?.cancel();
    if (widget.client == null) _client.close();
    super.dispose();
  }

  Future<void> _load() async {
    final controller = widget.controller;
    final wallet = controller.isPhoneWalletActive
        ? controller.summary?.address
        : null;
    final accounts = wallet == null
        ? null
        : await _keys.read(walletAddress: wallet);
    if (!mounted) return;
    setState(() {
      _account = accounts?[_chain];
      _loading = false;
    });
    if (_account != null) await _refresh();
  }

  Future<void> _refresh() async {
    final account = _account;
    if (account == null || _refreshing) return;
    setState(() {
      _refreshing = true;
      _error = null;
    });
    try {
      final state = await _client.addressState(account);
      if (mounted) setState(() => _state = state);
    } on Object catch (failure) {
      if (mounted) setState(() => _error = failure);
    } finally {
      if (mounted) setState(() => _refreshing = false);
    }
  }

  Future<void> _enable() async {
    final l10n = AppLocalizations.of(context);
    final accounts = await _withPin(
      reason: l10n.btcEnableReason,
      run: _keys.remember,
    );
    if (accounts == null || !mounted) return;
    setState(() => _account = accounts[_chain]);
    await _refresh();
  }

  /// One PIN sheet around one use of the phrase; null when cancelled.
  Future<T?> _withPin<T>({
    required String reason,
    required Future<T> Function(WalletMaterial material) run,
  }) {
    final style = PlatformStyle.of(context);
    return showModalBottomSheet<T>(
      context: context,
      isScrollControlled: true,
      isDismissible: false,
      enableDrag: false,
      backgroundColor: context.nocturne.surface,
      shape: RoundedRectangleBorder(borderRadius: style.sheetBorderRadius),
      builder: (_) => _BitcoinPinSheet<T>(
        controller: widget.controller,
        reason: reason,
        run: run,
      ),
    );
  }

  Future<void> _send() async {
    final account = _account;
    final state = _state;
    if (account == null || state == null) return;
    final plan = await showModalBottomSheet<BitcoinTransferPlan>(
      context: context,
      isScrollControlled: true,
      isDismissible: false,
      enableDrag: false,
      backgroundColor: context.nocturne.surface,
      builder: (_) =>
          _BitcoinSendSheet(account: account, state: state, client: _client),
    );
    if (plan == null || !mounted) return;
    final l10n = AppLocalizations.of(context);
    final signed = await _withPin(
      reason: l10n.btcSignReason,
      run: (material) => BitcoinTransferBuilder.sign(
        plan,
        PhoneBitcoinKeys.signer(material.mnemonic, _chain),
      ),
    );
    if (signed == null || !mounted) return;
    try {
      final txid = await _client.broadcast(_chain, signed.rawHex);
      if (!mounted) return;
      setState(() {
        _lastTxid = txid;
        _lastConfirmed = false;
      });
      _poll?.cancel();
      _poll = Timer.periodic(_pollEvery, (_) => unawaited(_track()));
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(l10n.btcSent)));
      await _refresh();
    } on Object catch (failure) {
      if (mounted) setState(() => _error = failure);
    }
  }

  Future<void> _track() async {
    final txid = _lastTxid;
    if (txid == null) return;
    try {
      final confirmed = await _client.isConfirmed(_chain, txid);
      if (confirmed != true || !mounted) return;
      _poll?.cancel();
      setState(() => _lastConfirmed = true);
      await _refresh();
    } on Object {
      // The next tick asks again.
    }
  }

  void _receive(BitcoinAccount account) {
    final l10n = AppLocalizations.of(context);
    _tonShowSheet(
      context,
      _TonSheet(
        title: l10n.receiveTitle,
        children: [
          SelectableText(account.address),
          _TonQr(value: account.address, label: l10n.receiveTitle),
          OutlinedButton(
            onPressed: () async {
              await Clipboard.setData(ClipboardData(text: account.address));
              if (!mounted) return;
              ScaffoldMessenger.of(
                context,
              ).showSnackBar(SnackBar(content: Text(l10n.addressCopied)));
            },
            child: Text(l10n.actionCopyAddress),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final account = _account;
    final state = _state;
    final error = _error;
    return Scaffold(
      appBar: AppBar(
        title: Text(l10n.btcOpenWallet),
        actions: [
          IconButton(
            onPressed: account == null || _refreshing ? null : _refresh,
            icon: const Icon(Icons.refresh),
            tooltip: l10n.actionRetry,
          ),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : SafeArea(
              top: false,
              child: Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 640),
                  child: ListView(
                    padding: const EdgeInsets.all(NocturneSpacing.gutter),
                    children: [
                      if (!widget.controller.isPhoneWalletActive)
                        Text(l10n.btcPhoneOnly)
                      else if (account == null) ...[
                        Text(l10n.btcEnableBody),
                        const SizedBox(height: NocturneSpacing.x6),
                        FilledButton(
                          onPressed: _enable,
                          child: Text(l10n.btcEnableAction),
                        ),
                      ] else ...[
                        SelectableText(
                          account.address,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: context.nocturne.textMuted,
                          ),
                        ),
                        const SizedBox(height: NocturneSpacing.x4),
                        if (error != null)
                          _ErrorBanner(message: describeError(l10n, error)),
                        if (_refreshing) const LinearProgressIndicator(),
                        if (state != null) ...[
                          _BalanceHero(
                            amount: _formatBtc(state.confirmed),
                            symbol: 'tBTC',
                          ),
                          if (state.pending != BigInt.zero)
                            Text(
                              l10n.btcPending(_formatBtc(state.pending)),
                              style: theme.textTheme.bodySmall,
                            ),
                        ],
                        const SizedBox(height: NocturneSpacing.x4),
                        Row(
                          children: [
                            Expanded(
                              child: OutlinedButton(
                                onPressed: () => _receive(account),
                                child: Text(l10n.actionReceive),
                              ),
                            ),
                            const SizedBox(width: NocturneSpacing.x4),
                            Expanded(
                              child: FilledButton(
                                onPressed: state == null ? null : _send,
                                child: Text(l10n.actionSend),
                              ),
                            ),
                          ],
                        ),
                        if (_lastTxid case final String txid) ...[
                          const SizedBox(height: NocturneSpacing.x4),
                          Text(
                            _lastConfirmed
                                ? l10n.btcTxConfirmed
                                : l10n.btcTxPending,
                          ),
                          SelectableText(
                            txid,
                            style: theme.textTheme.bodySmall,
                          ),
                        ],
                        if (state != null) ...[
                          const SizedBox(height: NocturneSpacing.x8),
                          _SectionTitle(l10n.tabActivity),
                          if (state.activity.isEmpty) Text(l10n.activityEmpty),
                          for (final entry in state.activity)
                            ListTile(
                              contentPadding: EdgeInsets.zero,
                              leading: Icon(
                                entry.amount.isNegative
                                    ? Icons.arrow_upward
                                    : Icons.arrow_downward,
                              ),
                              title: Text(
                                '${entry.amount.isNegative ? '−' : '+'}'
                                '${_formatBtc(entry.amount.abs())} tBTC',
                              ),
                              subtitle: Text(
                                entry.confirmed
                                    ? '${entry.txid.substring(0, 12)}…'
                                    : '${entry.txid.substring(0, 12)}… · '
                                          '${l10n.btcInMempool}',
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                        ],
                      ],
                    ],
                  ),
                ),
              ),
            ),
    );
  }
}

/// Satoshi as BTC with up to eight decimals and no trailing zeros.
String _formatBtc(BigInt sats) {
  final negative = sats.isNegative;
  final digits = sats.abs().toString().padLeft(9, '0');
  final whole = digits.substring(0, digits.length - 8);
  final fraction = digits
      .substring(digits.length - 8)
      .replaceAll(RegExp(r'0+$'), '');
  return '${negative ? '−' : ''}$whole${fraction.isEmpty ? '' : '.$fraction'}';
}

/// BTC typed by the user as satoshi; null unless it is a plain decimal with
/// at most eight places.
BigInt? _parseBtc(String text) {
  final match = RegExp(r'^(\d+)(?:[.,](\d{1,8}))?$').firstMatch(text.trim());
  if (match == null) return null;
  final fraction = (match.group(2) ?? '').padRight(8, '0');
  return BigInt.parse(match.group(1)!) * BigInt.from(100000000) +
      BigInt.parse(fraction);
}

/// The PIN for one use of the phrase, on the shared keypad.
class _BitcoinPinSheet<T> extends StatefulWidget {
  const _BitcoinPinSheet({
    required this.controller,
    required this.reason,
    required this.run,
  });

  final WalletFlowController controller;
  final String reason;
  final Future<T> Function(WalletMaterial material) run;

  @override
  State<_BitcoinPinSheet<T>> createState() => _BitcoinPinSheetState<T>();
}

class _BitcoinPinSheetState<T> extends State<_BitcoinPinSheet<T>> {
  bool _busy = false;
  Object? _error;

  Future<void> _go({String? pin, bool biometrics = false}) async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final result = await widget.controller.withPhoneMaterial(
        pin: pin,
        useBiometrics: biometrics,
        use: widget.run,
      );
      if (mounted) Navigator.of(context).pop(result);
    } on Object catch (failure) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = failure;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final error = _error;
    return PopScope(
      canPop: !_busy,
      child: _SheetSafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(NocturneSpacing.gutter),
          child: _busy
              ? const Padding(
                  padding: EdgeInsets.all(NocturneSpacing.x8),
                  child: Center(child: CircularProgressIndicator()),
                )
              : Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (error != null) ...[
                      _ErrorBanner(message: describeError(l10n, error)),
                      const SizedBox(height: NocturneSpacing.x4),
                    ],
                    _PinEntryPanel(
                      reason: widget.reason,
                      biometricsOffered:
                          widget.controller.canUnlockWithBiometrics,
                      onPin: (pin) => _go(pin: pin),
                      onBiometrics: () => _go(biometrics: true),
                      onCancel: () => Navigator.of(context).pop(),
                    ),
                  ],
                ),
        ),
      ),
    );
  }
}

/// The send form and its review: recipient and amount, then what the send
/// will do — amount, fee, change — before the PIN is asked.
class _BitcoinSendSheet extends StatefulWidget {
  const _BitcoinSendSheet({
    required this.account,
    required this.state,
    required this.client,
  });

  final BitcoinAccount account;
  final BitcoinAddressState state;
  final BitcoinExplorerClient client;

  @override
  State<_BitcoinSendSheet> createState() => _BitcoinSendSheetState();
}

class _BitcoinSendSheetState extends State<_BitcoinSendSheet> {
  final _recipient = TextEditingController();
  final _amount = TextEditingController();
  BitcoinTransferPlan? _plan;
  String? _error;
  bool _busy = false;

  @override
  void dispose() {
    _recipient.dispose();
    _amount.dispose();
    super.dispose();
  }

  Future<void> _review() async {
    final l10n = AppLocalizations.of(context);
    final amount = _parseBtc(_amount.text);
    if (amount == null) {
      setState(() => _error = l10n.btcAmountInvalid);
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final rate = await widget.client.feeRate(widget.account.chain);
      final plan = BitcoinTransferBuilder.plan(
        account: widget.account,
        recipient: _recipient.text,
        amount: amount,
        feeRate: rate,
        utxos: widget.state.utxos,
      );
      if (mounted) setState(() => _plan = plan);
    } on Object catch (failure) {
      if (mounted) setState(() => _error = describeError(l10n, failure));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final plan = _plan;
    final error = _error;
    return _TonSheet(
      title: plan == null ? l10n.actionSend : l10n.transferReview,
      busy: _busy,
      children: [
        if (error != null) _ErrorBanner(message: error),
        if (plan == null) ...[
          TextField(
            controller: _recipient,
            decoration: InputDecoration(labelText: l10n.transferRecipientLabel),
          ),
          TextField(
            controller: _amount,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            decoration: InputDecoration(labelText: l10n.btcAmountLabel),
          ),
          FilledButton(
            onPressed: _busy ? null : _review,
            child: Text(l10n.transferPreviewAction),
          ),
        ] else ...[
          _SummaryTile(
            label: l10n.transferRecipientLabel,
            value: plan.recipient,
          ),
          _SummaryTile(
            label: l10n.btcAmountLabel,
            value: '${_formatBtc(plan.amount)} tBTC',
          ),
          Text(
            l10n.btcFee(_formatBtc(plan.fee), plan.feeRate.toStringAsFixed(1)),
          ),
          if (plan.change > BigInt.zero)
            Text(l10n.btcChange(_formatBtc(plan.change))),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(plan),
            child: Text(l10n.btcSignAndSend),
          ),
        ],
      ],
    );
  }
}
