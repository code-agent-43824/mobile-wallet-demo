part of 'wallet_flow_screen.dart';

/// One row of the wallet switcher.
///
/// A wallet is no longer the same thing as a storage backend: the card backend
/// can hold several registered cards, each its own wallet, so a row names the
/// backend *and* — for a card — which registered profile it means.
class SwitchableWallet {
  const SwitchableWallet({
    required this.backendId,
    required this.label,
    required this.address,
    required this.isCardStorage,
    this.isTonOnly = false,
    this.cardProfileId,
    this.serial,
    this.serials = const [],
  });

  final String backendId;

  /// True for both a registered card and the card backend's empty row, so the
  /// UI can word that row as "add a card" rather than as a generic empty slot.
  final bool isCardStorage;

  /// Translated name of the storage, not of this particular wallet.
  final String label;

  /// The wallet's Ethereum address, if it has one.
  final String? address;

  final bool isTonOnly;

  /// Which registered card this row means. Null for the phone vault and for
  /// the card backend's empty slot.
  final String? cardProfileId;

  /// The card's own serial, when it was reported when the card was registered.
  final String? serial;
  final List<String> serials;

  SwitchableWallet withCard(String selected) => SwitchableWallet(
    backendId: backendId,
    label: label,
    address: address,
    isCardStorage: isCardStorage,
    cardProfileId: cardProfileId,
    serials: serials,
    serial: selected,
  );

  bool get isCard => cardProfileId != null;
  bool get isEmptySlot => address == null && !isTonOnly;
}

enum _FundSearchStatus { noKeys, unavailable, partial, empty, found }

typedef _WalletFundSearch = ({
  BitcoinChain bitcoinChain,
  TonNetwork tonNetwork,
  _FundSearchStatus bitcoin,
  _FundSearchStatus ton,
  bool recoverTonKeys,
});

/// Owns the wallet onboarding/unlock state machine and every domain action,
/// independent of any widget. [WalletFlowScreen] is now a thin listener that
/// renders [stage] and forwards user intents to the methods here, so this logic
/// is unit-testable without pumping a widget.
///
/// Behavior is preserved 1:1 from the former `State`: each action mutates plain
/// fields and then calls [_notify] (the old single `setState`), and
/// `if (_disposed)` guards replace the old `if (!mounted)` guards so a late
/// async completion after [dispose] is a harmless no-op.
class WalletFlowController extends ChangeNotifier {
  WalletFlowController({
    required SecureKeyValueStore store,
    required BiometricAuthGateway biometricAuthGateway,
    WalletConnectService walletConnectService =
        const UnavailableWalletConnectService(),
    WalletConnectTransactionPreflight walletConnectPreflight =
        const RequestFieldsWalletConnectTransactionPreflight(),
    TransactionService? transactionService,
    TransactionBroadcaster? transactionBroadcaster,
    NonceProvider? nonceProvider,
    QrScanner qrScanner = const UnavailableQrScanner(),
    RutokenNativeAdapter? rutokenNativeAdapter,
    AppLocalizations? messages,
    DateTime Function()? now,
    Duration walletConnectResponseTimeout = const Duration(seconds: 30),
  }) : _messages = messages ?? lookupAppLocalizations(const Locale('ru')),
       _now = now ?? DateTime.now,
       _walletConnectResponseTimeout = walletConnectResponseTimeout,
       _store = store,
       _airGapSignedRequests = AirGapSignedRequestLog(store: store),
       _walletConnectService = walletConnectService,
       _walletConnectPreflight = walletConnectPreflight,
       _qrScanner = qrScanner,
       _rutokenNativeAdapter = rutokenNativeAdapter,
       _transactionService =
           transactionService ??
           const HardenedTransactionServiceImplementation(),
       _transactionBroadcaster =
           transactionBroadcaster ?? PublicRpcTransactionBroadcaster(),
       _nonceProvider = nonceProvider ?? PublicRpcNonceProvider() {
    // The system biometric dialog reads its sentence from the active language
    // at the moment it opens, not from the language at construction.
    String promptText(BiometricPrompt prompt) =>
        biometricPromptText(_messages, prompt);
    _vault = PhoneSecureVault(
      store: store,
      biometricAuth: biometricAuthGateway,
      biometricPromptText: promptText,
    );
    _rutokenProvisioning = rutokenNativeAdapter == null
        ? null
        : RutokenProvisioningService(
            adapter: rutokenNativeAdapter,
            store: store,
          );
    _rutokenBiometricPinStore = rutokenNativeAdapter == null
        ? null
        : RutokenBiometricPinStore(
            store: store,
            biometricAuth: biometricAuthGateway,
            biometricPromptText: promptText,
          );
    _rutokenBackend =
        rutokenNativeAdapter == null || _rutokenProvisioning == null
        ? null
        : RutokenCustodyBackend(
            adapter: rutokenNativeAdapter,
            publicAccountLoader: _rutokenProvisioning.loadPublicAccount,
            accountLoader: _rutokenProvisioning.loadAccountDescriptor,
            biometricPinStore: _rutokenBiometricPinStore,
            biometricCardLoader: () async {
              final profile = await _rutokenProvisioning.loadSelectedProfile();
              final serial = profile?.serial;
              if (profile == null || serial == null || serial.isEmpty) {
                return null;
              }
              return (address: profile.id, serial: serial);
            },
          );
    // The catalogue's label/description are technical identifiers for
    // diagnostics, not product copy — the UI derives what it shows from
    // [WalletBackendDescriptor.kind] via [_labelForBackendKind].
    _backendRegistry = WalletBackendRegistry(
      store: store,
      entries: <WalletBackendCatalogEntry>[
        WalletBackendCatalogEntry(
          descriptor: const WalletBackendDescriptor(
            id: 'phone_secure_vault',
            kind: WalletBackendKind.phoneSecureVault,
            label: 'Phone Secure Vault',
            description:
                'BIP-39 seed encrypted at rest on this device under a '
                'PIN-derived key, with optional biometric unlock.',
          ),
          backend: _vault,
        ),
        if (_rutokenBackend case final backend?)
          WalletBackendCatalogEntry(
            descriptor: const WalletBackendDescriptor(
              id: 'rutoken_nfc',
              kind: WalletBackendKind.externalDevice,
              label: 'Rutoken NFC',
              description:
                  'Non-exporting ECDSA custody: only the public profile is '
                  'retained in the app, and every signature needs an NFC tap '
                  'and the card PIN.',
            ),
            backend: backend,
          ),
      ],
    );

    _walletConnectSessions = _walletConnectService.activeSessions;
    _walletConnectProposalSub = _walletConnectService.sessionProposals.listen((
      proposal,
    ) {
      _pairingWatch?.cancel();
      // A wallet with no Ethereum account has nothing to offer an EVM dApp;
      // TON proposals reach the TON page through their own channel.
      if (_summary != null && !_hasEthereum) {
        unawaited(
          _walletConnectService
              .rejectSession(
                proposal: proposal,
                reason: DappErrorText.noEthereumAccount,
              )
              .catchError((Object _) {}),
        );
        _errorMessage = describeError(
          _messages,
          const VaultFailure.coded(AppErrorCode.walletTonOnly),
        );
        _notify();
        return;
      }
      _pendingProposal = proposal;
      _notify();
    });
    _walletConnectSessionsSub = _walletConnectService.sessionsChanges.listen((
      sessions,
    ) {
      _walletConnectSessions = sessions;
      _notify();
    });
    _walletConnectRequestSub = _walletConnectService.requests.listen((request) {
      const codec = WalletConnectV2RequestCodec();
      if (codec.isAutoAnsweredMethod(request.method)) {
        unawaited(_autoRespond(request));
        return;
      }
      final alreadyQueued = _pendingRequests.any(
        (queued) => queued.id == request.id && queued.topic == request.topic,
      );
      if (!alreadyQueued) {
        final wasEmpty = _pendingRequests.isEmpty;
        _pendingRequests.addLast(request);
        if (wasEmpty) {
          unawaited(_preparePendingRequestPreview());
        }
      }
      _notify();
    });
    // TON and Bitcoin answer on their own pages; the shell only counts what
    // waits there, so their changes repaint it.
    _sideChannelSubs = [
      if (_walletConnectService case final TonWalletConnectService ton)
        ton.tonChanges.listen((_) => _notify()),
      if (_walletConnectService case final BitcoinWalletConnectService btc)
        btc.bitcoinChanges.listen((_) => _notify()),
    ];
    unawaited(_walletConnectService.init());
  }

  /// Source of every user-visible string this controller produces.
  ///
  /// The controller has no `BuildContext`, so the localizations are injected
  /// like every other collaborator (see the DI seam in `app.dart`): an optional
  /// constructor argument defaulting to the production implementation, which
  /// here is the Russian bundle. [WalletFlowScreen] re-points it at the
  /// context's bundle whenever the locale changes, so the next action speaks
  /// the chosen language. Strings already produced and stored (an
  /// [errorMessage], a diagnostic result) keep the wording they were created
  /// with — retranslating them would mean re-running the operation.
  AppLocalizations _messages;

  set messages(AppLocalizations value) => _messages = value;

  late final PhoneSecureVault _vault;

  /// The phone wallet's TON key, for the TON page: it comes from the same
  /// phrase and opens with the same PIN.
  late final PhoneTonVault phoneTon = PhoneTonVault(
    vault: _vault,
    store: _store,
  );
  late final WalletBackendRegistry _backendRegistry;
  final SecureKeyValueStore _store;
  final AirGapSignedRequestLog _airGapSignedRequests;
  final DateTime Function() _now;
  final WalletConnectService _walletConnectService;
  final WalletConnectTransactionPreflight _walletConnectPreflight;
  final QrScanner _qrScanner;
  final RutokenNativeAdapter? _rutokenNativeAdapter;
  late final RutokenProvisioningService? _rutokenProvisioning;
  late final RutokenBiometricPinStore? _rutokenBiometricPinStore;
  late final RutokenCustodyBackend? _rutokenBackend;
  final TransactionService _transactionService;
  final TransactionBroadcaster _transactionBroadcaster;
  final NonceProvider _nonceProvider;

  /// How long the dApp gets to send its proposal after pairing, and to
  /// acknowledge an approved session. A dApp page whose relay link died
  /// answers neither, and the user is told to reload it instead of waiting.
  final Duration _walletConnectResponseTimeout;

  /// Fires when a pairing produced no proposal in time.
  Timer? _pairingWatch;

  late final StreamSubscription<WalletConnectSessionProposal>
  _walletConnectProposalSub;
  late final StreamSubscription<List<WalletConnectSession>>
  _walletConnectSessionsSub;
  late final StreamSubscription<WalletConnectRequest> _walletConnectRequestSub;
  late final List<StreamSubscription<void>> _sideChannelSubs;

  /// Stateless signing authorizer used by the unlocked send flow.
  final WalletOperationAuthorizer walletOperationAuthorizer =
      const WalletOperationAuthorizer();

