import 'dart:async';
import 'dart:collection';
import 'dart:math' show Random;
import 'dart:typed_data';

// Flutter 3.50 deprecates the library in favour of package:material_ui;
// see docs/PLAN.md for the migration.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show Clipboard, ClipboardData;
import 'package:zxing2/qrcode.dart';

import 'airgap/account_export.dart';
import 'airgap/airgap_signed_requests.dart';
import 'airgap/eip4527.dart';
import 'airgap/eip4527_inbound.dart';
import 'airgap/eip4527_message_preview.dart';
import 'airgap/eip4527_transaction_preview.dart';
import 'auth/biometric_auth.dart';
import 'auth/external_digest_signer.dart';
import 'auth/phone_pin.dart';
import 'auth/wallet_operation_auth.dart';
import 'blockchain/blockchain_provider.dart';
import 'blockchain/evm_network_preference.dart';
import 'blockchain/network_config.dart';
import 'blockchain/snapshot_cache.dart';
import '../l10n/app_localizations.dart';
import 'app_locale.dart';
import 'chain_data_controller.dart';
import 'design/app_shell.dart';
import 'design/nocturne.dart';
import 'design/nocturne_palette.dart';
import 'design/platform_style.dart';
import 'error_text.dart';
import 'errors/app_error.dart';
import 'key_storage/backend_registry.dart';
import 'key_storage/custody_backend.dart';
import 'key_storage/key_derivation.dart';
import 'key_storage/key_storage_backend.dart';
import 'key_storage/bitcoin_key_store.dart';
import 'key_storage/phone_secure_vault.dart';
import 'key_storage/phone_ton_vault.dart';
import 'key_storage/rutoken_biometric_pin_store.dart';
import 'key_storage/rutoken_method_channel_adapter.dart';
import 'key_storage/rutoken_provisioning.dart';
import 'key_storage/rutoken_ton_vault.dart';
import 'key_storage/secure_key_value_store.dart';
import 'phrase/phrase_discovery.dart';
import 'phrase/phrase_keys.dart';
import 'phrase/phrase_wallet_records.dart';
import 'phrase/wallet_phrase.dart';
import 'qr/qr_scanner.dart';
import 'qr/ur_qr.dart';
import 'ton/keeper_sign_request.dart';
import 'ton/ton_account.dart';
import 'ton/ton_assets.dart';
import 'ton/ton_center_client.dart';
import 'bitcoin/bitcoin_account_export.dart';
import 'bitcoin/bitcoin_chain_preference.dart';
import 'bitcoin/bitcoin_dapp.dart';
import 'bitcoin/bitcoin_explorer_client.dart';
import 'bitcoin/bitcoin_key_access.dart';
import 'bitcoin/bitcoin_local_data.dart';
import 'bitcoin/bitcoin_network.dart';
import 'bitcoin/bitcoin_psbt.dart';
import 'bitcoin/bitcoin_psbt_ur.dart';
import 'bitcoin/bitcoin_hd.dart';
import 'bitcoin/bitcoin_transfer.dart';
import 'bitcoin/bitcoin_wallet_reader.dart';
import 'ton/ton_connect_service.dart';
import 'ton/ton_network.dart';
import 'ton/ton_network_preference.dart';
import 'ton/ton_requests.dart';
import 'ton/ton_transfer_service.dart';
import 'ton/ton_wallet_controller.dart';
import 'ton/ton_wallet_versions.dart';
import 'transactions/erc20_calldata.dart';
import 'transactions/hardened_transaction_service.dart';
import 'transactions/transaction_service.dart';
import 'transactions/transaction_tracker.dart';
import 'walletconnect/eip712.dart';
import 'walletconnect/eip712_preview.dart';
import 'walletconnect/wallet_connect_inbound.dart';
import 'walletconnect/wallet_connect_preflight.dart';
import 'walletconnect/wallet_connect_service.dart';
import 'walletconnect/wallet_connect_v2.dart';

