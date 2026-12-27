// TON requests over WalletConnect: Связи names the wallet each one was sent
// to and opens that wallet, on its network, with its connections.
import 'dart:convert';

import 'package:convert/convert.dart';
// Flutter 3.50 migration is tracked in docs/PLAN.md.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:mobile_wallet_demo/src/app.dart';
import 'package:mobile_wallet_demo/src/blockchain/blockchain_provider.dart';
import 'package:mobile_wallet_demo/src/blockchain/network_config.dart';
import 'package:mobile_wallet_demo/src/key_storage/phone_secure_vault.dart';
import 'package:mobile_wallet_demo/src/key_storage/phone_ton_vault.dart';
import 'package:mobile_wallet_demo/src/key_storage/secure_key_value_store.dart';
import 'package:mobile_wallet_demo/src/ton/ton_account.dart';
import 'package:mobile_wallet_demo/src/ton/ton_center_client.dart';
import 'package:mobile_wallet_demo/src/ton/ton_network.dart';
import 'package:mobile_wallet_demo/src/ton/ton_network_preference.dart';
import 'package:mobile_wallet_demo/src/ton/ton_requests.dart';
import 'package:mobile_wallet_demo/src/walletconnect/reown_wallet_connect_service.dart';
import 'package:reown_walletkit/reown_walletkit.dart';

import 'fixtures/phone_wallet_fixture.dart';
import 'fixtures/reown_relay_fake.dart';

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
    fetchedAtUtc: DateTime.utc(2026, 12, 26),
    tokenBalances: const <TokenBalanceSnapshot>[],
    recentTransactions: const <RecentTransactionSnapshot>[],
  );
}

/// The relay with a session for every account in [accounts] (CAIP-10), each
/// with a dApp of its own, named in order.
class _TonDapps implements IReownWalletKit {
  _TonDapps(this.accounts);

  final List<String> accounts;
  final responses = <JsonRpcResponse>[];
  final responseTopics = <String>[];

  @override
  final FakeReownCore core = FakeReownCore();
  @override
  final Event<SessionProposalEvent> onSessionProposal = Event();
  @override
  final Event<SessionRequestEvent> onSessionRequest = Event();
  @override
  final Event<SessionConnect> onSessionConnect = Event();
  @override
  final Event<SessionDelete> onSessionDelete = Event();

  @override
  Map<String, SessionData> getActiveSessions() => {
    for (final (index, account) in accounts.indexed)
      'topic-$index': SessionData(
        topic: 'topic-$index',
        pairingTopic: 'pairing-$index',
        relay: Relay('irn'),
        expiry: 4102444800,
        acknowledged: true,
        controller: 'wallet-key',
        namespaces: {
          'ton': Namespace(
            chains: [account.substring(0, account.lastIndexOf(':'))],
            accounts: [account],
            methods: ['ton_signData'],
            events: [],
          ),
        },
        self: ConnectionMetadata(publicKey: 'wallet-key', metadata: _named(0)),
        peer: ConnectionMetadata(
          publicKey: 'dapp-key-$index',
          metadata: _named(index),
        ),
      ),
  };

  static PairingMetadata _named(int index) => PairingMetadata(
    name: 'dApp $index',
    description: '',
    url: 'https://dapp$index.example',
    icons: const [],
  );

  /// The dApp of session [index] asks for a signature.
  void ask(int id, int index) {
    final account = accounts[index];
    onSessionRequest.broadcast(
      SessionRequestEvent(
        id,
        'topic-$index',
        'ton_signData',
        account.substring(0, account.lastIndexOf(':')),
        {'type': 'text', 'text': 'Hello $id'},
        TransportType.relay,
      ),
    );
  }

