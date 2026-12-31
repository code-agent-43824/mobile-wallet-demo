part of 'wallet_flow_screen.dart';

/// Bitcoin on testnet4 and Mainnet (docs/PLAN.md): an HD wallet from the
/// phrase — BIP-84, and BIP-44 when it has history (owner decisions,
/// docs/JOURNAL.md 2026-12-09) — on the phone or a card. The account keys
/// are learnt once, through the same confirmation sheet as every
/// private-key operation, and every send asks again. The network is chosen
/// on the page and remembered.
class _BitcoinWalletPage extends StatefulWidget {
  const _BitcoinWalletPage({
    required this.controller,
    required this.store,
    required this.client,
    required this.scanner,
    required this.walletConnect,
    this.reader,
    this.showWalletConnect = false,
    this.chain,
  });

  final WalletFlowController controller;
  final SecureKeyValueStore store;
  final BitcoinExplorerClient? client;
  final BitcoinWalletReader? reader;
  final QrScanner scanner;

  /// WalletConnect `bip122`; null where the app has no relay (desktop, or
  /// no project id).
  final BitcoinWalletConnectService? walletConnect;

  /// Opens straight on the WalletConnect connections (from Связи).
  final bool showWalletConnect;

  /// The network shown instead of the remembered one, without changing it:
  /// that of the waiting request.
  final BitcoinChain? chain;

  @override
  State<_BitcoinWalletPage> createState() => _BitcoinWalletPageState();
}

class _BitcoinWalletPageState extends State<_BitcoinWalletPage> {
  static const Duration _pollEvery = Duration(seconds: 15);

  late final BitcoinExplorerClient _client =
      widget.client ?? BitcoinExplorerClient();
  late final BitcoinWalletReader _reader =
      widget.reader ?? BitcoinWalletReader(_client);
  late final BitcoinKeyStore _keyStore = BitcoinKeyStore(store: widget.store);
  late final BitcoinLocalData _local = BitcoinLocalData(widget.store);
  late final BitcoinChainPreference _preference = BitcoinChainPreference(
    widget.store,
  );

  BitcoinChain _chain = BitcoinChainPreference.defaultChain;
  String? _walletAddress;
  BitcoinWalletKeys? _keys;
  BitcoinWalletState? _state;
  Object? _error;
  bool _loading = true;

  /// What [_show] last showed: a read started for an earlier network or
  /// wallet lands nowhere.
  int _generation = 0;
  int? _refreshingGeneration;
  Future<BitcoinWalletState>? _reading;
  bool _loadingOlder = false;
  BitcoinPendingSend? _pending;
  bool _lastConfirmed = false;
  Timer? _poll;

  WalletFlowController get _controller => widget.controller;

