import 'dart:convert';

// Flutter 3.50 migration is tracked in docs/PLAN.md.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:mobile_wallet_demo/l10n/app_localizations.dart';
import 'package:mobile_wallet_demo/src/app.dart';
import 'package:mobile_wallet_demo/src/blockchain/blockchain_provider.dart';
import 'package:mobile_wallet_demo/src/blockchain/network_config.dart';
import 'package:mobile_wallet_demo/src/key_storage/custody_backend.dart';
import 'package:mobile_wallet_demo/src/key_storage/phone_secure_vault.dart';
import 'package:mobile_wallet_demo/src/key_storage/phone_ton_vault.dart';
import 'package:mobile_wallet_demo/src/key_storage/rutoken_ton_vault.dart';
import 'package:mobile_wallet_demo/src/key_storage/secure_key_value_store.dart';
import 'package:mobile_wallet_demo/src/ton/ton_account.dart';
import 'package:mobile_wallet_demo/src/ton/ton_assets.dart';
import 'package:mobile_wallet_demo/src/ton/ton_center_client.dart';
import 'package:mobile_wallet_demo/src/ton/ton_network.dart';
import 'package:mobile_wallet_demo/src/ton/ton_network_preference.dart';
import 'package:mobile_wallet_demo/src/ton/ton_requests.dart';
import 'package:mobile_wallet_demo/src/ton/ton_wallet_controller.dart';
import 'package:mobile_wallet_demo/src/ton/ton_wallet_versions.dart';
import 'package:ton_dart/ton_dart.dart'
    show beginCell, Cell, CommonMessageInfoExternalIn, Message, TonAddress;

import '../qa170/transfer_checks.dart';
import '../qa_upgrade/verified_paste.dart';
import 'fixtures/phone_wallet_fixture.dart';
import 'fixtures/qa_link_paste.dart';
import 'package:convert/convert.dart';

// The phone key's W5 wallet ([phoneTonPublicKey]) on each network.
const _address = '0QAv8yxABtwIU3PWbF9IaoqHU3bxnwQULF284VGebGTTG8-4';
const _publicKey = phoneTonPublicKey;
final _master = '0:${'22' * 32}';
final _mainnetOwner = TonAddress(
  'UQDgqUrPw2Cf81f34ZhbBxzfEfjKhTSYGkYLma7zuWcXiYxq',
);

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

/// Opens the TON page from the wallet's network picker.
Future<void> _openTon(WidgetTester tester) async {
  await tester.tap(find.text('Ethereum Mainnet'));
  await tester.pumpAndSettle();
  await tester.tap(find.text('TON').last);
  await tester.pumpAndSettle();
}