  WalletFlowStage _stage = WalletFlowStage.loading;
  StoredWalletSummary? _summary;
  WalletMaterial? _material;
  String? _errorMessage;
  String? _busyMessage;
  bool _awaitingCard = false;
  Future<void> Function()? _busyCancelAction;
  bool _busyCancellationRequested = false;
  String? _pendingBiometricPin;
  String? _selectedBackendId;
  WalletConnectSessionProposal? _pendingProposal;
  final ListQueue<WalletConnectRequest> _pendingRequests =
      ListQueue<WalletConnectRequest>();
  bool _isHandlingWalletConnectRequest = false;
  WalletConnectTransactionPreview? _pendingRequestPreview;
  String? _pendingRequestPreviewError;
  bool _isPendingRequestPreviewLoading = false;
  String? _airGapAccountExportPayload;
  String? _airGapRequestPayload;
  EthSignRequest? _airGapRequest;
  Eip4527TransactionPreview? _airGapRequestPreview;
  Eip4527MessagePreview? _airGapMessagePreview;
  Eip712Preview? _airGapTypedDataPreview;
  DateTime? _airGapRequestSignedBefore;
  String? _airGapResponsePayload;
  List<WalletConnectSession> _walletConnectSessions =
      const <WalletConnectSession>[];
  WalletAuthMethod _lastUnlockAuthMethod = WalletAuthMethod.pin;
  bool _biometricsEnabled = false;
  bool _biometricsAvailable = false;
  bool _disposed = false;
  String? _rutokenDiagnosticResult;
  String? _rutokenProvisioningResult;
  ({RutokenPinBinding card, String pin})? _pendingRutokenBiometricPin;

  static const String _rutokenRegistrationStorageKey =
      'wallet.rutoken_backend_registered.v1';

  // Read-only surface consumed by the widget layer.
  WalletFlowStage get stage => _stage;
  StoredWalletSummary? get summary => _summary;

  /// Whether the active wallet has Ethereum (and Bitcoin) keys; a phone
  /// wallet of a TON-only phrase has neither.
  bool get hasEthereum => _hasEthereum;
  bool get _hasEthereum => _summary?.hasEthereum ?? false;
  WalletMaterial? get material => _material;
  String? get errorMessage => _errorMessage;

  /// Non-null while a long operation (create/import/unlock) runs; the UI shows a
  /// progress overlay with this message so key derivation isn't a frozen screen.
  String? get busyMessage => _busyMessage;
  bool get canCancelBusyOperation => _busyCancelAction != null;

  /// True while the app is waiting for the user to hold the card against the
  /// phone. The UI renders the tap animation for this state, so it is an
  /// explicit flag rather than an inference from the busy message or from the
  /// operation happening to be cancellable.
  bool get isAwaitingCard => _awaitingCard;
  bool get isBusyCancellationRequested => _busyCancellationRequested;
  String? get selectedBackendId => _selectedBackendId;
  WalletAuthMethod get lastUnlockAuthMethod => _lastUnlockAuthMethod;
  bool get biometricsEnabled => _biometricsEnabled;
  bool get biometricsAvailable => _biometricsAvailable;
  List<WalletBackendCatalogEntry> get backendEntries =>
      _backendRegistry.entries;
  String get defaultBackendId => _backendRegistry.defaultBackendId;

  /// The backend id to preselect in the welcome stage.
  String get effectiveBackendId => _selectedBackendId ?? defaultBackendId;

  /// Whether the biometric-unlock affordance should be offered.
  bool get canUnlockWithBiometrics =>
      _biometricsEnabled && _biometricsAvailable;

  /// Whether a relay-backed WalletConnect client is configured and usable.
  bool get isWalletConnectAvailable => _walletConnectService.isAvailable;

  /// Whether live camera QR scanning is wired (the camera affordance is shown).
  bool get isQrCameraAvailable => _qrScanner.isCameraScanAvailable;

  /// Whether loading a QR from an image file is available (all platforms).
  bool get isQrFileLoadAvailable => _qrScanner.isFileLoadAvailable;
  bool get hasRutokenNativeAdapter => _rutokenNativeAdapter != null;
  String? get rutokenDiagnosticResult => _rutokenDiagnosticResult;
  String? get rutokenProvisioningResult => _rutokenProvisioningResult;
  bool get hasPendingRutokenBiometricOffer =>
      _pendingRutokenBiometricPin != null && _busyMessage == null;

  /// Active WalletConnect sessions (wallet-side view).
  List<WalletConnectSession> get walletConnectSessions =>
      _walletConnectSessions;

  /// The incoming session proposal awaiting approve/reject, if any.
  WalletConnectSessionProposal? get pendingProposal => _pendingProposal;

  /// The incoming signing request awaiting approve/reject, if any.
  WalletConnectRequest? get pendingRequest =>
      _pendingRequests.isEmpty ? null : _pendingRequests.first;

  int get pendingRequestCount => _pendingRequests.length;

  /// TON proposals and requests waiting on the TON page.
  int get tonWalletConnectWaiting => switch (_walletConnectService) {
    final TonWalletConnectService ton =>
      ton.tonProposals.length + ton.tonRequests.length,
    _ => 0,
  };

  /// The TON wallets with requests waiting, by the account their session was
  /// approved for, with the dApps that ask; the oldest request comes first.
  Map<TonWalletAddress, List<WalletConnectPeer>> get tonWalletConnectWallets {
    final service = _walletConnectService;
    final wallets = <TonWalletAddress, List<WalletConnectPeer>>{};
    if (service is! TonWalletConnectService) return wallets;
    final sessions = service.tonSessions;
    for (final request in service.tonRequests) {
      final session = sessions
          .where((session) => session.topic == request.topic)
          .firstOrNull;
      final network = TonNetwork.values
          .where((network) => network.caipId == request.chainId)
          .firstOrNull;
      final prefix = '${request.chainId}:';
      final account = session?.accounts
          .where((account) => account.startsWith(prefix))
          .firstOrNull;
      if (session == null || network == null || account == null) continue;
      wallets
          .putIfAbsent((
            network: network,
            address: account.substring(prefix.length),
          ), () => [])
          .add(session.peer);
    }
    return wallets;
  }

  /// Bitcoin proposals and requests waiting on the Bitcoin page.
  int get bitcoinWalletConnectWaiting => switch (_walletConnectService) {
    final BitcoinWalletConnectService btc =>
      btc.bitcoinProposals.length + btc.bitcoinRequests.length,
    _ => 0,
  };

  /// The network of the first waiting Bitcoin request: the page answers
  /// only requests for the network it shows.
  BitcoinChain? get bitcoinWalletConnectChain {
    final service = _walletConnectService;
    if (service is! BitcoinWalletConnectService) return null;
    final chainId = service.bitcoinRequests.firstOrNull?.chainId;
    return BitcoinChain.values
        .where((chain) => chain.caipId == chainId)
        .firstOrNull;
  }

  /// Everything WalletConnect waits on the user for, on every network: the
  /// count on the Связи tab.
  int get walletConnectWaiting =>
      (_pendingProposal == null ? 0 : 1) +
      _pendingRequests.length +
      tonWalletConnectWaiting +
      bitcoinWalletConnectWaiting;

  /// Whether [request] is still the one awaiting a decision: a tap or a PIN
  /// sheet meant for an answered request must not act on the next one.
  bool isPendingRequest(WalletConnectRequest request) {
    final head = pendingRequest;
    return head != null && head.id == request.id && head.topic == request.topic;
  }

  WalletConnectTransactionPreview? get pendingRequestPreview =>
      _pendingRequestPreview;

  String? get pendingRequestPreviewError => _pendingRequestPreviewError;

  bool get isPendingRequestPreviewLoading => _isPendingRequestPreviewLoading;

  /// MetaMask-compatible account export and transaction signing state.
  String? get airGapAccountExportPayload => _airGapAccountExportPayload;
  EthSignRequest? get airGapRequest => _airGapRequest;
  Eip4527TransactionPreview? get airGapRequestPreview => _airGapRequestPreview;

  /// The loaded `personal_sign` request's message; null for a transaction.
  Eip4527MessagePreview? get airGapMessagePreview => _airGapMessagePreview;

  /// The loaded EIP-712 request's preview; null for other requests.
  Eip712Preview? get airGapTypedDataPreview => _airGapTypedDataPreview;

  /// When the loaded AirGap request was signed before (UTC), or null.
  DateTime? get airGapRequestSignedBefore => _airGapRequestSignedBefore;

  /// The most recent EIP-4527 `eth-signature` response, if any.
  String? get airGapResponsePayload => _airGapResponsePayload;

  WalletBackend get activeBackend {
    // Once a wallet exists, its persisted summary is authoritative. The
    // mutable onboarding selection must never redirect a private-key operation
    // to another (uninitialized) vault.
    final backendId = _summary?.backendId ?? _selectedBackendId;
    if (backendId != null) {
      final backend = _backendRegistry.backendById(backendId);
      if (backend != null) {
        return backend;
      }
    }
    return _vault;
  }

  /// The phone's vault when the active wallet is kept there, so its PIN is
  /// the phone's; null for a card.
  PhoneSecureVault? get activePhoneVault => switch (activeBackend) {
    final PhoneSecureVault vault => vault,
    _ => null,
  };

  bool get isExternalBackendSelected => activeBackend is WalletCustodyBackend;

  bool get isRutokenSelected => activeBackend is RutokenCustodyBackend;

  /// Display label for the active/selected backend (locked & unlocked stages).
  ///
  /// The catalogue's own `label` is a technical identifier ("Phone Secure
  /// Vault", "Rutoken NFC") used in diagnostics; the UI shows the translated
  /// name of the *kind*, so the vendor name never reaches the product surface.
  String get backendLabel {
    final id = _summary?.backendId ?? _selectedBackendId ?? '';
    final kind = _backendRegistry.descriptorById(id)?.kind;
    return _labelForBackendKind(kind);
  }

  String _labelForBackendKind(WalletBackendKind? kind) => switch (kind) {
    WalletBackendKind.phoneSecureVault => _messages.custodyPhone,
    WalletBackendKind.externalDevice => _messages.custodyCard,
    null => _messages.storageUnknown,
  };

  @override
  void dispose() {
    _disposed = true;
    _pendingRutokenBiometricPin = null;
    _pairingWatch?.cancel();
    unawaited(_walletConnectProposalSub.cancel());
    unawaited(_walletConnectSessionsSub.cancel());
    unawaited(_walletConnectRequestSub.cancel());
    for (final subscription in _sideChannelSubs) {
      unawaited(subscription.cancel());
    }
    super.dispose();
  }

  void _notify() {
    if (_disposed) {
      return;
    }
    notifyListeners();
  }

