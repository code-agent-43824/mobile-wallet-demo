// Deleting the phone wallet (owner, 2026-11-26): what is erased, what is
// closed, and that the settings make it hard to do by accident.
import 'dart:convert';

// Flutter 3.50 deprecates the library in favour of package:material_ui;
// see docs/PLAN.md for the migration.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mobile_wallet_demo/src/app.dart';
import 'package:mobile_wallet_demo/src/auth/biometric_auth.dart';
import 'package:mobile_wallet_demo/src/bitcoin/bitcoin_hd.dart';
import 'package:mobile_wallet_demo/src/blockchain/blockchain_provider.dart';
import 'package:mobile_wallet_demo/src/blockchain/network_config.dart';
import 'package:mobile_wallet_demo/src/blockchain/snapshot_cache.dart';
import 'package:mobile_wallet_demo/src/key_storage/bitcoin_key_store.dart';
import 'package:mobile_wallet_demo/src/key_storage/phone_secure_vault.dart';
import 'package:mobile_wallet_demo/src/key_storage/phone_ton_vault.dart';
import 'package:mobile_wallet_demo/src/key_storage/secure_key_value_store.dart';
import 'package:mobile_wallet_demo/src/ton/ton_connect_service.dart';
import 'package:mobile_wallet_demo/src/ton/ton_network.dart';
import 'package:mobile_wallet_demo/src/walletconnect/wallet_connect_service.dart';
import 'package:mobile_wallet_demo/src/wallet_flow_screen.dart';

import 'fixtures/bitcoin_explorer_fake.dart';
import 'fixtures/phone_wallet_fixture.dart';
import 'fixtures/phrase_create_fixture.dart';

class _FakeBlockchainProvider implements BlockchainProvider {
  @override
  Future<WalletChainSnapshot> loadSnapshot({
    required EvmNetwork network,
    required String address,
  }) async => _snapshot(network, address);
}

WalletChainSnapshot _snapshot(EvmNetwork network, String address) =>
    WalletChainSnapshot(
      network: network,
      address: address,
      nativeBalanceWei: BigInt.one,
      nativeBalanceFormatted: '0.000000000000000001',
      baseFeeGwei: 1,
      providerLabel: 'fake-rpc.local',
      fetchedAtUtc: DateTime.utc(2026, 11, 26),
      tokenBalances: const <TokenBalanceSnapshot>[],
      recentTransactions: const <RecentTransactionSnapshot>[],
    );

/// The platform store refuses to write the Bitcoin records.
class _FailingBitcoinStore extends InMemorySecureKeyValueStore {
  bool failing = false;

  @override
  Future<void> write(String key, String value) async {
    if (failing && key == BitcoinKeyStore.storageKey) {
      throw StateError('store is unavailable');
    }
    await super.write(key, value);
  }
}

