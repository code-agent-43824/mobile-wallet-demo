import 'dart:async';
import 'dart:io';

// Flutter 3.50 deprecates the library in favour of package:material_ui;
// see docs/PLAN.md for the migration.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';

import '../l10n/app_localizations.dart';
import 'app_locale.dart';
import 'app_version.dart';
import 'auth/biometric_auth.dart';
import 'blockchain/blockchain_provider.dart';
import 'design/app_theme.dart';
import 'key_storage/secure_key_value_store.dart';
import 'key_storage/custody_backend.dart';
import 'key_storage/rutoken_method_channel_adapter.dart';
import 'qr/camera_qr_scanner.dart';
import 'qr/file_qr_scanner.dart';
import 'qr/qr_scanner.dart';
import 'ton/ton_center_client.dart';
import 'bitcoin/bitcoin_explorer_client.dart';
import 'bitcoin/bitcoin_wallet_reader.dart';
import 'transactions/transaction_service.dart';
import 'transactions/hardened_transaction_service.dart';
import 'wallet_flow_screen.dart';
import 'walletconnect/reown_wallet_connect_service.dart';
import 'walletconnect/wallet_connect_preflight.dart';
import 'walletconnect/wallet_connect_service.dart';
import 'walletconnect/wc_config.dart';
import 'widgets/version_banner.dart';

/// The production [WalletConnectService]: the real reown impl on mobile when a
/// `WC_PROJECT_ID` is configured (reown is Android/iOS only), otherwise the
/// inert [UnavailableWalletConnectService]. Tests inject [FakeWalletConnectService].
WalletConnectService _defaultWalletConnectService() {
  if (isWalletConnectConfigured && (Platform.isAndroid || Platform.isIOS)) {
    return ReownWalletConnectService();
  }
  return const UnavailableWalletConnectService();
}

/// Global navigator key installed on the app's `MaterialApp`, so the
/// [CameraQrScanner] can push the camera-scanner route without a `BuildContext`
/// (the `QrScanner` seam is UI-agnostic). There is one app `Navigator`, so one
/// key for the app's lifetime is correct.
final GlobalKey<NavigatorState> _appNavigatorKey = GlobalKey<NavigatorState>();

/// The production [QrScanner]: live camera + file load on Android/iOS (via
/// [CameraQrScanner]), file load only on the desktop builds. Tests inject [FakeQrScanner].
QrScanner _defaultQrScanner() {
  if (Platform.isAndroid || Platform.isIOS) {
    return CameraQrScanner(navigatorKey: _appNavigatorKey);
  }
  return FileQrScanner();
}

class MobileWalletDemoApp extends StatefulWidget {
  const MobileWalletDemoApp({
    super.key,
    SecureKeyValueStore? store,
    BlockchainProvider? blockchainProvider,
    TransactionService? transactionService,
    TransactionBroadcaster? transactionBroadcaster,
    NonceProvider? nonceProvider,
    JsonRpcTransport? trackingTransport,
    BiometricAuthGateway? biometricAuthGateway,
    WalletConnectService? walletConnectService,
    WalletConnectTransactionPreflight? walletConnectPreflight,
    QrScanner? qrScanner,
    RutokenNativeAdapter? rutokenNativeAdapter,
    TonCenterClient? tonClient,
    BitcoinExplorerClient? bitcoinClient,
    BitcoinWalletReader? bitcoinReader,
    Locale? locale,
  }) : _store = store,
       _locale = locale,
       _blockchainProvider = blockchainProvider,
       _transactionService = transactionService,
       _transactionBroadcaster = transactionBroadcaster,
       _nonceProvider = nonceProvider,
       _trackingTransport = trackingTransport,
       _biometricAuthGateway = biometricAuthGateway,
       _walletConnectService = walletConnectService,
       _walletConnectPreflight = walletConnectPreflight,
       _qrScanner = qrScanner,
       _rutokenNativeAdapter = rutokenNativeAdapter,
       _tonClient = tonClient,
       _bitcoinClient = bitcoinClient,
       _bitcoinReader = bitcoinReader;

  final SecureKeyValueStore? _store;
  final BlockchainProvider? _blockchainProvider;
  final TransactionService? _transactionService;
  final TransactionBroadcaster? _transactionBroadcaster;
  final NonceProvider? _nonceProvider;
  final JsonRpcTransport? _trackingTransport;
  final BiometricAuthGateway? _biometricAuthGateway;
  final WalletConnectService? _walletConnectService;
  final WalletConnectTransactionPreflight? _walletConnectPreflight;
  final QrScanner? _qrScanner;
  final RutokenNativeAdapter? _rutokenNativeAdapter;
  final TonCenterClient? _tonClient;
  final BitcoinExplorerClient? _bitcoinClient;
  final BitcoinWalletReader? _bitcoinReader;

  /// Pins the UI language regardless of the stored choice or the system
  /// locale. Widget tests set this so copy assertions stay deterministic; the
  /// product leaves it null and honours the user's pick in Настройки.
  final Locale? _locale;

  @override
  State<MobileWalletDemoApp> createState() => _MobileWalletDemoAppState();
}

