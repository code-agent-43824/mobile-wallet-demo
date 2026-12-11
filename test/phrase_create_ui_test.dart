import 'dart:typed_data';

import 'package:convert/convert.dart';
// Flutter 3.50 migration is tracked in docs/PLAN.md.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mobile_wallet_demo/src/app.dart';
import 'package:mobile_wallet_demo/src/blockchain/blockchain_provider.dart';
import 'package:mobile_wallet_demo/src/blockchain/network_config.dart';
import 'package:mobile_wallet_demo/src/key_storage/bitcoin_key_store.dart';
import 'package:mobile_wallet_demo/src/key_storage/custody_backend.dart';
import 'package:mobile_wallet_demo/src/key_storage/phone_secure_vault.dart';
import 'package:mobile_wallet_demo/src/key_storage/phone_ton_vault.dart';
import 'package:mobile_wallet_demo/src/key_storage/secure_key_value_store.dart';
import 'package:mobile_wallet_demo/src/phrase/phrase_keys.dart';
import 'package:mobile_wallet_demo/src/phrase/wallet_phrase.dart';

import 'fixtures/phrase_create_fixture.dart';

class _FakeBlockchainProvider implements BlockchainProvider {
  @override
  Future<WalletChainSnapshot> loadSnapshot({
    required EvmNetwork network,
    required String address,
  }) async => WalletChainSnapshot(
    network: network,
    address: address,
    nativeBalanceWei: BigInt.zero,
    nativeBalanceFormatted: '0',
    baseFeeGwei: 1,
    providerLabel: 'fake-rpc.local',
    fetchedAtUtc: DateTime.utc(2026, 12, 9),
    tokenBalances: const <TokenBalanceSnapshot>[],
    recentTransactions: const <RecentTransactionSnapshot>[],
  );
}

/// Makes the card choice appear; no test here touches a card.
class _UnusedRutokenAdapter implements RutokenNativeAdapter {
  @override
  Future<void> cancelPendingOperation() async {}

  @override
  Future<void> closeSession(RutokenNativeSession session) =>
      throw UnimplementedError();

  @override
  Future<WalletAccountDescriptor> importWallet({
    required RutokenNativeSession session,
    required Uint8List masterPrivateKey,
    required Uint8List chainCode,
  }) => throw UnimplementedError();

  @override
  Future<RutokenNativeSession> openSession({required String pin}) =>
      throw UnimplementedError();

  @override
  Future<WalletAccountDescriptor?> readAccountDescriptor(
    RutokenNativeSession session,
  ) => throw UnimplementedError();

  @override
  Future<RawEcdsaSignature> signDigest({
    required RutokenNativeSession session,
    required String derivationPath,
    required Uint8List digest,
  }) => throw UnimplementedError();
}

Future<void> _tap(WidgetTester tester, Finder finder) async {
  await tester.ensureVisible(finder.last);
  await tester.pumpAndSettle();
  await tester.tap(finder.last);
  await tester.pumpAndSettle();
}

Future<void> _enterPin(WidgetTester tester) async {
  final fields = find.byType(TextField);
  await tester.enterText(fields.at(0), '1234');
  await tester.enterText(fields.at(1), '1234');
  await _tap(tester, find.text('Создать кошелёк'));
}

