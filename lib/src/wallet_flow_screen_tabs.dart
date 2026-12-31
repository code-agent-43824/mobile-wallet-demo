part of 'wallet_flow_screen.dart';

/// The user-facing name of a network. [EvmNetworkConfig.name] is the technical
/// identifier used in diagnostics and logs; the UI shows a translated label so
/// «Тестовая сеть Sepolia» reads as what it is rather than as a chain id.
String _networkLabel(AppLocalizations l10n, EvmNetwork network) =>
    switch (network) {
      EvmNetwork.ethereumMainnet => l10n.networkMainnet,
      EvmNetwork.ethereumSepolia => l10n.networkSepolia,
    };

/// What the wallet switcher renders: the wallets plus which card is active.
///
/// Both are loaded together so the sheet resolves them in one `FutureBuilder`
/// and never draws a list with no row ticked.
class _WalletSwitcherData {
  const _WalletSwitcherData({
    required this.wallets,
    required this.selectedCardProfileId,
  });

  final List<SwitchableWallet> wallets;
  final String? selectedCardProfileId;

  /// The active wallet is the active *backend*, and for a card also the
  /// selected profile — otherwise every registered card would tick at once.
  bool isActive(SwitchableWallet wallet, String currentBackendId) {
    if (wallet.backendId != currentBackendId) return false;
    if (!wallet.isCard) return !wallet.isEmptySlot;
    return wallet.cardProfileId == selectedCardProfileId;
  }
}

/// A language's name in that language — deliberately not translated, so the
/// list reads the same whichever language the app is currently showing.
String _historyDirectionLabel(AppLocalizations l10n, HistoryDirection value) =>
    switch (value) {
      HistoryDirection.incoming => l10n.historyIncoming,
      HistoryDirection.outgoing => l10n.historyOutgoing,
      HistoryDirection.self => l10n.historySelf,
      HistoryDirection.contract => l10n.historyContract,
      HistoryDirection.unknown => l10n.historyUnknown,
    };

String _historyStatusLabel(AppLocalizations l10n, HistoryStatus value) =>
    switch (value) {
      HistoryStatus.success => l10n.historySuccess,
      HistoryStatus.failed => l10n.historyFailed,
      HistoryStatus.pending => l10n.historyPending,
      HistoryStatus.unknown => l10n.historyUnknown,
    };

String _languageName(Locale locale) => switch (locale.languageCode) {
  'en' => 'English',
  _ => 'Русский',
};

/// The **Активность** tab: the wallet's recent transactions.
///
/// Reads the shared [ChainDataController] rather than loading its own snapshot,
/// so switching tabs never re-fetches what the Кошелёк tab already has.
class _ActivityTab extends StatelessWidget {
  const _ActivityTab({required this.chainData});

  final ChainDataController chainData;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final snapshot = chainData.snapshot;

    if (chainData.isInitialLoad) {
      return const Padding(
        padding: EdgeInsets.only(top: NocturneSpacing.x8),
        child: Center(child: CircularProgressIndicator()),
      );
    }

    if (chainData.errorMessage case final String error) {
      return Padding(
        padding: const EdgeInsets.only(top: NocturneSpacing.x4),
        child: _ErrorBanner(message: error),
      );
    }

    final transactions = snapshot?.recentTransactions ?? const [];
    if (transactions.isEmpty) {
      return Padding(
        padding: const EdgeInsets.only(top: NocturneSpacing.x8),
        child: Center(
          child: Text(
            l10n.activityEmpty,
            style: theme.textTheme.bodyMedium?.copyWith(
              color: context.nocturne.textMuted,
            ),
          ),
        ),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (chainData.isFromCache) ...[
          const _OfflineCacheBanner(),
          const SizedBox(height: NocturneSpacing.x4),
        ],
        for (final tx in transactions)
          Padding(
            padding: const EdgeInsets.only(bottom: NocturneSpacing.x3),
            child: _SummaryTile(
              label:
                  '${_historyDirectionLabel(l10n, tx.direction)} · '
                  '${_historyStatusLabel(l10n, tx.status)}',
              value:
                  '${tx.valueFormatted}\n${tx.counterparty}\n'
                  '${tx.timestampUtc?.toIso8601String() ?? l10n.activityUnknownTime}',
            ),
          ),
      ],
    );
  }
}

/// The **Настройки** tab.
///
/// Holds the wallet-level switches, and is where the redesign parks the
/// technical rows (RPC endpoint, fetch time, data source) behind a
/// «Подробности» sheet instead of showing them on the main screen.
class _SettingsTab extends StatelessWidget {
  const _SettingsTab({
    required this.chainData,
    required this.address,
    required this.backendLabel,
    required this.currentBackendId,
    required this.biometricsEnabled,
    required this.biometricsAvailable,
    required this.phoneVault,
    required this.isHardwareCustody,
    required this.lockOnOpenEnabled,
    required this.onBiometricsChanged,
    required this.onLockOnOpenChanged,
    required this.onLock,
    required this.onRefresh,
    required this.onFindFunds,
    required this.onListWallets,
    required this.onSwitchWallet,
    required this.onSelectedCardProfileId,
    required this.onForgetCard,
    required this.onConnectAnotherCard,
    required this.onDeleteWallet,
  });

  final ChainDataController chainData;
  final String address;
  final String backendLabel;
  final String currentBackendId;
  final bool biometricsEnabled;
  final bool biometricsAvailable;

  /// The vault the wallet PIN opens; null for a card.
  final PhoneSecureVault? phoneVault;
  final bool isHardwareCustody;
  final bool lockOnOpenEnabled;

