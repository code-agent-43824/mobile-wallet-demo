import 'dart:async';

import 'package:flutter/foundation.dart';

import '../errors/app_error.dart';
import '../key_storage/phone_ton_vault.dart';
import '../key_storage/rutoken_ton_vault.dart';
import '../transactions/transaction_service.dart';
import 'ton_account.dart';
import 'ton_assets.dart';
import 'ton_network.dart';
import 'ton_network_preference.dart';
import 'ton_requests.dart';
import 'ton_transfer_service.dart';

enum TonSetupMethod {
  phoneCreate,
  phoneImport,
  cardCreate,
  cardImport,
  cardGenerate,
  cardAdopt;

  bool get usesCard => this != phoneCreate && this != phoneImport;
  bool get createsPhrase => this == phoneCreate || this == cardCreate;
  bool get usesPhrase =>
      createsPhrase || this == phoneImport || this == cardImport;
}

class TonWalletSelection {
  const TonWalletSelection.phone(this.account) : card = null;
  TonWalletSelection.card(RutokenTonProfile profile)
    : card = profile,
      account = profile.key.account;

  final TonAccount account;
  final RutokenTonProfile? card;
}

class TonWalletController extends ChangeNotifier {
  TonWalletController({
    required PhoneTonVault phone,
    required RutokenTonVault? card,
    required TonTransferService transfers,
    required TonNetworkPreference networkPreference,
  }) : _phone = phone,
       _card = card,
       _transfers = transfers,
       _networkPreference = networkPreference;

  final PhoneTonVault _phone;
  final RutokenTonVault? _card;
  final TonTransferService _transfers;
  final TonNetworkPreference _networkPreference;

  TonWalletSelection? phone;
  List<TonWalletSelection> cards = const [];
  TonWalletSelection? selection;
  TonNetwork _network = TonNetworkPreference.defaultNetwork;
  TonNetwork get network => _network;
  TonSnapshot? snapshot;
  TonJettonSnapshot? jettons;
  Object? error;
  bool loading = true;
  bool networkPreferenceUnavailable = false;
  bool refreshing = false;
  bool awaitingTransfer = false;
  bool biometricsAvailable = false;
  bool biometricsEnabled = false;
  bool _disposed = false;
  bool _authorizing = false;
  int _refreshId = 0;

  bool get cardAvailable => _card != null;

  TonAccount accountFor(TonWalletSelection wallet) =>
      wallet.account.onNetwork(network);

  Future<void> load() async {
    try {
      _network = await _networkPreference.read();
    } catch (_) {
      networkPreferenceUnavailable = true;
    }
    // A failure in one vault must still let the other wallet open.
    try {
      final account = await _phone.getAccount();
      if (account != null) phone = TonWalletSelection.phone(account);
    } catch (failure) {
      error = failure;
    }
    try {
      cards = (await _card?.profiles() ?? [])
          .map(TonWalletSelection.card)
          .toList();
    } catch (failure) {
      error = failure;
    }
    loading = false;
    selection = phone ?? cards.firstOrNull;
    _changed();
    await _loadBiometrics();
    await refresh();
  }

  /// Deletes the phone wallet: its encrypted phrase, biometric key, cached
  /// reads and pending transfers. A registered card, if any, takes its place.
  Future<void> deletePhone() async {
    final wallet = phone;
    if (_disposed || wallet == null) return;
    await _phone.delete();
    await _transfers.forget(wallet.account);
    phone = null;
    biometricsEnabled = false;
    selection = cards.firstOrNull;
    _reloadSelection();
  }

  void select(TonWalletSelection wallet) {
    if (identical(selection, wallet)) return;
    selection = wallet;
    _reloadSelection();
  }

  Future<void> selectNetwork(TonNetwork selected) async {
    if (_disposed || loading || network == selected) return;
    loading = true;
    _changed();
    try {
      await _networkPreference.save(selected);
    } catch (_) {
      loading = false;
      networkPreferenceUnavailable = true;
      _changed();
      return;
    }
    if (_disposed) return;
    loading = false;
    networkPreferenceUnavailable = false;
    _network = selected;
    _reloadSelection();
  }

  void _reloadSelection() {
    _refreshId++;
    snapshot = null;
    jettons = null;
    error = null;
    refreshing = false;
    awaitingTransfer = false;
    _changed();
    unawaited(refresh());
  }

  Future<void> refresh() async {
    final selected = selection;
    if (_disposed || selected == null) return;
    final requestId = ++_refreshId;
    refreshing = true;
    error = null;
    _changed();
    try {
      final account = accountFor(selected);
      await Future.wait([
        _refreshNative(account, requestId),
        _refreshJettons(account, requestId),
      ]);
    } finally {
      if (requestId == _refreshId) {
        refreshing = false;
        _changed();
      }
    }
  }

  Future<void> _refreshNative(TonAccount account, int requestId) async {
    try {
      if (snapshot == null) {
        final cached = await _transfers.cached(account);
        if (_disposed || requestId != _refreshId) return;
        if (cached != null) {
          snapshot = cached;
          _changed();
        }
      }
      final fresh = await _transfers.load(account);
      if (requestId == _refreshId) {
        snapshot = fresh;
        if (!fresh.fromCache) {
          awaitingTransfer = fresh.lastSubmission == TonTransferStatus.pending;
        }
        _changed();
      }
    } catch (failure) {
      if (requestId == _refreshId) {
        error = failure;
        snapshot = snapshot?.asCached();
        _changed();
      }
    }
  }