void main() {
  setUp(() => PhoneSecureVault.debugIterationsOverride = 2);
  tearDown(() => PhoneSecureVault.debugIterationsOverride = null);

  Future<void> open(
    WidgetTester tester,
    SecureKeyValueStore store, {
    RutokenNativeAdapter? card,
  }) async {
    await tester.binding.setSurfaceSize(const Size(430, 1400));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      MobileWalletDemoApp(
        locale: const Locale('ru'),
        store: store,
        blockchainProvider: _FakeBlockchainProvider(),
        rutokenNativeAdapter: card,
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('a new phrase is shown once, checked by three words and kept '
      'on the phone with its TON and Bitcoin keys', (tester) async {
    final store = InMemorySecureKeyValueStore();
    await open(tester, store);

    await _tap(tester, find.text('Создать кошелёк'));
    expect(find.text('Новый кошелёк'), findsOneWidget);
    await _tap(tester, find.text('Создать фразу'));

    expect(find.text('Запишите фразу'), findsOneWidget);
    final words = shownPhraseWords(tester);
    final phrase = words.join(' ');
    final analysis = WalletPhrase.analyze(phrase);
    expect(analysis.bip39, isTrue);
    expect(analysis.ton, TonPhraseKind.basic);

    await _tap(tester, find.text('Я записал фразу'));
    final positions = checkedPositions();
    expect(positions, hasLength(3));
    expect(positions.toSet(), hasLength(3));
    expect(find.text('Слово №${positions.first + 1}'), findsOneWidget);

    // A wrong word sends the user back to the phrase.
    final wrong = List.of(words)
      ..[positions.first] = words[positions.first] == 'zoo' ? 'abandon' : 'zoo';
    await enterCheckedWords(tester, wrong);
    await _tap(tester, find.text('Проверить'));
    expect(
      find.text(
        'Слова не совпадают с фразой. Посмотрите фразу ещё раз и исправьте '
        'запись.',
      ),
      findsOneWidget,
    );
    await _tap(tester, find.text('Показать фразу'));
    expect(shownPhraseWords(tester), words);

    await _tap(tester, find.text('Я записал фразу'));
    await enterCheckedWords(tester, words);
    await _tap(tester, find.text('Проверить'));
    // Without a card there is nothing to choose: the phone's PIN is next.
    expect(find.text('Где хранить кошелёк'), findsNothing);
    expect(find.text('PIN этого телефона'), findsOneWidget);
    await _enterPin(tester);
    await _tap(tester, find.text('Пока без биометрии'));
    expect(find.text('Баланс'), findsWidgets);

    final keys = PhraseKeys.deriveSync(phrase);
    final vault = PhoneSecureVault(store: store);
    expect(
      (await vault.getWalletSummary())?.address?.toLowerCase(),
      keys.ethereumAddress!.toLowerCase(),
    );
    expect(
      await PhoneTonVault(
        vault: vault,
        store: store,
      ).getAccount().then((account) => account?.publicKeyHex),
      hex.encode(keys.tonPublicKeys[TonKeyScheme.native]!),
    );
    expect(
      await BitcoinKeyStore(
        store: store,
      ).read(walletAddress: keys.ethereumAddress!),
      isNotNull,
    );
  });

  testWidgets('with a card the new phrase asks where to keep it; a passphrase '
      'is confirmed, shown and moves TON to SLIP-10', (tester) async {
    final store = InMemorySecureKeyValueStore();
    await open(tester, store, card: _UnusedRutokenAdapter());

    await _tap(tester, find.text('У меня есть карта'));
    await _tap(tester, find.text('Создать на карте'));
    await _tap(tester, find.text('Дополнительно'));
    final fields = find.byType(TextField);
    await tester.enterText(fields.at(0), 'offline secret');
    await tester.enterText(fields.at(1), 'offline secrets');
    await _tap(tester, find.text('Создать фразу'));
    expect(
      find.text('Passphrase и подтверждение не совпадают.'),
      findsOneWidget,
    );
    await tester.enterText(fields.at(1), 'offline secret');
    await _tap(tester, find.text('Создать фразу'));

    final words = shownPhraseWords(tester);
    expect(
      tester.widget<Text>(find.byKey(const ValueKey('phrase-passphrase'))).data,
      'offline secret',
    );
    await _tap(tester, find.text('Я записал фразу'));
    await enterCheckedWords(tester, words);
    await _tap(tester, find.text('Проверить'));

    expect(find.text('Где хранить кошелёк'), findsOneWidget);
    expect(find.text('Записать на карту'), findsOneWidget);
    await _tap(tester, find.text('Сохранить на этом телефоне'));
    await _enterPin(tester);
    await _tap(tester, find.text('Пока без биометрии'));

    final keys = PhraseKeys.deriveSync(
      words.join(' '),
      passphrase: 'offline secret',
    );
    final vault = PhoneSecureVault(store: store);
    expect(
      (await vault.getWalletSummary())?.address?.toLowerCase(),
      keys.ethereumAddress!.toLowerCase(),
    );
    expect(
      await PhoneTonVault(
        vault: vault,
        store: store,
      ).getAccount().then((account) => account?.publicKeyHex),
      hex.encode(keys.tonPublicKeys[TonKeyScheme.slip10]!),
    );
    final record = await store.read(PhoneSecureVault.storageKey);
    expect(record, isNotNull);
    expect(record, isNot(contains('offline secret')));
    expect(record, isNot(contains(words.join(' '))));
  });
}
