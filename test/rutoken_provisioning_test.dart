import 'dart:convert';
import 'dart:typed_data';

import 'package:bip32/bip32.dart' as bip32;
import 'package:bip39/bip39.dart' as bip39;
import 'package:convert/convert.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mobile_wallet_demo/src/auth/biometric_auth.dart';
import 'package:mobile_wallet_demo/src/auth/wallet_operation_auth.dart';
import 'package:mobile_wallet_demo/src/blockchain/blockchain_provider.dart';
import 'package:mobile_wallet_demo/src/bitcoin/bitcoin_hd.dart';
import 'package:mobile_wallet_demo/src/bitcoin/bitcoin_network.dart';
import 'package:mobile_wallet_demo/src/blockchain/network_config.dart';
import 'package:mobile_wallet_demo/src/errors/app_error.dart';
import 'package:mobile_wallet_demo/src/key_storage/bitcoin_key_store.dart';
import 'package:mobile_wallet_demo/src/key_storage/custody_backend.dart';
import 'package:mobile_wallet_demo/src/key_storage/key_storage_backend.dart';
import 'package:mobile_wallet_demo/src/key_storage/phone_secure_vault.dart';
import 'package:mobile_wallet_demo/src/key_storage/public_wallet_records.dart';
import 'package:mobile_wallet_demo/src/key_storage/rutoken_biometric_pin_store.dart';
import 'package:mobile_wallet_demo/src/key_storage/rutoken_method_channel_adapter.dart';
import 'package:mobile_wallet_demo/src/key_storage/rutoken_provisioning.dart';
import 'package:mobile_wallet_demo/src/key_storage/rutoken_ton_vault.dart';
import 'package:mobile_wallet_demo/src/key_storage/secure_key_value_store.dart';
import 'package:mobile_wallet_demo/src/phrase/phrase_discovery.dart';
import 'package:mobile_wallet_demo/src/phrase/phrase_keys.dart';
import 'package:mobile_wallet_demo/src/ton/ton_account.dart';
import 'package:mobile_wallet_demo/src/ton/ton_network.dart';
import 'package:mobile_wallet_demo/src/ton/ton_wallet_versions.dart';
import 'package:mobile_wallet_demo/src/transactions/hardened_transaction_service.dart';
import 'package:mobile_wallet_demo/src/transactions/transaction_service.dart';
import 'package:mobile_wallet_demo/src/transactions/transaction_tracker.dart';
import 'package:mobile_wallet_demo/src/wallet_flow_screen.dart';
import 'package:mobile_wallet_demo/src/walletconnect/wallet_connect_service.dart';
import 'package:web3dart/web3dart.dart'
    show EthPrivateKey, bytesToHex, publicKeyToAddress, sign;

import 'fixtures/phone_wallet_fixture.dart';

const _mnemonic =
    'abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon about';
const _expectedMasterPrivateKey =
    'cbedc75b0d6412c85c79bc13875112ef912fd1e756631b5a00330866f22ff184';
const _expectedMasterChainCode =
    'a3fa8c983223306de0f0f65e74ebb1e98aba751633bf91d5fb56529aa5c132c1';