// The wallet state machine + every domain action live in a widget-free
// WalletFlowController; the presentational widgets for each WalletFlowStage live
// in part files. This orchestrator just owns the controller and renders its
// current stage.
part 'wallet_flow_controller.dart';
part 'wallet_flow_screen_widgets.dart';
part 'wallet_flow_screen_onboarding.dart';
part 'wallet_flow_screen_phrase.dart';
part 'wallet_flow_screen_phrase_create.dart';
part 'wallet_flow_screen_unlocked.dart';
part 'wallet_flow_screen_tabs.dart';
part 'wallet_flow_screen_connections.dart';
part 'wallet_flow_screen_confirm.dart';
part 'wallet_flow_screen_phone_pin.dart';
part 'wallet_flow_screen_ton.dart';
part 'wallet_flow_screen_bitcoin.dart';
part 'wallet_flow_screen_bitcoin_airgap.dart';
part 'wallet_flow_screen_bitcoin_connections.dart';
part 'wallet_flow_screen_ton_requests.dart';
part 'wallet_flow_screen_ton_connections.dart';

enum WalletFlowStage {
  loading,
  welcome,
  phraseCreate,
  phraseImport,
  addCard,
  biometricPrompt,
  locked,
  unlocked,
  connections,
}

/// Only an explicit positive action authorizes a last attempt.
Future<bool> showRutokenLastAttemptDialog(BuildContext context) async {
  final l10n = AppLocalizations.of(context);
  final confirmed = await showDialog<bool>(
    context: context,
    barrierDismissible: false,
    builder: (context) => AlertDialog(
      title: Text(l10n.cardLastAttemptTitle),
      content: Text(l10n.cardLastAttemptWarning),
      actions: [
        TextButton(
          autofocus: true,
          onPressed: () => Navigator.pop(context, false),
          child: Text(l10n.actionCancel),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(context, true),
          child: Text(l10n.cardLastAttemptSubmit),
        ),
      ],
    ),
  );
  return confirmed == true;
}

class WalletFlowScreen extends StatefulWidget {
  const WalletFlowScreen({
    required this.store,
    required this.blockchainProvider,
    required this.transactionService,
    required this.transactionBroadcaster,
    required this.nonceProvider,
    required this.trackingTransport,
    required this.biometricAuthGateway,
    required this.walletConnectService,
    required this.walletConnectPreflight,
    required this.qrScanner,
    this.rutokenNativeAdapter,
    this.tonClient,
    this.bitcoinClient,
    this.bitcoinReader,
    super.key,
  });

  final SecureKeyValueStore store;
  final BlockchainProvider blockchainProvider;
  final TransactionService transactionService;
  final TransactionBroadcaster transactionBroadcaster;
  final NonceProvider nonceProvider;
  final JsonRpcTransport trackingTransport;
  final BiometricAuthGateway biometricAuthGateway;
  final WalletConnectService walletConnectService;
  final WalletConnectTransactionPreflight walletConnectPreflight;
  final QrScanner qrScanner;
  final RutokenNativeAdapter? rutokenNativeAdapter;
  final TonCenterClient? tonClient;
  final BitcoinExplorerClient? bitcoinClient;

  /// Reads the Bitcoin wallet; tests pass one without pauses.
  final BitcoinWalletReader? bitcoinReader;

  @override
  State<WalletFlowScreen> createState() => _WalletFlowScreenState();
}