  Future<void> loadInitialState() async {
    try {
      var selectedBackendId = await _backendRegistry.loadSelectedBackendId();
      final rutokenBackend = _rutokenBackend;
      // v1.47 could provision a real token but intentionally did not register
      // it as the active wallet. Migrate that active public profile exactly
      // once; later explicit backend choices remain authoritative.
      if (rutokenBackend != null &&
          await _store.read(_rutokenRegistrationStorageKey) != '1' &&
          await rutokenBackend.hasWallet()) {
        selectedBackendId = rutokenBackend.backendId;
        await _backendRegistry.selectBackend(selectedBackendId);
        await _store.write(_rutokenRegistrationStorageKey, '1');
      }
      var backend = _backendRegistry.backendById(selectedBackendId) ?? _vault;
      var summary = await backend.getWalletSummary();

      // A backend-selection write and a wallet-payload write are separate
      // durable records. If Android killed the process between them (or an old
      // build left a stale selection), recover the existing wallet by scanning
      // the small backend catalog instead of incorrectly returning to welcome.
      if (summary == null) {
        for (final entry in _backendRegistry.availableEntries) {
          final candidate = entry.backend;
          if (candidate == null || candidate.backendId == backend.backendId) {
            continue;
          }
          final candidateSummary = await candidate.getWalletSummary();
          if (candidateSummary != null) {
            backend = candidate;
            summary = candidateSummary;
            selectedBackendId = candidate.backendId;
            await _backendRegistry.selectBackend(selectedBackendId);
            break;
          }
        }
      }
      final biometricsEnabled = await backend.isBiometricUnlockEnabled();
      final biometricsAvailable = await backend.isBiometricUnlockAvailable();
      final lockOnOpen = await _store.read(_lockOnOpenStorageKey) == '1';
      if (_disposed) {
        return;
      }
      _lockOnOpen = lockOnOpen;
      _selectedBackendId = selectedBackendId;
      _summary = summary;
      _biometricsEnabled = biometricsEnabled;
      _biometricsAvailable = biometricsAvailable;
      // An existing wallet opens STRAIGHT to the read-only dashboard
      // (WalletFlowStage.unlocked, whose semantics are now "read-only
      // dashboard"): no PIN/biometric/PBKDF2 just to view it. The private key is
      // only touched per-operation. _material stays null — the dashboard renders
      // from _summary. With lock-on-open turned on it opens on the locked
      // screen instead.
      _stage = summary == null
          ? WalletFlowStage.welcome
          : lockOnOpen
          ? WalletFlowStage.locked
          : WalletFlowStage.unlocked;
      _notify();
    } on VaultFailure catch (error) {
      // A corrupt or unsupported at-rest payload must not crash startup; surface
      // it and fall back to the welcome flow so the wallet can be re-created.
      if (_disposed) {
        return;
      }
      _errorMessage = describeError(_messages, error);
      _stage = WalletFlowStage.welcome;
      _notify();
    }
  }

  /// Physical transport probe. It does not provision or mutate master keys: it
  /// verifies NFC/login, the address public point, one per-operation child-key
  /// derivation,
  /// one raw CKM_ECDSA operation and unconditional native-session teardown.
  Future<void> runRutokenTransportDiagnostic(String pin) async {
    final adapter = _rutokenNativeAdapter;
    if (adapter == null) return;
    await _runBusy(
      _messages.tapCardTitle,
      () async {
        final session = await adapter.openSession(pin: pin);
        Object? primaryFailure;
        try {
          await adapter.checkCardAccess(session);
          final account = await adapter.readAccountDescriptor(session);
          if (account == null) {
            throw const RutokenNativeException.coded(
              AppErrorCode.cardNoCompatibleWallet,
            );
          }
          final digest = Uint8List.fromList(List<int>.generate(32, (i) => i));
          final signature = await adapter.signDigest(
            session: session,
            derivationPath: account.derivationPath,
            digest: digest,
          );
          _rutokenDiagnosticResult = _messages.cardCheckSuccess(
            account.address,
            signature.toBytes().length,
          );
        } catch (error) {
          primaryFailure = error;
          rethrow;
        } finally {
          try {
            await adapter.closeSession(session);
          } catch (_) {
            if (primaryFailure == null) rethrow;
          }
        }
      },
      onCancel: adapter.cancelPendingOperation,
      awaitingCard: true,
    );
  }

  /// The wallets the user can switch between: the phone vault, plus one entry
  /// per registered card rather than a single "card" row.
  ///
  /// Everything here is read from software-retained data, so listing costs no
  /// NFC tap — including the serials, which were recorded when each card was
  /// registered.
  Future<List<SwitchableWallet>> listSwitchableWallets() async {
    final result = <SwitchableWallet>[];
    for (final entry in _backendRegistry.availableEntries) {
      final backend = entry.backend;
      if (backend == null) {
        continue;
      }
      if (entry.descriptor.kind == WalletBackendKind.externalDevice) {
        final profiles =
            await _rutokenProvisioning?.loadProfiles() ??
            const <RutokenCardProfile>[];
        for (final profile in profiles) {
          result.add(
            SwitchableWallet(
              backendId: entry.descriptor.id,
              label: _labelForBackendKind(entry.descriptor.kind),
              address: profile.account.address,
              isCardStorage: true,
              cardProfileId: profile.id,
              serial: profile.serial,
              serials: [for (final card in profile.cards) card.serial],
            ),
          );
        }
        // Always offer the empty slot: it is how another card gets connected
        // once the phone already holds a wallet.
        result.add(
          SwitchableWallet(
            backendId: entry.descriptor.id,
            label: _labelForBackendKind(entry.descriptor.kind),
            address: null,
            isCardStorage: true,
          ),
        );
        continue;
      }
      final summary = await backend.getWalletSummary();
      result.add(
        SwitchableWallet(
          backendId: entry.descriptor.id,
          label: _labelForBackendKind(entry.descriptor.kind),
          address: summary?.address,
          isCardStorage: false,
          isTonOnly: summary?.hasEthereum == false,
        ),
      );
    }
    return result;
  }

  /// The card profile operations are currently bound to, or null when the
  /// active wallet is not a card.
  Future<String?> selectedCardProfileId() async =>
      (await _rutokenProvisioning?.loadSelectedProfile())?.id;

  /// Switches the active wallet to [wallet] and reloads everything that
  /// describes it.
  ///
  /// [selectBackend] alone only records the choice — it does not reload the
  /// summary, so using it to switch would leave the previous wallet's address
  /// on screen. This mirrors the resolution [loadInitialState] performs, and
  /// drops any held material so nothing survives the switch.
  Future<void> switchActiveWallet(SwitchableWallet wallet) async {
    // The card backend's empty row adds a card; with a wallet already active it
    // opens «Новая карта» and leaves the active wallet alone until a card is
    // connected.
    if (wallet.isEmptySlot && wallet.isCardStorage && _summary != null) {
      openAddCard();
      return;
    }
    final currentCard = await _rutokenProvisioning?.loadSelectedProfile();
    if (!wallet.isEmptySlot &&
        wallet.backendId == effectiveBackendId &&
        wallet.cardProfileId == currentCard?.id &&
        wallet.serial == currentCard?.serial) {
      return;
    }
    await _runBusy(_messages.busySwitchingWallet, () async {
      // Point the card backend at this profile *before* resolving the summary,
      // so the address, the biometric PIN slot and every later operation all
      // read the same card.
      if (wallet.cardProfileId case final String profileId) {
        await _rutokenProvisioning?.selectProfile(
          profileId,
          serial: wallet.serial,
        );
      }
      _pendingRutokenBiometricPin = null;
      await _backendRegistry.selectBackend(wallet.backendId);
      final backend = _backendRegistry.backendById(wallet.backendId) ?? _vault;
      final summary = await backend.getWalletSummary();
      _selectedBackendId = wallet.backendId;
      _summary = summary;
      _material = null;
      _forgetAccountQrState();
      _biometricsEnabled = await backend.isBiometricUnlockEnabled();
      _biometricsAvailable = await backend.isBiometricUnlockAvailable();
      // A backend with no wallet yet starts its own onboarding rather than
      // showing an empty dashboard. The card backend's empty row does too even
      // when a card is registered — it is the "set up another card" entry, and
      // resolving it to the already-selected card's summary would make it a
      // no-op.
      _stage = wallet.isEmptySlot || summary == null
          ? WalletFlowStage.welcome
          : WalletFlowStage.unlocked;
      _errorMessage = null;
      await _closeWalletConnectSessionsOfOtherAccounts();
    });
  }

  /// Removes the local wallet profile and the PIN bindings for all its
  /// cards. The cards can be connected again later.
  ///
  /// Forgetting the active card leaves the app on whatever wallet the store
  /// falls back to, so the reload runs through the same path as a switch.
  Future<void> forgetCard(String cardProfileId) async {
    final provisioning = _rutokenProvisioning;
    if (provisioning == null) return;
    await _runBusy(_messages.busyForgettingCard, () async {
      final profile = (await provisioning.loadProfiles())
          .where((profile) => profile.id == cardProfileId)
          .singleOrNull;
      if (profile == null) return;
      if (_pendingRutokenBiometricPin?.card.address == cardProfileId) {
        _pendingRutokenBiometricPin = null;
      }
      for (final card in profile.cards) {
        await _rutokenBiometricPinStore?.forget((
          address: profile.id,
          serial: card.serial,
        ));
      }
      await _rutokenBiometricPinStore?.forgetLegacy(profile.id);
      await provisioning.forgetProfile(cardProfileId);
      // A card's Bitcoin account keys are filed by its address.
      await _forgetBitcoin(cardProfileId);
      final backend = _rutokenBackend;
      if (backend == null || effectiveBackendId != backend.backendId) {
        return;
      }
      _forgetAccountQrState();
      final summary = await backend.getWalletSummary();
      if (summary != null) {
        _summary = summary;
        _biometricsEnabled = await backend.isBiometricUnlockEnabled();
        _biometricsAvailable = await backend.isBiometricUnlockAvailable();
        _errorMessage = null;
        await _closeWalletConnectSessionsOfOtherAccounts();
        return;
      }
      // That was the last card: fall back to the phone vault, or to onboarding
      // when it holds nothing either.
      final vaultSummary = await _vault.getWalletSummary();
      await _backendRegistry.selectBackend(_vault.backendId);
      _selectedBackendId = _vault.backendId;
      _summary = vaultSummary;
      _material = null;
      _biometricsEnabled = await _vault.isBiometricUnlockEnabled();
      _biometricsAvailable = await _vault.isBiometricUnlockAvailable();
      _stage = vaultSummary == null
          ? WalletFlowStage.welcome
          : WalletFlowStage.unlocked;
      _errorMessage = null;
      await _closeWalletConnectSessionsOfOtherAccounts();
    });
  }

  /// Whether the active wallet can hold Bitcoin: the phone's or a card's
  /// (docs/JOURNAL.md 2026-12-09).
  bool get isBitcoinAvailable =>
      _summary != null &&
      (effectiveBackendId == _vault.backendId ||
          activeBackend is RutokenCustodyBackend);