void main() {
  testWidgets(
    'TON starts on Mainnet and restores an explicit network after restart',
    (tester) async {
      final store = _NetworkStore();
      await seedPhoneWallet(tester, store);
      final reads = <(String, String?)>[];
      final client = TonCenterClient(
        requestInterval: Duration.zero,
        client: MockClient((request) async {
          final url = request.url;
          if (url.path.endsWith('/getAddressInformation')) {
            reads.add((url.host, url.queryParameters['address']));
            return http.Response(
              '{"ok":true,"result":{"state":"nonexist","balance":"0"}}',
              200,
            );
          }
          if (url.path.endsWith('/jettons/history')) {
            return http.Response('{"operations":[]}', 200);
          }
          if (url.path.endsWith('/jettons')) {
            return http.Response('{"balances":[]}', 200);
          }
          throw StateError('Unexpected TON RPC request');
        }),
      );
      addTearDown(client.close);

      Future<void> openApp() async {
        reads.clear();
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpWidget(
          MobileWalletDemoApp(
            store: store,
            tonClient: client,
            blockchainProvider: _FakeBlockchainProvider(),
            locale: const Locale('ru'),
          ),
        );
        await tester.pumpAndSettle();
        await _openTon(tester);
      }

      final selector = find.byType(DropdownButton<TonNetwork>);
      final mainnetRead = ('toncenter.com', _mainnetOwner.toRawAddress());
      final testnetRead = (
        'testnet.toncenter.com',
        TonAddress(_address).toRawAddress(),
      );
      // v3R2 and v4R2 have one address on both networks.
      final older = {
        for (final version in [TonWalletVersion.v3r2, TonWalletVersion.v4r2])
          TonAccount(hex.decode(_publicKey), version: version).rawAddress,
      };
      // The page reads the W5 wallet; the older versions are looked up once
      // per network and remembered.
      List<(String, String?)> w5Reads() =>
          reads.where((read) => !older.contains(read.$2)).toList();
      Set<String> olderLookups() => {
        for (final read in reads)
          if (older.contains(read.$2)) read.$1,
      };
      await openApp();
      final l10n = AppLocalizations.of(tester.element(selector));
      expect(
        tester.widget<DropdownButton<TonNetwork>>(selector).value,
        TonNetwork.mainnet,
      );
      expect(w5Reads(), [mainnetRead]);
      expect(olderLookups(), {'toncenter.com'});
      expect(await store.read(TonNetworkPreference.storageKey), isNull);

      store.rejectSave = true;
      await _selectNetwork(tester, l10n.tonNetwork);
      expect(
        tester.widget<DropdownButton<TonNetwork>>(selector).value,
        TonNetwork.mainnet,
      );
      expect(find.text(l10n.tonNetworkPreferenceUnavailable), findsOneWidget);
      expect(w5Reads(), [mainnetRead]);

      store.rejectSave = false;
      await _selectNetwork(tester, l10n.tonNetwork);
      expect(await store.read(TonNetworkPreference.storageKey), 'testnet');
      expect(w5Reads(), [mainnetRead, testnetRead]);
      expect(olderLookups(), {'toncenter.com', 'testnet.toncenter.com'});

      await openApp();
      expect(
        tester.widget<DropdownButton<TonNetwork>>(selector).value,
        TonNetwork.testnet,
      );
      expect(reads, [testnetRead]);
      await _selectNetwork(tester, l10n.tonMainnet);
      expect(await store.read(TonNetworkPreference.storageKey), 'mainnet');

      await openApp();
      expect(reads, [mainnetRead]);
      await store.write(TonNetworkPreference.storageKey, 'unknown');
      await openApp();
      expect(reads, [mainnetRead]);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets('keys already on a card are adopted as TON wallets', (
    tester,
  ) async {
    final store = InMemorySecureKeyValueStore();
    final card = _TonCard();
    final versions = TonWalletVersionStore(store);
    final older = TonAccount(
      hex.decode(_TonCard.publicKey),
      version: TonWalletVersion.v4r2,
    );
    var olderActive = false;
    final client = TonCenterClient(
      requestInterval: Duration.zero,
      client: MockClient((request) async {
        final url = request.url;
        if (url.path.endsWith('/jettons')) {
          return http.Response('{"balances":[]}', 200);
        }
        final active =
            olderActive && url.queryParameters['address'] == older.rawAddress;
        return http.Response(
          jsonEncode({
            'ok': true,
            'result': url.pathSegments.last == 'getAddressInformation'
                ? {'state': active ? 'active' : 'nonexist', 'balance': '0'}
                : [],
          }),
          200,
        );
      }),
    );
    addTearDown(client.close);
    await tester.pumpWidget(
      MobileWalletDemoApp(
        store: store,
        rutokenNativeAdapter: card,
        tonClient: client,
        locale: const Locale('ru'),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('TON'));
    await tester.pumpAndSettle();
    final l10n = AppLocalizations.of(
      tester.element(find.text('TON Mainnet').first),
    );
    await tester.tap(find.text(l10n.tonAdoptCard));
    await tester.pumpAndSettle();
    expect(find.text(l10n.tonAdoptCardBody), findsOneWidget);
    await tester.enterText(find.byType(TextField), '123456');
    await tester.tap(find.text(l10n.authConfirmAction));
    await tester.pumpAndSettle();
    expect(card.reads, 1);
    expect(card.closedSessions, 1);
    expect(await store.read(RutokenTonVault.storageKey), isNotNull);
    expect(await store.read(PhoneTonVault.storageKey), isNull);
    expect(find.text(l10n.tonCardOnlyBackup), findsOneWidget);

    expect(
      await versions.read(TonNetwork.mainnet, _TonCard.publicKey),
      isEmpty,
    );
    olderActive = true;
    await tester.tap(find.byTooltip(l10n.actionRetry));
    await tester.pumpAndSettle();
    expect(await versions.read(TonNetwork.mainnet, _TonCard.publicKey), {
      TonWalletVersion.v4r2,
    });
    expect(card.reads, 1);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('an older v4R2 wallet of the phone key is a wallet of its own', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(800, 1100);
    PhoneSecureVault.debugIterationsOverride = 1;
    addTearDown(() {
      tester.view.resetDevicePixelRatio();
      tester.view.resetPhysicalSize();
      PhoneSecureVault.debugIterationsOverride = null;
    });
    final store = InMemorySecureKeyValueStore();
    final v4 = TonAccount(
      hex.decode(_publicKey),
      version: TonWalletVersion.v4r2,
    );
    String? boc;
    final client = TonCenterClient(
      requestInterval: Duration.zero,
      client: MockClient((request) async {
        if (request.url.path.endsWith('/jettons/history')) {
          return http.Response('{"operations":[]}', 200);
        }
        if (request.url.path.endsWith('/jettons')) {
          return http.Response('{"balances":[]}', 200);
        }
        final address = request.url.queryParameters['address'];
        final ours = address == v4.rawAddress;
        final Object result;
        switch (request.url.pathSegments.last) {
          case 'getAddressInformation':
            result = ours
                ? {'balance': '5000000000', 'state': 'active'}
                : {'balance': '0', 'state': 'nonexist'};
          case 'getWalletInformation':
            expect(ours, isTrue);
            result = {
              'balance': '5000000000',
              'seqno': 3,
              'account_state': 'active',
              'wallet_type': 'wallet v4 r2',
            };
          case 'getTransactions':
            result = [];
          case 'estimateFee':
            result = {
              'source_fees': {
                'in_fwd_fee': 500000,
                'storage_fee': 0,
                'gas_fee': 3500000,
                'fwd_fee': 1000000,
              },
            };
          case 'sendBoc':
            boc = (jsonDecode(request.body) as Map)['boc'] as String;
            result = {'@type': 'ok'};
          default:
            throw StateError('Unexpected TON RPC request');
        }
        return http.Response(jsonEncode({'ok': true, 'result': result}), 200);
      }),
    );
    addTearDown(client.close);

    await seedPhoneWallet(tester, store);
    await tester.pumpWidget(
      MobileWalletDemoApp(
        store: store,
        tonClient: client,
        blockchainProvider: _FakeBlockchainProvider(),
        locale: const Locale('ru'),
      ),
    );
    await tester.pumpAndSettle();
    await _openTon(tester);
    final l10n = AppLocalizations.of(
      tester.element(find.text('TON Mainnet').first),
    );
    await _selectNetwork(tester, l10n.tonNetwork);
    // The network's first visit looks up the key's older versions and
    // remembers them.
    await _pumpUntil(
      tester,
      () async =>
          await store.read('wallet.ton.versions.v1.testnet.$_publicKey') ==
          '["v4r2"]',
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byType(DropdownButtonFormField<TonWalletSelection>));
    await tester.pumpAndSettle();
    final phone = '${l10n.tonPhone} · ${l10n.tonKeyNative} · ';
    expect(
      find.textContaining('$phone${_address.substring(0, 6)}…'),
      findsWidgets,
    );
    await tester.tap(find.textContaining('${phone}v4R2 · ').last);
    await tester.pumpAndSettle();
    expect(find.text('5'), findsOneWidget);

    await tester.tap(find.text(l10n.actionReceive));
    await tester.pumpAndSettle();
    expect(
      find.byWidgetPredicate(
        (widget) =>
            widget is SelectableText &&
            widget.data == v4.onNetwork(TonNetwork.testnet).address,
      ),
      findsOneWidget,
    );
    await tester.tap(find.text(l10n.actionClose));
    await tester.pumpAndSettle();

    await tester.tap(find.text(l10n.actionSend));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).at(0), '0:${'11' * 32}');
    await tester.enterText(find.byType(TextField).at(1), '1');
    await tester.tap(find.text(l10n.transferPreviewAction));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), '123456');
    await tester.tap(find.text(l10n.transferSignAndSend));
    await _pumpUntil(tester, () async => boc != null);
    await tester.pumpAndSettle();
    expect(find.text(l10n.tonSubmitted), findsOneWidget);
    // v4R2's external message: to the v4R2 contract, the signature first,
    // then its subwallet and the seqno the wallet reported.
    final sent = Message.deserialize(Cell.fromBase64(boc!).beginParse());
    expect(
      (sent.info as CommonMessageInfoExternalIn).dest.toRawAddress(),
      v4.rawAddress,
    );
    final body = sent.body.beginParse()..loadBuffer(64);
    expect(body.loadUint32(), 698983191);
    body.loadUint32(); // Deadline.
    expect(body.loadUint32(), 3);
    await tester.tap(find.text(l10n.actionClose));
    await tester.pumpAndSettle();

    // Tonkeeper's signer pairs with W5 only.
    await tester.tap(find.text(l10n.tonAirGap));
    await tester.pumpAndSettle();
    expect(find.text(l10n.errTonAirGapW5Only), findsOneWidget);
    expect(find.text(l10n.tonKeeperPair), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    'TON wallet signs Testnet GRAM and reviews a Mainnet Jetton transfer',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(800, 1100);
      PhoneSecureVault.debugIterationsOverride = 1;
      addTearDown(() {
        tester.view.resetDevicePixelRatio();
        tester.view.resetPhysicalSize();
        PhoneSecureVault.debugIterationsOverride = null;
      });
      final store = InMemorySecureKeyValueStore();
      var broadcasts = 0;
      final client = TonCenterClient(
        requestInterval: Duration.zero,
        client: MockClient((request) async {
          if (request.url.path.endsWith('/jettons/history')) {
            return http.Response('{"operations":[]}', 200);
          }
          if (request.url.path.endsWith('/jettons')) {
            return http.Response(
              jsonEncode({
                'balances': [
                  if (request.url.host == 'tonapi.io')
                    {
                      'balance': '2500000',
                      'jetton': {
                        'address': _master,
                        'symbol': 'JET',
                        'name': 'Demo Jetton',
                        'decimals': 6,
                      },
                    },
                ],
              }),
              200,
            );
          }
          final Object result;
          switch (request.url.pathSegments.last) {
            case 'getAddressInformation':
              result = {'balance': '4000000000', 'state': 'active'};
            case 'getWalletInformation':
              result = {
                'balance': '4000000000',
                'seqno': 3,
                'account_state': 'active',
                'wallet_type': 'wallet v5 r1',
              };
            case 'getTransactions':
              result = [];
            case 'estimateFee':
              result = {
                'source_fees': {
                  'in_fwd_fee': 500000,
                  'storage_fee': 0,
                  'gas_fee': 3500000,
                  'fwd_fee': 1000000,
                },
              };
            case 'runGetMethod':
              expect(request.url.host, 'toncenter.com');
              final input = jsonDecode(request.body) as Map;
              Object addressCell(String value) => [
                'cell',
                {
                  'bytes': beginCell()
                      .storeAddress(TonAddress(value))
                      .endCell()
                      .toBase64(),
                },
              ];
              result = {
                'exit_code': 0,
                'stack': [
                  if (input['method'] == 'get_wallet_address')
                    addressCell('0:${'33' * 32}')
                  else ...[
                    ['num', '2500000'],
                    addressCell(_mainnetOwner.toRawAddress()),
                    addressCell(_master),
                  ],
                ],
              };
            case 'sendBoc':
              broadcasts++;
              expect(request.url.host, 'testnet.toncenter.com');
              expect((jsonDecode(request.body) as Map)['boc'], isA<String>());
              result = {'@type': 'ok'};
            default:
              throw StateError('Unexpected TON RPC request');
          }
          return http.Response(jsonEncode({'ok': true, 'result': result}), 200);
        }),
      );
      addTearDown(client.close);

      await seedPhoneWallet(tester, store);
      await tester.pumpWidget(
        MobileWalletDemoApp(
          store: store,
          tonClient: client,
          blockchainProvider: _FakeBlockchainProvider(),
          locale: const Locale('ru'),
        ),
      );
      await tester.pumpAndSettle();
      await _openTon(tester);
      final l10n = AppLocalizations.of(
        tester.element(find.text('TON Mainnet').first),
      );
      await _selectNetwork(tester, l10n.tonNetwork);
      await tester.pumpAndSettle();
      expect(find.text('GRAM'), findsOneWidget);

      await tester.tap(find.text(l10n.actionReceive));
      await tester.pumpAndSettle();
      expect(
        find.byWidgetPredicate(
          (widget) => widget is SelectableText && widget.data == _address,
        ),
        findsOneWidget,
      );
      await tester.tap(find.text(l10n.actionClose));
      await tester.pumpAndSettle();

      await tester.tap(find.text(l10n.actionSend));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField).at(0), '0:${'11' * 32}');
      await tester.enterText(find.byType(TextField).at(1), '0');
      await tester.tap(find.text(l10n.transferPreviewAction));
      await tester.pumpAndSettle();
      expect(find.text('Сумма должна быть больше нуля.'), findsOneWidget);
      await tester.enterText(find.byType(TextField).at(1), '1,25');
      await tester.tap(find.text(l10n.transferPreviewAction));
      await tester.pumpAndSettle();
      expect(find.text(l10n.wcAmountLine('1.25', 'GRAM')), findsOneWidget);
      verifyTransferPreview(
        tester,
        id: 'TON',
        recipient: TonNetwork.testnet.friendly(TonAddress('0:${'11' * 32}')),
        amount: '1.25',
      );
      expect(broadcasts, 0);
      // The phone PIN rule holds here too, with the way in for an earlier PIN.
      await tester.enterText(find.byType(TextField), '12a4');
      await tester.tap(find.text(l10n.transferSignAndSend));
      await tester.pumpAndSettle();
      expect(find.text(l10n.errPinFormat(4, 12)), findsOneWidget);
      expect(find.text(l10n.pinEarlierLink(12)), findsOneWidget);
      await tester.enterText(find.byType(TextField), '123456');
      await tester.tap(find.text(l10n.transferSignAndSend));
      await _pumpUntil(tester, () async => broadcasts == 1);
      await tester.pumpAndSettle();
      expect(find.text(l10n.tonSubmitted), findsOneWidget);
      expect(broadcasts, 1);

      await tester.tap(find.text(l10n.actionClose));
      await tester.pumpAndSettle();
      await _selectNetwork(tester, l10n.tonMainnet);
      expect(find.text('2.5 JET'), findsOneWidget);
      await tester.tap(find.text(l10n.actionSend));
      await tester.pumpAndSettle();
      await tester.tap(find.byType(DropdownButtonFormField<TonJetton>));
      await tester.pumpAndSettle();
      await tester.tap(find.textContaining('JET · Jetton').last);
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField).at(0), '0:${'11' * 32}');
      await tester.enterText(find.byType(TextField).at(1), '0,0');
      await tester.tap(find.text(l10n.transferPreviewAction));
      await tester.pumpAndSettle();
      expect(find.text('Сумма должна быть больше нуля.'), findsOneWidget);
      await tester.enterText(find.byType(TextField).at(1), '1,250001');
      await tester.tap(find.text(l10n.transferPreviewAction));
      await tester.pumpAndSettle();
      expect(find.text(l10n.wcAmountLine('1.250001', 'JET')), findsOneWidget);
      expect(
        find.byWidgetPredicate(
          (widget) => widget is SelectableText && widget.data == _master,
        ),
        findsOneWidget,
      );
      expect(
        find.text('${l10n.tonJettonAttachment} · 0.1 GRAM'),
        findsOneWidget,
      );
      expect(find.text('${l10n.tonWalletFee} · 0.005 GRAM'), findsOneWidget);
      expect(broadcasts, 1);

      await tester.tap(find.text(l10n.actionClose));
      await tester.pumpAndSettle();
      await tester.tap(find.text(l10n.tonAirGap));
      await tester.pumpAndSettle();
      final offlineAccount = TonAccount(
        hex.decode(_publicKey),
        network: TonNetwork.mainnet,
      );
      final offlinePayment = TonTransactionRequest.parse(
        account: offlineAccount,
        payload: {
          'messages': [
            {'address': _mainnetOwner.address, 'amount': '12345'},
          ],
        },
      );
      final offlineRequest = TonWalletRequest.create(
        account: offlineAccount,
        seqno: 3,
        validUntil: DateTime.now().millisecondsSinceEpoch ~/ 1000 + 180,
        messages: offlinePayment.messages,
      );
      final link = Uri(
        scheme: 'tonsign',
        host: 'v1',
        path: '/',
        queryParameters: {
          'pk': offlineAccount.publicKeyHex,
          'tn': '-239',
          'v': 'v5r1',
          'body': offlineRequest.body.toHex(),
        },
      ).toString();
      await pasteTestLink(tester, link);
      expect(
        tester
            .widget<TextField>(
              find.widgetWithText(TextField, l10n.tonKeeperLink),
            )
            .controller!
            .text,
        link,
      );
      await tester.tap(find.text(l10n.transferPreviewAction));
      await tester.pumpAndSettle();
      expect(find.text(l10n.tonOfflineReview), findsOneWidget);
      expect(
        find.text(l10n.wcAmountLine('0.000012345', 'GRAM')),
        findsOneWidget,
      );
      await enterVerifiedText(
        tester,
        find.widgetWithText(TextField, l10n.pinLabel),
        '123456',
      );
      await tester.tap(find.text(l10n.tonOfflineSign));
      await _pumpUntil(
        tester,
        () async => find.text(l10n.tonKeeperSignature).evaluate().isNotEmpty,
      );
      expect(broadcasts, 1);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}

