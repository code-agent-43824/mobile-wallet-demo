import 'dart:convert';

import 'package:bitcoin_base/bitcoin_base.dart' as btc;
import 'package:blockchain_utils/blockchain_utils.dart'
    show Bip32KeyIndex, BytesUtils, StringUtils, StringEncoding;

// Flutter 3.50 migration is tracked in docs/PLAN.md.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:convert/convert.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mobile_wallet_demo/src/app.dart';
import 'package:mobile_wallet_demo/src/bitcoin/bitcoin_chain_preference.dart';
import 'package:mobile_wallet_demo/src/bitcoin/bitcoin_account_export.dart';
import 'package:mobile_wallet_demo/src/bitcoin/bitcoin_hd.dart';
import 'package:mobile_wallet_demo/src/bitcoin/bitcoin_network.dart';
import 'package:mobile_wallet_demo/src/blockchain/blockchain_provider.dart';
import 'package:mobile_wallet_demo/src/blockchain/network_config.dart';
import 'package:mobile_wallet_demo/src/key_storage/bitcoin_key_store.dart';
import 'package:mobile_wallet_demo/src/key_storage/phone_secure_vault.dart';
import 'package:mobile_wallet_demo/src/key_storage/secure_key_value_store.dart';

import '../qa170/transfer_checks.dart';
import 'fixtures/bitcoin_explorer_fake.dart';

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
    fetchedAtUtc: DateTime.utc(2026, 12, 8),
    tokenBalances: const <TokenBalanceSnapshot>[],
    recentTransactions: const <RecentTransactionSnapshot>[],
  );
}

Future<void> _tap(WidgetTester tester, Finder finder) async {
  await tester.ensureVisible(finder.last);
  await tester.pumpAndSettle();
  await tester.tap(finder.last);
  await tester.pumpAndSettle();
}

/// The shared confirmation sheet: the PIN, then its result step.
Future<void> _confirmWithPin(WidgetTester tester, String result) async {
  for (final digit in '1234'.split('')) {
    await tester.tap(find.byKey(ValueKey<String>('pin-key-$digit')));
    await tester.pump();
  }
  await _tap(tester, find.text('Подтвердить'));
  expect(find.text(result), findsOneWidget);
  await _tap(tester, find.text('Продолжить'));
}

/// An unsigned PSBT, as a coordinator would build it, spending one 50 000
/// sat coin of the wallet's address [owned]: 30 000 sat away, 19 800 sat
/// back, 200 sat fee, replaceable (BIP125). With [master] the input
/// carries its BIP-32 derivation record, as a watching wallet writes it.
String _coordinatorPsbt(BitcoinOwnedAddress owned, {int? master}) {
  final builder = btc.PsbtBuilderV0.create();
  final ours = owned.baseAddress;
  final fingerprint = master == null
      ? null
      : [
          for (final shift in const [24, 16, 8, 0]) (master >> shift) & 0xff,
        ];
  final indexes = [
    for (final part in owned.path.split('/').skip(1))
      part.endsWith("'")
          ? Bip32KeyIndex.hardenIndex(
              int.parse(part.substring(0, part.length - 1)),
            )
          : Bip32KeyIndex(int.parse(part)),
  ];
  final publicKey = BytesUtils.fromHexString(owned.publicKeyHex);
  builder.addInput(
    btc.PsbtTransactionInput.witnessV0(
      outIndex: 0,
      txId: 'd' * 64,
      sequence: btc.BitcoinOpCodeConst.replaceByFeeSequence,
      amount: BigInt.from(50000),
      scriptPubKey: ours.toScriptPubKey(),
      bip32derivationPath: fingerprint == null
          ? null
          : [
              btc.PsbtInputBip32DerivationPath(
                fingerprint: fingerprint,
                indexes: indexes,
                publicKey: publicKey,
              ),
            ],
    ),
  );
  builder.addOutput(
    btc.PsbtTransactionOutput(
      amount: BigInt.from(30000),
      address: btc.P2wpkhAddress.fromAddress(
        address: 'tb1qw508d6qejxtdg4y5r3zarvary0c5xw7kxpjzsx',
        network: btc.BitcoinNetwork.testnet4,
      ),
    ),
  );
  builder.addOutput(
    btc.PsbtTransactionOutput.witnessV0(
      amount: BigInt.from(19800),
      address: ours,
      bip32derivationPath: fingerprint == null
          ? null
          : [
              btc.PsbtOutputBip32DerivationPath(
                fingerprint: fingerprint,
                indexes: indexes,
                publicKey: publicKey,
              ),
            ],
    ),
  );
  return StringUtils.decode(builder.toBytes(), encoding: StringEncoding.base64);
}