  /// Runs one Bitcoin operation with the active wallet's key: the phone's,
  /// unlocked with the PIN or biometrics, or a card's, opened with its PIN
  /// and a tap. Like every operation it runs busy, and a failure lands in
  /// [errorMessage]; the result comes back, or null after a failure.
  Future<T?> runBitcoinOperation<T>({
    String? pin,
    bool useBiometrics = false,
    required Future<T> Function(BitcoinKeyAccess access) use,
  }) async {
    T? result;
    final backend = activeBackend;
    if (backend is RutokenCustodyBackend) {
      await _runBusy(
        _messages.tapCardTitle,
        () async {
          final session = useBiometrics
              ? await _openBiometricSession(backend)
              : await backend.openSigningSession(pin: pin ?? '');
          try {
            result = await use(
              CardBitcoinAccess(
                session,
                readAccounts: session.readBitcoinAccountKeys,
              ),
            );
          } finally {
            await session.close();
          }
        },
        awaitingCard: true,
        onCancel: _rutokenNativeAdapter?.cancelPendingOperation,
      );
      return result;
    }
    await _runBusy(_messages.busyUnlockingForSignature, () async {
      if (effectiveBackendId != _vault.backendId || _summary == null) {
        throw const VaultFailure.coded(AppErrorCode.walletNotInitialized);
      }
      final material = useBiometrics
          ? await _vault.unlockWithBiometrics()
          : await _vault.unlock(pin: pin ?? '');
      try {
        result = await use(PhoneBitcoinAccess(material));
      } finally {
        _vault.lock();
      }
    });
    return result;
  }

  /// Deletes the phone wallet: the encrypted seed phrase, its biometric key
  /// and the cached balances of its address. Without the seed phrase saved
  /// elsewhere this cannot be undone — the settings ask before calling it.
  ///
  /// WalletConnect sessions and the AirGap account QR of that address go with
  /// it. The app moves to a registered card if there is one, otherwise back to
  /// the welcome screen.
  Future<void> deletePhoneWallet() async {
    if (effectiveBackendId != _vault.backendId) return;
    await _runBusy(_messages.busyDeletingWallet, () async {
      final address = (await _vault.getWalletSummary())?.address;
      await _forgetPhoneTon();
      await _vault.clear();
      // The phrase is gone. If a cleanup below fails, its error is shown on
      // the welcome screen, never over the erased wallet.
      _material = null;
      _summary = null;
      _biometricsEnabled = false;
      _stage = WalletFlowStage.welcome;
      _forgetAccountQrState();
      if (address != null) {
        await SnapshotCache(_store).forget(address);
        // The Bitcoin account keys come from the same phrase, so they go too.
        await _forgetBitcoin(address);
      }

      final card = _rutokenBackend;
      final cardSummary = await card?.getWalletSummary();
      if (card != null && cardSummary != null) {
        await _backendRegistry.selectBackend(card.backendId);
        _selectedBackendId = card.backendId;
        _summary = cardSummary;
        _biometricsEnabled = await card.isBiometricUnlockEnabled();
        _biometricsAvailable = await card.isBiometricUnlockAvailable();
        _stage = WalletFlowStage.unlocked;
      } else {
        await _backendRegistry.selectBackend(_vault.backendId);
        _selectedBackendId = _vault.backendId;
        _biometricsAvailable = await _vault.isBiometricUnlockAvailable();
      }
      _errorMessage = null;
      await _closeWalletConnectSessionsOfOtherAccounts();
    });
  }

  /// Drops the Bitcoin records of a wallet that has just been removed.
  Future<void> _forgetBitcoin(String address) async {
    bool lastWallet;
    try {
      final cards = await _rutokenProvisioning?.loadProfiles();
      lastWallet =
          (cards == null || cards.isEmpty) &&
          await _vault.getWalletSummary() == null;
    } on Object {
      // A wallet list that cannot be read may still name another wallet.
      lastWallet = false;
    }
    await BitcoinKeyStore(
      store: _store,
    ).forget(walletAddress: address, lastWallet: lastWallet);
  }

  /// Drops public keys, cached reads, pending transfers and dApp sessions
  /// for every TON key of the deleted phone wallet.
  Future<void> _forgetPhoneTon() async {
    final List<TonAccount> keys;
    try {
      keys = await phoneTon.getAccounts();
    } on Object {
      await phoneTon.forget();
      return;
    }
    await phoneTon.forget();
    if (keys.isEmpty) return;
    final accounts = [
      for (final key in keys)
        for (final network in TonNetwork.values)
          for (final version in TonWalletVersion.values)
            key.onNetwork(network).withVersion(version),
    ];
    for (final key in keys) {
      for (final version in TonWalletVersion.values) {
        await TonTransferService.forget(_store, key.withVersion(version));
      }
      await TonWalletVersionStore(_store).forget(key.publicKeyHex);
    }
    await TonConnectService.forgetStored(
      _store,
      (network, rawAddress) => accounts.any(
        (account) =>
            account.network == network && account.rawAddress == rawAddress,
      ),
    );
    if (_walletConnectService case final TonWalletConnectService relay) {
      final caip = {
        for (final account in accounts)
          '${account.network.caipId}:${account.address}',
      };
      for (final session in relay.tonSessions.toList()) {
        if (!session.accounts.any(caip.contains)) continue;
        try {
          await relay.disconnect(topic: session.topic);
        } on Object {
          // Offline relay: the dApp drops the session later.
        }
      }
    }
  }

  /// The account QR and any AirGap request belong to the account they were
  /// made for; once that account is gone or another is active, showing them
  /// would hand MetaMask the wrong key.
  void _forgetAccountQrState() {
    _airGapAccountExportPayload = null;
    _airGapRequestPayload = null;
    _airGapRequest = null;
    _airGapRequestPreview = null;
    _airGapMessagePreview = null;
    _airGapTypedDataPreview = null;
    _airGapRequestSignedBefore = null;
    _airGapResponsePayload = null;
  }

  Future<void> selectBackend(String backendId) async {
    await _runGuarded(() async {
      await _backendRegistry.selectBackend(backendId);
      _selectedBackendId = backendId;
      _errorMessage = null;
    });
  }

  void goToWelcome() {
    _errorMessage = null;
    _cardSetupReturnStage = WalletFlowStage.welcome;
    _stage = WalletFlowStage.welcome;
    _notify();
  }

  /// Where the card's create/import stages return on «Назад»: the welcome
  /// screen during onboarding, the add-card screen when that is where they
  /// were opened from.
  WalletFlowStage _cardSetupReturnStage = WalletFlowStage.welcome;

  /// Opens «Новая карта» from an existing wallet. Nothing about the active
  /// wallet changes until a card is actually connected or written.
  void openAddCard() {
    if (_rutokenProvisioning == null) return;
    _errorMessage = null;
    _rutokenDiagnosticResult = null;
    _rutokenProvisioningResult = null;
    _cardSetupReturnStage = WalletFlowStage.addCard;
    _stage = WalletFlowStage.addCard;
    _notify();
  }

  /// Leaves «Новая карта» for the wallet that was active before.
  void closeAddCard() {
    _errorMessage = null;
    _cardSetupReturnStage = WalletFlowStage.welcome;
    _stage = _summary == null
        ? WalletFlowStage.welcome
        : WalletFlowStage.unlocked;
    _notify();
  }

  /// «Назад» from the card's create, import or backup stage.
  void leaveCardSetup() {
    _errorMessage = null;
    _stage = _cardSetupReturnStage;
    _notify();
  }

  /// «Создать кошелёк»: a new phrase, shown once and checked, then kept
  /// where the user chooses — the same choice as for an entered phrase.
  void goToCreateWallet() {
    _errorMessage = null;
    _stage = WalletFlowStage.phraseCreate;
    _notify();
  }

  /// «У меня есть фраза»: one flow for the phone and the card, which asks
  /// where to keep the wallet at its end.
  void goToImportWallet() {
    _errorMessage = null;
    _stage = WalletFlowStage.phraseImport;
    _notify();
  }

  /// A new or entered phrase may be kept on this phone when its flow was
  /// opened from the welcome screen; «Новая карта» offers only the card.
  bool get phraseOnPhone => _cardSetupReturnStage == WalletFlowStage.welcome;

  /// …and on a card wherever this build drives one.
  bool get phraseOnCard => _rutokenProvisioning != null;

  /// A new phrase of [WalletPhrase.generatedWordCount] words, valid for
  /// BIP-39 and TON, made off the UI isolate.
  static Future<String> generatePhrase() =>
      runKeyDerivation(() => WalletPhrase.generateWith(Random.secure()));

  /// The public side of [phrase]'s keys, derived off the UI isolate.
  static Future<PhraseKeys> derivePhraseKeys(
    String phrase,
    String passphrase,
  ) => runKeyDerivation(
    () => PhraseKeys.deriveSync(phrase, passphrase: passphrase),
  );

  Future<void> selectBitcoinNetwork(BitcoinChain chain) =>
      BitcoinChainPreference(_store).save(chain);

  Future<void> selectTonNetwork(TonNetwork network) =>
      TonNetworkPreference(_store).save(network);

  /// The networks chosen for Bitcoin and TON, where a phrase's funds are
  /// looked for (owner decision, docs/JOURNAL.md 2026-12-09).
  /// [selectBitcoinNetwork] and [selectTonNetwork] change them; the pages
  /// of those networks open on the same choice.
  Future<(BitcoinChain, TonNetwork)> phraseSearchNetworks() async => (
    await BitcoinChainPreference(_store).read(),
    await TonNetworkPreference(_store).read(),
  );

  /// Runs the search against the active wallet's saved public keys.
  Future<_WalletFundSearch?> _rescanWalletFunds(
    PhraseDiscoverer discoverer,
  ) async {
    final wallet = _summary;
    if (wallet == null || _busyMessage != null) return null;
    _WalletFundSearch? result;
    await _runBusy(_messages.phraseSearchingTitle, () async {
      final (chain, network) = await phraseSearchNetworks();
      final (bitcoin, (ton, recoverTonKeys)) = await (
        _rescanBitcoin(wallet, chain, discoverer),
        _rescanTon(wallet, network, discoverer),
      ).wait;
      if (!_disposed && identical(_summary, wallet)) {
        result = (
          bitcoinChain: chain,
          tonNetwork: network,
          bitcoin: bitcoin,
          ton: ton,
          recoverTonKeys: recoverTonKeys,
        );
      }
    });
    return result;
  }

  Future<_FundSearchStatus> _rescanBitcoin(
    StoredWalletSummary wallet,
    BitcoinChain chain,
    PhraseDiscoverer discoverer,
  ) async {
    final address = wallet.address;
    if (address == null) return _FundSearchStatus.noKeys;
    try {
      final store = BitcoinKeyStore(store: _store);
      final keys = await store.read(walletAddress: address);
      if (keys == null) return _FundSearchStatus.noKeys;
      final accounts = await discoverer.scanBitcoinAccounts(
        keys.accounts,
        chain,
      );
      if (accounts == null || _disposed || !identical(_summary, wallet)) {
        return _FundSearchStatus.unavailable;
      }
      await store.rememberLegacyUse(
        walletAddress: address,
        scannedKeys: keys,
        chain: chain,
        used: accounts.any(
          (account) =>
              account.account.purpose == BitcoinPurpose.bip44 && account.found,
        ),
        rescanned: true,
      );
      return accounts.any((account) => account.found)
          ? _FundSearchStatus.found
          : _FundSearchStatus.empty;
    } on Object {
      return _FundSearchStatus.unavailable;
    }
  }

