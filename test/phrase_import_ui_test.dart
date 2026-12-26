import 'dart:convert';

import 'package:convert/convert.dart';
// Flutter 3.50 migration is tracked in docs/PLAN.md.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:mobile_wallet_demo/src/app.dart';
import 'package:mobile_wallet_demo/src/bitcoin/bitcoin_chain_preference.dart';
import 'package:mobile_wallet_demo/src/bitcoin/bitcoin_hd.dart';
import 'package:mobile_wallet_demo/src/bitcoin/bitcoin_network.dart';
import 'package:mobile_wallet_demo/src/blockchain/blockchain_provider.dart';
import 'package:mobile_wallet_demo/src/blockchain/evm_network_preference.dart';
import 'package:mobile_wallet_demo/src/blockchain/network_config.dart';
import 'package:mobile_wallet_demo/src/key_storage/bitcoin_key_store.dart';
import 'package:mobile_wallet_demo/src/key_storage/phone_secure_vault.dart';
import 'package:mobile_wallet_demo/src/key_storage/phone_ton_vault.dart';
import 'package:mobile_wallet_demo/src/key_storage/secure_key_value_store.dart';
import 'package:mobile_wallet_demo/src/phrase/phrase_keys.dart';
import 'package:mobile_wallet_demo/src/ton/ton_account.dart';
import 'package:mobile_wallet_demo/src/ton/ton_center_client.dart';
import 'package:mobile_wallet_demo/src/ton/ton_network.dart';
import 'package:mobile_wallet_demo/src/ton/ton_network_preference.dart';
import 'package:mobile_wallet_demo/src/ton/ton_wallet_versions.dart';

import 'fixtures/bitcoin_explorer_fake.dart';
import 'fixtures/phone_wallet_fixture.dart';

class _FakeBlockchainProvider implements BlockchainProvider {
  _FakeBlockchainProvider({this.ether = 0});

  final int ether;
  final reads = <(EvmNetwork, String)>[];

  @override
  Future<WalletChainSnapshot> loadSnapshot({
    required EvmNetwork network,
    required String address,
  }) async {
    reads.add((network, address));
    return WalletChainSnapshot(
      network: network,
      address: address,
      nativeBalanceWei: BigInt.from(ether) * BigInt.from(10).pow(18),
      nativeBalanceFormatted: '$ether',
      baseFeeGwei: 1,
      providerLabel: 'fake-rpc.local',
      fetchedAtUtc: DateTime.utc(2026, 12, 9),
      tokenBalances: const <TokenBalanceSnapshot>[],
      recentTransactions: const <RecentTransactionSnapshot>[],
    );
  }
}

/// TON Center states by raw address (`uninitialized` otherwise, as TON
/// Center reports an untouched address); no Jettons anywhere.
TonCenterClient _tonClient(Map<String, String> states) => TonCenterClient(
  requestInterval: Duration.zero,
  client: MockClient((request) async {
    final uri = request.url;
    if (uri.path == '/api/v2/getAddressInformation') {
      final state = states[uri.queryParameters['address']] ?? 'uninitialized';
      return http.Response(
        jsonEncode({
          'ok': true,
          'result': {
            'state': state,
            'balance': state == 'uninitialized' ? '0' : '2500000000',
          },
        }),
        200,
      );
    }
    if (uri.path.endsWith('/jettons')) {
      return http.Response(jsonEncode({'balances': []}), 200);
    }
    return http.Response('{}', 503);
  }),
);

Future<void> _tap(WidgetTester tester, Finder finder) async {
  await tester.ensureVisible(finder.last);
  await tester.pumpAndSettle();
  await tester.tap(finder.last);
  await tester.pumpAndSettle();
}

/// Lets the search's pauses pass on the fake clock until it shows what it
/// found.
Future<void> _search(WidgetTester tester) async {
  final search = find.text('Найти средства');
  await tester.ensureVisible(search);
  await tester.pump();
  await tester.tap(search);
  final found = find.text('Что нашлось');
  for (var step = 0; step < 600 && found.evaluate().isEmpty; step++) {
    await tester.pump(const Duration(milliseconds: 200));
  }
  await tester.pumpAndSettle();
  expect(found, findsOneWidget);
}