  Future<void> _refreshJettons(TonAccount account, int requestId) async {
    if (jettons == null) {
      final cached = await _transfers.cachedJettons(account);
      if (_disposed || requestId != _refreshId) return;
      if (cached != null) {
        jettons = cached;
        _changed();
      }
    }
    final fresh = await _transfers.loadJettons(account);
    if (requestId == _refreshId) {
      jettons = fresh ?? jettons?.asCached();
      _changed();
    }
  }

  Future<void> setup({
    required TonSetupMethod method,
    required String phrase,
    required String pin,
    String? expectedAddress,
  }) async {
    if (method.usesCard) {
      final vault = _card!;
      final created = switch (method) {
        TonSetupMethod.cardGenerate => await vault.generateOnCard(pin: pin),
        TonSetupMethod.cardAdopt => await vault.adopt(pin: pin),
        _ => await vault.importMnemonic(
          mnemonic: phrase,
          pin: pin,
          expectedAddress: expectedAddress,
          network: network,
        ),
      };
      final wallet = TonWalletSelection.card(created);
      cards = [
        ...cards.where((candidate) => candidate.card!.serial != created.serial),
        wallet,
      ];
      select(wallet);
    } else {
      final account = await _phone.importMnemonic(
        mnemonic: phrase,
        pin: pin,
        expectedAddress: expectedAddress,
        network: network,
      );
      final wallet = TonWalletSelection.phone(account);
      phone = wallet;
      select(wallet);
      await _loadBiometrics();
    }
  }

  Future<TonTransferQuote> prepare(
    TonWalletSelection wallet,
    String recipient,
    String amount, {
    TonJetton? jetton,
  }) => _transfers.prepare(
    account: accountFor(wallet),
    recipient: recipient,
    amount: amount,
    jetton: jetton,
  );

  Future<bool> submit(
    TonWalletSelection wallet,
    TonTransferQuote quote, {
    String? pin,
    void Function(bool waiting)? onCardPrompt,
  }) async {
    _checkSelection(wallet, quote.account);
    final accepted = await _transfers.submit(
      quote,
      signerFor(wallet, quote.account, pin: pin, onCardPrompt: onCardPrompt),
    );
    if (identical(wallet, selection) && quote.account.network == network) {
      awaitingTransfer = true;
      unawaited(refresh());
    }
    return accepted;
  }

  Future<TonDappTransferQuote> prepareDapp(TonTransactionRequest request) {
    _checkSelection(selection, request.account);
    return _transfers.prepareDapp(request);
  }

  Future<String> submitDapp(
    TonDappTransferQuote quote,
    TonHashSigner authorize,
  ) async {
    final wallet = selection;
    _checkSelection(wallet, quote.request.account);
    final boc = await _transfers.submitDapp(quote, authorize);
    if (identical(selection, wallet) &&
        quote.request.account.network == network) {
      unawaited(refresh());
    }
    return boc;
  }

  TonHashSigner signerFor(
    TonWalletSelection wallet,
    TonAccount account, {
    String? pin,
    void Function(bool waiting)? onCardPrompt,
  }) => (hash) async {
    _checkSelection(wallet, account);
    if (_authorizing) {
      throw const TransactionFailure.coded(AppErrorCode.tonTransferPending);
    }
    _authorizing = true;
    final card = wallet.card;
    try {
      final Uint8List signature;
      if (card == null) {
        signature = await _phone.sign(account: account, hash: hash, pin: pin);
      } else {
        if (pin == null) {
          throw const TransactionFailure.coded(AppErrorCode.cardPinEmpty);
        }
        onCardPrompt?.call(true);
        try {
          signature = await _card!.sign(profile: card, pin: pin, hash: hash);
        } finally {
          onCardPrompt?.call(false);
        }
      }
      _checkSelection(wallet, account);
      return signature;
    } finally {
      _authorizing = false;
    }
  };

  void _checkSelection(TonWalletSelection? wallet, TonAccount account) {
    if (_disposed ||
        wallet == null ||
        !identical(wallet, selection) ||
        wallet.account.publicKeyHex != account.publicKeyHex ||
        account.network != network) {
      throw wrongTonAccount;
    }
  }

  Future<void> setBiometrics({
    required bool enabled,
    required String pin,
  }) async {
    await _phone.setBiometricUnlockEnabled(enabled: enabled, pin: pin);
    await _loadBiometrics();
  }

  Future<void> _loadBiometrics() async {
    if (phone == null) return;
    try {
      biometricsAvailable = await _phone.isBiometricUnlockAvailable();
      biometricsEnabled = await _phone.isBiometricUnlockEnabled();
      _changed();
    } catch (failure) {
      error = failure;
      _changed();
    }
  }

  Future<void> cancelCardOperation() async {
    await _card?.cancelPendingOperation();
  }

  void _changed() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    unawaited(cancelCardOperation());
    super.dispose();
  }
}