  Future<(_FundSearchStatus, bool)> _rescanTon(
    StoredWalletSummary wallet,
    TonNetwork network,
    PhraseDiscoverer discoverer,
  ) async {
    final List<TonAccount> accounts;
    final bool recoverTonKeys;
    try {
      accounts = await _tonAccountsForSearch();
      recoverTonKeys =
          effectiveBackendId == _vault.backendId &&
          await phoneTon.canRecoverPublicKeys();
    } on Object {
      return (_FundSearchStatus.unavailable, false);
    }
    if (accounts.isEmpty) return (_FundSearchStatus.noKeys, false);
    final store = TonWalletVersionStore(_store);
    var checked = 0;
    var found = false;
    for (final key in accounts) {
      try {
        final account = key.onNetwork(network);
        final used = await discoverer.scanTonVersions(account);
        if (_disposed || !identical(_summary, wallet)) {
          return (_FundSearchStatus.unavailable, false);
        }
        await store.rememberFound(account, used);
        checked++;
        found = found || used.isNotEmpty;
      } on Object {
        // Other registered keys can still be checked.
      }
    }
    if (checked == 0) return (_FundSearchStatus.unavailable, recoverTonKeys);
    if (checked < accounts.length) {
      return (_FundSearchStatus.partial, recoverTonKeys);
    }
    return (
      found ? _FundSearchStatus.found : _FundSearchStatus.empty,
      recoverTonKeys,
    );
  }

  Future<List<TonAccount>> _tonAccountsForSearch() async {
    if (activeBackend is! RutokenCustodyBackend) {
      return phoneTon.getAccounts();
    }
    final adapter = _rutokenNativeAdapter;
    final card = await _rutokenProvisioning?.loadSelectedProfile();
    if (adapter is! RutokenTonAdapter || card == null) return [];
    final profiles = await RutokenTonVault(
      adapter: adapter,
      store: _store,
    ).wallets(serials: {for (final item in card.cards) item.serial});
    return [for (final profile in profiles) profile.key.account];
  }

  Future<void> _recoverTonSearchKeys(String? pin, bool useBiometrics) =>
      _runBusy(_messages.busyUnlockingWallet, () async {
        if (_summary == null || effectiveBackendId != _vault.backendId) {
          throw const WalletNotInitializedFailure();
        }
        await phoneTon.recoverPublicKeys(pin: useBiometrics ? null : pin ?? '');
      });

  /// Keeps an entered phrase on this phone: the vault seals it and its
  /// BIP-39 [passphrase] under [pin]; the TON key of [tonScheme] and what
  /// [discovery] found are kept beside it.
  Future<void> savePhraseOnPhone({
    required String phrase,
    required String passphrase,
    required String pin,
    required PhraseKeys keys,
    PhraseDiscovery? discovery,
    TonKeyScheme? tonScheme,
  }) async {
    Future<void> keep(String? address) async {
      if (tonScheme != null) {
        await phoneTon.remember(
          scheme: tonScheme,
          publicKey: keys.tonPublicKeys[tonScheme]!,
          derivedKeys: keys.tonPublicKeys,
        );
      }
      await PhraseWalletRecords(_store).save(
        walletAddress: address,
        keys: keys,
        discovery: discovery,
        tonScheme: tonScheme,
      );
    }

    await selectBackend(_vault.backendId);
    if (keys.ethereumAddress == null) {
      await _importTonPhrase(phrase: phrase, pin: pin, keep: keep);
      return;
    }
    await importWallet(
      mnemonic: phrase,
      passphrase: passphrase,
      pin: pin,
      keep: keep,
    );
  }

  /// A TON-only phrase on this phone: no Ethereum key, so the wallet's
  /// summary has no address and its other keys are TON's alone.
  Future<void> _importTonPhrase({
    required String phrase,
    required String pin,
    required Future<void> Function(String? address) keep,
  }) => _runBusy(_messages.busyImportingWallet, () async {
    _summary = await _vault.importTonPhrase(phrase: phrase, pin: pin);
    await keep(null);
    _material = null;
    _pendingBiometricPin = pin;
    _lastUnlockAuthMethod = WalletAuthMethod.pin;
    _stage = WalletFlowStage.biometricPrompt;
    await _closeWalletConnectSessionsOfOtherAccounts();
  });

  /// Writes an entered phrase to a card (its master key and the TON key of
  /// [tonScheme]); what [discovery] found is kept by the card's address.
  Future<void> savePhraseOnCard({
    required String phrase,
    required String passphrase,
    required String pin,
    required PhraseKeys keys,
    PhraseDiscovery? discovery,
    TonKeyScheme? tonScheme,
  }) => keys.ethereumAddress == null
      ? _saveTonPhraseOnCard(
          phrase: phrase,
          pin: pin,
          keys: keys,
          discovery: discovery,
        )
      : _provisionRutoken(
          mnemonic: phrase,
          passphrase: passphrase,
          pin: pin,
          tonScheme: tonScheme,
          keep: (address) => PhraseWalletRecords(_store).save(
            walletAddress: address,
            keys: keys,
            discovery: discovery,
            tonScheme: tonScheme,
          ),
        );

  /// A TON-only phrase on a card: only its TON key is written, and no
  /// wallet of this app becomes active — the card's wallet is on the TON
  /// page.
  Future<void> _saveTonPhraseOnCard({
    required String phrase,
    required String pin,
    required PhraseKeys keys,
    PhraseDiscovery? discovery,
  }) async {
    final provisioning = _rutokenProvisioning;
    if (provisioning == null) return;
    await _runBusy(
      _messages.busyTapEmptyCard,
      () async {
        await provisioning.provisionTon(mnemonic: phrase, pin: pin);
        await PhraseWalletRecords(_store).save(
          walletAddress: null,
          keys: keys,
          discovery: discovery,
          tonScheme: TonKeyScheme.native,
        );
        _rutokenProvisioningResult = _messages.cardTonProvisionSuccess;
        _cardSetupReturnStage = WalletFlowStage.welcome;
        _stage = _summary == null
            ? WalletFlowStage.welcome
            : WalletFlowStage.unlocked;
      },
      onCancel: _rutokenNativeAdapter?.cancelPendingOperation,
      awaitingCard: true,
    );
  }

  void goToRutokenCreate() {
    if (_rutokenProvisioning == null) return;
    _errorMessage = null;
    _stage = WalletFlowStage.phraseCreate;
    _notify();
  }

  void goToRutokenImport() {
    if (_rutokenProvisioning == null) return;
    _errorMessage = null;
    _stage = WalletFlowStage.phraseImport;
    _notify();
  }

  Future<void> provisionImportedRutoken({
    required String mnemonic,
    required String passphrase,
    required String pin,
    TonKeyScheme? tonScheme,
    Future<void> Function(String address)? keep,
  }) {
    return _provisionRutoken(
      mnemonic: mnemonic,
      passphrase: passphrase,
      pin: pin,
      tonScheme: tonScheme,
      keep: keep,
    );
  }

  Future<void> adoptExistingRutoken({required String pin}) async {
    final provisioning = _rutokenProvisioning;
    final backend = _rutokenBackend;
    if (provisioning == null || backend == null) return;
    await _runBusy(
      _messages.busyTapExistingCard,
      () async {
        final wallet = await provisioning.connectCard(pin: pin);
        final account = wallet.account;
        await _backendRegistry.selectBackend(backend.backendId);
        await _store.write(_rutokenRegistrationStorageKey, '1');
        _selectedBackendId = backend.backendId;
        _summary = StoredWalletSummary(
          address: account.address,
          backendId: backend.backendId,
          createdAtUtc: DateTime.now().toUtc(),
        );
        _material = null;
        _lastUnlockAuthMethod = WalletAuthMethod.externalDevice;
        _stage = WalletFlowStage.unlocked;
        _cardSetupReturnStage = WalletFlowStage.welcome;
        _rutokenProvisioningResult = _messages.cardAdoptSuccess(
          account.address,
        );
        await _closeWalletConnectSessionsOfOtherAccounts();
        _pendingRutokenBiometricPin = null;
        _biometricsAvailable = await backend.isBiometricUnlockAvailable();
        _biometricsEnabled = await backend.isBiometricUnlockEnabled();
        await _queueRutokenBiometricOffer(pin, account, wallet.serial);
      },
      onCancel: _rutokenNativeAdapter?.cancelPendingOperation,
      awaitingCard: true,
    );
  }

  Future<void> _provisionRutoken({
    required String mnemonic,
    required String passphrase,
    required String pin,
    TonKeyScheme? tonScheme,
    Future<void> Function(String address)? keep,
  }) async {
    final provisioning = _rutokenProvisioning;
    if (provisioning == null) return;
    await _runBusy(
      _messages.busyTapEmptyCard,
      () async {
        final result = await provisioning.provision(
          mnemonic: mnemonic,
          passphrase: passphrase,
          pin: pin,
          tonScheme: tonScheme,
        );
        await keep?.call(result.account.address);
        _rutokenProvisioningResult = _messages.cardProvisionSuccess(
          result.account.address,
        );
        final backend = _rutokenBackend;
        if (backend == null) {
          throw VaultFailure(_messages.errorCardUnsupportedBuild);
        }
        await _backendRegistry.selectBackend(backend.backendId);
        await _store.write(_rutokenRegistrationStorageKey, '1');
        _selectedBackendId = backend.backendId;
        _summary = StoredWalletSummary(
          address: result.account.address,
          backendId: backend.backendId,
          createdAtUtc: DateTime.now().toUtc(),
        );
        _material = null;
        _lastUnlockAuthMethod = WalletAuthMethod.externalDevice;
        _stage = WalletFlowStage.unlocked;
        _cardSetupReturnStage = WalletFlowStage.welcome;
        await _closeWalletConnectSessionsOfOtherAccounts();
        _pendingRutokenBiometricPin = null;
        _biometricsAvailable = await backend.isBiometricUnlockAvailable();
        _biometricsEnabled = await backend.isBiometricUnlockEnabled();
        await _queueRutokenBiometricOffer(pin, result.account, result.serial);
      },
      onCancel: _rutokenNativeAdapter?.cancelPendingOperation,
      awaitingCard: true,
    );
  }

  Future<void> completeRutokenBiometricOffer(bool enabled) async {
    final offer = _pendingRutokenBiometricPin;
    final backend = _rutokenBackend;
    final store = _rutokenBiometricPinStore;
    if (offer == null || backend == null || store == null) return;
    _pendingRutokenBiometricPin = null;
    await _runBusy(
      enabled ? _messages.busySavingPinBiometrics : _messages.busySavingChoice,
      () async {
        if (activeBackend != backend ||
            await backend.biometricCard() != offer.card) {
          return;
        }
        if (enabled) {
          await store.enable(card: offer.card, pin: offer.pin);
        } else {
          await store.decline(offer.card);
        }
        _biometricsAvailable = await backend.isBiometricUnlockAvailable();
        _biometricsEnabled = await backend.isBiometricUnlockEnabled();
      },
    );
  }

  Future<void> _queueRutokenBiometricOffer(
    String pin,
    WalletAccountDescriptor account,
    String? serial,
  ) async {
    if (serial == null || serial.trim().isEmpty) return;
    final card = (
      address: account.address.toLowerCase(),
      serial: serial.trim(),
    );
    final store = _rutokenBiometricPinStore;
    if (store == null ||
        pin.isEmpty ||
        _pendingRutokenBiometricPin != null ||
        !await store.shouldOffer(card) ||
        await _rutokenBackend?.biometricCard() != card ||
        _disposed) {
      return;
    }
    _pendingRutokenBiometricPin = (card: card, pin: pin);
    _notify();
  }