class _WalletFlowScreenState extends State<WalletFlowScreen>
    with WidgetsBindingObserver {
  late final WalletFlowController _controller;
  late final ChainDataController _chainData;
  late final _tonNetworkPreference = TonNetworkPreference(widget.store);

  /// Which tab of the redesigned shell is showing. Pure presentation state, so
  /// it lives here rather than in the domain controller.
  AppTab _selectedTab = AppTab.wallet;
  bool _rutokenBiometricDialogOpen = false;
  bool _tonRouteOpen = false;

  bool _bitcoinRouteOpen = false;

  /// Opens the Bitcoin page; with [showWalletConnect], straight on its
  /// WalletConnect connections (from Связи), on [chain] when given.
  Future<void> _openBitcoinWallet({
    bool showWalletConnect = false,
    BitcoinChain? chain,
  }) async {
    if (!mounted || _bitcoinRouteOpen) return;
    _bitcoinRouteOpen = true;
    final relay = widget.walletConnectService;
    try {
      await Navigator.of(context).push<void>(
        MaterialPageRoute(
          builder: (_) => _BitcoinWalletPage(
            controller: _controller,
            store: widget.store,
            client: widget.bitcoinClient,
            reader: widget.bitcoinReader,
            scanner: widget.qrScanner,
            walletConnect: relay is BitcoinWalletConnectService ? relay : null,
            showWalletConnect: showWalletConnect,
            chain: chain,
          ),
        ),
      );
    } finally {
      _bitcoinRouteOpen = false;
    }
  }

  void _openTonConnections(TonWalletAddress? wallet) =>
      unawaited(_openTonWallet(showWalletConnect: true, open: wallet));

  /// Opens the TON page; with [showWalletConnect], straight on its
  /// connections (from Связи), on the wallet [open] when given.
  Future<void> _openTonWallet({
    bool showWalletConnect = false,
    TonWalletAddress? open,
  }) async {
    if (!mounted || _tonRouteOpen) return;
    _tonRouteOpen = true;
    final relay = widget.walletConnectService;
    try {
      await Navigator.of(context).push<void>(
        MaterialPageRoute(
          builder: (_) => _TonWalletPage(
            store: widget.store,
            networkPreference: _tonNetworkPreference,
            phone: _controller.phoneTon,
            adapter: _rutokenNativeAdapter,
            client: widget.tonClient,
            scanner: widget.qrScanner,
            walletConnect: relay is TonWalletConnectService ? relay : null,
            showWalletConnect: showWalletConnect,
            open: open,
          ),
        ),
      );
    } finally {
      _tonRouteOpen = false;
    }
  }

  /// The busy/NFC overlay lives in the ROOT overlay, not in the page, so it
  /// covers modal sheets too. Rendered inside the page it sat *below* the send
  /// sheet, which hid the card-tap prompt — and with it the cancel action.
  OverlayEntry? _busyEntry;
  late final RutokenNativeAdapter? _rutokenNativeAdapter;
  bool _confirmingLastAttempt = false;

  Future<bool> _confirmLastAttempt() async {
    if (!mounted || _confirmingLastAttempt) return false;
    _confirmingLastAttempt = true;
    _syncBusyOverlay();
    try {
      final confirmed = await showRutokenLastAttemptDialog(context);
      return mounted && confirmed;
    } finally {
      _confirmingLastAttempt = false;
      if (mounted) _syncBusyOverlay();
    }
  }

  @override
  void initState() {
    super.initState();
    _rutokenNativeAdapter =
        widget.rutokenNativeAdapter ??
        (isRutokenSupportedOnThisDevice
            ? MethodChannelRutokenNativeAdapter(
                confirmLastAttempt: _confirmLastAttempt,
              )
            : null);
    _controller = WalletFlowController(
      store: widget.store,
      biometricAuthGateway: widget.biometricAuthGateway,
      walletConnectService: widget.walletConnectService,
      walletConnectPreflight: widget.walletConnectPreflight,
      transactionService: widget.transactionService,
      transactionBroadcaster: widget.transactionBroadcaster,
      nonceProvider: widget.nonceProvider,
      qrScanner: widget.qrScanner,
      rutokenNativeAdapter: _rutokenNativeAdapter,
    )..addListener(_onControllerChanged);
    _chainData = ChainDataController(
      blockchainProvider: widget.blockchainProvider,
      networkPreference: EvmNetworkPreference(widget.store),
    )..addListener(_onChainDataChanged);
    unawaited(_open());
    WidgetsBinding.instance.addObserver(this);
  }

  /// The stored network first: the wallet's first request goes to it.
  Future<void> _open() async {
    await _chainData.restoreNetwork();
    if (mounted) await _controller.loadInitialState();
  }

  /// Feeds lock-on-open: the controller decides whether the time away was long
  /// enough to ask again.
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    switch (state) {
      case AppLifecycleState.paused:
      case AppLifecycleState.hidden:
        _controller.appBackgrounded();
      case AppLifecycleState.resumed:
        _controller.appResumed();
      case AppLifecycleState.inactive:
      case AppLifecycleState.detached:
        break;
    }
  }

  /// The controllers produce user-visible strings but hold no `BuildContext`,
  /// so the active bundle is pushed into them here — on first build and again
  /// whenever the locale changes.
  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final l10n = AppLocalizations.of(context);
    _controller.messages = l10n;
    _chainData.messages = l10n;
  }

  /// The tabs render from [_chainData], so the shell must rebuild when a
  /// snapshot, network or loading state changes — not only when the wallet
  /// controller ticks.
  void _onChainDataChanged() {
    if (mounted) {
      setState(() {});
    }
  }

  WalletFlowStage? _lastStage;

  void _onControllerChanged() {
    if (mounted) {
      final stage = _controller.stage;
      // Locking must not leave a sheet (the send form, a wallet list) showing
      // the wallet over the lock screen.
      if (stage == WalletFlowStage.locked &&
          _lastStage != WalletFlowStage.locked) {
        Navigator.of(context).popUntil((route) => route.isFirst);
      }
      _lastStage = stage;
      // Keep the shared chain data pointed at whatever wallet is active; the
      // controller ignores a repeated address, so this is cheap on every tick.
      _chainData.setAddress(_controller.summary?.address);
      // The controller can leave the connections stage on its own (its own back
      // action, or a rejected request). Follow it back to the wallet tab,
      // otherwise the shell would keep showing an emptied Связи tab.
      if (_selectedTab == AppTab.connections &&
          _controller.stage != WalletFlowStage.connections) {
        _selectedTab = AppTab.wallet;
      }
      setState(() {});
      _syncBusyOverlay();
      _scheduleRutokenBiometricOffer();
    }
  }

  void _syncBusyOverlay() {
    final message = _controller.busyMessage;
    // A confirmation sheet shows the operation's progress in its own step;
    // the overlay on top of it would hide that step and its cancel action.
    if (message == null ||
        _confirmingLastAttempt ||
        _controller.isInlineConfirmationActive) {
      _busyEntry?.remove();
      _busyEntry = null;
      return;
    }
    if (_busyEntry case final OverlayEntry entry) {
      entry.markNeedsBuild();
      return;
    }
    final entry = OverlayEntry(
      builder: (_) => _BusyOverlay(
        message: _controller.busyMessage ?? message,
        onCancel: _controller.canCancelBusyOperation
            ? _controller.cancelBusyOperation
            : null,
        cancellationRequested: _controller.isBusyCancellationRequested,
        awaitingCard: _controller.isAwaitingCard,
      ),
    );
    _busyEntry = entry;
    Overlay.of(context, rootOverlay: true).insert(entry);
  }

  void _scheduleRutokenBiometricOffer() {
    // Waits for any confirmation sheet to close, so the offer follows the
    // operation's result instead of covering it.
    if (_rutokenBiometricDialogOpen ||
        _controller.isInlineConfirmationActive ||
        !_controller.hasPendingRutokenBiometricOffer) {
      return;
    }
    _rutokenBiometricDialogOpen = true;
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted) {
        _rutokenBiometricDialogOpen = false;
        return;
      }
      final enabled = await showDialog<bool>(
        context: context,
        barrierDismissible: false,
        builder: (context) {
          final l10n = AppLocalizations.of(context);
          return AlertDialog(
            title: Text(l10n.cardBiometricOfferTitle),
            content: Text(l10n.cardBiometricOfferBody),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(context).pop(false),
                child: Text(l10n.cardBiometricOfferDecline),
              ),
              FilledButton(
                onPressed: () => Navigator.of(context).pop(true),
                child: Text(l10n.cardBiometricOfferAccept),
              ),
            ],
          );
        },
      );
      if (mounted) {
        await _controller.completeRutokenBiometricOffer(enabled ?? false);
      }
      _rutokenBiometricDialogOpen = false;
      if (mounted) {
        _scheduleRutokenBiometricOffer();
      }
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _busyEntry?.remove();
    _busyEntry = null;
    _controller.removeListener(_onControllerChanged);
    _controller.dispose();
    _chainData.removeListener(_onChainDataChanged);
    _chainData.dispose();
    super.dispose();
  }

  /// Whether the current stage is part of the main app (which the redesign
  /// presents as four tabs) rather than the onboarding/auth flow (which stays
  /// full-screen, with no tab bar).
  bool get _isMainAppStage =>
      _controller.stage == WalletFlowStage.unlocked ||
      _controller.stage == WalletFlowStage.connections;

  void _onTabSelected(AppTab tab) {
    // `connections` is still a controller stage, so selecting its tab enters
    // that stage and leaving it returns to the dashboard.
    if (tab == AppTab.connections) {
      if (_controller.stage != WalletFlowStage.connections) {
        _controller.openConnections();
      }
    } else if (_controller.stage == WalletFlowStage.connections) {
      _controller.closeConnections();
    }
    setState(() => _selectedTab = tab);
  }

  @override
  Widget build(BuildContext context) {
    if (_isMainAppStage) {
      return _buildMainApp(context);
    }
    if (_controller.stage == WalletFlowStage.locked) {
      // A screen of its own, not the onboarding card: the card's header and
      // margins left no room for the keypad (owner, iPhone Duo, 2026-11-26).
      return Scaffold(body: SafeArea(child: _buildStageBody()));
    }
    return _buildOnboarding(context);
  }

  Widget _buildMainApp(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    // The tab the shell shows follows the controller when it drives the stage
    // itself (e.g. an incoming WalletConnect request opens Connections).
    final tab = _controller.stage == WalletFlowStage.connections
        ? AppTab.connections
        : _selectedTab;
    final errorMessage = _controller.errorMessage;

    return Stack(
      children: [
        AppShell(
          title: switch (tab) {
            AppTab.wallet => l10n.tabWallet,
            AppTab.activity => l10n.tabActivity,
            AppTab.connections => l10n.tabConnections,
            AppTab.settings => l10n.tabSettings,
          },
          tabs: <AppTabItem>[
            AppTabItem(
              tab: AppTab.wallet,
              label: l10n.tabWallet,
              icon: Icons.account_balance_wallet_outlined,
              iosSymbol: 'wallet.pass',
            ),
            AppTabItem(
              tab: AppTab.activity,
              label: l10n.tabActivity,
              icon: Icons.history,
              iosSymbol: 'clock.arrow.circlepath',
            ),
            AppTabItem(
              tab: AppTab.connections,
              label: l10n.tabConnections,
              icon: Icons.hub_outlined,
              iosSymbol: 'link',
              badge: _controller.walletConnectWaiting,
            ),
            AppTabItem(
              tab: AppTab.settings,
              label: l10n.tabSettings,
              icon: Icons.settings_outlined,
              iosSymbol: 'gearshape',
            ),
          ],
          currentTab: tab,
          onTabSelected: _onTabSelected,
          banner: errorMessage == null
              ? null
              : Padding(
                  padding: const EdgeInsets.fromLTRB(
                    NocturneSpacing.gutter,
                    0,
                    NocturneSpacing.gutter,
                    NocturneSpacing.x3,
                  ),
                  child: _ErrorBanner(message: errorMessage),
                ),
          // Pull to refresh on every tab: the balance, the asset list and the
          // history all come from the same snapshot, so one gesture reloads
          // whichever tab is showing.
          child: RefreshIndicator(
            onRefresh: _chainData.refresh,
            color: context.nocturne.accent,
            backgroundColor: context.nocturne.surface,
            child: SingleChildScrollView(
              physics: const AlwaysScrollableScrollPhysics(),
              padding: const EdgeInsets.fromLTRB(
                NocturneSpacing.gutter,
                0,
                NocturneSpacing.gutter,
                NocturneSpacing.x8,
              ),
              child: _buildTabBody(tab),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildTabBody(AppTab tab) {
    // A TON-only wallet has no Ethereum account: its wallet, history and
    // connections all live on the TON page.
    if (!_controller.hasEthereum && tab != AppTab.settings) {
      return _TonOnlyPanel(
        tonWaiting: _controller.tonWalletConnectWaiting,
        tonWallets: _controller.tonWalletConnectWallets,
        onOpenTon: _openTonWallet,
        onOpenTonConnections: _openTonConnections,
      );
    }
    switch (tab) {
      case AppTab.wallet:
        return _WalletTab(
          controller: _controller,
          chainData: _chainData,
          address: _controller.summary?.address ?? '—',
          transactionService: widget.transactionService,
          trackingTransport: widget.trackingTransport,
          canUnlockWithBiometrics: _controller.canUnlockWithBiometrics,
          onScan: () => _onTabSelected(AppTab.connections),
          onOpenTon: _openTonWallet,
          onOpenBitcoin: _openBitcoinWallet,
        );
      case AppTab.connections:
        return _buildStageBody();
      case AppTab.activity:
        return _ActivityTab(chainData: _chainData);
      case AppTab.settings:
        return _SettingsTab(
          chainData: _chainData,
          address:
              _controller.summary?.address ??
              (_controller.hasEthereum ? '—' : 'TON'),
          backendLabel: _controller.backendLabel,
          currentBackendId: _controller.effectiveBackendId,
          biometricsEnabled: _controller.biometricsEnabled,
          biometricsAvailable: _controller.biometricsAvailable,
          phoneVault: _controller.activePhoneVault,
          isHardwareCustody: _controller.activeBackend is WalletCustodyBackend,
          lockOnOpenEnabled: _controller.lockOnOpenEnabled,
          onBiometricsChanged: _controller.setBiometricsFromSettings,
          onLockOnOpenChanged: _controller.setLockOnOpen,
          onLock: _controller.lockWallet,
          onRefresh: _chainData.refresh,
          onFindFunds: _findWalletFunds,
          onListWallets: _controller.listSwitchableWallets,
          onSwitchWallet: _controller.switchActiveWallet,
          onSelectedCardProfileId: _controller.selectedCardProfileId,
          onForgetCard: _controller.forgetCard,
          // Goes straight to adoption rather than back to the welcome screen:
          // that screen's «Создать кошелёк» writes a fresh seed into the phone
          // vault, and routing here would put that one tap away from a wallet
          // the user already has.
          // Opens the add-card screen rather than the welcome screen: that
          // screen's «Создать кошелёк» writes a fresh seed into the phone vault,
          // which must not be one tap away from a wallet the user already has.
          onConnectAnotherCard: _rutokenNativeAdapter == null
              ? null
              : _controller.openAddCard,
          onDeleteWallet: _controller.activeBackend is WalletCustodyBackend
              ? null
              : _deletePhoneWallet,
        );
    }
  }

  Future<void> _findWalletFunds() async {
    final recoverTonKeys = await _showWalletFunds();
    if (!recoverTonKeys || !mounted || !_isMainAppStage) return;
    final l10n = AppLocalizations.of(context);
    final recovered = await _confirmOperation(
      context,
      controller: _controller,
      reason: l10n.settingsFundSearchTonReason,
      phoneVault: _controller.activePhoneVault,
      biometricsOffered: _controller.canUnlockWithBiometrics,
      run: _controller._recoverTonSearchKeys,
      successBody: () => l10n.settingsFundSearchTonReady,
    );
    if (recovered && mounted && _isMainAppStage) await _showWalletFunds();
  }

  Future<bool> _showWalletFunds() async {
    final bitcoin = widget.bitcoinClient ?? BitcoinExplorerClient();
    final ton = widget.tonClient ?? TonCenterClient();
    final _WalletFundSearch? result;
    try {
      result = await _controller._rescanWalletFunds(
        PhraseDiscoverer(bitcoin: bitcoin, ton: ton),
      );
    } finally {
      if (widget.bitcoinClient == null) bitcoin.close();
      if (widget.tonClient == null) ton.close();
    }
    final search = result;
    if (!mounted || !_isMainAppStage || search == null) return false;
    final recover = await showDialog<bool>(
      context: context,
      builder: (context) {
        final l10n = AppLocalizations.of(context);
        String label(_FundSearchStatus status) => switch (status) {
          _FundSearchStatus.noKeys => l10n.settingsFundSearchNoKeys,
          _FundSearchStatus.unavailable => l10n.settingsFundSearchUnavailable,
          _FundSearchStatus.partial => l10n.settingsFundSearchPartial,
          _FundSearchStatus.empty => l10n.settingsFundSearchEmpty,
          _FundSearchStatus.found => l10n.settingsFundSearchFound,
        };
        return AlertDialog(
          scrollable: true,
          title: Text(l10n.settingsFundSearchTitle),
          content: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _SummaryTile(
                label: _btcChainLabel(l10n, search.bitcoinChain),
                value: label(search.bitcoin),
              ),
              const SizedBox(height: NocturneSpacing.x3),
              _SummaryTile(
                label: _tonNetworkLabel(l10n, search.tonNetwork),
                value: label(search.ton),
              ),
            ],
          ),
          actions: [
            if (search.recoverTonKeys)
              TextButton(
                onPressed: () => Navigator.pop(context, true),
                child: Text(l10n.settingsFundSearchMoreTon),
              ),
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: Text(l10n.actionDone),
            ),
          ],
        );
      },
    );
    return recover ?? false;
  }

  /// After deleting, the next wallet starts on its first tab, not on the
  /// Settings tab the deletion was made from.
  Future<void> _deletePhoneWallet() async {
    await _controller.deletePhoneWallet();
    if (mounted) {
      setState(() => _selectedTab = AppTab.wallet);
    }
  }

  Widget _buildOnboarding(BuildContext context) {
    final theme = Theme.of(context);
    final errorMessage = _controller.errorMessage;

    return Scaffold(
      body: Stack(
        children: [
          SafeArea(
            child: Center(
              child: SingleChildScrollView(
                padding: const EdgeInsets.all(24),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 560),
                  child: Card(
                    elevation: 0,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(28),
                      side: BorderSide(color: theme.colorScheme.outlineVariant),
                    ),
                    child: Padding(
                      padding: const EdgeInsets.all(28),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const _Header(),
                          if (errorMessage != null) ...[
                            const SizedBox(height: 20),
                            _ErrorBanner(message: errorMessage),
                          ],
                          const SizedBox(height: 24),
                          _buildStageBody(),
                          if (_controller.stage == WalletFlowStage.welcome)
                            TextButton(
                              onPressed: _openTonWallet,
                              child: Text(
                                AppLocalizations.of(context).tonOpenWallet,
                              ),
                            ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildStageBody() {
    final controller = _controller;
    switch (controller.stage) {
      case WalletFlowStage.loading:
        return const Center(child: CircularProgressIndicator());
      case WalletFlowStage.welcome:
        return _WelcomeStage(
          controller: controller,
          backendEntries: controller.backendEntries,
          isRutokenSelected: controller.isRutokenSelected,
          onBackendSelected: controller.selectBackend,
          onCreatePressed: controller.goToCreateWallet,
          onImportPressed: controller.goToImportWallet,
          onRutokenDiagnostic: controller.hasRutokenNativeAdapter
              ? controller.runRutokenTransportDiagnostic
              : null,
          onRutokenCreate: controller.hasRutokenNativeAdapter
              ? controller.goToRutokenCreate
              : null,
          onRutokenImport: controller.hasRutokenNativeAdapter
              ? controller.goToRutokenImport
              : null,
          onRutokenAdopt: controller.hasRutokenNativeAdapter
              ? controller.adoptExistingRutoken
              : null,
          rutokenDiagnosticResult: controller.rutokenDiagnosticResult,
          rutokenProvisioningResult: controller.rutokenProvisioningResult,
        );
      case WalletFlowStage.phraseCreate:
        return _PhraseCreateStage(controller: controller);
      case WalletFlowStage.phraseImport:
        return _PhraseImportStage(
          controller: controller,
          ethereum: widget.blockchainProvider,
          chainData: _chainData,
          bitcoinClient: widget.bitcoinClient,
          tonClient: widget.tonClient,
        );
      case WalletFlowStage.addCard:
        return _AddCardStage(controller: controller);
      case WalletFlowStage.biometricPrompt:
        return _BiometricPromptStage(
          isAvailable: controller.biometricsAvailable,
          isSimulated: isDesktopPlatform,
          onSkip: () => controller.completeBiometricChoice(false),
          onEnable: controller.biometricsAvailable
              ? () => controller.completeBiometricChoice(true)
              : null,
        );
      case WalletFlowStage.locked:
        return _LockedStage(
          summary: controller.summary,
          backendLabel: controller.backendLabel,
          isExternalBackend: controller.isExternalBackendSelected,
          biometricsEnabled: controller.biometricsEnabled,
          errorMessage: controller.errorMessage,
          onUnlock: controller.unlockWallet,
          onUnlockWithBiometrics: controller.canUnlockWithBiometrics
              ? controller.unlockWithBiometrics
              : null,
          phoneVault: controller.activePhoneVault,
        );
      case WalletFlowStage.unlocked:
        // Reached only through the tab shell, which renders _WalletTab; this
        // arm keeps the switch exhaustive.
        return const SizedBox.shrink();
      case WalletFlowStage.connections:
        return _ConnectionsStage(
          controller: controller,
          walletConnect: widget.walletConnectService,
          sessions: controller.walletConnectSessions,
          pendingProposal: controller.pendingProposal,
          pendingRequest: controller.pendingRequest,
          pendingRequestPreview: controller.pendingRequestPreview,
          pendingRequestPreviewError: controller.pendingRequestPreviewError,
          isPendingRequestPreviewLoading:
              controller.isPendingRequestPreviewLoading,
          airGapAccountExportPayload: controller.airGapAccountExportPayload,
          airGapRequest: controller.airGapRequest,
          airGapRequestPreview: controller.airGapRequestPreview,
          airGapMessagePreview: controller.airGapMessagePreview,
          airGapTypedDataPreview: controller.airGapTypedDataPreview,
          airGapRequestSignedBefore: controller.airGapRequestSignedBefore,
          airGapResponsePayload: controller.airGapResponsePayload,
          walletAddress: controller.summary?.address,
          isQrCameraAvailable: controller.isQrCameraAvailable,
          isQrFileLoadAvailable: controller.isQrFileLoadAvailable,
          canUnlockWithBiometrics: controller.canUnlockWithBiometrics,
          onScanQrCamera: controller.scanQrWithCamera,
          onLoadQrFromFile: controller.loadQrFromFile,
          onPair: controller.pairWalletConnect,
          onApprove: controller.approvePendingProposal,
          onReject: controller.rejectPendingProposal,
          onApproveRequest: controller.approvePendingRequest,
          onRejectRequest: controller.rejectPendingRequest,
          onPrepareAirGapAccountExport: controller.prepareAirGapAccountExport,
          onScanAirGapRequest: controller.scanAirGapRequestWithCamera,
          onLoadAirGapRequest: controller.loadAirGapRequestFromFile,
          onSignAirGapRequest: controller.signPendingAirGapRequest,
          onClearAirGapRequest: controller.clearAirGapRequest,
          onDisconnect: (topic) =>
              controller.disconnectWalletConnectSession(topic: topic),
          tonWaiting: controller.tonWalletConnectWaiting,
          tonWallets: controller.tonWalletConnectWallets,
          bitcoinWaiting: controller.bitcoinWalletConnectWaiting,
          onOpenTon: _openTonConnections,
          onOpenBitcoin: () => _openBitcoinWallet(
            showWalletConnect: true,
            chain: controller.bitcoinWalletConnectChain,
          ),
          onBack: controller.closeConnections,
        );
    }
  }
}