  bool get _refreshing => _refreshingGeneration == _generation;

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
    try {
      await _loadWallet();
    } catch (failure) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = failure;
      });
    }
  }

  Future<void> _loadWallet() async {
    final wallet = _controller.isBitcoinAvailable
        ? _controller.summary?.address
        : null;
    final chain = widget.chain ?? await _preference.read();
    final keys = wallet == null
        ? null
        : await _keyStore.read(walletAddress: wallet);
    if (!mounted) return;
    _chain = chain;
    _walletAddress = wallet;
    _keys = keys;
    final walletConnect = widget.walletConnect;
    if (widget.showWalletConnect &&
        keys != null &&
        walletConnect != null &&
        walletConnect.isAvailable) {
      // The page loads underneath; back from there lands on it.
      unawaited(_openConnections(keys, walletConnect));
    }
    await _show();
  }

  /// Proposals and this network's requests waiting for the user.
  int _walletConnectWaiting(BitcoinWalletConnectService wc) =>
      wc.bitcoinProposals.length +
      wc.bitcoinRequests
          .where((request) => request.chainId == _chain.caipId)
          .length;

  /// Shows the wallet on [_chain] from a clean slate: the last read while
  /// a new one runs.
  Future<void> _show() async {
    _poll?.cancel();
    final generation = ++_generation;
    final keys = _keys;
    final id = keys?.id(_chain);
    final pending = id == null ? null : await _local.pending(id);
    final cached = id == null ? null : await _local.cachedState(id);
    if (!mounted || generation != _generation) return;
    setState(() {
      _state = cached;
      _error = null;
      _pending = pending;
      _lastConfirmed = false;
      _loading = false;
    });
    if (pending != null) _startTracking();
    if (keys != null) await _refresh();
  }

  Future<void> _selectChain(BitcoinChain chain) async {
    if (chain == _chain) return;
    setState(() => _chain = chain);
    try {
      await _preference.save(chain);
    } on Object catch (failure) {
      // The page still switches; only the next opening forgets the choice.
      if (mounted) setState(() => _error = failure);
    }
    if (!mounted || _chain != chain) return;
    await _show();
  }

  Future<void> _refresh() async {
    final keys = _keys;
    final wallet = _walletAddress;
    final chain = _chain;
    final generation = _generation;
    if (keys == null || wallet == null || _refreshing) return;
    setState(() {
      _refreshingGeneration = generation;
      _error = null;
    });
    final reading = _reading = _reader.read(keys.toRead(chain));
    try {
      final state = await reading;
      // BIP-44 is read until a first read finds it unused.
      if (!keys.legacyUsed.containsKey(chain)) {
        final checked = await _keyStore.rememberLegacyUse(
          walletAddress: wallet,
          scannedKeys: keys,
          chain: chain,
          used: state.addresses.any((address) => address.owned.legacy),
        );
        if (checked != null && identical(_keys, keys)) _keys = checked;
      }
      await _local.saveState(keys.id(chain), state);
      if (mounted && generation == _generation) {
        setState(() => _state = state);
      }
    } on Object catch (failure) {
      final cached = await _local.cachedState(keys.id(chain));
      if (mounted && generation == _generation) {
        setState(() {
          _error = failure;
          if (cached != null) _state = cached;
        });
      }
    } finally {
      if (identical(_reading, reading)) _reading = null;
      if (mounted && _refreshingGeneration == generation) {
        setState(() => _refreshingGeneration = null);
      }
    }
  }

  /// The wallet read on [_chain] for a request that needs it: the page's
  /// read, the one under way, or a new one.
  Future<BitcoinWalletState> _currentWallet() async {
    if (_state case final state? when !state.fromCache) return state;
    if (_reading case final reading?) return reading;
    await _refresh();
    if (_state case final state? when !state.fromCache) return state;
    throw _error ??
        const TransactionFailure.coded(AppErrorCode.bitcoinApiUnavailable);
  }

  Future<void> _loadOlder() async {
    final state = _state;
    final generation = _generation;
    if (state == null || _loadingOlder) return;
    setState(() => _loadingOlder = true);
    try {
      final older = await _reader.older(state);
      if (mounted && generation == _generation && identical(_state, state)) {
        setState(() => _state = older);
      }
    } on Object catch (failure) {
      if (mounted) setState(() => _error = failure);
    } finally {
      if (mounted) setState(() => _loadingOlder = false);
    }
  }

  Future<T?> _confirm<T>({
    required String reason,
    required String Function() successBody,
    required Future<T> Function(BitcoinKeyAccess access) use,
  }) => _bitcoinConfirm(
    context,
    _controller,
    reason: reason,
    successBody: successBody,
    use: use,
  );

  Future<void> _enable() async {
    final wallet = _walletAddress;
    if (wallet == null) return;
    final l10n = AppLocalizations.of(context);
    final accounts = await _confirm(
      reason: l10n.btcEnableReason,
      successBody: () => l10n.btcEnabled,
      use: (access) => access.accountKeys(),
    );
    if (accounts == null || !mounted) return;
    final keys = BitcoinWalletKeys(accounts: accounts);
    await _keyStore.remember(walletAddress: wallet, keys: keys);
    if (!mounted) return;
    _keys = keys;
    await _show();
  }

  /// Signs [plan] and sends it; the explorer's refusal shows on the sheet.
  Future<String?> _signAndSend(
    BitcoinTransferPlan plan, {
    required String reason,
    required String Function() successBody,
  }) => _confirm(
    reason: reason,
    successBody: successBody,
    use: (access) async {
      final signed = await BitcoinTransferBuilder.sign(
        plan,
        access.inputSigner(),
      );
      return _client.broadcast(plan.chain, signed.rawHex);
    },
  );

  Future<void> _send() async {
    final state = _state;
    if (state == null || state.fromCache) return;
    final plan = await showModalBottomSheet<BitcoinTransferPlan>(
      context: context,
      isScrollControlled: true,
      isDismissible: false,
      enableDrag: false,
      backgroundColor: context.nocturne.surface,
      builder: (_) => _BitcoinSendSheet(wallet: state, client: _client),
    );
    if (plan == null || !mounted) return;
    final l10n = AppLocalizations.of(context);
    final txid = await _signAndSend(
      plan,
      reason: l10n.btcSignReason,
      successBody: () => l10n.btcSent,
    );
    if (txid != null) {
      await _sent(BitcoinPendingSend.planned(txid: txid, plan: plan));
    }
  }

  /// Replaces the waiting send with the same coins at the next-block rate,
  /// at least 1 sat/vB above the old one.
  Future<void> _bump() async {
    final pending = _pending;
    final sent = pending?.plan;
    if (pending == null || sent == null) return;
    final l10n = AppLocalizations.of(context);
    try {
      final options = await _client.feeOptions(sent.chain);
      final rate = options.fast > sent.feeRate + 1
          ? options.fast
          : sent.feeRate + 1;
      final plan = BitcoinTransferBuilder.bump(sent, rate);
      if (!mounted) return;
      final txid = await _signAndSend(
        plan,
        reason: l10n.btcBumpReason(
          _formatBtc(plan.fee),
          plan.feeRate.toStringAsFixed(1),
          plan.chain.symbol,
        ),
        successBody: () => l10n.btcBumped,
      );
      if (txid != null) {
        await _sent(BitcoinPendingSend.planned(txid: txid, plan: plan));
      }
    } on Object catch (failure) {
      if (mounted) setState(() => _error = failure);
    }
  }

  /// A send made here or on a page opened from here (AirGap,
  /// WalletConnect) waits for a block; it shows unless the network has been
  /// switched since.
  Future<void> _sent(BitcoinPendingSend send) async {
    final keys = _keys;
    if (keys == null) return;
    await _local.savePending(keys.id(send.chain), send);
    if (!mounted || send.chain != _chain) return;
    setState(() {
      _pending = send;
      _lastConfirmed = false;
    });
    _startTracking();
    await _refresh();
  }

  void _startTracking() {
    _poll?.cancel();
    _poll = Timer.periodic(_pollEvery, (_) => unawaited(_track()));
  }

  Future<void> _track() async {
    final pending = _pending;
    final keys = _keys;
    if (pending == null || keys == null) return;
    try {
      final confirmed = await _client.isConfirmed(pending.chain, pending.txid);
      if (confirmed != true || !mounted || !identical(_pending, pending)) {
        return;
      }
      _poll?.cancel();
      await _local.clearPending(keys.id(pending.chain));
      if (!mounted) return;
      setState(() {
        _pending = null;
        _lastConfirmed = true;
      });
      await _refresh();
    } on Object {
      // The next tick asks again.
    }
  }

  Future<void> _openAirGap(BitcoinWalletKeys keys) async {
    final chain = _chain;
    final wallet = _state;
    await Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => _BitcoinAirGapPage(
          controller: _controller,
          chain: chain,
          wallet: wallet?.chain == chain ? wallet : null,
          keys: keys,
          client: _client,
          scanner: widget.scanner,
          onSent: _sent,
        ),
      ),
    );
    // A PSBT broadcast there changes what this page shows.
    if (mounted) await _refresh();
  }

  Future<void> _openConnections(
    BitcoinWalletKeys keys,
    BitcoinWalletConnectService walletConnect,
  ) async {
    await Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => _BitcoinConnectionsPage(
          controller: _controller,
          chain: _chain,
          session: keys.sessionAddress(_chain),
          wallet: _currentWallet,
          lastRead: () => _state,
          client: _client,
          scanner: widget.scanner,
          walletConnect: walletConnect,
          onSent: _sent,
        ),
      ),
    );
    // A signed PSBT may have been broadcast there.
    if (mounted) await _refresh();
  }

  void _receive(BitcoinOwnedAddress receive) {
    final l10n = AppLocalizations.of(context);
    _tonShowSheet(
      context,
      _TonSheet(
        title: l10n.receiveTitle,
        children: [
          SelectableText(receive.address),
          _TonQr(value: receive.address, label: l10n.receiveTitle),
          OutlinedButton(
            onPressed: () async {
              await Clipboard.setData(ClipboardData(text: receive.address));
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
    final keys = _keys;
    final state = _state;
    final error = _error;
    final pending = _pending;
    final history = state?.activity ?? const <BitcoinActivity>[];
    final symbol = _chain.symbol;
    return Scaffold(
      appBar: AppBar(
        title: Text(l10n.btcOpenWallet),
        actions: [
          IconButton(
            onPressed: keys == null || _refreshing ? null : _refresh,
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
                      if (!_controller.isBitcoinAvailable)
                        Text(l10n.btcUnavailable)
                      else if (keys == null && error != null) ...[
                        _ErrorBanner(message: describeError(l10n, error)),
                        TextButton(
                          onPressed: _load,
                          child: Text(l10n.actionRetry),
                        ),
                      ] else ...[
                        InputDecorator(
                          decoration: const InputDecoration(),
                          child: DropdownButtonHideUnderline(
                            child: DropdownButton<BitcoinChain>(
                              value: _chain,
                              isDense: true,
                              isExpanded: true,
                              items: [
                                for (final chain in BitcoinChain.values)
                                  DropdownMenuItem(
                                    value: chain,
                                    child: Text(_btcChainLabel(l10n, chain)),
                                  ),
                              ],
                              onChanged: (chain) {
                                if (chain != null) {
                                  unawaited(_selectChain(chain));
                                }
                              },
                            ),
                          ),
                        ),
                        const SizedBox(height: NocturneSpacing.x4),
                        if (_chain == BitcoinChain.mainnet) ...[
                          _ErrorBanner(message: l10n.btcMainnetWarning),
                          const SizedBox(height: NocturneSpacing.x4),
                        ],
                        if (keys == null) ...[
                          Text(l10n.btcEnableBody),
                          const SizedBox(height: NocturneSpacing.x6),
                          FilledButton(
                            onPressed: _enable,
                            child: Text(l10n.btcEnableAction),
                          ),
                        ] else ...[
                          if (state != null)
                            SelectableText(
                              state.receive.address,
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: context.nocturne.textMuted,
                              ),
                            ),
                          const SizedBox(height: NocturneSpacing.x4),
                          if (error != null)
                            _ErrorBanner(message: describeError(l10n, error)),
                          if ((state?.fromCache ?? false) && !_refreshing)
                            const _OfflineCacheBanner(),
                          if (_refreshing) const LinearProgressIndicator(),
                          if (state != null) ...[
                            _BalanceHero(
                              amount: _formatBtc(state.confirmed),
                              symbol: symbol,
                            ),
                            if (state.pending != BigInt.zero)
                              Text(
                                l10n.btcPending(
                                  _formatBtc(state.pending),
                                  symbol,
                                ),
                                style: theme.textTheme.bodySmall,
                              ),
                          ],
                          const SizedBox(height: NocturneSpacing.x4),
                          Row(
                            children: [
                              Expanded(
                                child: OutlinedButton(
                                  onPressed: state == null
                                      ? null
                                      : () => _receive(state.receive),
                                  child: Text(l10n.actionReceive),
                                ),
                              ),
                              const SizedBox(width: NocturneSpacing.x4),
                              Expanded(
                                child: FilledButton(
                                  onPressed:
                                      state == null ||
                                          state.fromCache ||
                                          pending != null
                                      ? null
                                      : _send,
                                  child: Text(l10n.actionSend),
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: NocturneSpacing.x3),
                          OutlinedButton.icon(
                            onPressed: () => _openAirGap(keys),
                            icon: const Icon(Icons.qr_code_scanner),
                            label: Text(l10n.btcAirGap),
                          ),
                          if (widget.walletConnect
                              case final BitcoinWalletConnectService wc
                              when wc.isAvailable) ...[
                            const SizedBox(height: NocturneSpacing.x3),
                            ListenableBuilder(
                              // The controller repaints on Bitcoin
                              // WalletConnect changes.
                              listenable: _controller,
                              builder: (context, _) => OutlinedButton.icon(
                                onPressed: () => _openConnections(keys, wc),
                                icon: Badge.count(
                                  count: _walletConnectWaiting(wc),
                                  isLabelVisible: _walletConnectWaiting(wc) > 0,
                                  child: const Icon(Icons.link),
                                ),
                                label: Text(l10n.btcConnections),
                              ),
                            ),
                          ],
                          if (pending != null) ...[
                            const SizedBox(height: NocturneSpacing.x4),
                            Text(l10n.btcTxPending),
                            SelectableText(
                              pending.txid,
                              style: theme.textTheme.bodySmall,
                            ),
                            if (pending.plan case final plan?
                                when plan.change > BigInt.zero)
                              Align(
                                alignment: AlignmentDirectional.centerStart,
                                child: TextButton.icon(
                                  onPressed: state?.fromCache ?? true
                                      ? null
                                      : _bump,
                                  icon: const Icon(Icons.speed),
                                  label: Text(l10n.btcBump),
                                ),
                              ),
                          ] else if (_lastConfirmed) ...[
                            const SizedBox(height: NocturneSpacing.x4),
                            Text(l10n.btcTxConfirmed),
                          ],
                          if (state != null) ...[
                            const SizedBox(height: NocturneSpacing.x8),
                            _SectionTitle(l10n.tabActivity),
                            if (history.isEmpty) Text(l10n.activityEmpty),
                            for (final entry in history)
                              ListTile(
                                contentPadding: EdgeInsets.zero,
                                leading: Icon(
                                  entry.amount.isNegative
                                      ? Icons.arrow_upward
                                      : Icons.arrow_downward,
                                ),
                                title: Text(
                                  '${entry.amount.isNegative ? '−' : '+'}'
                                  '${_formatBtc(entry.amount.abs())} $symbol',
                                ),
                                subtitle: Text(
                                  entry.confirmed
                                      ? '${entry.txid.substring(0, 12)}…'
                                      : '${entry.txid.substring(0, 12)}… · '
                                            '${l10n.btcInMempool}',
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                            if (state.hasOlder && !state.fromCache)
                              TextButton(
                                onPressed: _loadingOlder ? null : _loadOlder,
                                child: Text(l10n.btcMoreHistory),
                              ),
                          ],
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

/// One operation with the wallet's Bitcoin key on the shared confirmation
/// sheet — the phone's PIN, or a card's PIN and tap; null when cancelled or
/// failed (the sheet shows why).
Future<T?> _bitcoinConfirm<T>(
  BuildContext context,
  WalletFlowController controller, {
  required String reason,
  required String Function() successBody,
  required Future<T> Function(BitcoinKeyAccess access) use,
}) async {
  T? result;
  await _confirmOperation(
    context,
    controller: controller,
    reason: reason,
    phoneVault: controller.activePhoneVault,
    biometricsOffered: controller.canUnlockWithBiometrics,
    run: (pin, useBiometrics) async {
      result = await controller.runBitcoinOperation(
        pin: pin,
        useBiometrics: useBiometrics,
        use: use,
      );
    },
    successBody: successBody,
  );
  return result;
}

String _btcChainLabel(AppLocalizations l10n, BitcoinChain chain) =>
    switch (chain) {
      BitcoinChain.testnet4 => l10n.btcChainTestnet4,
      BitcoinChain.mainnet => l10n.btcChainMainnet,
    };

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

enum _FeeSpeed { fast, normal, slow }

/// The send form and its review: recipient, amount or everything, and the
/// speed; then what the send will do — amount, fee, change — before the
/// confirmation sheet.
class _BitcoinSendSheet extends StatefulWidget {
  const _BitcoinSendSheet({required this.wallet, required this.client});

  final BitcoinWalletState wallet;
  final BitcoinExplorerClient client;

  @override
  State<_BitcoinSendSheet> createState() => _BitcoinSendSheetState();
}

class _BitcoinSendSheetState extends State<_BitcoinSendSheet> {
  final _recipient = TextEditingController();
  final _amount = TextEditingController();
  _FeeSpeed _speed = _FeeSpeed.normal;
  bool _sendAll = false;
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
    final amount = _sendAll ? BigInt.zero : _parseBtc(_amount.text);
    if (amount == null) {
      setState(
        () => _error = l10n.btcAmountInvalid(widget.wallet.chain.symbol),
      );
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final options = await widget.client.feeOptions(widget.wallet.chain);
      final rate = switch (_speed) {
        _FeeSpeed.fast => options.fast,
        _FeeSpeed.normal => options.normal,
        _FeeSpeed.slow => options.slow,
      };
      final plan = BitcoinTransferBuilder.plan(
        chain: widget.wallet.chain,
        recipient: _recipient.text,
        amount: amount,
        feeRate: rate,
        coins: widget.wallet.coins,
        changeAddress: widget.wallet.change,
        sendAll: _sendAll,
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
    final symbol = widget.wallet.chain.symbol;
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
            enabled: !_sendAll,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            decoration: InputDecoration(
              labelText: l10n.btcAmountLabel(symbol),
              helperText: _sendAll ? l10n.btcSendAllHint : null,
              helperMaxLines: 3,
            ),
          ),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            value: _sendAll,
            onChanged: (value) => setState(() => _sendAll = value),
            title: Text(l10n.btcSendAll),
          ),
          Text(l10n.btcSpeed),
          Wrap(
            spacing: NocturneSpacing.x3,
            runSpacing: NocturneSpacing.x2,
            children: [
              for (final speed in _FeeSpeed.values)
                ChoiceChip(
                  label: Text(switch (speed) {
                    _FeeSpeed.fast => l10n.btcSpeedFast,
                    _FeeSpeed.normal => l10n.btcSpeedNormal,
                    _FeeSpeed.slow => l10n.btcSpeedSlow,
                  }),
                  selected: _speed == speed,
                  onSelected: (_) => setState(() => _speed = speed),
                ),
            ],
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
            label: l10n.btcAmountLabel(symbol),
            value: '${_formatBtc(plan.amount)} $symbol',
          ),
          Text(
            l10n.btcFee(
              _formatBtc(plan.fee),
              plan.feeRate.toStringAsFixed(1),
              symbol,
            ),
          ),
          if (plan.change > BigInt.zero)
            Text(l10n.btcChange(_formatBtc(plan.change), symbol)),
          if (widget.wallet.chain == BitcoinChain.mainnet)
            _ErrorBanner(message: l10n.btcMainnetWarning),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(plan),
            child: Text(l10n.btcSignAndSend),
          ),
        ],
      ],
    );
  }
}
