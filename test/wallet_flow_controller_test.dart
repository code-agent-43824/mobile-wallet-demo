import 'package:convert/convert.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mobile_wallet_demo/src/auth/biometric_auth.dart';
import 'package:mobile_wallet_demo/src/key_storage/bitcoin_key_store.dart';
import 'package:mobile_wallet_demo/src/key_storage/phone_secure_vault.dart';
import 'package:mobile_wallet_demo/src/key_storage/secure_key_value_store.dart';
import 'package:mobile_wallet_demo/src/phrase/phrase_keys.dart';
import 'package:mobile_wallet_demo/src/phrase/wallet_phrase.dart';
import 'package:mobile_wallet_demo/src/transactions/transaction_service.dart';
import 'package:mobile_wallet_demo/src/wallet_flow_screen.dart';
import 'package:mobile_wallet_demo/src/walletconnect/wallet_connect_service.dart';

import 'fixtures/phone_wallet_fixture.dart';

/// Drives the wallet state machine straight through [WalletFlowController],
/// without pumping a widget — the unit-test seam the orchestrator refactor
/// unlocked.
void main() {
  // Shrink PBKDF2 (and run it inline, not on a background isolate) so
  // create/unlock are instant in tests.
  setUp(() => PhoneSecureVault.debugIterationsOverride = 2);
  tearDown(() => PhoneSecureVault.debugIterationsOverride = null);

  WalletFlowController buildController({SecureKeyValueStore? store}) =>
      WalletFlowController(
        store: store ?? InMemorySecureKeyValueStore(),
        biometricAuthGateway: const SimulatedBiometricAuthGateway(),
      );

  test('fresh store lands on welcome after loadInitialState', () async {
    final controller = buildController();
    expect(controller.stage, WalletFlowStage.loading);

    await controller.loadInitialState();

    expect(controller.stage, WalletFlowStage.welcome);
    expect(controller.summary, isNull);
    controller.dispose();
  });

  test('create → a new phrase kept on the phone → biometric prompt → read-only '
      'dashboard (no unlock)', () async {
    final store = InMemorySecureKeyValueStore();
    final controller = buildController(store: store);
    await controller.loadInitialState();

    var notifications = 0;
    controller.addListener(() => notifications++);

    controller.goToCreateWallet();
    expect(controller.stage, WalletFlowStage.phraseCreate);
    expect(controller.phraseOnPhone, isTrue);

    final phrase = await WalletFlowController.generatePhrase();
    final analysis = WalletPhrase.analyze(phrase);
    expect(analysis.words, hasLength(24));
    expect(analysis.bip39, isTrue);
    expect(analysis.ton, TonPhraseKind.basic);

    final keys = await WalletFlowController.derivePhraseKeys(phrase, '');
    await controller.savePhraseOnPhone(
      phrase: phrase,
      passphrase: '',
      pin: '1234',
      keys: keys,
      tonScheme: TonKeyScheme.native,
    );
    expect(controller.stage, WalletFlowStage.biometricPrompt);
    expect(
      controller.summary!.address!.toLowerCase(),
      keys.ethereumAddress!.toLowerCase(),
    );
    // Bitcoin and TON open without being switched on.
    expect(
      await BitcoinKeyStore(
        store: store,
      ).read(walletAddress: controller.summary!.address!),
      isNotNull,
    );
    expect(
      (await controller.phoneTon.getAccount())?.publicKeyHex,
      hex.encode(keys.tonPublicKeys[TonKeyScheme.native]!),
    );

    // Onboarding now ends straight on the read-only dashboard — no separate
    // unlock step, and no key material is held.
    await controller.completeBiometricChoice(false);
    expect(controller.stage, WalletFlowStage.unlocked);
    expect(controller.material, isNull);

    expect(notifications, greaterThan(0));
    controller.dispose();
  });

  test('a TON-only phrase is kept on the phone without Ethereum or Bitcoin, '
      'and its PIN still unlocks', () async {
    final store = InMemorySecureKeyValueStore();
    final controller = buildController(store: store);
    await controller.loadInitialState();
    controller.goToImportWallet();

    final keys = await WalletFlowController.derivePhraseKeys(_tonOnly, '');
    expect(keys.ethereumAddress, isNull);
    await controller.savePhraseOnPhone(
      phrase: _tonOnly,
      passphrase: '',
      pin: '1234',
      keys: keys,
      tonScheme: TonKeyScheme.native,
    );
    expect(controller.stage, WalletFlowStage.biometricPrompt);
    expect(controller.summary!.address, isNull);
    expect(controller.hasEthereum, isFalse);
    expect(
      (await controller.phoneTon.getAccount())?.publicKeyHex,
      hex.encode(keys.tonPublicKeys[TonKeyScheme.native]!),
    );
    expect(await store.read(BitcoinKeyStore.storageKey), isNull);

    await controller.completeBiometricChoice(false);
    expect(controller.stage, WalletFlowStage.unlocked);

    controller.lockWallet();
    await controller.unlockWallet('0000');
    expect(controller.stage, WalletFlowStage.locked);
    expect(controller.errorMessage, isNotNull);
    await controller.unlockWallet('1234');
    expect(controller.stage, WalletFlowStage.unlocked);
    expect(controller.material, isNull);
    controller.dispose();
  });

  test('a wallet without Ethereum turns down an EVM dApp', () async {
    final service = FakeWalletConnectService();
    final controller = WalletFlowController(
      store: InMemorySecureKeyValueStore(),
      biometricAuthGateway: const SimulatedBiometricAuthGateway(),
      walletConnectService: service,
    );
    await controller.loadInitialState();
    controller.goToImportWallet();
    await controller.savePhraseOnPhone(
      phrase: _tonOnly,
      passphrase: '',
      pin: '1234',
      keys: await WalletFlowController.derivePhraseKeys(_tonOnly, ''),
      tonScheme: TonKeyScheme.native,
    );
    await controller.completeBiometricChoice(false);

    final proposal = service.simulateProposal(
      peer: const WalletConnectPeer(name: 'dApp', url: 'https://dapp.example'),
    );
    await pumpEventQueue();
    expect(controller.pendingProposal, isNull);
    expect(service.rejectedProposals, [
      (id: proposal.id, reason: DappErrorText.noEthereumAccount),
    ]);
    expect(controller.errorMessage, isNotNull);
    controller.dispose();
  });

  test(
    'a wrong PIN on a per-op sign surfaces an error and holds no key',
    () async {
      final service = FakeWalletConnectService();
      final controller = WalletFlowController(
        store: InMemorySecureKeyValueStore(),
        biometricAuthGateway: const SimulatedBiometricAuthGateway(),
        walletConnectService: service,
        transactionService: const LocalTransactionService(),
      );
      await controller.loadInitialState();
      controller.goToCreateWallet();
      await createPhoneWallet(controller);
      expect(controller.stage, WalletFlowStage.unlocked);

      final request = service.simulateRequest(
        topic: 'topic-1',
        method: 'personal_sign',
        chainId: 'eip155:1',
        params: <Object?>['0x48656c6c6f', controller.summary!.address],
      );
      await pumpEventQueue();
      expect(controller.pendingRequest, isNotNull);

      // Wrong PIN: the op fails, the request stays visible (cleared only on
      // success), the dashboard stays put, and no key material lingers.
      await controller.approvePendingRequest(pin: '9999');

      expect(controller.errorMessage, isNotNull);
      expect(controller.stage, WalletFlowStage.unlocked);
      expect(controller.pendingRequest, isNotNull);
      expect(controller.material, isNull);
      expect(service.respondedResults, isEmpty);

      // The correct PIN then signs and clears the request.
      await controller.approvePendingRequest(pin: '1234');
      expect(controller.errorMessage, isNull);
      expect(controller.pendingRequest, isNull);
      expect(controller.material, isNull);
      expect(service.respondedResults.single.id, request.id);

      controller.dispose();
      await service.dispose();
    },
  );
}

// A TON phrase that is not BIP-39 (also in phrase_keys_test.dart).
const _tonOnly =
    'skate achieve plate stereo noise scrub aspect online winter figure beef '
    'prison crunch release expire senior record twenty federal turn bone junk '
    'kick gun';