  @override
  Future<void> respondSessionRequest({
    required String topic,
    required JsonRpcResponse response,
  }) async {
    responseTopics.add(topic);
    responses.add(response);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

String _ends(String address) =>
    '${address.substring(0, 6)}…${address.substring(address.length - 4)}';

void main() {
  final native = TonAccount(hex.decode(phoneTonPublicKey));
  final slip10 = TonAccount(hex.decode(phoneTonSlip10PublicKey));
  String address(TonAccount account, TonNetwork network) =>
      account.onNetwork(network).address;
  String caip(TonAccount account, TonNetwork network) =>
      '${network.caipId}:${address(account, network)}';

  setUp(() => PhoneSecureVault.debugIterationsOverride = 1);
  tearDown(() => PhoneSecureVault.debugIterationsOverride = null);

  Future<void> tap(WidgetTester tester, Finder finder) async {
    await tester.ensureVisible(finder.last);
    await tester.pumpAndSettle();
    await tester.tap(finder.last);
    await tester.pumpAndSettle();
  }

  /// The app with the phone wallet whose phrase gives both TON keys.
  Future<InMemorySecureKeyValueStore> open(
    WidgetTester tester,
    IReownWalletKit kit,
  ) async {
    await tester.binding.setSurfaceSize(const Size(430, 1200));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final store = InMemorySecureKeyValueStore();
    await seedPhoneWallet(tester, store);
    await tester.runAsync(
      () => PhoneTonVault(
        vault: PhoneSecureVault(store: store),
        store: store,
      ).recoverPublicKeys(pin: phoneTestPin),
    );
    final client = TonCenterClient(
      requestInterval: Duration.zero,
      client: MockClient((request) async {
        final path = request.url.path;
        if (path.endsWith('/getAddressInformation')) {
          return http.Response(
            '{"ok":true,"result":{"state":"nonexist","balance":"0"}}',
            200,
          );
        }
        return http.Response(
          jsonEncode(
            path.endsWith('/history') ? {'operations': []} : {'balances': []},
          ),
          200,
        );
      }),
    );
    addTearDown(client.close);
    final service = ReownWalletConnectService.withKit(kit, listen: true);
    addTearDown(service.dispose);
    await tester.pumpWidget(
      MobileWalletDemoApp(
        locale: const Locale('ru'),
        store: store,
        tonClient: client,
        blockchainProvider: _FakeBlockchainProvider(),
        walletConnectService: service,
      ),
    );
    await tester.pumpAndSettle();
    return store;
  }

  testWidgets('one phrase, two W5 wallets: the list names the key and the '
      'address of each', (tester) async {
    await open(tester, _TonDapps([]));
    await tap(tester, find.text('Ethereum Mainnet'));
    await tap(tester, find.text('TON'));
    final first =
        'На этом телефоне · ключ TON · '
        '${_ends(address(native, TonNetwork.mainnet))}';
    final second =
        'На этом телефоне · SLIP-10 · '
        '${_ends(address(slip10, TonNetwork.mainnet))}';
    expect(first, isNot(second));
    expect(find.text(first), findsWidgets);
    await tap(tester, find.text(first));
    await tap(tester, find.text(second));
    expect(find.text(second), findsWidgets);
    await tap(tester, find.text('Получить'));
    expect(find.text(address(slip10, TonNetwork.mainnet)), findsOneWidget);
  });

  testWidgets('Связи opens the wallet and the network of the request', (
    tester,
  ) async {
    // Neither is what the page shows by itself: Mainnet, the TON key first.
    final kit = _TonDapps([
      caip(native, TonNetwork.mainnet),
      caip(slip10, TonNetwork.testnet),
    ]);
    final store = await open(tester, kit);
    kit
      ..ask(7, 1)
      ..ask(8, 0)
      ..ask(9, 1);
    await tester.pumpAndSettle();
    await tap(tester, find.text('Связи'));

    // Each wallet has its row, with its dApp and its share of the requests.
    final testnetRow = find.widgetWithText(
      ListTile,
      'TON Testnet · ${_ends(address(slip10, TonNetwork.testnet))}',
    );
    final mainnetRow = find.widgetWithText(
      ListTile,
      'TON Mainnet · ${_ends(address(native, TonNetwork.mainnet))}',
    );
    expect(
      find.descendant(
        of: testnetRow,
        matching: find.text('dApp 1\nЖдут ответа: 2'),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: mainnetRow,
        matching: find.text('dApp 0\nЖдут ответа: 1'),
      ),
      findsOneWidget,
    );
    expect(find.widgetWithText(ListTile, 'TON'), findsNothing);

    await tap(tester, testnetRow);
    expect(find.text('Подключения TON'), findsWidgets);
    expect(find.text('ton_signData'), findsNWidgets(2));
    expect(find.text('TON Testnet'), findsWidgets);
    // Shown, not chosen: the next opening is on the remembered network.
    expect(await store.read(TonNetworkPreference.storageKey), isNull);

    await tap(tester, find.byTooltip('Отклонить запрос'));
    await tap(tester, find.byTooltip('Отклонить запрос'));
    expect(kit.responses.map((response) => response.id).toSet(), {7, 9});
    expect(find.text('ton_signData'), findsNothing);
  });

  testWidgets('two W5 keys on the same chain answer only their own session', (
    tester,
  ) async {
    const network = TonNetwork.testnet;
    final accounts = [native.onNetwork(network), slip10.onNetwork(network)];
    final kit = _TonDapps([for (final key in accounts) caip(key, network)]);
    final store = await open(tester, kit);
    // A JSON-RPC id is scoped to its session. Deliberately reuse it.
    kit
      ..ask(17, 0)
      ..ask(17, 1);
    await tester.pumpAndSettle();
    await tap(tester, find.text('Связи'));
    Finder row(TonAccount account) => find.widgetWithText(
      ListTile,
      'TON Testnet · ${_ends(account.address)}',
    );
    expect(row(accounts.first), findsOneWidget);
    expect(row(accounts.last), findsOneWidget);

    for (final index in [1, 0]) {
      final account = accounts[index];
      await tap(tester, row(account));
      expect(find.text('ton_signData'), findsOneWidget);
      // The connections sheet shows progress while the approval sheet is open.
      await tester.tap(find.text('ton_signData'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      expect(find.text('Hello 17'), findsOneWidget);
      final domain = 'dapp$index.example';
      expect(find.text(domain), findsOneWidget);
      await tester.enterText(find.byType(TextField).last, phoneTestPin);
      final sign = find.text('Подписать данные');
      await tester.ensureVisible(sign);
      await tester.pump();
      await tester.tap(sign);
      await tester.pumpAndSettle();
      expect(kit.responseTopics.last, 'topic-$index');
      final reply = kit.responses.last;
      expect(reply.id, 17);
      final data = reply.result as Map<String, Object?>;
      expect(data['address'], account.rawAddress);
      expect(data['domain'], domain);
      const payload = {'type': 'text', 'text': 'Hello 17'};
      expect(data['payload'], payload);
      final signature = base64Decode(data['signature'] as String);
      // Replay verification against the reviewed request and the session key.
      final request = TonSignData.parse(
        account: account,
        domain: domain,
        payload: payload,
      );
      await request.approve((digest) async {
        expect(await accounts[1 - index].verify(digest, signature), isFalse);
        return signature;
      }, timestamp: data['timestamp'] as int);
      expect(find.text('ton_signData'), findsNothing);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(row(account), findsNothing);
      expect(await store.read(TonNetworkPreference.storageKey), isNull);
    }
    expect(kit.responseTopics, ['topic-1', 'topic-0']);
  });

  testWidgets('a request for a wallet that is gone says so', (tester) async {
    // The public key of RFC 8032's first Ed25519 test vector.
    final other = TonAccount(
      hex.decode(
        'd75a980182b10ab7d54bfed3c964073a0ee172f3daa62325af021a68f707511a',
      ),
    );
    final kit = _TonDapps([caip(other, TonNetwork.mainnet)]);
    await open(tester, kit);
    kit.ask(7, 0);
    await tester.pumpAndSettle();
    await tap(tester, find.text('Связи'));
    await tap(tester, find.textContaining('TON Mainnet · '));
    expect(
      find.text(
        'Кошелька, которому отправлен запрос, нет на телефоне и среди '
        'добавленных карт.',
      ),
      findsOneWidget,
    );
    expect(find.text('ton_signData'), findsNothing);
  });
}