void main() {
  test(
    'imports the BIP39 vector, persists only public metadata, and closes',
    () async {
      final store = _RecordingStore();
      final adapter = _ProvisioningAdapter();
      final service = RutokenProvisioningService(
        adapter: adapter,
        store: store,
      );

      final result = await service.provision(
        mnemonic: _mnemonic,
        passphrase: 'TREZOR',
        pin: '12345678',
      );

      expect(bytesToHex(adapter.masterCopy!), _expectedMasterPrivateKey);
      expect(bytesToHex(adapter.chainCodeCopy!), _expectedMasterChainCode);
      expect(adapter.openCount, 1);
      expect(adapter.closeCount, 1);
      expect(adapter.masterReference, everyElement(0));
      expect(adapter.chainCodeReference, everyElement(0));
      expect(result.account.address, hasLength(42));

      final publicAccount = await service.loadPublicAccount();
      expect(publicAccount?.account.address, result.account.address);
      expect(publicAccount?.accountPath, "m/44'/60'/0'");
      expect(publicAccount?.compressedPublicKey, hasLength(33));
      expect(publicAccount?.chainCode, hasLength(32));

      final persisted = store.values.values.join();
      expect(persisted, isNot(contains('abandon')));
      expect(persisted, isNot(contains('TREZOR')));
      expect(persisted, isNot(contains(_expectedMasterPrivateKey)));
      expect(persisted, contains('"state":"active"'));
    },
  );

  test('normalizes equivalent Unicode passphrases with BIP39 NFKD', () async {
    final composed = _ProvisioningAdapter();
    final decomposed = _ProvisioningAdapter();

    await RutokenProvisioningService(
      adapter: composed,
      store: _RecordingStore(),
    ).provision(mnemonic: _mnemonic, passphrase: 'caf\u00e9', pin: '1234');
    await RutokenProvisioningService(
      adapter: decomposed,
      store: _RecordingStore(),
    ).provision(mnemonic: _mnemonic, passphrase: 'cafe\u0301', pin: '1234');

    expect(composed.masterCopy, decomposed.masterCopy);
    expect(composed.chainCodeCopy, decomposed.chainCodeCopy);
  });

  test(
    'rejects invalid mnemonic before NFC and keeps no active metadata',
    () async {
      final adapter = _ProvisioningAdapter();
      final service = RutokenProvisioningService(
        adapter: adapter,
        store: _RecordingStore(),
      );

      await expectLater(
        service.provision(
          mnemonic: 'abandon abandon abandon',
          passphrase: '',
          pin: '1234',
        ),
        throwsA(isA<RutokenNativeException>()),
      );
      expect(adapter.openCount, 0);
      expect(await service.loadPublicAccount(), isNull);
    },
  );

  test(
    'keeps failed provisioning metadata non-active and closes session',
    () async {
      final adapter = _ProvisioningAdapter(failImport: true);
      final service = RutokenProvisioningService(
        adapter: adapter,
        store: _RecordingStore(),
      );

      await expectLater(
        service.provision(mnemonic: _mnemonic, passphrase: '', pin: '1234'),
        throwsA(isA<StateError>()),
      );
      expect(adapter.closeCount, 1);
      expect(await service.loadPublicAccount(), isNull);
    },
  );

  test(
    'keeps verified public metadata if teardown reports after import',
    () async {
      final adapter = _ProvisioningAdapter(failClose: true);
      final service = RutokenProvisioningService(
        adapter: adapter,
        store: _RecordingStore(),
      );

      await expectLater(
        service.provision(mnemonic: _mnemonic, passphrase: '', pin: '1234'),
        throwsA(isA<StateError>()),
      );
      expect(adapter.closeCount, 1);
      expect(await service.loadPublicAccount(), isNotNull);
    },
  );

  test("writes the phrase's TON key before the master key and keeps the "
      'public halves of TON and Bitcoin', () async {
    final store = InMemorySecureKeyValueStore();
    final adapter = _TonProvisioningAdapter();
    final result = await RutokenProvisioningService(
      adapter: adapter,
      store: store,
    ).provision(mnemonic: phoneTestPhrase, passphrase: '', pin: '1234');

    expect(adapter.calls, ['importTonKey', 'importWallet']);
    expect(hex.encode(adapter.tonPublicKey!), phoneTonPublicKey);
    expect(adapter.tonSeed, everyElement(0));
    expect(adapter.closeCount, 1);

    final ton = (await RutokenTonVault(
      adapter: adapter,
      store: store,
    ).profiles()).single;
    expect(adapter.requiredEmptyMasterSlot, isTrue);
    expect(ton.serial, 'SERIAL-A');
    expect(ton.key.account.publicKeyHex, phoneTonPublicKey);

    final root = bip32.BIP32.fromSeed(bip39.mnemonicToSeed(phoneTestPhrase));
    final bitcoin = await BitcoinKeyStore(
      store: store,
    ).read(walletAddress: result.account.address);
    expect(
      bitcoin?.accounts.map((account) => account.toJson()),
      BitcoinAccountKey.allFromRoot(root).map((account) => account.toJson()),
    );

    final records = [
      for (final key in [
        BitcoinKeyStore.storageKey,
        RutokenTonVault.storageKey,
        'rutoken.public_account.v1',
      ])
        await store.read(key),
    ].join();
    expect(records, isNot(contains(phoneTestPhrase.split(' ').first)));
  });

  for (final stop in [
    BitcoinKeyStore.storageKey,
    RutokenTonVault.storageKey,
    PublicWalletRecords.profiles,
    PublicWalletRecords.journal,
  ]) {
    test('resumes verified registration after interruption at $stop', () async {
      final store = _InterruptedStore(stop);
      final adapter = _TonProvisioningAdapter();
      final service = RutokenProvisioningService(
        adapter: adapter,
        store: store,
      );
      await expectLater(
        service.provision(
          mnemonic: phoneTestPhrase,
          passphrase: '',
          pin: '1234',
        ),
        throwsStateError,
      );
      final journal = store.values[PublicWalletRecords.journal]!;
      expect(journal, isNot(contains(phoneTestPhrase)));
      expect(journal, isNot(contains(hex.encode(adapter.masterCopy!))));
      final before = jsonDecode(store.values[PublicWalletRecords.profiles]!);
      if (stop != PublicWalletRecords.journal) {
        expect(before['selectedId'], isNull);
        expect(before['profiles'].single['state'], 'pending');
      }
      final reopened = InMemorySecureKeyValueStore();
      for (final entry in store.values.entries) {
        await reopened.write(entry.key, entry.value);
      }
      final ton = RutokenTonVault(adapter: adapter, store: reopened);
      // A different screen may access these records first at startup.
      expect(
        (await ton.profiles()).single.key.account.publicKeyHex,
        phoneTonPublicKey,
      );
      final connected = RutokenProvisioningService(
        adapter: adapter,
        store: reopened,
      );
      final wallet = (await connected.loadSelectedProfile())!;
      expect(wallet.serial, 'SERIAL-A');
      expect(
        await BitcoinKeyStore(store: reopened).read(walletAddress: wallet.id),
        isNotNull,
      );
      expect(await reopened.read(PublicWalletRecords.journal), isNull);
      expect(adapter.importCount, 1);
      expect(adapter.openCount, 1);
    });
  }

  test(
    'a stale commit cannot replace later records or publish a partial wallet',
    () async {
      final store = _InterruptedStore(BitcoinKeyStore.storageKey);
      final adapter = _TonProvisioningAdapter();
      final service = RutokenProvisioningService(
        adapter: adapter,
        store: store,
      );
      await expectLater(
        service.provision(
          mnemonic: phoneTestPhrase,
          passphrase: '',
          pin: '1234',
        ),
        throwsStateError,
      );
      store.values[RutokenTonVault.storageKey] = '[]';
      final snapshot = Map.of(store.values);
      await expectLater(service.loadProfiles(), throwsA(isA<VaultFailure>()));
      expect(store.values, snapshot);
      store.values[PublicWalletRecords.journal] = '{broken';
      await expectLater(service.loadProfiles(), throwsA(isA<VaultFailure>()));
      expect(store.values[BitcoinKeyStore.storageKey], isNull);
    },
  );

  test(
    'refuses corrupt Bitcoin data before writing anything to the card',
    () async {
      final store = _RecordingStore();
      store.values[BitcoinKeyStore.storageKey] = 'broken';
      final adapter = _TonProvisioningAdapter();
      await expectLater(
        RutokenProvisioningService(
          adapter: adapter,
          store: store,
        ).provision(mnemonic: phoneTestPhrase, passphrase: '', pin: '1234'),
        throwsA(isA<VaultFailure>()),
      );
      expect(adapter.openCount, 0);
      expect(store.values, {BitcoinKeyStore.storageKey: 'broken'});
    },
  );

  test('writes the TON key of the scheme the user chose', () async {
    final adapter = _TonProvisioningAdapter();
    final store = InMemorySecureKeyValueStore();
    await RutokenProvisioningService(adapter: adapter, store: store).provision(
      mnemonic: phoneTestPhrase,
      passphrase: '',
      pin: '1234',
      tonScheme: TonKeyScheme.slip10,
    );
    expect(hex.encode(adapter.tonPublicKey!), phoneTonSlip10PublicKey);
  });

  test('saving a found phrase on a card keeps what the search found under '
      'the card address', () async {
    final store = InMemorySecureKeyValueStore();
    final adapter = _TonProvisioningAdapter();
    final controller = WalletFlowController(
      store: store,
      biometricAuthGateway: const SimulatedBiometricAuthGateway(),
      rutokenNativeAdapter: adapter,
    );
    addTearDown(controller.dispose);
    await controller.loadInitialState();
    final keys = PhraseKeys.deriveSync(phoneTestPhrase);
    final legacy = keys.bitcoinAccount(
      BitcoinPurpose.bip44,
      BitcoinChain.testnet4,
    )!;
    await controller.savePhraseOnCard(
      phrase: phoneTestPhrase,
      passphrase: '',
      pin: '1234',
      keys: keys,
      tonScheme: TonKeyScheme.slip10,
      discovery: PhraseDiscovery(
        keys: keys,
        bitcoinChain: BitcoinChain.testnet4,
        tonNetwork: TonNetwork.testnet,
        bitcoin: [
          BitcoinAccountDiscovery(
            account: legacy,
            used: [
              DiscoveredBitcoinAddress(
                change: false,
                index: 0,
                address: 'n1',
                confirmed: BigInt.one,
                pending: BigInt.zero,
              ),
            ],
            nextReceiveIndex: 1,
            nextChangeIndex: 0,
          ),
        ],
        ton: [
          TonWalletDiscovery(
            wallet: keys.tonWallets.singleWhere(
              (wallet) =>
                  wallet.scheme == TonKeyScheme.slip10 &&
                  wallet.version == TonWalletVersion.v3r2,
            ),
            status: 'active',
            balance: BigInt.one,
            hasJettons: false,
          ),
        ],
      ),
    );

    final address = controller.summary!.address!;
    expect(address, keys.ethereumAddress!.toLowerCase());
    expect(hex.encode(adapter.tonPublicKey!), phoneTonSlip10PublicKey);
    final bitcoin = (await BitcoinKeyStore(
      store: store,
    ).read(walletAddress: address))!;
    expect(bitcoin.legacyUsed, {BitcoinChain.testnet4: true});
    expect(
      await TonWalletVersionStore(
        store,
      ).read(TonNetwork.testnet, phoneTonSlip10PublicKey),
      {TonWalletVersion.v3r2},
    );
  });

  test('a TON-only phrase writes only its TON key to the card', () async {
    final store = InMemorySecureKeyValueStore();
    final adapter = _TonProvisioningAdapter();
    final service = RutokenProvisioningService(adapter: adapter, store: store);
    final keys = PhraseKeys.deriveSync(_tonOnly);

    // A BIP-39 phrase is not a TON-only one: refused before the tap.
    await expectLater(
      service.provisionTon(mnemonic: phoneTestPhrase, pin: '1234'),
      throwsA(
        isA<RutokenNativeException>().having(
          (error) => error.errorCode,
          'code',
          AppErrorCode.invalidMnemonic,
        ),
      ),
    );
    expect(adapter.calls, isEmpty);

    final profile = await service.provisionTon(mnemonic: _tonOnly, pin: '1234');
    expect(adapter.calls, ['importTonKey']);
    expect(adapter.closeCount, 1);
    expect(adapter.tonSeed, everyElement(0));
    final native = hex.encode(keys.tonPublicKeys[TonKeyScheme.native]!);
    expect(adapter.requiredEmptyMasterSlot, isFalse);
    expect(profile.key.account.publicKeyHex, native);
    expect(profile.serial, 'SERIAL-A');
    expect(
      (await RutokenTonVault(
        adapter: adapter,
        store: store,
      ).profiles()).single.key.account.publicKeyHex,
      native,
    );
    expect(await service.loadPublicAccount(), isNull);
    expect(await store.read(BitcoinKeyStore.storageKey), isNull);
  });

  test(
    'saving a TON-only phrase on a card leaves no Ethereum wallet',
    () async {
      final store = InMemorySecureKeyValueStore();
      final adapter = _TonProvisioningAdapter();
      final controller = WalletFlowController(
        store: store,
        biometricAuthGateway: const SimulatedBiometricAuthGateway(),
        rutokenNativeAdapter: adapter,
      );
      addTearDown(controller.dispose);
      await controller.loadInitialState();
      controller.goToRutokenImport();
      final keys = PhraseKeys.deriveSync(_tonOnly);
      await controller.savePhraseOnCard(
        phrase: _tonOnly,
        passphrase: '',
        pin: '1234',
        keys: keys,
        tonScheme: TonKeyScheme.native,
      );

      expect(controller.errorMessage, isNull);
      expect(controller.stage, WalletFlowStage.welcome);
      expect(controller.summary, isNull);
      expect(
        controller.rutokenProvisioningResult,
        'Ключ TON записан на карту. Её кошелёк — на странице TON.',
      );
      expect(adapter.calls, ['importTonKey']);
      expect(
        (await RutokenTonVault(
          adapter: adapter,
          store: store,
        ).profiles()).single.key.account.publicKeyHex,
        hex.encode(keys.tonPublicKeys[TonKeyScheme.native]!),
      );
    },
  );

  test('a card that returns another TON key gets no master key', () async {
    final adapter = _TonProvisioningAdapter(wrongTonKey: true);
    final store = InMemorySecureKeyValueStore();
    await expectLater(
      RutokenProvisioningService(
        adapter: adapter,
        store: store,
      ).provision(mnemonic: phoneTestPhrase, passphrase: '', pin: '1234'),
      throwsA(
        isA<RutokenNativeException>().having(
          (error) => error.errorCode,
          'code',
          AppErrorCode.cardAddressMismatch,
        ),
      ),
    );
    expect(adapter.calls, ['importTonKey']);
    expect(adapter.closeCount, 1);
    expect(await store.read(RutokenTonVault.storageKey), isNull);
  });

  test(
    'adopts an existing card without importing and keeps xpub optional',
    () async {
      final adapter = _ProvisioningAdapter();
      await RutokenProvisioningService(
        adapter: adapter,
        store: InMemorySecureKeyValueStore(),
      ).provision(mnemonic: _mnemonic, passphrase: '', pin: '1234');
      final importCountBeforeAdoption = adapter.importCount;
      final store = InMemorySecureKeyValueStore();
      final service = RutokenProvisioningService(
        adapter: adapter,
        store: store,
      );

      final account = await service.adoptExisting(pin: '1234');

      expect(adapter.importCount, importCountBeforeAdoption);
      expect(await service.loadAccountDescriptor(), isNotNull);
      expect(await service.loadPublicAccount(), isNull);
      expect(account.address, adapter.account?.address);
      final publicProfile = await store.read('rutoken.public_account.v1');
      expect(publicProfile, contains('"schema":3'));
      expect(publicProfile, isNot(contains('1234')));
    },
  );

  test(
    'migrates a legacy single-profile record and keeps it selected',
    () async {
      for (final schema in <int>[1, 2]) {
        final store = InMemorySecureKeyValueStore();
        await store.write(
          'rutoken.public_account.v1',
          jsonEncode(_legacyRecord(schema: schema)),
        );
        final service = RutokenProvisioningService(
          adapter: _ProvisioningAdapter(),
          store: store,
        );

        expect(await service.loadAccountDescriptor(), isNotNull);
        expect(await service.loadPublicAccount(), isNotNull);
        final profiles = await service.loadProfiles();
        expect(profiles, hasLength(1), reason: 'schema $schema');
        expect(profiles.single.id, _legacyAddress.toLowerCase());
        expect(profiles.single.serial, isNull);
        expect((await service.loadSelectedProfile())?.id, profiles.single.id);
      }
    },
  );

  test(
    'a legacy half-written record migrates unusable, not selected',
    () async {
      final store = InMemorySecureKeyValueStore();
      await store.write(
        'rutoken.public_account.v1',
        jsonEncode(_legacyRecord(schema: 2, state: 'pending')),
      );
      final service = RutokenProvisioningService(
        adapter: _ProvisioningAdapter(),
        store: store,
      );

      expect(await service.loadProfiles(), isEmpty);
      expect(await service.loadSelectedProfile(), isNull);
      expect(await service.loadAccountDescriptor(), isNull);
    },
  );

  test('records the token serial reported when the session opened', () async {
    final store = InMemorySecureKeyValueStore();
    final service = RutokenProvisioningService(
      adapter: _ProvisioningAdapter(serial: 'RT-0001', tokenLabel: 'Blue'),
      store: store,
    );

    await service.provision(mnemonic: _mnemonic, passphrase: '', pin: '1234');

    final profile = await service.loadSelectedProfile();
    expect(profile?.serial, 'RT-0001');
    expect(profile?.label, 'Blue');
  });

  test('adopting a registered card adds a serial it did not have', () async {
    final store = InMemorySecureKeyValueStore();
    await store.write(
      'rutoken.public_account.v1',
      jsonEncode(_legacyRecord(schema: 2)),
    );
    final adapter = _ProvisioningAdapter(serial: 'RT-0002')
      ..account = const WalletAccountDescriptor(
        backendId: 'rutoken_nfc',
        address: _legacyAddress,
        derivationPath: "m/44'/60'/0'/0/0",
      );
    final service = RutokenProvisioningService(adapter: adapter, store: store);

    await service.adoptExisting(pin: '1234');

    final profile = await service.loadSelectedProfile();
    expect(profile?.serial, 'RT-0002');
    expect(
      profile?.publicAccount,
      isNotNull,
      reason: 'recording the serial must not drop the retained xpub',
    );
  });

  test('switching wallets drops the previous account QR', () async {
    PhoneSecureVault.debugIterationsOverride = 2;
    addTearDown(() => PhoneSecureVault.debugIterationsOverride = null);
    final store = InMemorySecureKeyValueStore();
    final controller = WalletFlowController(
      store: store,
      biometricAuthGateway: const SimulatedBiometricAuthGateway(),
      rutokenNativeAdapter: _ProvisioningAdapter(serial: 'RT-A'),
    );
    await controller.loadInitialState();
    await createPhoneWallet(controller);
    final phoneAddress = controller.summary!.address!;
    controller.openAddCard();
    await controller.provisionImportedRutoken(
      mnemonic: _mnemonic,
      passphrase: '',
      pin: '1234',
    );
    final wallets = await controller.listSwitchableWallets();
    final phone = wallets.firstWhere(
      (wallet) => wallet.address == phoneAddress,
    );
    final card = wallets.firstWhere((wallet) => wallet.isCard);

    await controller.switchActiveWallet(phone);
    await controller.prepareAirGapAccountExport(pin: '1234');
    expect(controller.airGapAccountExportPayload, isNotNull);

    // MetaMask would import the phone's account from a QR left on screen
    // under the card's address.
    await controller.switchActiveWallet(card);
    expect(controller.summary!.address, card.address);
    expect(controller.airGapAccountExportPayload, isNull);
    controller.dispose();
  });

  test('adopts a second card instead of refusing it', () async {
    final store = InMemorySecureKeyValueStore();
    final adapter = _ProvisioningAdapter(serial: 'RT-A');
    final service = RutokenProvisioningService(adapter: adapter, store: store);
    await service.provision(mnemonic: _mnemonic, passphrase: '', pin: '1234');
    final first = (await service.loadSelectedProfile())!;

    // A second physical card carrying a different key.
    final second = _ProvisioningAdapter(serial: 'RT-B')
      ..account = const WalletAccountDescriptor(
        backendId: 'rutoken_nfc',
        address: _legacyAddress,
        derivationPath: "m/44'/60'/0'/0/0",
      );
    final withSecondCard = RutokenProvisioningService(
      adapter: second,
      store: store,
    );
    await withSecondCard.adoptExisting(pin: '1234');

    final profiles = await withSecondCard.loadProfiles();
    expect(profiles.map((profile) => profile.id), <String>[
      first.id,
      _legacyAddress.toLowerCase(),
    ]);
    expect(
      (await withSecondCard.loadSelectedProfile())?.id,
      _legacyAddress.toLowerCase(),
      reason: 'connecting a card is deliberate, so it becomes the active one',
    );
    expect(
      profiles.first.publicAccount,
      isNotNull,
      reason: 'registering another card must not disturb the first',
    );
    expect(profiles.last.serial, 'RT-B');
  });

  test('the selected profile still binds each operation to one card', () async {
    final store = InMemorySecureKeyValueStore();
    final adapter = _ProvisioningAdapter();
    final service = RutokenProvisioningService(adapter: adapter, store: store);
    await service.provision(mnemonic: _mnemonic, passphrase: '', pin: '1234');
    final provisioned = (await service.loadSelectedProfile())!;

    final other = _ProvisioningAdapter()
      ..account = const WalletAccountDescriptor(
        backendId: 'rutoken_nfc',
        address: _legacyAddress,
        derivationPath: "m/44'/60'/0'/0/0",
      );
    await RutokenProvisioningService(
      adapter: other,
      store: store,
    ).adoptExisting(pin: '1234');
    // Back to the first card; the second one is registered but not selected.
    await service.selectProfile(provisioned.id);

    final backend = RutokenCustodyBackend(
      adapter: other,
      accountLoader: service.loadAccountDescriptor,
      publicAccountLoader: service.loadPublicAccount,
    );

    await expectLater(
      backend.openSigningSession(pin: '1234'),
      throwsA(isA<VaultFailure>()),
      reason: 'a registered but unselected card must not sign for the other',
    );
  });

  test('switches between two registered cards and forgets one', () async {
    final store = InMemorySecureKeyValueStore();
    final cardA = _ProvisioningAdapter(serial: 'RT-A');
    final controller = WalletFlowController(
      store: store,
      biometricAuthGateway: const SimulatedBiometricAuthGateway(),
      rutokenNativeAdapter: cardA,
    );
    await controller.loadInitialState();
    await controller.provisionImportedRutoken(
      mnemonic: _mnemonic,
      passphrase: '',
      pin: '1234',
    );
    final addressA = controller.summary!.address!;

    // A second card, registered from Настройки while the first is active.
    cardA.account = const WalletAccountDescriptor(
      backendId: 'rutoken_nfc',
      address: _legacyAddress,
      derivationPath: "m/44'/60'/0'/0/0",
    );
    await controller.adoptExistingRutoken(pin: '1234');

    expect(controller.errorMessage, isNull);
    expect(controller.summary?.address, _legacyAddress);

    final wallets = await controller.listSwitchableWallets();
    final cards = wallets.where((wallet) => wallet.isCard).toList();
    expect(cards, hasLength(2));
    expect(
      cards.map((card) => card.address),
      containsAll(<String>[addressA, _legacyAddress]),
    );
    expect(
      await controller.selectedCardProfileId(),
      _legacyAddress.toLowerCase(),
    );

    // Back to the first card: the dashboard must follow, not keep the other
    // card's address on screen.
    final first = cards.firstWhere((card) => card.address == addressA);
    await controller.switchActiveWallet(first);

    expect(controller.summary?.address, addressA);
    expect(await controller.selectedCardProfileId(), first.cardProfileId);

    // Forgetting the active card falls back to the other registered one.
    await controller.forgetCard(first.cardProfileId!);

    expect(controller.errorMessage, isNull);
    expect(controller.summary?.address, _legacyAddress);
    expect(
      (await controller.listSwitchableWallets())
          .where((wallet) => wallet.isCard)
          .length,
      1,
    );
    controller.dispose();
  });

  test(
    'a wallet switch closes the WalletConnect sessions of the other address',
    () async {
      final card = _ProvisioningAdapter(serial: 'RT-A');
      final walletConnect = FakeWalletConnectService();
      final controller = WalletFlowController(
        store: InMemorySecureKeyValueStore(),
        biometricAuthGateway: const SimulatedBiometricAuthGateway(),
        walletConnectService: walletConnect,
        rutokenNativeAdapter: card,
      );
      await controller.loadInitialState();
      await controller.provisionImportedRutoken(
        mnemonic: _mnemonic,
        passphrase: '',
        pin: '1234',
      );
      final addressA = controller.summary!.address!;
      card.account = const WalletAccountDescriptor(
        backendId: 'rutoken_nfc',
        address: _legacyAddress,
        derivationPath: "m/44'/60'/0'/0/0",
      );
      await controller.adoptExistingRutoken(pin: '1234');
      expect(controller.summary?.address, _legacyAddress);

      Future<String> connectDapp() async {
        await controller.pairWalletConnect(uri: 'wc:demo@2');
        await pumpEventQueue();
        await controller.approvePendingProposal();
        return walletConnect.activeSessions.last.topic;
      }

      final sessionOfB = await connectDapp();
      walletConnect.simulateRequest(
        topic: sessionOfB,
        method: 'personal_sign',
        params: <Object?>['0x48656c6c6f', _legacyAddress],
      );
      await pumpEventQueue();
      expect(controller.pendingRequest, isNotNull);

      final cardA = (await controller.listSwitchableWallets()).firstWhere(
        (wallet) => wallet.isCard && wallet.address == addressA,
      );
      await controller.switchActiveWallet(cardA);

      expect(controller.summary?.address, addressA);
      expect(walletConnect.activeSessions, isEmpty);
      expect(controller.walletConnectSessions, isEmpty);
      expect(
        controller.pendingRequest,
        isNull,
        reason: 'a request of the closed session can no longer be answered',
      );

      // A session approved for this card survives nothing but this card.
      final sessionOfA = await connectDapp();
      await controller.forgetCard(cardA.cardProfileId!);

      expect(controller.summary?.address, _legacyAddress);
      expect(
        walletConnect.activeSessions.map((session) => session.topic),
        isNot(contains(sessionOfA)),
      );

      controller.dispose();
      await walletConnect.dispose();
    },
  );

  test('the new-card row opens setup even when a card is active', () async {
    final adapter = _ProvisioningAdapter();
    final controller = WalletFlowController(
      store: InMemorySecureKeyValueStore(),
      biometricAuthGateway: const SimulatedBiometricAuthGateway(),
      rutokenNativeAdapter: adapter,
    );
    await controller.loadInitialState();
    await controller.provisionImportedRutoken(
      mnemonic: _mnemonic,
      passphrase: '',
      pin: '1234',
    );
    expect(controller.stage, WalletFlowStage.unlocked);

    final newCardRow = (await controller.listSwitchableWallets()).firstWhere(
      (wallet) => wallet.isCardStorage && wallet.isEmptySlot,
    );
    final activeAddress = controller.summary?.address;
    await controller.switchActiveWallet(newCardRow);

    expect(
      controller.stage,
      WalletFlowStage.addCard,
      reason: 'the row exists to set up another card, not to re-pick this one',
    );
    expect(
      controller.summary?.address,
      activeAddress,
      reason: 'opening «Новая карта» must not change the active wallet',
    );

    // A new phrase made from here goes only to a card and returns to «Новая
    // карта», not to the welcome screen with its phone-wallet creation.
    controller.goToRutokenCreate();
    expect(controller.stage, WalletFlowStage.phraseCreate);
    expect(controller.phraseOnPhone, isFalse);
    expect(controller.phraseOnCard, isTrue);
    controller.leaveCardSetup();
    expect(controller.stage, WalletFlowStage.addCard);

    controller.closeAddCard();
    expect(controller.stage, WalletFlowStage.unlocked);
    expect(controller.summary?.address, activeAddress);
    controller.dispose();
  });

  test('damaged Bitcoin records do not stop forgetting a card', () async {
    final store = InMemorySecureKeyValueStore();
    final adapter = _ProvisioningAdapter(serial: 'RT-A');
    final controller = WalletFlowController(
      store: store,
      biometricAuthGateway: const SimulatedBiometricAuthGateway(),
      rutokenNativeAdapter: adapter,
    );
    addTearDown(controller.dispose);
    await controller.loadInitialState();
    await controller.provisionImportedRutoken(
      mnemonic: _mnemonic,
      passphrase: '',
      pin: '1234',
    );
    final first = controller.summary!.address!;
    adapter.account = const WalletAccountDescriptor(
      backendId: 'rutoken_nfc',
      address: _legacyAddress,
      derivationPath: "m/44'/60'/0'/0/0",
    );
    await controller.adoptExistingRutoken(pin: '1234');
    expect(controller.summary?.address, _legacyAddress);
    await store.write(BitcoinKeyStore.storageKey, '{');

    // The other card may have records in the same document: it stays as is.
    await controller.forgetCard(_legacyAddress.toLowerCase());
    expect(controller.errorMessage, isNull);
    expect(controller.summary?.address, first);
    expect(await store.read(BitcoinKeyStore.storageKey), '{');

    await controller.forgetCard(first.toLowerCase());
    expect(controller.errorMessage, isNull);
    expect(controller.stage, WalletFlowStage.welcome);
    expect(controller.summary, isNull);
    expect(await store.read(BitcoinKeyStore.storageKey), '{}');
  });

  test('forgetting a card takes its biometric PIN with it', () async {
    final store = InMemorySecureKeyValueStore();
    final adapter = _ProvisioningAdapter();
    final controller = WalletFlowController(
      store: store,
      biometricAuthGateway: const SimulatedBiometricAuthGateway(),
      rutokenNativeAdapter: adapter,
    );
    await controller.loadInitialState();
    await controller.provisionImportedRutoken(
      mnemonic: _mnemonic,
      passphrase: '',
      pin: '1234',
    );
    await controller.completeRutokenBiometricOffer(true);
    expect(controller.biometricsEnabled, isTrue);
    final card = (await controller.listSwitchableWallets()).firstWhere(
      (wallet) => wallet.isCard,
    );

    await controller.forgetCard(card.cardProfileId!);
    controller.dispose();

    // Re-adopting the same card must find no leftover PIN and no remembered
    // answer to the biometric offer.
    final pinStore = RutokenBiometricPinStore(
      store: store,
      biometricAuth: const SimulatedBiometricAuthGateway(),
    );
    expect(
      await pinStore.isEnabled((address: card.address!, serial: card.serial!)),
      isFalse,
    );
    expect(
      await pinStore.shouldOffer((
        address: card.address!,
        serial: card.serial!,
      )),
      isTrue,
    );
  });

  test(
    'one wallet retains two physical cards, preferred PIN and xpub',
    () async {
      final store = InMemorySecureKeyValueStore();
      final adapter = _ProvisioningAdapter(serial: 'A');
      final controller = WalletFlowController(
        store: store,
        biometricAuthGateway: const SimulatedBiometricAuthGateway(),
        rutokenNativeAdapter: adapter,
      );
      addTearDown(controller.dispose);
      await controller.loadInitialState();
      await controller.provisionImportedRutoken(
        mnemonic: _mnemonic,
        passphrase: '',
        pin: '0123',
      );
      await controller.completeRutokenBiometricOffer(true);
      final service = RutokenProvisioningService(
        adapter: adapter,
        store: store,
      );
      final xpub = await service.loadPublicAccount();
      adapter.serial = 'B';
      await controller.adoptExistingRutoken(pin: '4567');
      expect(controller.biometricsEnabled, isFalse);
      expect(controller.hasPendingRutokenBiometricOffer, isTrue);
      await controller.completeRutokenBiometricOffer(true);
      await controller.adoptExistingRutoken(pin: '4567');
      expect(controller.hasPendingRutokenBiometricOffer, isFalse);
      final wallet = (await controller.listSwitchableWallets()).singleWhere(
        (w) => w.isCard,
      );
      expect(wallet.serials, ['A', 'B']);
      expect(wallet.serial, 'B');
      expect(
        (await service.loadPublicAccount())!.compressedPublicKey,
        xpub!.compressedPublicKey,
      );
      await expectLater(
        service.selectProfile(wallet.cardProfileId!, serial: 'C'),
        throwsA(isA<RutokenNativeException>()),
      );
      final backend = controller.activeBackend as RutokenCustodyBackend;
      final session = await backend.openWithBiometrics();
      await session.close();
      expect(adapter.openPins.last, '4567');
      await controller.switchActiveWallet(wallet.withCard('A'));
      expect((await service.loadSelectedProfile())!.serial, 'A');
      final before = adapter.openCount;
      await expectLater(
        backend.openWithBiometrics(),
        throwsA(
          isA<RutokenNativeException>().having(
            (e) => e.errorCode,
            'code',
            AppErrorCode.cardWrongCard,
          ),
        ),
      );
      expect(
        adapter.openCount,
        before,
        reason: 'wrong card never gets a login attempt',
      );
      adapter.serial = 'A';
      await (await backend.openWithBiometrics()).close();
      expect(adapter.openPins.last, '0123');
      adapter.loginFailure = AppErrorCode.cardPinInvalid;
      await expectLater(
        backend.openWithBiometrics(),
        throwsA(isA<RutokenNativeException>()),
      );
      expect(await backend.isBiometricUnlockEnabled(), isFalse);
      await controller.switchActiveWallet(wallet.withCard('B'));
      expect(await backend.isBiometricUnlockEnabled(), isTrue);
      await controller.forgetCard(wallet.cardProfileId!);
      final pins = RutokenBiometricPinStore(
        store: store,
        biometricAuth: const SimulatedBiometricAuthGateway(),
      );
      for (final serial in wallet.serials) {
        expect(
          await pins.shouldOffer((address: wallet.address!, serial: serial)),
          isTrue,
        );
      }
    },
  );

  test(
    'a failed second import and a serial-less tap cannot replace card A',
    () async {
      final store = InMemorySecureKeyValueStore();
      final card = _ProvisioningAdapter(serial: 'A');
      final service = RutokenProvisioningService(adapter: card, store: store);
      final result = await service.provision(
        mnemonic: _mnemonic,
        passphrase: '',
        pin: '1234',
      );
      final second = RutokenProvisioningService(
        adapter: _ProvisioningAdapter(serial: 'B', failImport: true),
        store: store,
      );
      await expectLater(
        second.provision(mnemonic: _mnemonic, passphrase: '', pin: '1234'),
        throwsStateError,
      );
      expect((await service.loadSelectedProfile())!.serial, 'A');
      card.serial = null;
      await service.adoptExisting(pin: '1234');
      final profile = (await service.loadSelectedProfile())!;
      expect(profile.serial, isNull);
      expect(profile.cards.single.serial, 'A');
      expect(
        profile.publicAccount!.compressedPublicKey,
        result.publicAccount.compressedPublicKey,
      );
    },
  );

  test(
    'a card without a serial never offers to store the wallet PIN',
    () async {
      final controller = WalletFlowController(
        store: InMemorySecureKeyValueStore(),
        biometricAuthGateway: const SimulatedBiometricAuthGateway(),
        rutokenNativeAdapter: _ProvisioningAdapter(serial: null),
      );
      addTearDown(controller.dispose);
      await controller.loadInitialState();
      await controller.provisionImportedRutoken(
        mnemonic: _mnemonic,
        passphrase: '',
        pin: '1234',
      );
      expect(controller.errorMessage, isNull);
      expect(controller.hasPendingRutokenBiometricOffer, isFalse);
      expect(controller.biometricsEnabled, isFalse);
    },
  );

  test('selecting an unregistered card is refused', () async {
    final service = RutokenProvisioningService(
      adapter: _ProvisioningAdapter(),
      store: InMemorySecureKeyValueStore(),
    );

    await expectLater(
      service.selectProfile('0xdead'),
      throwsA(isA<RutokenNativeException>()),
    );
  });

  test(
    'adopting the same registered card preserves its retained xpub',
    () async {
      final store = InMemorySecureKeyValueStore();
      final adapter = _ProvisioningAdapter();
      final service = RutokenProvisioningService(
        adapter: adapter,
        store: store,
      );
      await service.provision(mnemonic: _mnemonic, passphrase: '', pin: '1234');
      final importCount = adapter.importCount;

      await service.adoptExisting(pin: '1234');

      expect(adapter.importCount, importCount);
      expect(await service.loadPublicAccount(), isNotNull);
    },
  );

  test(
    'offers biometric PIN after adoption and uses it after cold restart',
    () async {
      final adapter = _ProvisioningAdapter();
      await RutokenProvisioningService(
        adapter: adapter,
        store: InMemorySecureKeyValueStore(),
      ).provision(mnemonic: _mnemonic, passphrase: '', pin: '1234');
      final importCountBeforeAdoption = adapter.importCount;
      final store = InMemorySecureKeyValueStore();
      final first = WalletFlowController(
        store: store,
        biometricAuthGateway: const SimulatedBiometricAuthGateway(),
        rutokenNativeAdapter: adapter,
      );
      await first.loadInitialState();

      await first.adoptExistingRutoken(pin: '1234');

      expect(first.errorMessage, isNull);
      expect(first.summary?.address, adapter.account?.address);
      expect(first.hasPendingRutokenBiometricOffer, isTrue);
      expect(adapter.importCount, importCountBeforeAdoption);

      await first.completeRutokenBiometricOffer(true);

      expect(first.hasPendingRutokenBiometricOffer, isFalse);
      expect(first.biometricsEnabled, isTrue);
      expect(first.canUnlockWithBiometrics, isTrue);
      first.dispose();

      final walletConnect = FakeWalletConnectService();
      final restored = WalletFlowController(
        store: store,
        biometricAuthGateway: const SimulatedBiometricAuthGateway(),
        walletConnectService: walletConnect,
        rutokenNativeAdapter: adapter,
      );
      await restored.loadInitialState();

      expect(restored.biometricsEnabled, isTrue);
      expect(restored.canUnlockWithBiometrics, isTrue);
      walletConnect.simulateRequest(
        topic: 'rutoken-biometric',
        method: 'personal_sign',
        chainId: 'eip155:1',
        params: <Object?>['0x48656c6c6f', restored.summary!.address],
      );
      await pumpEventQueue();
      await restored.approvePendingRequest(useBiometrics: true);

      expect(restored.errorMessage, isNull);
      expect(restored.pendingRequest, isNull);
      expect(walletConnect.respondedResults, hasLength(1));
      expect(adapter.openPins.last, '1234');
      expect(restored.lastUnlockAuthMethod, WalletAuthMethod.biometric);

      restored.dispose();
      await walletConnect.dispose();
    },
  );

  test(
    'selects the real backend, restores it without NFC, and signs through it',
    () async {
      final store = InMemorySecureKeyValueStore();
      final adapter = _ProvisioningAdapter();
      final first = WalletFlowController(
        store: store,
        biometricAuthGateway: const SimulatedBiometricAuthGateway(),
        rutokenNativeAdapter: adapter,
        transactionService: const HardenedTransactionServiceImplementation(),
        transactionBroadcaster: _RecordingBroadcaster(),
        nonceProvider: _StaticNonceProvider(),
      );
      await first.loadInitialState();

      await first.provisionImportedRutoken(
        mnemonic: 'test test test test test test test test test test test junk',
        passphrase: '',
        pin: '1234',
      );

      expect(first.errorMessage, isNull);
      expect(first.stage, WalletFlowStage.unlocked);
      expect(first.summary?.backendId, 'rutoken_nfc');
      expect(first.activeBackend, isA<RutokenCustodyBackend>());
      expect(first.material, isNull);
      expect(adapter.openCount, 1);
      expect(adapter.closeCount, 1);
      final expectedAddress = first.summary!.address!;
      first.dispose();

      final service = FakeWalletConnectService();
      final restored = WalletFlowController(
        store: store,
        biometricAuthGateway: const SimulatedBiometricAuthGateway(),
        walletConnectService: service,
        rutokenNativeAdapter: adapter,
        transactionService: const HardenedTransactionServiceImplementation(),
        transactionBroadcaster: _RecordingBroadcaster(),
        nonceProvider: _StaticNonceProvider(),
      );
      await restored.loadInitialState();

      expect(restored.stage, WalletFlowStage.unlocked);
      expect(restored.summary?.backendId, 'rutoken_nfc');
      expect(restored.summary?.address, expectedAddress);
      expect(restored.activeBackend, isA<RutokenCustodyBackend>());
      expect(
        adapter.openCount,
        1,
        reason: 'read-only startup must use public metadata without NFC',
      );

      service.simulateRequest(
        topic: 'rutoken-topic',
        method: 'personal_sign',
        chainId: 'eip155:1',
        params: <Object?>['0x48656c6c6f', expectedAddress],
      );
      await pumpEventQueue();
      await restored.approvePendingRequest(pin: '1234');

      expect(restored.errorMessage, isNull);
      expect(restored.pendingRequest, isNull);
      expect(service.respondedErrors, isEmpty);
      expect(service.respondedResults.single.result, isA<String>());
      expect(adapter.openCount, 2);
      expect(adapter.closeCount, 2);
      expect(adapter.signCount, 1);
      expect(restored.material, isNull);

      const transactionService = HardenedTransactionServiceImplementation();
      final snapshot = WalletChainSnapshot(
        network: EvmNetwork.ethereumSepolia,
        address: expectedAddress,
        nativeBalanceWei: BigInt.parse('1000000000000000000'),
        nativeBalanceFormatted: '1',
        baseFeeGwei: 1,
        providerLabel: 'fake-rpc',
        fetchedAtUtc: DateTime.utc(2026, 7, 23),
        tokenBalances: const <TokenBalanceSnapshot>[],
        recentTransactions: const <RecentTransactionSnapshot>[],
      );
      final result = await restored.authorizeAndSubmitTransfer(
        snapshot: snapshot,
        fromAddress: expectedAddress,
        toAddress: '0x1111111111111111111111111111111111111111',
        amountText: '0.01',
        asset: transactionService
            .availableAssets(
              snapshot: snapshot,
              networkConfig: evmNetworkConfigs[snapshot.network]!,
            )
            .first,
        tracker: TransactionTracker(
          rpcTransport: const _ReceiptTransport(),
          pollInterval: Duration.zero,
          maxAttempts: 1,
        ),
        pin: '1234',
      );

      expect(result, isNotNull);
      expect(await result!.trackingFuture, isNotNull);
      expect(adapter.openCount, 3);
      expect(adapter.closeCount, 3);
      expect(adapter.signCount, 2);
      expect(restored.material, isNull);

      restored.dispose();
      await service.dispose();
    },
  );

  test('migrates a v1.47 public profile to the active backend once', () async {
    final store = InMemorySecureKeyValueStore();
    final adapter = _ProvisioningAdapter();
    await RutokenProvisioningService(
      adapter: adapter,
      store: store,
    ).provision(mnemonic: _mnemonic, passphrase: '', pin: '1234');
    expect(await store.read('wallet.rutoken_backend_registered.v1'), isNull);
    final opensAfterProvisioning = adapter.openCount;

    final controller = WalletFlowController(
      store: store,
      biometricAuthGateway: const SimulatedBiometricAuthGateway(),
      rutokenNativeAdapter: adapter,
    );
    await controller.loadInitialState();

    expect(controller.stage, WalletFlowStage.unlocked);
    expect(controller.summary?.backendId, 'rutoken_nfc');
    expect(controller.activeBackend, isA<RutokenCustodyBackend>());
    expect(await store.read('wallet.rutoken_backend_registered.v1'), '1');
    expect(
      adapter.openCount,
      opensAfterProvisioning,
      reason: 'registration migration must not touch NFC',
    );
    controller.dispose();
  });
}