void main() {
  setUp(() => PhoneSecureVault.debugIterationsOverride = 2);
  tearDown(() => PhoneSecureVault.debugIterationsOverride = null);

  test('erases the seed, its cached balances, its sessions and its account '
      'QR, and returns to the welcome screen', () async {
    final store = InMemorySecureKeyValueStore();
    final service = FakeWalletConnectService();
    final controller = WalletFlowController(
      store: store,
      biometricAuthGateway: const SimulatedBiometricAuthGateway(),
      walletConnectService: service,
    );
    await controller.loadInitialState();
    await createPhoneWallet(controller);
    final address = controller.summary!.address!;

    // TON comes from the same phrase: its key, what was read for it, and a
    // dApp session of its W5 wallet must go with the phrase; another
    // wallet's session stays.
    final ton = (await controller.phoneTon.getAccount())!;
    final tonLeftovers = <String>[
      for (final network in TonNetwork.values) ...[
        'wallet.ton.snapshot.v1.${network.name}.${ton.onNetwork(network).rawAddress}',
        'wallet.ton_${network.name}.submission.${ton.onNetwork(network).rawAddress}',
        'wallet.ton.versions.v1.${network.name}.${ton.publicKeyHex}',
      ],
    ];
    for (final key in tonLeftovers) {
      await store.write(key, '{}');
    }
    Map<String, Object> tonConnectRow(String rawAddress) => {
      'peer': '00' * 32,
      'name': 'dApp',
      'domain': 'dapp.example',
      'address': rawAddress,
      'network': 'testnet',
      'publicKey': '11' * 32,
      'secretKey': '22' * 32,
    };
    final otherWallet = '0:${'44' * 32}';
    await store.write(
      TonConnectService.storageKey,
      jsonEncode([tonConnectRow(ton.rawAddress), tonConnectRow(otherWallet)]),
    );

    // Bitcoin keys come from the same phrase and must go with it.
    await BitcoinKeyStore(store: store).remember(
      walletAddress: address,
      keys: BitcoinWalletKeys(accounts: bitcoinTestAccounts),
    );
    final cache = SnapshotCache(store);
    for (final network in EvmNetwork.values) {
      await cache.write(_snapshot(network, address));
    }
    await controller.pairWalletConnect(uri: 'wc:demo@2');
    await pumpEventQueue();
    await controller.approvePendingProposal();
    expect(controller.walletConnectSessions, hasLength(1));
    await controller.prepareAirGapAccountExport(pin: '1234');
    expect(controller.airGapAccountExportPayload, isNotNull);

    await controller.deletePhoneWallet();

    expect(controller.stage, WalletFlowStage.welcome);
    expect(controller.summary, isNull);
    expect(await store.read(PhoneSecureVault.storageKey), isNull);
    expect(
      await BitcoinKeyStore(store: store).read(walletAddress: address),
      isNull,
    );
    for (final network in EvmNetwork.values) {
      expect(
        await cache.read(network: network, address: address),
        isNull,
        reason: network.name,
      );
    }
    expect(controller.walletConnectSessions, isEmpty);
    expect(controller.airGapAccountExportPayload, isNull);
    expect(await store.read(PhoneTonVault.storageKey), isNull);
    for (final key in tonLeftovers) {
      expect(await store.read(key), isNull, reason: key);
    }
    expect(jsonDecode((await store.read(TonConnectService.storageKey))!), [
      isA<Map<String, dynamic>>().having(
        (row) => row['address'],
        'address',
        otherWallet,
      ),
    ]);

    // A fresh start finds no wallet, and a new one gets a new address.
    controller.dispose();
    final restarted = WalletFlowController(
      store: store,
      biometricAuthGateway: const SimulatedBiometricAuthGateway(),
    );
    await restarted.loadInitialState();
    expect(restarted.stage, WalletFlowStage.welcome);
    await createPhoneWallet(
      restarted,
      pin: '5678',
      phrase: await WalletFlowController.generatePhrase(),
    );
    expect(restarted.summary!.address, isNot(address));
    restarted.dispose();
    await service.dispose();
  });

  for (final (name, damaged) in <(String, String Function(String))>[
    ('document', (_) => '{'),
    ('entry', (address) => '{"$address":{"accounts":[]},"0xother":{}}'),
    ('empty entry', (address) => '{"$address":null}'),
  ]) {
    test('damaged Bitcoin records do not stop the deletion: $name', () async {
      final store = InMemorySecureKeyValueStore();
      final service = FakeWalletConnectService();
      final controller = WalletFlowController(
        store: store,
        biometricAuthGateway: const SimulatedBiometricAuthGateway(),
        walletConnectService: service,
      );
      addTearDown(controller.dispose);
      await controller.loadInitialState();
      await createPhoneWallet(controller);
      final address = controller.summary!.address!;
      final cache = SnapshotCache(store);
      await cache.write(_snapshot(EvmNetwork.ethereumSepolia, address));
      await controller.pairWalletConnect(uri: 'wc:demo@2');
      await pumpEventQueue();
      await controller.approvePendingProposal();
      expect(controller.walletConnectSessions, hasLength(1));
      await store.write(
        BitcoinKeyStore.storageKey,
        damaged(address.toLowerCase()),
      );

      await controller.deletePhoneWallet();

      expect(controller.errorMessage, isNull);
      expect(controller.stage, WalletFlowStage.welcome);
      expect(controller.summary, isNull);
      expect(await store.read(PhoneSecureVault.storageKey), isNull);
      expect(
        await cache.read(network: EvmNetwork.ethereumSepolia, address: address),
        isNull,
      );
      expect(controller.walletConnectSessions, isEmpty);
      final left = jsonDecode((await store.read(BitcoinKeyStore.storageKey))!);
      expect(
        left,
        name == 'entry' ? {'0xother': <String, Object?>{}} : isEmpty,
      );

      // The next wallet on this phone has Bitcoin again.
      await createPhoneWallet(controller);
      expect(controller.errorMessage, isNull);
      expect(
        await BitcoinKeyStore(
          store: store,
        ).read(walletAddress: controller.summary!.address!),
        isNotNull,
      );
    });
  }

  test(
    'a cleanup that fails never leaves the erased wallet on screen',
    () async {
      final store = _FailingBitcoinStore();
      final controller = WalletFlowController(
        store: store,
        biometricAuthGateway: const SimulatedBiometricAuthGateway(),
      );
      addTearDown(controller.dispose);
      await controller.loadInitialState();
      await createPhoneWallet(controller);
      store.failing = true;

      await controller.deletePhoneWallet();

      expect(await store.read(PhoneSecureVault.storageKey), isNull);
      expect(controller.stage, WalletFlowStage.welcome);
      expect(controller.summary, isNull);
      expect(controller.errorMessage, isNotNull);
    },
  );

  testWidgets('Settings: the danger zone asks, and a tick arms the button', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(430, 932));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final store = InMemorySecureKeyValueStore();
    await tester.pumpWidget(
      MobileWalletDemoApp(
        locale: const Locale('ru'),
        store: store,
        blockchainProvider: _FakeBlockchainProvider(),
      ),
    );
    await tester.pumpAndSettle();
    Future<void> tapShown(Finder finder) async {
      await tester.ensureVisible(finder.last);
      await tester.pumpAndSettle();
      await tester.tap(finder.last);
      await tester.pumpAndSettle();
    }

    await createWalletInApp(tester);
    await tapShown(find.text('Пока без биометрии'));
    await tapShown(find.text('Настройки'));

    expect(find.text('Опасная зона'), findsOneWidget);
    await tapShown(find.text('Удалить кошелёк с телефона'));
    expect(find.text('Удалить кошелёк?'), findsOneWidget);
    expect(find.textContaining('будут потеряны навсегда'), findsOneWidget);
    // Bitcoin and TON come from the same phrase; the warning says so.
    expect(find.textContaining('Bitcoin и TON этого кошелька'), findsOneWidget);
    FilledButton deleteButton() => tester.widget<FilledButton>(
      find.widgetWithText(FilledButton, 'Удалить навсегда'),
    );
    expect(deleteButton().onPressed, isNull, reason: 'not before the tick');

    // Cancelling keeps everything.
    await tapShown(find.text('Отмена'));
    expect(await store.read(PhoneSecureVault.storageKey), isNotNull);
    expect(find.text('Опасная зона'), findsOneWidget);

    await tapShown(find.text('Удалить кошелёк с телефона'));
    await tapShown(
      find.text('Я сохранил seed-фразу или согласен потерять средства'),
    );
    expect(deleteButton().onPressed, isNotNull);
    await tapShown(find.text('Удалить навсегда'));

    expect(await store.read(PhoneSecureVault.storageKey), isNull);
    expect(find.text('Создать кошелёк'), findsOneWidget);
    expect(find.text('Опасная зона'), findsNothing);
  });
}