void main() {
  setUp(() => PhoneSecureVault.debugIterationsOverride = 2);
  tearDown(() => PhoneSecureVault.debugIterationsOverride = null);

  testWidgets(
    'corrupt Bitcoin data offers retry without replacing the wallet',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(430, 1400));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final store = InMemorySecureKeyValueStore();
      await tester.runAsync(() async {
        final vault = PhoneSecureVault(store: store);
        await vault.importWallet(mnemonic: bitcoinTestMnemonic, pin: '1234');
        vault.lock();
        await store.write(BitcoinKeyStore.storageKey, '{broken');
      });
      await tester.pumpWidget(
        MobileWalletDemoApp(
          locale: const Locale('ru'),
          store: store,
          blockchainProvider: _FakeBlockchainProvider(),
        ),
      );
      await tester.pumpAndSettle();
      await _tap(tester, find.text('Ethereum Mainnet'));
      await _tap(tester, find.text('Bitcoin'));
      expect(
        find.text('Данные кошелька на телефоне повреждены или не читаются.'),
        findsOne,
      );
      expect(find.text('Включить Bitcoin'), findsNothing);
      expect(await store.read(BitcoinKeyStore.storageKey), '{broken');
    },
  );

  testWidgets('Bitcoin exports and signs offline before the first read', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(430, 1400));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final store = InMemorySecureKeyValueStore();
    await tester.runAsync(() async {
      final vault = PhoneSecureVault(store: store);
      final wallet = await vault.importWallet(
        mnemonic: bitcoinTestMnemonic,
        pin: '1234',
      );
      vault.lock();
      await BitcoinKeyStore(store: store).remember(
        walletAddress: wallet.address,
        keys: BitcoinWalletKeys(accounts: bitcoinTestAccounts),
      );
    });
    final explorer = FakeBitcoinExplorer()..down = true;
    final client = explorer.client();
    addTearDown(client.close);
    await tester.pumpWidget(
      MobileWalletDemoApp(
        locale: const Locale('ru'),
        store: store,
        blockchainProvider: _FakeBlockchainProvider(),
        bitcoinClient: client,
        bitcoinReader: FakeBitcoinExplorer.reader(client),
      ),
    );
    await tester.pumpAndSettle();
    await _tap(tester, find.text('Ethereum Mainnet'));
    await _tap(tester, find.text('Bitcoin'));
    final requests = explorer.requests.length;

    await _tap(tester, find.text('AirGap: подпись PSBT'));
    await _tap(tester, find.text('Данные для координатора'));
    expect(_accountsQr, findsOneWidget);
    await _tap(tester, find.text('Данные для координатора'));

    final segwit = bitcoinTestAccount(BitcoinPurpose.bip84);
    final psbt = _coordinatorPsbt(
      segwit.owned(index: 9),
      master: segwit.masterFingerprint,
    );
    await tester.enterText(find.byType(TextField).last, psbt);
    await _tap(tester, find.text('Проверить перевод'));
    expect(find.text('0.000198 tBTC · сдача на ваш адрес'), findsOneWidget);
    await _tap(tester, find.text('Подписать'));
    await _confirmWithPin(tester, 'PSBT подписан.');
    expect(find.text('Покажите этот QR координатору.'), findsOneWidget);
    expect(explorer.requests, hasLength(requests));
    expect(explorer.broadcasts, isEmpty);
  });

  testWidgets(
    'Bitcoin: found at import, sends, speeds up and falls back to the cache',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(430, 1400));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final store = InMemorySecureKeyValueStore();
      final segwit = bitcoinTestAccount(BitcoinPurpose.bip84);
      final legacy = bitcoinTestAccount(BitcoinPurpose.bip44);
      final explorer = FakeBitcoinExplorer()
        ..coins[segwit.address(index: 0)] = [
          (txid: 'a' * 64, vout: 0, value: 100000),
        ]
        ..coins[legacy.address(index: 0)] = [
          (txid: 'b' * 64, vout: 1, value: 50000),
        ];
      final client = explorer.client();
      await tester.pumpWidget(
        MobileWalletDemoApp(
          locale: const Locale('ru'),
          store: store,
          blockchainProvider: _FakeBlockchainProvider(),
          bitcoinClient: client,
          bitcoinReader: FakeBitcoinExplorer.reader(client),
        ),
      );
      await tester.pumpAndSettle();
      await importBitcoinTestWallet(tester);

      // Bitcoin sits next to TON in the network picker, on from the import:
      // the search kept the account keys.
      await _tap(tester, find.text('Ethereum Mainnet'));
      await _tap(tester, find.text('Bitcoin'));
      expect(find.text('Включить Bitcoin'), findsNothing);
      final stored = await store.read(BitcoinKeyStore.storageKey);
      expect(stored, isNotNull);
      // Public keys only: the account keys, BIP-44 marked as used.
      expect(stored, contains(hex.encode(segwit.publicKey)));
      expect(
        jsonDecode(stored!),
        isA<Map<String, dynamic>>().having(
          (all) => (all.values.single as Map)['legacyUsed'],
          'legacyUsed',
          {'testnet4': true},
        ),
      );
      // The balance is the sum over both accounts; coins arrive at the first
      // unused BIP-84 address.
      expect(find.text(segwit.address(index: 1)), findsOneWidget);
      expect(find.text('0.0015'), findsOneWidget);

      await _tap(tester, find.text('Отправить'));
      await tester.enterText(
        find.byType(TextField).at(0),
        'tb1qw508d6qejxtdg4y5r3zarvary0c5xw7kxpjzsx',
      );
      await tester.enterText(find.byType(TextField).at(1), '0.0004');
      await _tap(tester, find.text('Проверить перевод'));
      // The larger coin alone pays: one P2WPKH input, as before.
      verifyTransferPreview(
        tester,
        id: 'BTC',
        recipient: 'tb1qw508d6qejxtdg4y5r3zarvary0c5xw7kxpjzsx',
        amount: '0.0004',
      );
      expect(
        find.text('Комиссия: 0.00000282 tBTC (2.0 сат/vB)'),
        findsOneWidget,
      );
      expect(find.text('Сдача на ваш адрес: 0.00059718 tBTC'), findsOneWidget);
      expect(explorer.broadcasts, isEmpty, reason: 'nothing before the PIN');

      await _tap(tester, find.text('Подписать и отправить'));
      await _confirmWithPin(tester, 'Перевод отправлен.');
      expect(explorer.broadcasts, hasLength(1));
      expect(explorer.broadcasts.single, startsWith('02000000000101'));
      // Change goes to the first BIP-84 change address.
      final changeScript = hex.encode(
        segwit
            .owned(change: true, index: 0)
            .baseAddress
            .toScriptPubKey()
            .toBytes(),
      );
      expect(explorer.broadcasts.single, contains(changeScript));
      expect(
        find.text('Последний перевод ждёт подтверждения.'),
        findsOneWidget,
      );
      expect(find.text(explorer.txid), findsOneWidget);

      // A waiting send can be sped up: the same coins, a higher fee.
      await _tap(tester, find.text('Ускорить'));
      expect(
        find.textContaining('Ускорить перевод: новая комиссия'),
        findsOneWidget,
      );
      await _confirmWithPin(tester, 'Перевод ускорен.');
      expect(explorer.broadcasts, hasLength(2));

      // With every explorer down the last read stays, marked, and sending
      // waits for a fresh one.
      explorer.down = true;
      await _tap(tester, find.byTooltip('Повторить'));
      expect(find.byIcon(Icons.cloud_off), findsOneWidget);
      expect(find.text('0.0015'), findsOneWidget);

      // Mainnet: the Mainnet accounts' bc1q address, real-money warning,
      // BTC, and the choice is remembered.
      explorer.down = false;
      await _tap(tester, find.text('Bitcoin testnet4'));
      await _tap(tester, find.text('Bitcoin Mainnet'));
      expect(await store.read(BitcoinChainPreference.storageKey), 'mainnet');
      expect(find.textContaining('Mainnet — настоящие биткоины'), findsOne);
      expect(
        find.text(
          bitcoinTestAccount(
            BitcoinPurpose.bip84,
            BitcoinChain.mainnet,
          ).address(index: 0),
        ),
        findsOneWidget,
      );
      expect(find.text('BTC'), findsOneWidget);
      expect(
        find.text('Последний перевод ждёт подтверждения.'),
        findsNothing,
        reason: 'the testnet4 send stays with testnet4',
      );

      // AirGap: a coordinator's PSBT for one of the wallet's addresses,
      // reviewed, signed on the shared sheet, answered by QR and — every
      // input being the wallet's — broadcast.
      await _tap(tester, find.text('Bitcoin Mainnet'));
      await _tap(tester, find.text('Bitcoin testnet4'));
      await _tap(tester, find.text('AirGap: подпись PSBT'));
      // A watching wallet such as Sparrow takes the accounts from the
      // coordinator's data: their QR and descriptors.
      await _tap(tester, find.text('Данные для координатора'));
      expect(_accountsQr, findsOneWidget);
      expect(find.text('BIP-44 · Legacy: дескриптор сдачи'), findsOneWidget);
      final copied = <String>[];
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          if (call.method == 'Clipboard.setData') {
            copied.add(
              (call.arguments as Map<Object?, Object?>)['text']! as String,
            );
          }
          return null;
        },
      );
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          null,
        ),
      );
      // The first «Копировать» is BIP-84's receive descriptor.
      await tester.ensureVisible(find.text('Копировать').first);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Копировать').first);
      await tester.pumpAndSettle();
      expect(copied, [BitcoinAccountExport.descriptor(segwit)]);
      expect(
        copied.single,
        startsWith(
          "wpkh([${segwit.masterFingerprint.toRadixString(16).padLeft(8, '0')}/84h/1h/0h]tpub",
        ),
      );
      expect(
        copied.single,
        endsWith(
          '/0/*)#${BitcoinAccountExport.checksum(copied.single.split('#').first)}',
        ),
      );
      await _tap(tester, find.text('Данные для координатора'));
      // Sparrow's PSBT for an address the wallet has not read yet: its
      // derivation record names it.
      final psbt = _coordinatorPsbt(
        segwit.owned(index: 9),
        master: segwit.masterFingerprint,
      );
      await tester.enterText(find.byType(TextField).last, psbt);
      await _tap(tester, find.text('Проверить перевод'));
      expect(find.text('С ваших адресов: 0.0005 tBTC'), findsOneWidget);
      expect(find.text('Комиссия: 0.000002 tBTC'), findsOneWidget);
      expect(find.text('0.000198 tBTC · сдача на ваш адрес'), findsOneWidget);
      await _tap(tester, find.text('Подписать'));
      await _confirmWithPin(tester, 'PSBT подписан.');
      expect(find.text('Покажите этот QR координатору.'), findsOneWidget);
      final before = explorer.broadcasts.length;
      await _tap(tester, find.text('Отправить в сеть'));
      expect(explorer.broadcasts, hasLength(before + 1));
      expect(explorer.broadcasts.last, startsWith('02000000000101'));
      expect(find.text('Отправлено: ${explorer.txid}'), findsOneWidget);
      await _tap(tester, find.byType(BackButton));

      // It waits on the page in place of the earlier send, and the wallet
      // can rebuild it: one payee, change back, the RBF signal.
      final waiting =
          jsonDecode(
                (await store.read(
                  'wallet.bitcoin.pending.v2.${hex.encode(segwit.publicKey)}',
                ))!,
              )
              as Map<String, dynamic>;
      expect(
        waiting['recipient'],
        'tb1qw508d6qejxtdg4y5r3zarvary0c5xw7kxpjzsx',
      );
      expect((waiting['inputs'] as List).single['txid'], 'd' * 64);
      expect(
        find.text('Последний перевод ждёт подтверждения.'),
        findsOneWidget,
      );
      expect(find.text('Ускорить'), findsOneWidget);

      // Leaving the page stops its confirmation polling.
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}

/// The accounts' QR for a watching wallet, by its semantics label.
final _accountsQr = find.byWidgetPredicate(
  (widget) =>
      widget is Semantics &&
      widget.properties.label == 'QR счетов для Sparrow.',
);