const _legacyAddress = '0x1234567890AbcdEF1234567890aBcdef12345678';

/// A record exactly as v1.47–v1.53 wrote it: one profile inline, no id, no
/// serial. Hand-built rather than round-tripped through the current writer,
/// which no longer produces this shape.
Map<String, dynamic> _legacyRecord({
  required int schema,
  String state = 'active',
}) => <String, dynamic>{
  'schema': schema,
  'state': state,
  'backendId': 'rutoken_nfc',
  'address': _legacyAddress,
  'derivationPath': "m/44'/60'/0'/0/0",
  'accountPath': "m/44'/60'/0'",
  'accountDepth': 3,
  'compressedPublicKey': base64Encode(Uint8List(33)),
  'chainCode': base64Encode(Uint8List(32)),
  'sourceFingerprint': 111,
  'parentFingerprint': 222,
};

class _StaticNonceProvider implements NonceProvider {
  @override
  Future<LoadedNonce> loadNextNonce({
    required EvmNetworkConfig networkConfig,
    required String address,
  }) async {
    return LoadedNonce(
      network: networkConfig.network,
      address: address,
      nonce: 7,
      providerLabel: 'fake-nonce',
      loadedAtUtc: DateTime.utc(2026, 7, 23),
    );
  }
}

class _RecordingBroadcaster implements TransactionBroadcaster {
  @override
  Future<SubmittedTransfer> submit({
    required SignedTransfer signedTransfer,
  }) async {
    return SubmittedTransfer(
      signedTransfer: signedTransfer,
      providerLabel: 'fake-broadcast',
      networkTransactionHash: signedTransfer.transactionHashHex,
      submittedAtUtc: DateTime.utc(2026, 7, 23),
    );
  }
}