class _MobileWalletDemoAppState extends State<MobileWalletDemoApp> {
  /// Built once rather than per build: a locale change rebuilds this widget,
  /// and re-creating the store or the RPC transport there would churn live
  /// collaborators for a purely presentational change.
  late final SecureKeyValueStore _store;
  late final JsonRpcTransport _rpcTransport;
  late final BlockchainProvider _blockchainProvider;
  late final TransactionService _transactionService;
  late final TransactionBroadcaster _transactionBroadcaster;
  late final NonceProvider _nonceProvider;
  late final BiometricAuthGateway _biometricAuthGateway;
  late final WalletConnectService _walletConnectService;
  late final WalletConnectTransactionPreflight _walletConnectPreflight;
  late final QrScanner _qrScanner;
  late final RutokenNativeAdapter? _rutokenNativeAdapter;

  /// The user's explicit language choice; null means "follow the system".
  Locale? _selectedLocale;

  @override
  void initState() {
    super.initState();
    _store = widget._store ?? FlutterSecureKeyValueStore();
    _rpcTransport = widget._trackingTransport ?? HttpJsonRpcTransport();
    _blockchainProvider =
        widget._blockchainProvider ??
        PublicRpcBlockchainProvider(cacheStore: _store);
    _transactionService =
        widget._transactionService ??
        const HardenedTransactionServiceImplementation();
    _transactionBroadcaster =
        widget._transactionBroadcaster ?? PublicRpcTransactionBroadcaster();
    _nonceProvider = widget._nonceProvider ?? PublicRpcNonceProvider();
    _biometricAuthGateway =
        widget._biometricAuthGateway ?? defaultBiometricAuthGateway();
    _walletConnectService =
        widget._walletConnectService ?? _defaultWalletConnectService();
    _walletConnectPreflight =
        widget._walletConnectPreflight ??
        PublicRpcWalletConnectTransactionPreflight(rpcTransport: _rpcTransport);
    _qrScanner = widget._qrScanner ?? _defaultQrScanner();
    _rutokenNativeAdapter =
        widget._rutokenNativeAdapter ??
        (isRutokenSupportedOnThisDevice
            ? MethodChannelRutokenNativeAdapter()
            : null);
    unawaited(_restoreLocale());
  }

  /// Applies the persisted choice once it is read. The first frame renders in
  /// the system/default language; switching after that is a normal rebuild.
  Future<void> _restoreLocale() async {
    final stored = await readStoredLocale(_store);
    if (!mounted || stored == null) {
      return;
    }
    setState(() => _selectedLocale = stored);
  }

  Future<void> _handleLocaleChanged(Locale? locale) async {
    setState(() => _selectedLocale = locale);
    await writeStoredLocale(_store, locale);
  }

  @override
  Widget build(BuildContext context) {
    return AppLocaleScope(
      locale: widget._locale ?? _selectedLocale,
      onLocaleChanged: (locale) => unawaited(_handleLocaleChanged(locale)),
      child: MaterialApp(
        onGenerateTitle: (context) => AppLocalizations.of(context).appTitle,
        debugShowCheckedModeBanner: false,
        navigatorKey: _appNavigatorKey,
        // Follows the system's light or dark setting. The light palette is
        // derived from Nocturne's dark one (owner decision, JOURNAL
        // 2026-11-25).
        theme: buildNocturneTheme(brightness: Brightness.light),
        darkTheme: buildNocturneTheme(brightness: Brightness.dark),
        themeMode: ThemeMode.system,
        // A test pin wins, then the user's choice in Настройки; null hands the
        // decision to the system locale and the resolution callback below.
        locale: widget._locale ?? _selectedLocale,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        // Russian is the product's primary language: an unsupported system
        // locale falls back to it rather than to the ARB template (English).
        localeResolutionCallback: (locale, supported) {
          if (locale != null) {
            for (final candidate in supported) {
              if (candidate.languageCode == locale.languageCode) {
                return candidate;
              }
            }
          }
          return const Locale('ru');
        },
        builder: (context, child) {
          // The build strip takes real layout space above the app instead of
          // floating over it, and absorbs the status-bar inset for the content.
          return Column(
            children: [
              const VersionBanner(label: appVersionLabel),
              Expanded(
                child: MediaQuery.removePadding(
                  context: context,
                  removeTop: true,
                  child: child ?? const SizedBox.shrink(),
                ),
              ),
            ],
          );
        },
        home: WalletFlowScreen(
          store: _store,
          blockchainProvider: _blockchainProvider,
          transactionService: _transactionService,
          transactionBroadcaster: _transactionBroadcaster,
          nonceProvider: _nonceProvider,
          trackingTransport: _rpcTransport,
          biometricAuthGateway: _biometricAuthGateway,
          walletConnectService: _walletConnectService,
          walletConnectPreflight: _walletConnectPreflight,
          qrScanner: _qrScanner,
          rutokenNativeAdapter: _rutokenNativeAdapter,
          tonClient: widget._tonClient,
          bitcoinClient: widget._bitcoinClient,
          bitcoinReader: widget._bitcoinReader,
        ),
      ),
    );
  }
}