Future<void> _saveOnPhone(WidgetTester tester) async {
  await _tap(tester, find.text('Сохранить на этом телефоне'));
  final fields = find.byType(EditableText);
  await tester.enterText(fields.at(0), '1234');
  await tester.enterText(fields.at(1), '1234');
  await _tap(tester, find.text('Импортировать кошелёк'));
  expect(find.text('Пока без биометрии'), findsOneWidget);
}

void main() {
  setUp(() => PhoneSecureVault.debugIterationsOverride = 2);
  tearDown(() => PhoneSecureVault.debugIterationsOverride = null);

  final keys = PhraseKeys.deriveSync(phoneTestPhrase);

  testWidgets('Settings searches saved keys again in the selected networks', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(430, 1100));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final store = InMemorySecureKeyValueStore();
    await seedPhoneWallet(tester, store);

    const chain = BitcoinChain.mainnet;
    const network = TonNetwork.testnet;
    await BitcoinChainPreference(store).save(chain);
    await TonNetworkPreference(store).save(network);
    final address = keys.ethereumAddress!;
    final bitcoinStore = BitcoinKeyStore(store: store);
    await bitcoinStore.remember(
      walletAddress: address,
      keys: BitcoinWalletKeys(
        accounts: keys.bitcoinAccounts,
        legacyUsed: {chain: false, BitcoinChain.testnet4: true},
      ),
    );
    final tonStore = TonWalletVersionStore(store);
    await tonStore.save(network, phoneTonPublicKey, {});
    const oldVersion = TonWalletVersion.v4r2;
    final tonAccount = TonAccount(
      hex.decode(phoneTonPublicKey),
      network: network,
    );
    final tonStates = {tonAccount.withVersion(oldVersion).rawAddress: 'active'};
    final tonClient = _tonClient(tonStates);
    addTearDown(tonClient.close);

    final legacy = keys.bitcoinAccount(BitcoinPurpose.bip44, chain)!;
    final explorer = FakeBitcoinExplorer()
      ..coins[legacy.address(index: 0)] = [
        (txid: 'a' * 64, vout: 0, value: 50000),
      ];
    final bitcoinClient = explorer.client();
    addTearDown(bitcoinClient.close);
    await tester.pumpWidget(
      MobileWalletDemoApp(
        locale: const Locale('ru'),
        store: store,
        blockchainProvider: _FakeBlockchainProvider(),
        bitcoinClient: bitcoinClient,
        tonClient: tonClient,
      ),
    );
    await tester.pumpAndSettle();
    await _tap(tester, find.text('Настройки'));
    final search = find.text('Найти средства');
    await _tap(tester, search);

    expect(find.text('Результаты поиска средств'), findsOneWidget);
    expect(find.text('Найдены адреса с активностью'), findsNWidgets(2));
    expect(explorer.requests, isNotEmpty);
    expect(
      explorer.requests.every((uri) => !uri.path.contains('testnet4')),
      isTrue,
    );
    expect((await bitcoinStore.read(walletAddress: address))?.legacyUsed, {
      chain: true,
      BitcoinChain.testnet4: true,
    });
    expect(await tonStore.read(network, phoneTonPublicKey), {oldVersion});
    expect(await tonStore.read(TonNetwork.mainnet, phoneTonPublicKey), isNull);

    await _tap(tester, find.text('Готово'));
    // Bitcoin may be offline while TON can still find another version.
    explorer.down = true;
    const otherVersion = TonWalletVersion.v3r2;
    tonStates
      ..clear()
      ..[tonAccount.withVersion(otherVersion).rawAddress] = 'active';
    await _tap(tester, search);
    expect(find.text('Не удалось проверить эту сеть'), findsOneWidget);
    expect(find.text('Найдены адреса с активностью'), findsOneWidget);
    expect(
      (await bitcoinStore.read(walletAddress: address))?.legacyUsed[chain],
      isTrue,
    );
    expect(await tonStore.read(network, phoneTonPublicKey), {
      oldVersion,
      otherVersion,
    });
  });

  testWidgets('Settings recovers the other scheme of a saved TON wallet', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(430, 1100));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final store = InMemorySecureKeyValueStore();
    await seedPhoneWallet(tester, store);
    final alternate = TonAccount(
      hex.decode(phoneTonSlip10PublicKey),
      network: TonNetwork.mainnet,
      version: TonWalletVersion.v4r2,
    );
    final ton = _tonClient({alternate.rawAddress: 'active'});
    addTearDown(ton.close);
    await tester.pumpWidget(
      MobileWalletDemoApp(
        locale: const Locale('ru'),
        store: store,
        blockchainProvider: _FakeBlockchainProvider(),
        tonClient: ton,
      ),
    );
    await tester.pumpAndSettle();
    await _tap(tester, find.text('Настройки'));
    await _tap(tester, find.text('Найти средства'));
    expect(find.text('Активность не найдена'), findsOneWidget);

    final checkBoth = find.text('Проверить обе схемы TON');
    await _tap(tester, checkBoth);
    for (final digit in phoneTestPin.split('')) {
      await tester.tap(find.byKey(ValueKey<String>('pin-key-$digit')));
      await tester.pump();
    }
    await _tap(tester, find.text('Подтвердить'));
    expect(find.text('Публичные ключи TON готовы к поиску.'), findsOneWidget);
    await _tap(tester, find.text('Продолжить'));
    expect(find.text('Найдены адреса с активностью'), findsOneWidget);
    expect(checkBoth, findsNothing);
    expect(
      await TonWalletVersionStore(
        store,
      ).read(TonNetwork.mainnet, phoneTonSlip10PublicKey),
      {TonWalletVersion.v4r2},
    );

    final vault = PhoneTonVault(
      vault: PhoneSecureVault(store: store),
      store: store,
    );
    expect((await vault.getAccounts()).map((account) => account.publicKeyHex), [
      phoneTonPublicKey,
      phoneTonSlip10PublicKey,
    ]);
  });

  Future<void> open(
    WidgetTester tester,
    InMemorySecureKeyValueStore store, {
    required FakeBitcoinExplorer explorer,
    required Map<String, String> tonStates,
    BlockchainProvider? ethereum,
  }) async {
    await tester.binding.setSurfaceSize(const Size(430, 1400));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final ton = _tonClient(tonStates);
    addTearDown(ton.close);
    await tester.pumpWidget(
      MobileWalletDemoApp(
        locale: const Locale('ru'),
        store: store,
        blockchainProvider: ethereum ?? _FakeBlockchainProvider(),
        bitcoinClient: explorer.client(),
        tonClient: ton,
      ),
    );
    await tester.pumpAndSettle();
    await _tap(tester, find.text('Импортировать seed-фразу'));
  }

  testWidgets('import finds an Ethereum balance before saving the wallet', (
    tester,
  ) async {
    final store = InMemorySecureKeyValueStore();
    final ethereum = _FakeBlockchainProvider(ether: 1);
    await open(
      tester,
      store,
      explorer: FakeBitcoinExplorer(),
      tonStates: {},
      ethereum: ethereum,
    );
    await tester.enterText(find.byType(EditableText).first, phoneTestPhrase);
    await tester.pump();
    await _search(tester);
    expect(ethereum.reads, [
      (EvmNetwork.ethereumMainnet, keys.ethereumAddress!),
    ]);
    expect(find.text('1 ETH'), findsOneWidget);
    expect(find.textContaining('Средств не найдено.'), findsNothing);
    expect(await store.read(PhoneSecureVault.storageKey), isNull);
  });

  testWidgets('the networks chosen before the search are searched, named and '
      'kept for the wallet', (tester) async {
    final store = InMemorySecureKeyValueStore();
    final ethereum = _FakeBlockchainProvider(ether: 1);
    await open(
      tester,
      store,
      explorer: FakeBitcoinExplorer(),
      tonStates: {},
      ethereum: ethereum,
    );
    await tester.enterText(find.byType(EditableText).first, phoneTestPhrase);
    await tester.pump();

    // A clean install starts from the app's defaults.
    expect(find.text('Ethereum Mainnet'), findsOneWidget);
    expect(find.text('Bitcoin testnet4'), findsOneWidget);
    expect(find.text('TON Mainnet'), findsOneWidget);

    await _tap(tester, find.text('Ethereum Mainnet'));
    await _tap(tester, find.text('Тестовая сеть Sepolia'));
    await _tap(tester, find.text('Bitcoin testnet4'));
    await _tap(tester, find.text('Bitcoin Mainnet'));
    await _tap(tester, find.text('TON Mainnet'));
    await _tap(tester, find.text('TON Testnet'));
    expect(ethereum.reads, isEmpty);
    await _search(tester);

    expect(ethereum.reads, [
      (EvmNetwork.ethereumSepolia, keys.ethereumAddress!),
    ]);
    expect(find.text('1 SepoliaETH'), findsOneWidget);
    expect(
      await EvmNetworkPreference(store).read(),
      EvmNetwork.ethereumSepolia,
    );
    expect(await BitcoinChainPreference(store).read(), BitcoinChain.mainnet);
    expect(await TonNetworkPreference(store).read(), TonNetwork.testnet);

    await _saveOnPhone(tester);
    await _tap(tester, find.text('Пока без биометрии'));
    expect(find.text('SepoliaETH'), findsWidgets);
    expect(ethereum.reads.map((read) => read.$1).toSet(), {
      EvmNetwork.ethereumSepolia,
    });
  });

  testWidgets(
    'finds Bitcoin and an older TON wallet, keeps them with the phone wallet',
    (tester) async {
      final store = InMemorySecureKeyValueStore();
      final segwit = keys.bitcoinAccount(
        BitcoinPurpose.bip84,
        BitcoinChain.testnet4,
      )!;
      final native = keys.tonWallets.singleWhere(
        (wallet) =>
            wallet.scheme == TonKeyScheme.native &&
            wallet.version == TonWalletVersion.v4r2,
      );
      final explorer = FakeBitcoinExplorer()
        ..coins[segwit.address(index: 0)] = [
          (txid: 'a' * 64, vout: 0, value: 120000),
        ];
      await open(
        tester,
        store,
        explorer: explorer,
        tonStates: {native.rawAddress(TonNetwork.mainnet): 'active'},
      );

      expect(find.text('Найти средства'), findsOneWidget);
      await tester.enterText(find.byType(EditableText).first, phoneTestPhrase);
      await tester.pump();
      expect(find.text('Слов: 24'), findsOneWidget);
      expect(find.text('Подходит для Ethereum и Bitcoin'), findsOneWidget);
      expect(find.text('Подходит для TON'), findsOneWidget);
      await _search(tester);

      expect(find.text(keys.ethereumAddress!), findsOneWidget);
      expect(find.text('BIP-84 · 0.0012 tBTC'), findsOneWidget);
      // Traces under the native scheme settle the TON key without asking.
      expect(find.text('v4R2 · 2.5 GRAM'), findsOneWidget);
      expect(
        find.text('Где создавали фразу? От этого зависит ключ TON.'),
        findsNothing,
      );

      await _saveOnPhone(tester);
      expect(
        await PhoneTonVault(
          vault: PhoneSecureVault(store: store),
          store: store,
        ).getAccounts().then(
          (accounts) => accounts.map((key) => key.publicKeyHex),
        ),
        [phoneTonPublicKey, phoneTonSlip10PublicKey],
      );
      expect(
        await TonWalletVersionStore(
          store,
        ).read(TonNetwork.mainnet, phoneTonPublicKey),
        {TonWalletVersion.v4r2},
      );
      final bitcoin = (await BitcoinKeyStore(
        store: store,
      ).read(walletAddress: keys.ethereumAddress!))!;
      expect(bitcoin.legacyUsed, {BitcoinChain.testnet4: false});
      // The search found everything; nothing was asked twice.
      expect(explorer.broadcasts, isEmpty);
    },
  );

  testWidgets(
    'suggests list words, takes the passphrase and asks where the phrase '
    'was made',
    (tester) async {
      final store = InMemorySecureKeyValueStore();
      await open(
        tester,
        store,
        explorer: FakeBitcoinExplorer(),
        tonStates: const {},
      );
      final words = phoneTestPhrase.split(' ');
      final typo = [...words]..[1] = 'scorpoin';
      await tester.enterText(find.byType(EditableText).first, typo.join(' '));
      await tester.pump();
      expect(find.text('Слово 2 «scorpoin» не из словаря'), findsOneWidget);
      expect(
        tester
            .widget<FilledButton>(
              find.ancestor(
                of: find.text('Найти средства'),
                matching: find.byType(FilledButton),
              ),
            )
            .onPressed,
        isNull,
      );
      await _tap(tester, find.widgetWithText(ActionChip, 'scorpion'));
      expect(find.text('Подходит для Ethereum и Bitcoin'), findsOneWidget);

      await _tap(tester, find.text('Дополнительно'));
      await tester.enterText(find.byType(EditableText).at(1), 'extra words');
      await tester.pump();
      await _search(tester);

      final withPassphrase = PhraseKeys.deriveSync(
        phoneTestPhrase,
        passphrase: 'extra words',
      );
      expect(find.text(withPassphrase.ethereumAddress!), findsOneWidget);
      expect(
        find.text(
          'Средств не найдено. Если кошелёк не новый, проверьте фразу и '
          'пароль BIP-39.',
        ),
        findsOneWidget,
      );
      // No traces and both schemes possible: the user says which.
      expect(
        find.text('Где создавали фразу? От этого зависит ключ TON.'),
        findsOneWidget,
      );
      await _tap(
        tester,
        find.text("В многосетевом кошельке (SLIP-10, m/44'/607'/0')"),
      );
      await _saveOnPhone(tester);

      final vault = PhoneSecureVault(store: store);
      expect(
        (await vault.getWalletSummary())?.address,
        withPassphrase.ethereumAddress,
      );
      expect(
        (await PhoneTonVault(
          vault: vault,
          store: store,
        ).getAccount())?.publicKeyHex,
        hex.encode(withPassphrase.tonPublicKeys[TonKeyScheme.slip10]!),
      );
      expect(
        await store.read(PhoneSecureVault.storageKey),
        isNot(contains('extra words')),
      );
    },
  );

  testWidgets(
    'a TON-only phrase becomes a TON-only phone wallet with no Ethereum tab',
    (tester) async {
      final store = InMemorySecureKeyValueStore();
      final tonKeys = PhraseKeys.deriveSync(_tonOnly);
      final native = tonKeys.tonWallets.singleWhere(
        (wallet) =>
            wallet.scheme == TonKeyScheme.native &&
            wallet.version == TonWalletVersion.v4r2,
      );
      await open(
        tester,
        store,
        explorer: FakeBitcoinExplorer(),
        tonStates: {native.rawAddress(TonNetwork.mainnet): 'active'},
      );
      await tester.enterText(find.byType(EditableText).first, _tonOnly);
      await tester.pump();
      expect(find.text('Подходит для TON'), findsOneWidget);
      expect(find.text('Подходит для Ethereum и Bitcoin'), findsNothing);
      await _search(tester);

      // Only TON is found; no Ethereum or Bitcoin to show.
      expect(find.text('v4R2 · 2.5 GRAM'), findsOneWidget);
      expect(find.text('Ethereum Mainnet'), findsNothing);
      await _saveOnPhone(tester);
      await _tap(tester, find.text('Пока без биометрии'));

      expect(find.text('Кошелёк только для TON'), findsOneWidget);
      final vault = PhoneSecureVault(store: store);
      expect((await vault.getWalletSummary())?.address, isNull);
      expect(
        (await PhoneTonVault(
          vault: vault,
          store: store,
        ).getAccount())?.publicKeyHex,
        hex.encode(tonKeys.tonPublicKeys[TonKeyScheme.native]!),
      );
      expect(await store.read(BitcoinKeyStore.storageKey), isNull);

      await _tap(tester, find.text('Настройки'));
      await _tap(tester, find.text('Переключить кошелёк'));
      final phone = find.widgetWithText(ListTile, 'Кошелёк только для TON');
      expect(phone, findsOneWidget);
      expect(find.text('Пока пусто — откроется создание'), findsNothing);
      await _tap(tester, phone);

      // Connections and history point to the TON page too.
      await _tap(tester, find.text('Связи'));
      expect(find.text('Кошелёк только для TON'), findsOneWidget);
      expect(find.text('Подключить'), findsNothing);
      await _tap(tester, find.text('Открыть TON').last);
      expect(find.text('Кошелёк только для TON'), findsNothing);
    },
  );
}

// A TON phrase that is not BIP-39 (also in phrase_keys_test.dart).
const _tonOnly =
    'skate achieve plate stereo noise scrub aspect online winter figure beef '
    'prison crunch release expire senior record twenty federal turn bone junk '
    'kick gun';