class _ReceiptTransport implements JsonRpcTransport {
  const _ReceiptTransport();

  @override
  Future<Map<String, dynamic>> post({
    required Uri uri,
    required Map<String, dynamic> payload,
  }) async {
    return <String, dynamic>{
      'jsonrpc': '2.0',
      'id': 1,
      'result': <String, dynamic>{
        'status': '0x1',
        'blockNumber': '0x1',
        'gasUsed': '0x5208',
      },
    };
  }
}

class _ProvisioningAdapter implements RutokenBoundSessionAdapter {
  _ProvisioningAdapter({
    this.failImport = false,
    this.failClose = false,
    this.serial = 'SERIAL-A',
    this.tokenLabel = 'Card A',
  });

  final bool failImport;
  final bool failClose;
  String? serial;
  final String? tokenLabel;
  int openCount = 0;
  int closeCount = 0;
  Uint8List? masterCopy;
  Uint8List? chainCodeCopy;
  Uint8List? masterReference;
  Uint8List? chainCodeReference;
  WalletAccountDescriptor? account;
  Uint8List? addressPrivateKey;
  int signCount = 0;
  int importCount = 0;
  final List<String> openPins = <String>[];
  AppErrorCode? loginFailure;

  @override
  Future<RutokenNativeSession> openBoundSession({
    required String pin,
    required String expectedSerial,
  }) async {
    if (expectedSerial != serial) {
      throw const RutokenNativeException.coded(AppErrorCode.cardWrongCard);
    }
    if (loginFailure case final code?) throw RutokenNativeException.coded(code);
    return openSession(pin: pin);
  }