  Future<RutokenSigningSession> _openBiometricSession(
    RutokenCustodyBackend backend,
  ) async {
    try {
      return await backend.openWithBiometrics();
    } on CodedError catch (error) {
      if (error.errorCode == AppErrorCode.cardPinInvalid ||
          error.errorCode == AppErrorCode.cardPinLocked ||
          error.errorCode == AppErrorCode.cardManualPin) {
        _biometricsEnabled = false;
      }
      rethrow;
    }
  }

  /// Keeps [mnemonic] (with its BIP-39 [passphrase]) in the active phone
  /// vault under [pin]; [keep] then stores what else the wallet needs by its
  /// address.
  Future<void> importWallet({
    required String mnemonic,
    String passphrase = '',
    required String pin,
    Future<void> Function(String address)? keep,
  }) async {
    final busy = isExternalBackendSelected
        ? _messages.busyConnectingCard
        : _messages.busyImportingWallet;
    await _runBusy(busy, () async {
      final backend = activeBackend;
      if (backend is! KeyStorageBackend) {
        throw VaultFailure(_messages.errorUseCardImportFlow);
      }
      final material = await backend.importWallet(
        mnemonic: mnemonic,
        passphrase: passphrase,
        pin: pin,
      );
      _summary = StoredWalletSummary(
        address: material.address,
        backendId: backend.backendId,
        createdAtUtc: DateTime.now().toUtc(),
      );
      await keep?.call(material.address);
      _material = material;
      _pendingBiometricPin = pin;
      _lastUnlockAuthMethod = isExternalBackendSelected
          ? WalletAuthMethod.externalDevice
          : WalletAuthMethod.pin;
      if (isExternalBackendSelected) {
        _biometricsEnabled = false;
        _biometricsAvailable = false;
        _material = null;
        backend.lock();
        // Land on the read-only dashboard; the device "tap + PIN" path runs
        // per private-key operation.
        _stage = WalletFlowStage.unlocked;
      } else {
        _stage = WalletFlowStage.biometricPrompt;
      }
      await _closeWalletConnectSessionsOfOtherAccounts();
    });
  }

  /// Opens the locked screen (lock-on-open, or «Заблокировать снова»).
  ///
  /// The dashboard is read-only, so this proves who is holding the phone and
  /// keeps nothing: the phone vault's key is derived once and dropped, and a
  /// card is opened and closed without signing. The card path needs the tap,
  /// with the same cancel as any other card wait.
  Future<void> unlockWallet(String pin) async {
    final backend = activeBackend;
    if (backend is RutokenCustodyBackend) {
      await _runBusy(
        _messages.busyTapCardToUnlock,
        () async {
          final session = await backend.openSigningSession(pin: pin);
          await session.close();
          _lastUnlockAuthMethod = WalletAuthMethod.externalDevice;
          _stage = WalletFlowStage.unlocked;
        },
        awaitingCard: true,
        onCancel: _rutokenNativeAdapter?.cancelPendingOperation,
      );
      return;
    }
    await _runBusy(_messages.busyUnlockingWallet, () async {
      if (backend is! KeyStorageBackend) {
        throw VaultFailure(_messages.errorCardUnlocksPerSignature);
      }
      try {
        if (backend is PhoneSecureVault && !_hasEthereum) {
          await backend.verifyAccess(pin: pin);
        } else {
          await backend.unlock(pin: pin);
        }
      } finally {
        backend.lock();
        _material = null;
      }
      _lastUnlockAuthMethod = WalletAuthMethod.pin;
      _stage = WalletFlowStage.unlocked;
    });
  }

  Future<void> completeBiometricChoice(bool enabled) async {
    await _runGuarded(() async {
      final backend = activeBackend;
      if (backend is! KeyStorageBackend) {
        throw const BiometricUnavailableFailure();
      }
      final pin = _pendingBiometricPin;
      if (enabled) {
        if (pin == null || pin.isEmpty) {
          throw VaultFailure(_messages.errorBiometricsNoPin);
        }
        await backend.setBiometricUnlockEnabled(enabled: true, pin: pin);
      } else {
        await backend.setBiometricUnlockEnabled(enabled: false, pin: '');
      }

      _biometricsEnabled = enabled;
      _material = null;
      _pendingBiometricPin = null;
      // Onboarding ends on the read-only dashboard; the key is re-derived per
      // private-key operation. We still lock the backend + drop _material.
      _stage = WalletFlowStage.unlocked;
      activeBackend.lock();
    });
  }

  /// Settings toggle for biometric quick unlock (phone vault only). Turning
  /// it on re-asks for the wallet PIN — the DEK is unwrapped once and stored
  /// behind biometrics — turning it off just drops the stored secret. The
  /// card keeps its own read-only summary, so this is never called for it.
  Future<void> setBiometricsFromSettings(bool enabled, {String? pin}) async {
    final backend = activeBackend;
    if (backend is! KeyStorageBackend) {
      throw const BiometricUnavailableFailure();
    }
    if (enabled && (pin == null || pin.isEmpty)) {
      throw VaultFailure(_messages.errorBiometricsNoPin);
    }
    await _runBusy(_messages.busySavingPinBiometrics, () async {
      await backend.setBiometricUnlockEnabled(enabled: enabled, pin: pin ?? '');
      _biometricsEnabled = enabled;
      _material = null;
      activeBackend.lock();
    });
  }

  /// The biometric way through the locked screen. For a card this releases
  /// the stored card PIN — proof enough of who is holding the phone — and
  /// drops it at once, so no NFC tap is needed.
  Future<void> unlockWithBiometrics() async {
    await _runGuarded(() async {
      final backend = activeBackend;
      if (backend is RutokenCustodyBackend) {
        await backend.authenticateWithBiometrics();
      } else if (backend is KeyStorageBackend) {
        try {
          if (backend is PhoneSecureVault && !_hasEthereum) {
            await backend.verifyAccess();
          } else {
            await backend.unlockWithBiometrics();
          }
        } finally {
          backend.lock();
          _material = null;
        }
      } else {
        throw const BiometricUnavailableFailure();
      }
      _lastUnlockAuthMethod = WalletAuthMethod.biometric;
      _stage = WalletFlowStage.unlocked;
    });
  }

  /// Pairs with a dApp from a `wc:` URI; a proposal arrives via the proposals
  /// stream and surfaces as [pendingProposal].
  Future<void> pairWalletConnect({required String uri}) async {
    await _runGuarded(() async {
      _pairingWatch?.cancel();
      await _walletConnectService
          .pair(uri: uri)
          .timeout(_walletConnectResponseTimeout, onTimeout: _pairingTimedOut);
      if (_pendingProposal != null) {
        return;
      }
      _pairingWatch = Timer(_walletConnectResponseTimeout, () {
        if (_pendingProposal == null) {
          _errorMessage = describeAppError(
            _messages,
            AppErrorCode.wcPairingNoResponse,
          );
          _notify();
        }
      });
    });
  }

  Never _pairingTimedOut() => throw const WalletConnectServiceException.coded(
    AppErrorCode.wcPairingNoResponse,
  );

  /// Approves [pendingProposal], binding this wallet's account (CAIP-10) across
  /// each requested chain. No-op when there is no pending proposal or no wallet.
  Future<void> approvePendingProposal() async {
    await _runGuarded(() async {
      final proposal = _pendingProposal;
      final address = _summary?.address;
      if (proposal == null || address == null) {
        return;
      }
      final accounts = proposal.requiredChains
          .map((chain) => '$chain:$address')
          .toList();
      try {
        await _walletConnectService
            .approveSession(proposal: proposal, accounts: accounts)
            .timeout(_walletConnectResponseTimeout);
      } on TimeoutException {
        // The proposal is spent either way; a fresh QR is the way back.
        _pendingProposal = null;
        throw const WalletConnectServiceException.coded(
          AppErrorCode.wcApproveNoResponse,
        );
      }
      _pendingProposal = null;
      _walletConnectSessions = _walletConnectService.activeSessions;
    });
  }

  /// Rejects [pendingProposal] and clears it.
  Future<void> rejectPendingProposal() async {
    await _runGuarded(() async {
      final proposal = _pendingProposal;
      if (proposal == null) {
        return;
      }
      await _walletConnectService.rejectSession(proposal: proposal);
      _pendingProposal = null;
    });
  }

  /// Disconnects an active WalletConnect session by [topic].
  Future<void> disconnectWalletConnectSession({required String topic}) async {
    await _runGuarded(() async {
      await _walletConnectService.disconnect(topic: topic);
      _walletConnectSessions = _walletConnectService.activeSessions;
    });
  }

  /// Approves [pendingRequest]: signs it with the active backend and responds to
  /// the dApp via the inbound coordinator (broadcast for `eth_sendTransaction`,
  /// signed-tx hex for `eth_signTransaction`). A private-key operation, so it
  /// freshly unlocks for this request only (PIN or biometric for the phone
  /// vault; device "tap + PIN" for the external device) and re-locks after.
  /// The queue head is removed after the coordinator has answered the dApp; a
  /// wrong PIN/cancel leaves it visible to retry, while later requests remain
  /// queued instead of overwriting it. When [request] is given, nothing happens
  /// unless it is still the head, so a repeated tap cannot approve the next one.
  Future<void> approvePendingRequest({
    WalletConnectRequest? request,
    String? pin,
    bool useBiometrics = false,
  }) async {
    if (request != null && !isPendingRequest(request)) {
      return;
    }
    request ??= pendingRequest;
    if (request == null || _isHandlingWalletConnectRequest) {
      return;
    }
    final handled = request;
    _isHandlingWalletConnectRequest = true;
    _notify();
    try {
      final coordinator = _walletConnectCoordinator();
      const codec = WalletConnectV2RequestCodec();
      if (codec.isChainSwitchMethod(request.method)) {
        await _runGuarded(() async {
          try {
            await coordinator.switchChain(handled);
          } finally {
            // Answered either way, so the card goes; a failure stays visible
            // in the error banner.
            _removePendingRequest(handled);
          }
        });
        return;
      }
      final transactionPreview = codec.isTransactionMethod(request.method)
          ? _pendingRequestPreview
          : null;
      if (codec.isTransactionMethod(request.method) &&
          transactionPreview == null) {
        _errorMessage =
            _pendingRequestPreviewError ?? _messages.errorAwaitPreflight;
        return;
      }
      await _withFreshlyAuthorizedSigner(
        pin: pin,
        useBiometrics: useBiometrics,
        action: (signer) async {
          await coordinator.handleRequest(
            request: handled,
            signer: signer,
            transactionPreview: transactionPreview,
          );
          _removePendingRequest(handled);
        },
      );
    } finally {
      _isHandlingWalletConnectRequest = false;
      _notify();
    }
  }