  /// Toggles biometric quick unlock. Turning it on carries the wallet PIN
  /// from the confirmation sheet; turning it off needs no PIN.
  final Future<void> Function(bool enabled, {String? pin}) onBiometricsChanged;
  final Future<void> Function(bool enabled) onLockOnOpenChanged;
  final VoidCallback onLock;
  final Future<void> Function() onRefresh;
  final Future<void> Function() onFindFunds;
  final Future<List<SwitchableWallet>> Function() onListWallets;
  final Future<void> Function(SwitchableWallet wallet) onSwitchWallet;

  /// Which card profile is active, so the list can tick the right row when two
  /// cards share the same storage name.
  final Future<String?> Function() onSelectedCardProfileId;

  final Future<void> Function(String cardProfileId) onForgetCard;

  /// Null when this build has no card transport (desktop, or a test without an
  /// adapter) — the switcher then offers no way to add one.
  final VoidCallback? onConnectAnotherCard;

  /// Deletes the phone wallet; null for a card, whose key the phone does not
  /// hold (forgetting a card lives in the wallet switcher).
  final Future<void> Function()? onDeleteWallet;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final deleteWallet = onDeleteWallet;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _SummaryTile(label: l10n.settingsActiveAddress, value: address),
        const SizedBox(height: NocturneSpacing.x3),
        _SummaryTile(
          label: l10n.settingsKeyStorage,
          value: isHardwareCustody ? l10n.custodyCard : l10n.custodyPhone,
        ),
        const SizedBox(height: NocturneSpacing.x3),
        _SummaryTile(
          label: l10n.settingsKeyAccess,
          value: l10n.settingsKeyAccessViewOnly,
        ),
        const SizedBox(height: NocturneSpacing.x3),
        if (isHardwareCustody)
          _SummaryTile(
            label: l10n.settingsBiometrics,
            value: biometricsEnabled ? l10n.settingsOn : l10n.settingsOff,
          )
        else
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            value: biometricsEnabled,
            // Without biometrics on the device the switch stays off and dimmed;
            // the reason is on the subtitle, not in an error toast.
            onChanged: biometricsAvailable
                ? (enabled) => _toggleBiometrics(context, enabled)
                : null,
            title: Text(l10n.settingsBiometrics),
            subtitle: Text(l10n.settingsBiometricsBody),
          ),
        const SizedBox(height: NocturneSpacing.x3),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          value: lockOnOpenEnabled,
          onChanged: onLockOnOpenChanged,
          title: Text(l10n.settingsLockOnOpen),
          subtitle: Text(l10n.settingsLockOnOpenBody),
        ),
        const SizedBox(height: NocturneSpacing.x6),
        OutlinedButton.icon(
          onPressed: () => _showWalletSwitcher(context),
          icon: const Icon(Icons.swap_horiz),
          label: Text(l10n.settingsSwitchWallet),
        ),
        const SizedBox(height: NocturneSpacing.x3),
        if (AppLocaleScope.maybeOf(context) != null)
          OutlinedButton.icon(
            onPressed: () => _showLanguageSheet(context),
            icon: const Icon(Icons.translate),
            label: Text(l10n.settingsLanguage),
          ),
        const SizedBox(height: NocturneSpacing.x3),
        OutlinedButton(
          onPressed: () => _showDetailsSheet(context),
          child: Text(l10n.settingsDetails),
        ),
        const SizedBox(height: NocturneSpacing.x6),
        Wrap(
          spacing: NocturneSpacing.x4,
          runSpacing: NocturneSpacing.x4,
          children: [
            OutlinedButton.icon(
              onPressed: onRefresh,
              icon: const Icon(Icons.refresh),
              label: Text(l10n.settingsRefreshChain),
            ),
            OutlinedButton.icon(
              onPressed: onFindFunds,
              icon: const Icon(Icons.search),
              label: Text(l10n.phraseFindFunds),
            ),
            // A card unlocks with its PIN and a tap, so locking is offered for
            // both kinds of wallet.
            OutlinedButton.icon(
              onPressed: onLock,
              icon: const Icon(Icons.lock_outline),
              label: Text(l10n.settingsLockAgain),
            ),
          ],
        ),
        if (deleteWallet != null) ...[
          const SizedBox(height: NocturneSpacing.x8 * 2),
          _DangerZone(
            onDeleteWallet: () => _confirmDeleteWallet(context, deleteWallet),
          ),
        ],
      ],
    );
  }

  Future<void> _confirmDeleteWallet(
    BuildContext context,
    Future<void> Function() deleteWallet,
  ) async {
    // Bitcoin is derived from the same phrase, so its funds go with it.
    final note = AppLocalizations.of(context).deleteWalletOtherChainsNote;
    if (await _confirmWalletDeletion(context, address, note: note)) {
      await deleteWallet();
    }
  }

  /// Toggles biometric quick unlock from Settings. Turning it off is a single
  /// call; turning it on first asks for the wallet PIN in a sheet — the vault
  /// unwraps the key once and stores it behind biometrics.
  Future<void> _toggleBiometrics(BuildContext context, bool enabled) async {
    if (!enabled) {
      await onBiometricsChanged(false);
      return;
    }
    final l10n = AppLocalizations.of(context);
    final style = PlatformStyle.of(context);
    final pin = await showModalBottomSheet<String>(
      context: context,
      backgroundColor: context.nocturne.surface,
      shape: RoundedRectangleBorder(borderRadius: style.sheetBorderRadius),
      isScrollControlled: true,
      builder: (sheetContext) => _SheetSafeArea(
        child: SingleChildScrollView(
          padding: EdgeInsets.only(
            left: NocturneSpacing.x6,
            right: NocturneSpacing.x6,
            bottom: MediaQuery.of(sheetContext).viewInsets.bottom,
          ),
          child: _PinEntryPanel(
            title: l10n.settingsBiometrics,
            reason: l10n.settingsBiometricsEnableReason,
            phoneVault: phoneVault,
            confirmLabel: l10n.biometricsEnable,
            biometricsOffered: false,
            onPin: (pin) => Navigator.of(sheetContext).pop(pin),
            onBiometrics: () {},
            onCancel: () => Navigator.of(sheetContext).pop(),
          ),
        ),
      ),
    );
    if (pin != null && pin.isNotEmpty) {
      await onBiometricsChanged(true, pin: pin);
    }
  }

  /// Language picker. Each option is written in its own language, so it stays
  /// readable to someone who opened the app in a language they do not read;
  /// "system" clears the stored choice and follows the device again.
  void _showLanguageSheet(BuildContext context) {
    final scope = AppLocaleScope.maybeOf(context);
    if (scope == null) {
      return;
    }
    final l10n = AppLocalizations.of(context);
    final style = PlatformStyle.of(context);
    showModalBottomSheet<void>(
      context: context,
      // Sized by its content and scrollable, so large Dynamic Type or a short
      // window still reaches every row.
      isScrollControlled: true,
      backgroundColor: context.nocturne.surface,
      shape: RoundedRectangleBorder(borderRadius: style.sheetBorderRadius),
      builder: (sheetContext) => SafeArea(
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const SizedBox(height: NocturneSpacing.x6),
              for (final option in <({Locale? locale, String label})>[
                (locale: null, label: l10n.settingsLanguageSystem),
                for (final locale in selectableLocales)
                  (locale: locale, label: _languageName(locale)),
              ])
                ListTile(
                  title: Text(option.label),
                  trailing:
                      option.locale?.languageCode == scope.locale?.languageCode
                      ? Icon(Icons.check, color: context.nocturne.accent)
                      : null,
                  onTap: () {
                    Navigator.of(sheetContext).pop();
                    scope.onLocaleChanged(option.locale);
                  },
                ),
              const SizedBox(height: NocturneSpacing.x4),
            ],
          ),
        ),
      ),
    );
  }

  /// One row per wallet. Cards with the same account share a row, with a
  /// choice of which card to use for biometric PIN entry.
  void _showWalletSwitcher(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final style = PlatformStyle.of(context);
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: context.nocturne.surface,
      shape: RoundedRectangleBorder(borderRadius: style.sheetBorderRadius),
      isScrollControlled: true,
      builder: (sheetContext) {
        final theme = Theme.of(sheetContext);
        return SafeArea(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(NocturneSpacing.gutter),
            child: FutureBuilder<_WalletSwitcherData>(
              future: _loadSwitcherData(),
              builder: (builderContext, snapshot) {
                final data = snapshot.data;
                return Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(l10n.walletsTitle, style: theme.textTheme.titleLarge),
                    const SizedBox(height: NocturneSpacing.x4),
                    if (data == null)
                      const Padding(
                        padding: EdgeInsets.all(NocturneSpacing.x8),
                        child: Center(child: CircularProgressIndicator()),
                      )
                    else
                      for (final wallet in data.wallets)
                        ListTile(
                          contentPadding: EdgeInsets.zero,
                          title: Text(wallet.label),
                          subtitle: wallet.serials.length < 2
                              ? Text(
                                  _walletSubtitle(l10n, wallet),
                                  style: theme.textTheme.bodySmall,
                                )
                              : Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      wallet.address!,
                                      style: theme.textTheme.bodySmall,
                                    ),
                                    PopupMenuButton<String>(
                                      tooltip: l10n.walletsBiometricCard,
                                      initialValue: wallet.serial,
                                      onSelected: (serial) {
                                        Navigator.of(sheetContext).pop();
                                        onSwitchWallet(wallet.withCard(serial));
                                      },
                                      itemBuilder: (_) => [
                                        for (final serial in wallet.serials)
                                          CheckedPopupMenuItem(
                                            value: serial,
                                            checked: serial == wallet.serial,
                                            child: Text(serial),
                                          ),
                                      ],
                                      child: Padding(
                                        padding: const EdgeInsets.symmetric(
                                          vertical: 10,
                                        ),
                                        child: Row(
                                          children: [
                                            Flexible(
                                              child: Text(
                                                [
                                                  l10n.walletsBiometricCard,
                                                  if (wallet.serial != null)
                                                    wallet.serial!,
                                                ].join(' · '),
                                              ),
                                            ),
                                            const Icon(Icons.arrow_drop_down),
                                          ],
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                          leading: data.isActive(wallet, currentBackendId)
                              ? Icon(
                                  Icons.check,
                                  color: context.nocturne.accent,
                                )
                              : Icon(
                                  Icons.circle_outlined,
                                  color: context.nocturne.textFaint,
                                ),
                          // Forget the entire local profile, including every
                          // card registered to this wallet on this phone.
                          trailing: wallet.cardProfileId == null
                              ? null
                              : IconButton(
                                  icon: const Icon(Icons.delete_outline),
                                  tooltip: wallet.serials.length > 1
                                      ? l10n.walletsForgetCards
                                      : l10n.walletsForgetCard,
                                  onPressed: () =>
                                      _confirmForgetCard(sheetContext, wallet),
                                ),
                          onTap: () {
                            Navigator.of(sheetContext).pop();
                            onSwitchWallet(wallet);
                          },
                        ),
                    if (onConnectAnotherCard != null) ...[
                      const SizedBox(height: NocturneSpacing.x4),
                      OutlinedButton.icon(
                        onPressed: () {
                          Navigator.of(sheetContext).pop();
                          onConnectAnotherCard!();
                        },
                        icon: const Icon(Icons.add_card),
                        label: Text(l10n.walletsConnectAnotherCard),
                      ),
                    ] else ...[
                      const SizedBox(height: NocturneSpacing.x4),
                      const _CardsUnsupportedNote(),
                    ],
                    const SizedBox(height: NocturneSpacing.x4),
                    OutlinedButton(
                      onPressed: () => Navigator.of(sheetContext).pop(),
                      child: Text(l10n.actionClose),
                    ),
                  ],
                );
              },
            ),
          ),
        );
      },
    );
  }

  Future<_WalletSwitcherData> _loadSwitcherData() async {
    // Both reads come from software-retained data, so the list costs no tap.
    final wallets = await onListWallets();
    return _WalletSwitcherData(
      wallets: wallets,
      selectedCardProfileId: await onSelectedCardProfileId(),
    );
  }

  String _walletSubtitle(AppLocalizations l10n, SwitchableWallet wallet) {
    if (wallet.isTonOnly) return l10n.tonOnlyWalletTitle;
    final address = wallet.address;
    if (address == null) {
      // The card backend's empty row is always present, so it sits next to
      // registered cards under the same storage name — it has to say what
      // choosing it does, not just that it is empty.
      return wallet.isCardStorage
          ? l10n.walletsNewCardSlot
          : l10n.walletsEmptySlot;
    }
    final serial = wallet.serial;
    return serial == null ? address : '$address\n${l10n.walletsSerial(serial)}';
  }

  /// Confirm how many physical cards the phone will forget. Their keys
  /// stay on the cards and can be registered again.
  Future<void> _confirmForgetCard(
    BuildContext sheetContext,
    SwitchableWallet wallet,
  ) async {
    final l10n = AppLocalizations.of(sheetContext);
    final profileId = wallet.cardProfileId;
    if (profileId == null) return;
    final confirmed = await showDialog<bool>(
      context: sheetContext,
      builder: (dialogContext) => AlertDialog(
        title: Text(
          wallet.serials.length > 1
              ? l10n.walletsForgetCardsTitle
              : l10n.walletsForgetCardTitle,
        ),
        content: Text(
          wallet.serials.length > 1
              ? l10n.walletsForgetCardsBody
              : l10n.walletsForgetCardBody,
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: Text(l10n.actionCancel),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: Text(
              wallet.serials.length > 1
                  ? l10n.walletsForgetCards
                  : l10n.walletsForgetCard,
            ),
          ),
        ],
      ),
    );
    if (confirmed != true || !sheetContext.mounted) return;
    Navigator.of(sheetContext).pop();
    await onForgetCard(profileId);
  }

  /// The developer sheet. Everything here used to sit on the main screen; the
  /// redesign moves it out of the way of ordinary use without losing it.
  void _showDetailsSheet(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final style = PlatformStyle.of(context);
    final snapshot = chainData.snapshot;

    showModalBottomSheet<void>(
      context: context,
      backgroundColor: context.nocturne.surface,
      shape: RoundedRectangleBorder(borderRadius: style.sheetBorderRadius),
      isScrollControlled: true,
      builder: (sheetContext) {
        final theme = Theme.of(sheetContext);
        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.all(NocturneSpacing.gutter),
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(l10n.settingsDetails, style: theme.textTheme.titleLarge),
                  const SizedBox(height: NocturneSpacing.x6),
                  _SummaryTile(
                    label: l10n.settingsKeyStorage,
                    value: backendLabel,
                  ),
                  const SizedBox(height: NocturneSpacing.x3),
                  _SummaryTile(
                    label: l10n.detailsNetwork,
                    value: _networkLabel(l10n, chainData.selectedNetwork),
                  ),
                  if (snapshot != null) ...[
                    const SizedBox(height: NocturneSpacing.x3),
                    _SummaryTile(
                      label: 'RPC endpoint',
                      value: snapshot.providerLabel,
                    ),
                    const SizedBox(height: NocturneSpacing.x3),
                    _SummaryTile(
                      label: l10n.detailsUpdated,
                      value: snapshot.fetchedAtUtc.toIso8601String(),
                    ),
                    const SizedBox(height: NocturneSpacing.x3),
                    _SummaryTile(
                      label: l10n.detailsSource,
                      value: snapshot.loadedFromCache
                          ? l10n.detailsSourceCache
                          : l10n.detailsSourceLive,
                    ),
                  ],
                  const SizedBox(height: NocturneSpacing.x6),
                  OutlinedButton(
                    onPressed: () => Navigator.of(sheetContext).pop(),
                    child: Text(l10n.actionClose),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

/// Shown when every live endpoint failed and the snapshot came from the local
/// cache, so the user knows the numbers may be stale.
class _OfflineCacheBanner extends StatelessWidget {
  const _OfflineCacheBanner();

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return Container(
      padding: const EdgeInsets.all(NocturneSpacing.x4),
      decoration: BoxDecoration(
        color: context.nocturne.warning.withValues(alpha: 0.12),
        borderRadius: NocturneRadius.mdAll,
        border: Border.all(color: context.nocturne.warning),
      ),
      child: Row(
        children: [
          Icon(Icons.cloud_off, size: 18, color: context.nocturne.warning),
          const SizedBox(width: NocturneSpacing.x3),
          Expanded(
            child: Text(
              l10n.walletOfflineCache,
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ),
        ],
      ),
    );
  }
}

/// The **Кошелёк** tab: the balance hero, the quick actions and the asset list,
/// with the loading, empty and offline-cache states the design models.
/// The wallet, activity and connections tabs of a wallet whose phrase suits
/// TON only: everything it can do is on the TON page.
class _TonOnlyPanel extends StatelessWidget {
  const _TonOnlyPanel({
    required this.tonWaiting,
    required this.tonWallets,
    required this.onOpenTon,
    required this.onOpenTonConnections,
  });

  final int tonWaiting;
  final Map<TonWalletAddress, List<WalletConnectPeer>> tonWallets;
  final VoidCallback onOpenTon;
  final void Function(TonWalletAddress? wallet) onOpenTonConnections;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _SectionTitle(l10n.tonOnlyWalletTitle),
        const SizedBox(height: NocturneSpacing.x4),
        Text(l10n.tonOnlyWalletBody),
        const SizedBox(height: NocturneSpacing.x6),
        FilledButton.icon(
          onPressed: onOpenTon,
          icon: const Icon(Icons.account_balance_wallet_outlined),
          label: Text(l10n.tonOnlyOpen),
        ),
        if (tonWaiting > 0)
          _TonWaitingTiles(
            total: tonWaiting,
            wallets: tonWallets,
            onOpen: onOpenTonConnections,
          ),
      ],
    );
  }
}

class _WalletTab extends StatefulWidget {
  const _WalletTab({
    required this.controller,
    required this.chainData,
    required this.address,
    required this.transactionService,
    required this.trackingTransport,
    required this.canUnlockWithBiometrics,
    required this.onScan,
    required this.onOpenTon,
    required this.onOpenBitcoin,
  });

  /// Runs the send and drives the send sheet's signing step.
  final WalletFlowController controller;
  final ChainDataController chainData;
  final String address;
  final TransactionService transactionService;
  final JsonRpcTransport trackingTransport;
  final bool canUnlockWithBiometrics;

  /// Opens the surface where scanning happens (the Связи tab), so the design's
  /// third quick action leads somewhere real instead of being a dead button.
  final VoidCallback onScan;
  final VoidCallback onOpenTon;
  final VoidCallback onOpenBitcoin;

  @override
  State<_WalletTab> createState() => _WalletTabState();
}

class _WalletTabState extends State<_WalletTab> {
  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final chainData = widget.chainData;
    final snapshot = chainData.snapshot;
    final config = chainData.networkConfig;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _NetworkChip(
          label: _networkLabel(l10n, chainData.selectedNetwork),
          onTap: () => _showNetworkSheet(context),
        ),
        const SizedBox(height: NocturneSpacing.x6),

        if (chainData.networkPreferenceUnavailable) ...[
          _ErrorBanner(message: l10n.ethereumNetworkPreferenceUnavailable),
          const SizedBox(height: NocturneSpacing.x6),
        ],

        if (chainData.isInitialLoad)
          const _BalanceSkeleton()
        else ...[
          if (chainData.isFromCache) ...[
            const _OfflineCacheBanner(),
            const SizedBox(height: NocturneSpacing.x6),
          ],
          if (chainData.errorMessage case final String error) ...[
            _ErrorBanner(message: error),
            const SizedBox(height: NocturneSpacing.x4),
            Align(
              alignment: Alignment.centerLeft,
              child: OutlinedButton.icon(
                onPressed: chainData.refresh,
                icon: const Icon(Icons.refresh, size: 18),
                label: Text(l10n.actionRetry),
              ),
            ),
            const SizedBox(height: NocturneSpacing.x6),
          ],
          if (snapshot != null)
            _BalanceHero(
              amount: snapshot.nativeBalanceFormatted,
              symbol: config.nativeSymbol,
            )
          else if (chainData.errorMessage == null)
            // Never leave the tab blank: with no snapshot, no error and nothing
            // loading there would otherwise be only the chip and the actions.
            _NoDataYet(onRetry: chainData.refresh),
          const SizedBox(height: NocturneSpacing.x8),
          _QuickActions(
            onSend: snapshot == null
                ? null
                : () => _showSendSheet(context, snapshot, config),
            onReceive: () => _showReceiveSheet(context),
            onScan: widget.onScan,
          ),
          if (snapshot != null) ...[
            const SizedBox(height: NocturneSpacing.x8),
            _AssetList(snapshot: snapshot, nativeSymbol: config.nativeSymbol),
          ],
        ],
      ],
    );
  }

  /// The transfer form lives in a sheet rather than on the wallet screen, so
  /// the screen shows balance and assets and the form appears only when asked
  /// for. Scroll-controlled and inset-aware because the form is tall and the
  /// keyboard covers it otherwise.
  void _showSendSheet(
    BuildContext context,
    WalletChainSnapshot snapshot,
    EvmNetworkConfig config,
  ) {
    final style = PlatformStyle.of(context);
    final controller = widget.controller;
    // The sheet draws the signing step itself, so the root busy overlay stays
    // out of the way for as long as it is open.
    controller.beginInlineConfirmation();
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: context.nocturne.surface,
      shape: RoundedRectangleBorder(borderRadius: style.sheetBorderRadius),
      isScrollControlled: true,
      // Dismissal goes through the sheet's own close action and back gesture,
      // which it withholds while a signature is in flight.
      isDismissible: false,
      enableDrag: false,
      builder: (sheetContext) => Padding(
        padding: EdgeInsets.only(
          bottom: MediaQuery.viewInsetsOf(sheetContext).bottom,
        ),
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.sizeOf(sheetContext).height * 0.9,
          ),
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(NocturneSpacing.gutter),
            child: _TransferPreparationSection(
              controller: controller,
              snapshot: snapshot,
              fromAddress: widget.address,
              networkConfig: config,
              transactionService: widget.transactionService,
              trackingTransport: widget.trackingTransport,
              canUnlockWithBiometrics: widget.canUnlockWithBiometrics,
            ),
          ),
        ),
      ),
    ).whenComplete(controller.endInlineConfirmation);
  }

  void _showNetworkSheet(BuildContext context) {
    final style = PlatformStyle.of(context);
    showModalBottomSheet<void>(
      context: context,
      // Sized by its content and scrollable, so large Dynamic Type or a short
      // window still reaches every row.
      isScrollControlled: true,
      backgroundColor: context.nocturne.surface,
      shape: RoundedRectangleBorder(borderRadius: style.sheetBorderRadius),
      builder: (sheetContext) => SafeArea(
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const SizedBox(height: NocturneSpacing.x6),
              for (final network in EvmNetwork.values)
                ListTile(
                  title: Text(
                    _networkLabel(AppLocalizations.of(sheetContext), network),
                  ),
                  trailing: network == widget.chainData.selectedNetwork
                      ? Icon(Icons.check, color: context.nocturne.accent)
                      : null,
                  onTap: () {
                    Navigator.of(sheetContext).pop();
                    widget.chainData.selectNetwork(network);
                  },
                ),
              ListTile(
                title: Text(AppLocalizations.of(sheetContext).tonOpenWallet),
                onTap: () {
                  Navigator.of(sheetContext).pop();
                  widget.onOpenTon();
                },
              ),
              ListTile(
                title: Text(AppLocalizations.of(sheetContext).btcOpenWallet),
                onTap: () {
                  Navigator.of(sheetContext).pop();
                  widget.onOpenBitcoin();
                },
              ),
              const SizedBox(height: NocturneSpacing.x4),
            ],
          ),
        ),
      ),
    );
  }

  void _showReceiveSheet(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final style = PlatformStyle.of(context);
    showModalBottomSheet<void>(
      context: context,
      // Sized by its content rather than capped at 9/16 of the window, and
      // scrollable, so a short window (a phone or a closed iPhone Duo on its
      // side) still reaches «Закрыть».
      isScrollControlled: true,
      backgroundColor: context.nocturne.surface,
      shape: RoundedRectangleBorder(borderRadius: style.sheetBorderRadius),
      builder: (sheetContext) {
        final theme = Theme.of(sheetContext);
        // The sheet covers where a snack bar would appear, so the button
        // itself says the address was copied.
        var copied = false;
        return SafeArea(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(NocturneSpacing.gutter),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(l10n.receiveTitle, style: theme.textTheme.titleLarge),
                const SizedBox(height: NocturneSpacing.x6),
                SelectableText(
                  widget.address,
                  style: theme.textTheme.bodyMedium,
                ),
                const SizedBox(height: NocturneSpacing.x6),
                StatefulBuilder(
                  builder: (context, setSheetState) => FilledButton.icon(
                    onPressed: () async {
                      await Clipboard.setData(
                        ClipboardData(text: widget.address),
                      );
                      setSheetState(() => copied = true);
                    },
                    icon: Icon(copied ? Icons.check : Icons.copy_outlined),
                    label: Text(
                      copied ? l10n.addressCopied : l10n.actionCopyAddress,
                    ),
                  ),
                ),
                const SizedBox(height: NocturneSpacing.x3),
                OutlinedButton(
                  onPressed: () => Navigator.of(sheetContext).pop(),
                  child: Text(l10n.actionClose),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

/// The network selector chip above the balance.
class _NetworkChip extends StatelessWidget {
  const _NetworkChip({required this.label, required this.onTap});

  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Align(
      alignment: Alignment.centerLeft,
      child: InkWell(
        onTap: onTap,
        borderRadius: const BorderRadius.all(Radius.circular(999)),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
          decoration: BoxDecoration(
            color: context.nocturne.surface,
            borderRadius: const BorderRadius.all(Radius.circular(999)),
            border: Border.all(color: context.nocturne.neutral800),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 7,
                height: 7,
                decoration: BoxDecoration(
                  color: context.nocturne.accent,
                  shape: BoxShape.circle,
                ),
              ),
              const SizedBox(width: NocturneSpacing.x3),
              // Wraps rather than overflows at large Dynamic Type.
              Flexible(
                child: Text(
                  label,
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ),
              const SizedBox(width: NocturneSpacing.x2),
              Icon(
                Icons.keyboard_arrow_down,
                size: 16,
                color: context.nocturne.textSubtle,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// The balance figure. Deliberately the largest thing on the screen.
class _BalanceHero extends StatelessWidget {
  const _BalanceHero({required this.amount, required this.symbol});

  final String amount;
  final String symbol;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          l10n.walletBalance,
          style: Theme.of(
            context,
          ).textTheme.bodySmall?.copyWith(color: context.nocturne.textSubtle),
        ),
        const SizedBox(height: NocturneSpacing.x2),
        Row(
          crossAxisAlignment: CrossAxisAlignment.baseline,
          textBaseline: TextBaseline.alphabetic,
          children: [
            Flexible(
              child: Text(
                amount,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontFamily: NocturneType.family,
                  fontSize: 40,
                  height: 1.05,
                  letterSpacing: -0.8,
                  fontWeight: NocturneType.medium,
                  color: context.nocturne.text,
                ),
              ),
            ),
            const SizedBox(width: NocturneSpacing.x3),
            Text(
              symbol,
              style: TextStyle(
                fontFamily: NocturneType.family,
                fontSize: 17,
                color: context.nocturne.textSubtle,
              ),
            ),
          ],
        ),
      ],
    );
  }
}

/// Skeleton bars shown while the first snapshot loads — the design calls for a
/// skeleton rather than a spinner so the layout does not jump.
class _BalanceSkeleton extends StatelessWidget {
  const _BalanceSkeleton();

  @override
  Widget build(BuildContext context) {
    Widget bar(double width, double height) => Container(
      width: width,
      height: height,
      margin: const EdgeInsets.only(bottom: NocturneSpacing.x4),
      decoration: BoxDecoration(
        color: context.nocturne.neutral900,
        borderRadius: NocturneRadius.smAll,
      ),
    );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [bar(90, 13), bar(210, 40), bar(150, 15), bar(180, 15)],
    );
  }
}

/// Отправить / Получить / Сканировать.
class _QuickActions extends StatelessWidget {
  const _QuickActions({
    required this.onSend,
    required this.onReceive,
    required this.onScan,
  });

  final VoidCallback? onSend;
  final VoidCallback onReceive;
  final VoidCallback onScan;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return Row(
      children: [
        Expanded(
          child: _QuickAction(
            icon: Icons.north_east,
            label: l10n.actionSend,
            onTap: onSend,
          ),
        ),
        Expanded(
          child: _QuickAction(
            icon: Icons.south_west,
            label: l10n.actionReceive,
            onTap: onReceive,
          ),
        ),
        Expanded(
          child: _QuickAction(
            icon: Icons.qr_code_scanner,
            label: l10n.actionScan,
            onTap: onScan,
          ),
        ),
      ],
    );
  }
}

class _QuickAction extends StatelessWidget {
  const _QuickAction({
    required this.icon,
    required this.label,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final enabled = onTap != null;
    final color = enabled
        ? context.nocturne.accent
        : context.nocturne.text.withValues(alpha: 0.45);

    return InkWell(
      onTap: onTap,
      borderRadius: NocturneRadius.mdAll,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: NocturneSpacing.x4),
        child: Column(
          children: [
            Icon(icon, size: 22, color: color),
            const SizedBox(height: NocturneSpacing.x2),
            Text(
              label,
              style: TextStyle(
                fontFamily: NocturneType.family,
                fontSize: 13,
                fontWeight: NocturneType.medium,
                color: color,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// The asset list: the native coin first, then any tokens.
class _AssetList extends StatelessWidget {
  const _AssetList({required this.snapshot, required this.nativeSymbol});

  final WalletChainSnapshot snapshot;
  final String nativeSymbol;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    if (snapshot.nativeBalanceWei == BigInt.zero &&
        snapshot.tokenBalances.isEmpty) {
      return const _EmptyWallet();
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(vertical: NocturneSpacing.x3),
          child: Text(l10n.walletAssets, style: theme.textTheme.labelSmall),
        ),
        _AssetRow(
          short: nativeSymbol,
          name: nativeSymbol,
          sub: l10n.walletNativeCoin,
          amount: snapshot.nativeBalanceFormatted,
        ),
        for (final token in snapshot.tokenBalances)
          _AssetRow(
            short: token.symbol,
            name: token.name,
            sub: token.symbol,
            amount: token.balanceFormatted,
          ),
      ],
    );
  }
}

class _AssetRow extends StatelessWidget {
  const _AssetRow({
    required this.short,
    required this.name,
    required this.sub,
    required this.amount,
  });

  final String short;
  final String name;
  final String sub;
  final String amount;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: NocturneSpacing.x3),
      child: LayoutBuilder(
        builder: (context, constraints) => Row(
          children: [
            Container(
              width: 36,
              height: 36,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: context.nocturne.neutral900,
                shape: BoxShape.circle,
              ),
              child: Text(
                short.length <= 3 ? short : short.substring(0, 3),
                style: TextStyle(
                  fontFamily: NocturneType.family,
                  fontSize: 12,
                  fontWeight: NocturneType.semibold,
                  color: context.nocturne.neutral300,
                ),
              ),
            ),
            const SizedBox(width: NocturneSpacing.x4),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(name, style: theme.textTheme.bodyMedium),
                  Text(
                    sub,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: context.nocturne.textSubtle,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: NocturneSpacing.x3),
            // A balance can run past the row (a spam token's 30 digits): it gets
            // at most half the row and wraps, since a cut-off digit would show
            // a different amount.
            ConstrainedBox(
              constraints: BoxConstraints(maxWidth: constraints.maxWidth / 2),
              child: Text(
                amount,
                style: theme.textTheme.bodyMedium,
                textAlign: TextAlign.end,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// The empty-wallet state: what to do next, not just "nothing here".
class _EmptyWallet extends StatelessWidget {
  const _EmptyWallet();

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(l10n.walletEmptyTitle, style: theme.textTheme.titleLarge),
        const SizedBox(height: NocturneSpacing.x2),
        Text(
          l10n.walletEmptyBody,
          style: theme.textTheme.bodyMedium?.copyWith(
            color: context.nocturne.textMuted,
          ),
        ),
      ],
    );
  }
}

/// Shown when the tab has no snapshot to render and no error to explain why —
/// a state that must never render as an empty screen.
class _NoDataYet extends StatelessWidget {
  const _NoDataYet({required this.onRetry});

  final Future<void> Function() onRetry;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(l10n.walletNoDataTitle, style: theme.textTheme.titleLarge),
        const SizedBox(height: NocturneSpacing.x2),
        Text(
          l10n.walletNoDataBody,
          style: theme.textTheme.bodyMedium?.copyWith(
            color: context.nocturne.textMuted,
          ),
        ),
        const SizedBox(height: NocturneSpacing.x4),
        Align(
          alignment: Alignment.centerLeft,
          child: OutlinedButton.icon(
            onPressed: onRetry,
            icon: const Icon(Icons.refresh, size: 18),
            label: Text(l10n.actionRetry),
          ),
        ),
      ],
    );
  }
}

/// The entered-PIN indicator: one filled dot per digit.
///
/// Shows length only — never the digits — so a shoulder-surfer learns nothing
/// beyond how long the PIN is.
/// One filled dot per digit typed, then one faint dot where the next goes.
/// There are no empty places to fill: a PIN is 4 to 12 digits and its length
/// is stored nowhere, so a fixed row would suggest a length — four dots made
/// the owner, with a six-digit PIN, think four were expected (2026-11-26).
class _PinDots extends StatelessWidget {
  const _PinDots({required this.length, required this.maxLength});

  final int length;
  final int maxLength;

  @override
  Widget build(BuildContext context) {
    final palette = context.nocturne;
    Widget dot({required bool filled}) => Container(
      width: 12,
      height: 12,
      margin: const EdgeInsets.symmetric(horizontal: NocturneSpacing.x2),
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: filled ? palette.accent : Colors.transparent,
        border: Border.all(
          color: filled ? palette.accent : palette.outlineFaint,
        ),
      ),
    );
    // A long PIN is wider than the keypad's column: the dots shrink to fit.
    return FittedBox(
      fit: BoxFit.scaleDown,
      child: Row(
        key: const ValueKey<String>('pin-dots'),
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          for (var i = 0; i < length; i++) dot(filled: true),
          if (length < maxLength) dot(filled: false),
        ],
      ),
    );
  }
}

/// The numeric keypad. Key shape and fill come from [PlatformStyle]: circular
/// keys on a faint tint for iOS, 16dp rounded keys on the surface for Android.
class _PinKeypad extends StatelessWidget {
  const _PinKeypad({
    required this.style,
    required this.onDigit,
    required this.onBackspace,
    this.keyHeight = defaultKeyHeight,
  });

  static const double defaultKeyHeight = 56;

  final PlatformStyle style;
  final double keyHeight;
  final ValueChanged<String> onDigit;
  final VoidCallback onBackspace;

  @override
  Widget build(BuildContext context) {
    const rows = <List<String>>[
      ['1', '2', '3'],
      ['4', '5', '6'],
      ['7', '8', '9'],
      ['', '0', 'del'],
    ];

    return Column(
      children: [
        for (final row in rows)
          Padding(
            padding: const EdgeInsets.only(bottom: NocturneSpacing.x3),
            child: Row(
              children: [
                for (final key in row)
                  Expanded(
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: NocturneSpacing.x2,
                      ),
                      child: _PinKey(
                        key: ValueKey<String>('pin-key-$key'),
                        label: key,
                        style: style,
                        height: keyHeight,
                        onTap: key.isEmpty
                            ? null
                            : key == 'del'
                            ? onBackspace
                            : () => onDigit(key),
                      ),
                    ),
                  ),
              ],
            ),
          ),
      ],
    );
  }
}

class _PinKey extends StatelessWidget {
  const _PinKey({
    super.key,
    required this.label,
    required this.style,
    required this.onTap,
    required this.height,
  });

  final double height;
  final String label;
  final PlatformStyle style;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    if (label.isEmpty) {
      return SizedBox(height: height);
    }
    final radius = BorderRadius.circular(style.keypadKeyRadius);
    return Material(
      color: style.keypadKeyFill,
      borderRadius: radius,
      child: InkWell(
        onTap: onTap,
        borderRadius: radius,
        child: SizedBox(
          height: height,
          child: Center(
            child: label == 'del'
                ? const Icon(Icons.backspace_outlined, size: 20)
                : Text(
                    label,
                    style: TextStyle(
                      fontFamily: NocturneType.family,
                      fontSize: 24,
                      fontWeight: NocturneType.medium,
                      color: context.nocturne.text,
                    ),
                  ),
          ),
        ),
      ),
    );
  }
}