  @override
  Future<RutokenNativeSession> openSession({required String pin}) async {
    openCount++;
    openPins.add(pin);
    return RutokenNativeSession(
      id: 'provision-$openCount',
      openedAtUtc: DateTime.utc(2026, 7, 23),
      serial: serial,
      label: tokenLabel,
    );
  }

  @override
  Future<void> cancelPendingOperation() async {}

  @override
  Future<WalletAccountDescriptor> importWallet({
    required RutokenNativeSession session,
    required Uint8List masterPrivateKey,
    required Uint8List chainCode,
  }) async {
    importCount++;
    masterReference = masterPrivateKey;
    chainCodeReference = chainCode;
    masterCopy = Uint8List.fromList(masterPrivateKey);
    chainCodeCopy = Uint8List.fromList(chainCode);
    if (failImport) throw StateError('token is not empty');

    final master = bip32.BIP32.fromPrivateKey(masterPrivateKey, chainCode);
    final addressNode = master.derivePath(
      RutokenProvisioningService.addressPath,
    );
    final point = RutokenEcPoint.decode(addressNode.publicKey);
    addressPrivateKey = Uint8List.fromList(addressNode.privateKey!);
    account = WalletAccountDescriptor(
      backendId: 'rutoken_nfc',
      address: '0x${bytesToHex(publicKeyToAddress(point.uncompressedXY))}',
      derivationPath: RutokenProvisioningService.addressPath,
    );
    return account!;
  }