  /// Rejects [pendingRequest] with a JSON-RPC error to the dApp; when
  /// [request] is given, only while it is still the head.
  Future<void> rejectPendingRequest({WalletConnectRequest? request}) async {
    if (request != null && !isPendingRequest(request)) {
      return;
    }
    final rejected = request ?? pendingRequest;
    if (rejected == null || _isHandlingWalletConnectRequest) {
      return;
    }
    _isHandlingWalletConnectRequest = true;
    _notify();
    try {
      await _runGuarded(() async {
        await _walletConnectService.respondError(
          request: rejected,
          code: DappErrorCode.userRejected,
          message: DappErrorText.userRejected,
        );
        _removePendingRequest(rejected);
      });
    } finally {
      _isHandlingWalletConnectRequest = false;
      _notify();
    }
  }

  WalletConnectInboundCoordinator _walletConnectCoordinator() {
    return WalletConnectInboundCoordinator(
      service: _walletConnectService,
      transactionService: _transactionService,
      broadcaster: _transactionBroadcaster,
      nonceProvider: _nonceProvider,
      preflight: _walletConnectPreflight,
    );
  }

  /// Answers a request that needs no user decision (capabilities, the
  /// session's account or chain) without queueing it.
  Future<void> _autoRespond(WalletConnectRequest request) async {
    try {
      await _walletConnectCoordinator().handleRequest(
        request: request,
        walletAddress: _summary?.address,
      );
    } catch (error) {
      _errorMessage = describeError(_messages, error);
      _notify();
    }
  }

  Future<void> _preparePendingRequestPreview() async {
    final request = pendingRequest;
    const codec = WalletConnectV2RequestCodec();
    if (request == null || !codec.isTransactionMethod(request.method)) {
      _pendingRequestPreview = null;
      _pendingRequestPreviewError = null;
      _isPendingRequestPreviewLoading = false;
      _notify();
      return;
    }
    final address = _summary?.address;
    if (address == null) {
      _pendingRequestPreview = null;
      _pendingRequestPreviewError = _messages.errorWalletNotInitialized;
      _isPendingRequestPreviewLoading = false;
      _notify();
      return;
    }

    _pendingRequestPreview = null;
    _pendingRequestPreviewError = null;
    _isPendingRequestPreviewLoading = true;
    _notify();
    try {
      final preview = await _walletConnectPreflight.inspect(
        request: request,
        walletAddress: address,
      );
      if (pendingRequest?.id != request.id ||
          pendingRequest?.topic != request.topic) {
        return;
      }
      _pendingRequestPreview = preview;
    } catch (error) {
      if (pendingRequest?.id != request.id ||
          pendingRequest?.topic != request.topic) {
        return;
      }
      _pendingRequestPreviewError = describeError(_messages, error);
    } finally {
      if (pendingRequest?.id == request.id &&
          pendingRequest?.topic == request.topic) {
        _isPendingRequestPreviewLoading = false;
        _notify();
      }
    }
  }

  /// Closes the WalletConnect sessions that were approved for an address other
  /// than the active wallet's, with their queued requests.
  ///
  /// A session names the account the dApp may use; after a switch to another
  /// wallet (a different card, the phone vault, or none) it would keep the dApp
  /// on an account this wallet no longer signs for. Moving it to the new
  /// address instead would tell the dApp that both addresses belong together.
  Future<void> _closeWalletConnectSessionsOfOtherAccounts() async {
    final address = _summary?.address?.toLowerCase();
    final staleTopics = <String>{
      for (final session in _walletConnectService.activeSessions)
        if (!session.accounts.any(
          (account) => account.split(':').last.toLowerCase() == address,
        ))
          session.topic,
    };
    if (staleTopics.isEmpty) return;
    for (final topic in staleTopics) {
      try {
        await _walletConnectService.disconnect(topic: topic);
      } on Object {
        // Offline relay: the session lingers on the dApp's side, but requests
        // for its address are refused as another account's anyway.
      }
    }
    final head = pendingRequest;
    _pendingRequests.removeWhere(
      (request) => staleTopics.contains(request.topic),
    );
    if (head != null && pendingRequest != head) {
      _pendingRequestPreview = null;
      _pendingRequestPreviewError = null;
      _isPendingRequestPreviewLoading = false;
      unawaited(_preparePendingRequestPreview());
    }
    _walletConnectSessions = _walletConnectService.activeSessions;
  }

  void _removePendingRequest(WalletConnectRequest request) {
    _pendingRequests.removeWhere(
      (queued) => queued.id == request.id && queued.topic == request.topic,
    );
    _pendingRequestPreview = null;
    _pendingRequestPreviewError = null;
    _isPendingRequestPreviewLoading = false;
    unawaited(_preparePendingRequestPreview());
  }

  /// Runs [action] with one transient signer. Hardware custody provides a
  /// secret-free [CustodySigningSession]; the phone vault keeps its existing
  /// local-material implementation behind this orchestration boundary.
  ///
  /// Auth is collected per call (no session reuse): [useBiometrics] takes the
  /// biometric fast-path, otherwise [pin] is required. Runs behind the busy
  /// overlay and through [_runGuarded] so wrong-PIN/lockout/offline
  /// [VaultFailure]s surface via [errorMessage]. The `finally` lock+wipe runs
  /// even if [action] throws, so the key never outlives the operation.
  Future<void> _withFreshlyAuthorizedSigner({
    String? pin,
    bool useBiometrics = false,
    String? busyMessage,
    required Future<void> Function(WalletTransactionSigner signer) action,
  }) async {
    await _runBusy(
      busyMessage ?? _messages.busyUnlockingForSignature,
      () async {
        CustodySigningSession? custodySession;
        Object? primaryFailure;
        try {
          final backend = activeBackend;
          if (backend is WalletCustodyBackend) {
            final CustodySigningSession openedSession;
            if (useBiometrics) {
              if (backend is! RutokenCustodyBackend) {
                throw const BiometricUnavailableFailure();
              }
              openedSession = await _openBiometricSession(backend);
            } else {
              if (pin == null || pin.isEmpty) {
                throw VaultFailure(_messages.errorEnterCardPin);
              }
              openedSession = await backend.openSigningSession(pin: pin);
            }
            custodySession = openedSession;
            _lastUnlockAuthMethod = useBiometrics
                ? WalletAuthMethod.biometric
                : WalletAuthMethod.externalDevice;
            final operation = walletOperationAuthorizer.authorizeCustodySession(
              session: openedSession,
            );
            await action(operation.signer);
            if (!useBiometrics &&
                backend is RutokenCustodyBackend &&
                openedSession is RutokenSigningSession) {
              await _queueRutokenBiometricOffer(
                pin!,
                openedSession.account,
                openedSession.serial,
              );
            }
            return;
          }
          if (backend is! KeyStorageBackend) {
            throw VaultFailure(_messages.errorStorageCannotSignLocally);
          }
          if (useBiometrics) {
            _material = await backend.unlockWithBiometrics();
            _lastUnlockAuthMethod = WalletAuthMethod.biometric;
          } else {
            _material = await backend.unlock(pin: pin!);
            _lastUnlockAuthMethod = WalletAuthMethod.pin;
          }
          final operation = walletOperationAuthorizer
              .authorizeUnlockedLocalSigning(
                backend: backend,
                walletMaterial: _material,
                authMethod: _lastUnlockAuthMethod,
              );
          await action(operation.signer);
        } catch (error) {
          primaryFailure = error;
          rethrow;
        } finally {
          try {
            try {
              await custodySession?.close();
            } catch (_) {
              if (primaryFailure == null) rethrow;
            }
          } finally {
            activeBackend.lock();
            _material = null;
          }
        }
      },
      awaitingCard: activeBackend is RutokenCustodyBackend,
      onCancel: activeBackend is RutokenCustodyBackend
          ? _rutokenNativeAdapter?.cancelPendingOperation
          : null,
    );
  }

  /// Authorizes, signs and submits a transfer from the read-only dashboard send
  /// form. A private-key operation: freshly unlocks for this send only and
  /// re-locks after (no [_material] is held after this returns). The widget
  /// keeps the read-only `prepareTransfer` validation/preview; this method moves
  /// the authorize + (external-device PKCS#11 sign op) + `submitAuthorized
  /// TransferFlow` here so signing happens while the key is briefly in memory.
  ///
  /// Returns the [HardenedSubmitResult] (incl. the async `trackingFuture`) so
  /// the widget can render the result + drive tracking; throws on failure so
  /// the caller's wrapper surfaces it. Errors are also mirrored to
  /// [errorMessage] via [_runGuarded].
  Future<HardenedSubmitResult?> authorizeAndSubmitTransfer({
    required WalletChainSnapshot snapshot,
    required String fromAddress,
    required String toAddress,
    required String amountText,
    required TransferAssetOption asset,
    required TransactionTracker tracker,
    String? pin,
    bool useBiometrics = false,
  }) async {
    final transactionService = _transactionService;
    if (transactionService is! HardenedTransactionService) {
      throw TransactionFailure(_messages.errorHardenedFlowUnsupported);
    }

    HardenedSubmitResult? result;
    await _withFreshlyAuthorizedSigner(
      pin: pin,
      useBiometrics: useBiometrics,
      action: (signer) async {
        result = await transactionService.submitAuthorizedTransferFlow(
          snapshot: snapshot,
          fromAddress: fromAddress,
          toAddress: toAddress,
          amountText: amountText,
          asset: asset,
          signer: signer,
          broadcaster: _transactionBroadcaster,
          nonceProvider: _nonceProvider,
          tracker: tracker,
        );
      },
    );
    return result;
  }

  /// Exports only the account-level extended PUBLIC key as `crypto-hdkey`, for
  /// MetaMask's QR hardware-wallet account import.
  Future<void> prepareAirGapAccountExport({
    String? pin,
    bool useBiometrics = false,
  }) async {
    final backend = activeBackend;
    if (backend is WalletCustodyBackend) {
      await _runBusy(_messages.busyPreparingAccountQr, () async {
        if (useBiometrics) {
          if (backend is! RutokenCustodyBackend) {
            throw const BiometricUnavailableFailure();
          }
          await backend.authenticateWithBiometrics();
        }
        final publicAccount = await backend.readAccountPublicKey(
          pin: pin ?? '',
        );
        final export = const AccountExportDeriver().deriveFromPublicAccount(
          publicAccount: publicAccount,
          name: 'Wallet Demo',
        );
        _airGapAccountExportPayload = const Eip4527Codec().encodeHdKey(export);
      });
    } else {
      await _withFreshlyAuthorizedSigner(
        pin: pin,
        useBiometrics: useBiometrics,
        busyMessage: _messages.busyPreparingAccountQr,
        action: (_) async {
          final material = _material;
          if (material == null) {
            throw VaultFailure(_messages.errorWalletKeyUnavailable);
          }
          final export = const AccountExportDeriver().deriveAccountExport(
            mnemonic: material.mnemonic,
            passphrase: material.passphrase,
            name: 'Wallet Demo',
          );
          _airGapAccountExportPayload = const Eip4527Codec().encodeHdKey(
            export,
          );
        },
      );
    }
  }