/// Deleting a phone wallet is the one action that can lose money, so it asks
/// twice: a warning naming the address and what is lost, and a box to tick
/// before the button wakes up. Shared by the Ethereum and the TON wallet.
Future<bool> _confirmWalletDeletion(
  BuildContext context,
  String address, {
  String? note,
}) async {
  final l10n = AppLocalizations.of(context);
  final confirmed = await showDialog<bool>(
    context: context,
    builder: (dialogContext) {
      var acknowledged = false;
      return StatefulBuilder(
        builder: (context, setDialogState) {
          final theme = Theme.of(context);
          return AlertDialog(
            icon: Icon(
              Icons.warning_amber_rounded,
              color: theme.colorScheme.error,
            ),
            title: Text(l10n.deleteWalletTitle),
            content: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(l10n.deleteWalletBody(address)),
                  if (note != null) ...[
                    const SizedBox(height: NocturneSpacing.x3),
                    Text(note),
                  ],
                  const SizedBox(height: NocturneSpacing.x4),
                  CheckboxListTile(
                    contentPadding: EdgeInsets.zero,
                    controlAffinity: ListTileControlAffinity.leading,
                    value: acknowledged,
                    onChanged: (value) =>
                        setDialogState(() => acknowledged = value ?? false),
                    title: Text(l10n.deleteWalletConfirmCheck),
                  ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(dialogContext).pop(false),
                child: Text(l10n.actionCancel),
              ),
              FilledButton(
                style: FilledButton.styleFrom(
                  backgroundColor: theme.colorScheme.error,
                  foregroundColor: theme.colorScheme.onError,
                ),
                onPressed: acknowledged
                    ? () => Navigator.of(dialogContext).pop(true)
                    : null,
                child: Text(l10n.deleteWalletAction),
              ),
            ],
          );
        },
      );
    },
  );
  return confirmed == true;
}

/// The bottom of Settings, set apart by colour, for what cannot be undone.
class _DangerZone extends StatelessWidget {
  const _DangerZone({required this.onDeleteWallet});

  final VoidCallback onDeleteWallet;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final danger = theme.colorScheme.error;
    return Container(
      padding: const EdgeInsets.all(NocturneSpacing.x6),
      decoration: BoxDecoration(
        border: Border.all(color: danger.withValues(alpha: 0.5)),
        borderRadius: BorderRadius.circular(16),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            l10n.settingsDangerZone,
            style: theme.textTheme.titleMedium?.copyWith(color: danger),
          ),
          const SizedBox(height: NocturneSpacing.x2),
          Text(
            l10n.settingsDangerZoneBody,
            style: theme.textTheme.bodySmall?.copyWith(
              color: context.nocturne.textMuted,
            ),
          ),
          const SizedBox(height: NocturneSpacing.x4),
          OutlinedButton.icon(
            style: OutlinedButton.styleFrom(
              foregroundColor: danger,
              side: BorderSide(color: danger),
            ),
            onPressed: onDeleteWallet,
            icon: const Icon(Icons.delete_forever_outlined),
            label: Text(l10n.settingsDeleteWallet),
          ),
        ],
      ),
    );
  }
}