  @override
  Future<void> closeSession(RutokenNativeSession session) async {
    closeCount++;
    if (failClose) throw StateError('teardown failed');
  }

  @override
  Future<WalletAccountDescriptor?> readAccountDescriptor(
    RutokenNativeSession session,
  ) async => account;

  @override
  Future<RawEcdsaSignature> signDigest({
    required RutokenNativeSession session,
    required String derivationPath,
    required Uint8List digest,
  }) async {
    signCount++;
    final privateKey = addressPrivateKey;
    if (privateKey == null) {
      throw StateError('wallet not provisioned');
    }
    final signature = sign(digest, EthPrivateKey(privateKey).privateKey);
    return RawEcdsaSignature(
      r: _uint256(signature.r),
      s: _uint256(signature.s),
    );
  }
}

Uint8List _uint256(BigInt value) {
  final out = Uint8List(32);
  var remaining = value;
  for (var index = 31; index >= 0; index--) {
    out[index] = (remaining & BigInt.from(0xff)).toInt();
    remaining >>= 8;
  }
  return out;
}

class _TonProvisioningAdapter extends _ProvisioningAdapter
    implements RutokenTonAdapter {
  _TonProvisioningAdapter({this.wrongTonKey = false});

  final bool wrongTonKey;
  final calls = <String>[];
  bool? requiredEmptyMasterSlot;
  Uint8List? tonSeed;
  Uint8List? tonPublicKey;

  @override
  Future<RutokenTonKey> importTonKey({
    required RutokenNativeSession session,
    bool requireEmptyMasterSlot = false,
    required Uint8List seed,
    required Uint8List publicKey,
  }) async {
    requiredEmptyMasterSlot = requireEmptyMasterSlot;
    calls.add('importTonKey');
    expect(seed, hasLength(32));
    tonSeed = seed;
    tonPublicKey = Uint8List.fromList(publicKey);
    return RutokenTonKey(
      id: List.filled(16, 1),
      publicKey: wrongTonKey ? List.filled(32, 9) : publicKey,
      generatedOnCard: false,
    );
  }

  @override
  Future<WalletAccountDescriptor> importWallet({
    required RutokenNativeSession session,
    required Uint8List masterPrivateKey,
    required Uint8List chainCode,
  }) {
    calls.add('importWallet');
    return super.importWallet(
      session: session,
      masterPrivateKey: masterPrivateKey,
      chainCode: chainCode,
    );
  }

  @override
  Future<List<RutokenTonKey>> readTonKeys(RutokenNativeSession session) =>
      throw UnimplementedError();

  @override
  Future<Uint8List> signTonHash({
    required RutokenNativeSession session,
    required Uint8List keyId,
    required Uint8List hash,
  }) => throw UnimplementedError();
}

class _InterruptedStore extends _RecordingStore {
  _InterruptedStore(this.stop);
  final String stop;
  @override
  Future<void> write(String key, String value) {
    if (values.containsKey(PublicWalletRecords.journal) && key == stop) {
      throw StateError('interrupted write');
    }
    return super.write(key, value);
  }

  @override
  Future<void> delete(String key) {
    if (key == stop) throw StateError('interrupted delete');
    return super.delete(key);
  }
}

class _RecordingStore implements SecureKeyValueStore {
  final Map<String, String> values = <String, String>{};

  @override
  Future<void> delete(String key) async {
    values.remove(key);
  }

  @override
  Future<String?> read(String key) async => values[key];

  @override
  Future<void> write(String key, String value) async {
    values[key] = value;
  }
}

// A TON phrase that is not BIP-39 (also in phrase_keys_test.dart).
const _tonOnly =
    'skate achieve plate stereo noise scrub aspect online winter figure beef '
    'prison crunch release expire senior record twenty federal turn bone junk '
    'kick gun';