  /// Decodes and validates an EIP-4527 request without unlocking the key.
  Future<void> loadAirGapRequest(String payload) async {
    // Whatever was loaded before goes first: should this payload be refused,
    // its error must not sit above an older request that Sign would still
    // sign.
    _airGapRequestPayload = null;
    _airGapRequest = null;
    _airGapRequestPreview = null;
    _airGapMessagePreview = null;
    _airGapTypedDataPreview = null;
    _airGapRequestSignedBefore = null;
    _airGapResponsePayload = null;
    await _runGuarded(() async {
      final normalized = normalizeUr(payload);
      if (normalized.split('/').length != 2) {
        throw UrQrException(_messages.errorMultipartUrNeedsCamera);
      }
      final request = const Eip4527Codec().decodeSignRequest(normalized);
      // An EIP-191 message signature is the same on every chain, and typed
      // data names its chain in its own domain (checked below), so only a
      // transaction is held to the envelope's chain.
      final isMessage = request.dataType == EthSignDataType.rawBytes;
      final isTypedData = request.dataType == EthSignDataType.typedData;
      if (!isMessage &&
          !isTypedData &&
          request.chainId != 1 &&
          request.chainId != 11155111) {
        throw Eip4527Exception(
          _messages.errorUnsupportedChain(request.chainId),
        );
      }
      if (request.dataType == EthSignDataType.transaction &&
          request.chainId != 1) {
        throw Eip4527Exception(_messages.errorLegacyMainnetOnly);
      }
      final expectedAddress = _summary?.address?.toLowerCase();
      final requestAddress = request.addressHex?.toLowerCase();
      if (requestAddress != null && requestAddress != expectedAddress) {
        throw Eip4527Exception(
          _messages.errorRequestOtherAccount(requestAddress),
        );
      }
      if (requestAddress == null &&
          request.derivationPath.toPathString() != "M/44'/60'/0'/0/0") {
        throw Eip4527Exception(
          _messages.errorRequestUnknownPath(
            request.derivationPath.toPathString(),
          ),
        );
      }
      if (isMessage) {
        _airGapMessagePreview = Eip4527MessagePreview(request.signData);
      } else if (isTypedData) {
        _airGapTypedDataPreview = _airGapTypedDataPreviewOf(request);
      } else {
        _airGapRequestPreview = const Eip4527TransactionPreviewDecoder().decode(
          request,
        );
      }
      _airGapRequestPayload = normalized;
      _airGapRequest = request;
      _airGapRequestSignedBefore = await _airGapSignedBefore(request);
      _airGapResponsePayload = null;
    });
  }

  Future<void> scanAirGapRequestWithCamera() async {
    final payload = await _runQr(
      () => _qrScanner.scanUrWithCamera(
        title: 'MetaMask eth-sign-request',
        expectedType: Eip4527Codec.signRequestType,
      ),
    );
    if (payload != null) {
      await loadAirGapRequest(payload);
    }
  }

  Future<void> loadAirGapRequestFromFile() async {
    final payload = await _runQr(
      () => _qrScanner.loadUrFromFiles(
        expectedType: Eip4527Codec.signRequestType,
      ),
    );
    if (payload != null) {
      await loadAirGapRequest(payload);
    }
  }

  /// Signs the exact request that produced the visible preview. The online
  /// MetaMask instance remains responsible for assembly and broadcast.
  Future<void> signPendingAirGapRequest({
    String? pin,
    bool useBiometrics = false,
  }) async {
    final requestPayload = _airGapRequestPayload;
    final request = _airGapRequest;
    if (requestPayload == null || request == null) {
      await _runGuarded(() async {
        throw Eip4527Exception(_messages.errorScanRequestFirst);
      });
      return;
    }
    await _withFreshlyAuthorizedSigner(
      pin: pin,
      useBiometrics: useBiometrics,
      action: (signer) async {
        _airGapResponsePayload = await const Eip4527InboundCoordinator()
            .signRequestUr(
              requestUr: requestPayload,
              signer: signer,
              transactionService: _transactionService,
            );
        try {
          await _airGapSignedRequests.record(request, _now());
        } on Object {
          // The signature is made; losing the note only loses a later notice.
        }
      },
    );
  }

  /// The preview of an AirGap `typedData` request, or a coded failure for
  /// data that cannot be signed: unreadable, not hashable, or for a network
  /// the wallet does not know. MetaMask may leave the request envelope
  /// without a chain, so the domain's own `chainId` is what is checked.
  Eip712Preview _airGapTypedDataPreviewOf(EthSignRequest request) {
    final typedData = const Eip4527InboundCoordinator().decodeTypedData(
      request.signData,
    );
    // The digest that would be signed must exist before anything is shown.
    const Eip712Encoder().encode(typedData);
    final Eip712Preview preview;
    try {
      preview = Eip712Preview.parse(typedData);
    } on FormatException catch (error) {
      throw Eip4527SignException.coded(
        AppErrorCode.airgapTypedDataInvalid,
        <String, Object>{'detail': error.message},
      );
    }
    final chainId = preview.chainId;
    if (chainId != null && chainId != 1 && chainId != 11155111) {
      throw Eip4527Exception(_messages.errorUnsupportedChain(chainId));
    }
    return preview;
  }

  /// The log only informs: failing to read it never stands between the user
  /// and a request.
  Future<DateTime?> _airGapSignedBefore(EthSignRequest request) async {
    try {
      return await _airGapSignedRequests.signedAt(request);
    } on Object {
      return null;
    }
  }

  /// Clears the request/signature while keeping the reusable account QR.
  void clearAirGapRequest() {
    _airGapRequestPayload = null;
    _airGapRequest = null;
    _airGapRequestPreview = null;
    _airGapMessagePreview = null;
    _airGapTypedDataPreview = null;
    _airGapRequestSignedBefore = null;
    _airGapResponsePayload = null;
    _errorMessage = null;
    _notify();
  }

  /// Scans a QR with the camera; returns the decoded text or null. Surfaces a
  /// clear message via [errorMessage] on failure (paste stays as the fallback).
  Future<String?> scanQrWithCamera({String title = ''}) =>
      _runQr(() => _qrScanner.scanWithCamera(title: title));

  /// Loads a QR from a picked image file (works on every platform, incl.
  /// Windows); returns the decoded text or null.
  Future<String?> loadQrFromFile() => _runQr(_qrScanner.loadFromFile);

  Future<String?> _runQr(Future<String?> Function() action) async {
    try {
      final result = await action();
      _errorMessage = null;
      _notify();
      return result;
    } on QrScannerException catch (error) {
      _errorMessage = describeError(_messages, error);
      _notify();
      return null;
    } on UrQrException catch (error) {
      // Frames of another UR type, or a corrupt sequence, among the files.
      _errorMessage = describeError(_messages, error);
      _notify();
      return null;
    }
  }

  /// Drops the current error, e.g. once a confirmation sheet has shown it in
  /// its own result step.
  void clearError() {
    if (_errorMessage == null) return;
    _errorMessage = null;
    _notify();
  }

  int _inlineConfirmations = 0;

  /// True while a confirmation sheet draws the operation's progress itself;
  /// the root busy overlay and the card-PIN biometric offer then stay out of
  /// its way rather than stacking on top of it.
  bool get isInlineConfirmationActive => _inlineConfirmations > 0;

  void beginInlineConfirmation() {
    _inlineConfirmations++;
    _notify();
  }

  void endInlineConfirmation() {
    if (_inlineConfirmations == 0) return;
    _inlineConfirmations--;
    _notify();
  }

  /// Opens the Connections screen (from the unlocked dashboard).
  void openConnections() {
    _errorMessage = null;
    _stage = WalletFlowStage.connections;
    _notify();
  }

  /// Returns from the Connections screen to the unlocked dashboard.
  void closeConnections() {
    _errorMessage = null;
    _stage = WalletFlowStage.unlocked;
    _notify();
  }

  /// Puts the app behind the locked screen (lock-on-open, «Заблокировать
  /// снова»). Pending WalletConnect requests stay queued for after unlock.
  void lockWallet() {
    activeBackend.lock();
    _material = null;
    _pendingBiometricPin = null;
    _backgroundedAt = null;
    _stage = WalletFlowStage.locked;
    _notify();
  }

  static const String _lockOnOpenStorageKey = 'wallet.lock_on_open.v1';

  /// How long the app may sit in the background before lock-on-open asks
  /// again. A grace period rather than zero, because the file picker, the
  /// system biometric dialog and NFC hand-offs all background the app briefly
  /// in the middle of a task.
  static const Duration lockOnOpenGrace = Duration(minutes: 1);

  bool _lockOnOpen = false;
  DateTime? _backgroundedAt;

  /// Off by default: the dashboard is read-only and every key operation
  /// already asks for its own authorization. On, it is a privacy screen.
  bool get lockOnOpenEnabled => _lockOnOpen;

  Future<void> setLockOnOpen(bool enabled) async {
    await _runGuarded(() async {
      if (enabled) {
        await _store.write(_lockOnOpenStorageKey, '1');
      } else {
        await _store.delete(_lockOnOpenStorageKey);
      }
      _lockOnOpen = enabled;
    });
  }

  /// The app went to the background (paused or hidden).
  void appBackgrounded() {
    if (_stage == WalletFlowStage.unlocked ||
        _stage == WalletFlowStage.connections) {
      _backgroundedAt ??= _now();
    }
  }

  /// The app is in front again: lock when lock-on-open is on and it was away
  /// for at least [lockOnOpenGrace] — but never under an operation in flight.
  void appResumed() {
    final since = _backgroundedAt;
    _backgroundedAt = null;
    if (!_lockOnOpen || since == null || _summary == null) return;
    if (_busyMessage != null) return;
    if (_stage != WalletFlowStage.unlocked &&
        _stage != WalletFlowStage.connections) {
      return;
    }
    if (_now().difference(since) < lockOnOpenGrace) return;
    lockWallet();
  }

  /// Runs a long action behind a progress overlay: sets [busyMessage] (UI shows
  /// the overlay), runs it through [_runGuarded] (error handling + notify), then
  /// clears the overlay. Pairs with the off-isolate key derivation in the vault
  /// so the overlay actually animates instead of freezing.
  Future<void> cancelBusyOperation() async {
    final cancel = _busyCancelAction;
    if (cancel == null || _busyCancellationRequested) return;
    _busyCancellationRequested = true;
    _notify();
    try {
      await cancel();
    } catch (error) {
      _errorMessage = _messages.errorCancelNfcFailed('$error');
    } finally {
      _notify();
    }
  }

  Future<void> _runBusy(
    String message,
    Future<void> Function() action, {
    Future<void> Function()? onCancel,
    bool awaitingCard = false,
  }) async {
    _busyMessage = message;
    _busyCancelAction = onCancel;
    _busyCancellationRequested = false;
    _awaitingCard = awaitingCard;
    _notify();
    try {
      await _runGuarded(action);
    } finally {
      _busyMessage = null;
      _busyCancelAction = null;
      _busyCancellationRequested = false;
      _awaitingCard = false;
      _notify();
    }
  }

  Future<void> _runGuarded(Future<void> Function() action) async {
    try {
      await action();
      _errorMessage = null;
      _notify();
    } catch (error) {
      // Every failure must surface, not vanish — otherwise an action like
      // "approve request" looks like the button does nothing. Coded domain
      // failures read in the active language; anything unexpected keeps its
      // cause visible for diagnosis.
      _errorMessage = describeError(_messages, error);
      _notify();
    }
  }
}