class _NetworkStore extends InMemorySecureKeyValueStore {
  bool rejectSave = false;

  @override
  Future<void> write(String key, String value) async {
    if (rejectSave && key == TonNetworkPreference.storageKey) {
      throw StateError('Network preference write failed');
    }
    await super.write(key, value);
  }
}

Future<void> _selectNetwork(WidgetTester tester, String label) async {
  await tester.tap(find.byType(DropdownButton<TonNetwork>));
  await tester.pumpAndSettle();
  await tester.tap(find.text(label).last);
  await tester.pumpAndSettle();
}

class _TonCard implements RutokenTonAdapter {
  static const publicKey =
      'f6c450a16bb1c514e22f1977e390a3025599aa1e7b00068a6aacf2119484c1bd';

  int reads = 0;
  int closedSessions = 0;

  @override
  Future<RutokenNativeSession> openSession({required String pin}) async =>
      RutokenNativeSession(
        id: 'ui-test',
        openedAtUtc: DateTime.utc(2026),
        serial: 'test-card',
      );

  @override
  Future<List<RutokenTonKey>> readTonKeys(RutokenNativeSession session) async {
    reads++;
    return [
      RutokenTonKey(
        id: List<int>.filled(16, 9),
        publicKey: hex.decode(publicKey),
        generatedOnCard: true,
      ),
    ];
  }

  @override
  Future<void> closeSession(RutokenNativeSession session) async =>
      closedSessions++;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Future<void> _pumpUntil(
  WidgetTester tester,
  Future<bool> Function() ready,
) async {
  final deadline = DateTime.now().add(const Duration(seconds: 10));
  while (!await ready()) {
    if (DateTime.now().isAfter(deadline)) {
      fail('The TON wallet operation timed out');
    }
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pump(const Duration(milliseconds: 20));
  }
}
