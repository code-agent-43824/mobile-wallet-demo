import 'dart:convert';

import 'package:bitcoin_base/bitcoin_base.dart' as btc;
import 'package:blockchain_utils/blockchain_utils.dart'
    show StringUtils, StringEncoding;

// Flutter 3.50 migration is tracked in docs/PLAN.md.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:mobile_wallet_demo/src/app.dart';
import 'package:mobile_wallet_demo/src/bitcoin/bitcoin_chain_preference.dart';
import 'package:mobile_wallet_demo/src/bitcoin/bitcoin_explorer_client.dart';
import 'package:mobile_wallet_demo/src/bitcoin/bitcoin_network.dart';
import 'package:mobile_wallet_demo/src/bitcoin/bitcoin_psbt.dart';
import 'package:mobile_wallet_demo/src/blockchain/blockchain_provider.dart';
import 'package:mobile_wallet_demo/src/blockchain/network_config.dart';
import 'package:mobile_wallet_demo/src/key_storage/bitcoin_key_store.dart';
import 'package:mobile_wallet_demo/src/key_storage/phone_secure_vault.dart';
import 'package:mobile_wallet_demo/src/key_storage/secure_key_value_store.dart';
import 'package:mobile_wallet_demo/src/walletconnect/reown_wallet_connect_service.dart';

import 'fixtures/bitcoin_dapp_kit.dart';

const _testnet4 = BitcoinDappKit.testnet4;
const _recipient = 'tb1qw508d6qejxtdg4y5r3zarvary0c5xw7kxpjzsx';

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

/// One confirmed 100 000 sat coin for any address; any transaction accepted.
class _Explorer {
  final broadcasts = <String>[];
  final txid = 'c' * 64;

  BitcoinExplorerClient client() => BitcoinExplorerClient(
    client: MockClient((request) async {
      final path = request.url.path;
      if (request.method == 'POST' && path.endsWith('/tx')) {
        broadcasts.add(request.body);
        return http.Response(txid, 200);
      }
      if (path.endsWith('/utxo')) {
        return http.Response(
          jsonEncode([
            {
              'txid': 'a' * 64,
              'vout': 0,
              'value': 100000,
              'status': {'confirmed': true},
            },
          ]),
          200,
        );
      }
      if (path.endsWith('/txs')) return http.Response('[]', 200);
      if (path.endsWith('/fee-estimates')) {
        return http.Response('{"1": 3.0, "3": 2.0, "6": 1.0}', 200);
      }
      if (path.endsWith('/status')) {
        return http.Response('{"confirmed": false}', 200);
      }
      if (path.contains('/address/')) {
        return http.Response(
          jsonEncode({
            'chain_stats': {'funded_txo_sum': 100000, 'spent_txo_sum': 0},
            'mempool_stats': {'funded_txo_sum': 0, 'spent_txo_sum': 0},
          }),
          200,
        );
      }
      return http.Response('not found', 404);
    }),
  );
}

/// Badges with their count showing.
final _shownBadges = find.byWidgetPredicate(
  (widget) => widget is Badge && widget.isLabelVisible,
);

Future<void> _tap(WidgetTester tester, Finder finder) async {
  await tester.ensureVisible(finder.last);
  await tester.pumpAndSettle();
  await tester.tap(finder.last);
  await tester.pumpAndSettle();
}

Future<void> _confirmWithPin(WidgetTester tester, String result) async {
  for (final digit in '1234'.split('')) {
    await tester.tap(find.byKey(ValueKey<String>('pin-key-$digit')));
    await tester.pump();
  }
  await _tap(tester, find.text('Подтвердить'));
  expect(find.text(result), findsOneWidget);
  await _tap(tester, find.text('Продолжить'));
}

/// A dApp's PSBT spending one 50 000 sat coin of [account]: 30 000 sat
/// away, 19 800 sat back.
String _dappPsbt(BitcoinAccount account) {
  final builder = btc.PsbtBuilderV0.create();
  builder.addInput(
    btc.PsbtTransactionInput.witnessV0(
      outIndex: 0,
      txId: 'd' * 64,
      amount: BigInt.from(50000),
      scriptPubKey: account.segwitAddress.toScriptPubKey(),
    ),
  );
  builder.addOutput(
    btc.PsbtTransactionOutput(
      amount: BigInt.from(30000),
      address: btc.P2wpkhAddress.fromAddress(
        address: _recipient,
        network: btc.BitcoinNetwork.testnet4,
      ),
    ),
  );
  builder.addOutput(
    btc.PsbtTransactionOutput(
      amount: BigInt.from(19800),
      address: account.segwitAddress,
    ),
  );
  return StringUtils.decode(builder.toBytes(), encoding: StringEncoding.base64);
}

/// A wallet with Bitcoin turned on and a dApp connected from the Bitcoin
/// page on testnet4, left on its connections page.
Future<
  ({
    InMemorySecureKeyValueStore store,
    _Explorer explorer,
    BitcoinDappKit kit,
    ReownWalletConnectService service,
    BitcoinAccount account,
    List<Map<String, String>> addresses,
  })
>
_connected(WidgetTester tester) async {
  await tester.binding.setSurfaceSize(const Size(430, 1400));
  addTearDown(() => tester.binding.setSurfaceSize(null));
  final store = InMemorySecureKeyValueStore();
  final explorer = _Explorer();
  final kit = BitcoinDappKit();
  final service = ReownWalletConnectService.withKit(kit, listen: true);
  await tester.pumpWidget(
    MobileWalletDemoApp(
      locale: const Locale('ru'),
      store: store,
      blockchainProvider: _FakeBlockchainProvider(),
      bitcoinClient: explorer.client(),
      walletConnectService: service,
    ),
  );
  await tester.pumpAndSettle();
  await _tap(tester, find.text('Создать кошелёк'));
  final fields = find.byType(TextField);
  await tester.enterText(fields.at(0), '1234');
  await tester.enterText(fields.at(1), '1234');
  await _tap(tester, find.text('Создать кошелёк'));
  await _tap(tester, find.text('Я сохранил seed-фразу'));
  await _tap(tester, find.text('Пока без биометрии'));
  await _tap(tester, find.text('Ethereum Mainnet'));
  await _tap(tester, find.text('Bitcoin'));
  await _tap(tester, find.text('Включить Bitcoin'));
  await _confirmWithPin(tester, 'Bitcoin включён.');
  final keys =
      jsonDecode((await store.read(BitcoinKeyStore.storageKey))!)
          as Map<String, dynamic>;
  final account = BitcoinAccount(
    chain: BitcoinChain.testnet4,
    publicKeyHex: keys.values.single as String,
  );

  // Pairing from the Bitcoin page; the dApp gets this network's address.
  await _tap(tester, find.text('Подключения WalletConnect'));
  expect(find.text('Подключений и запросов нет.'), findsOneWidget);
  await tester.enterText(
    find.byType(TextField),
    'wc:pairing-topic@2?relay-protocol=irn&symKey=demo',
  );
  await _tap(tester, find.text('Подключить dApp'));
  await _tap(tester, find.text('Bitcoin dApp'));
  expect(find.text('btc.dapp.example'), findsOneWidget);
  await _tap(tester, find.text('Подключить dApp'));
  final namespace = kit.open['bitcoin-topic']!.namespaces['bip122']!;
  expect(namespace.chains, [_testnet4]);
  expect(namespace.accounts, [account.caipAccount]);
  final addresses = [
    {
      'address': account.address,
      'publicKey': account.publicKeyHex,
      'intention': 'payment',
    },
  ];
  expect(kit.properties, {'bip122_getAccountAddresses': jsonEncode(addresses)});
  expect(kit.events.single.name, 'bip122_addressesChanged');
  expect(find.text('Подключено'), findsOneWidget);
  return (
    store: store,
    explorer: explorer,
    kit: kit,
    service: service,
    account: account,
    addresses: addresses,
  );
}

void main() {
  setUp(() => PhoneSecureVault.debugIterationsOverride = 2);
  tearDown(() => PhoneSecureVault.debugIterationsOverride = null);

  testWidgets('Bitcoin WalletConnect: connects, answers addresses, signs a '
      'message and a PSBT, sends, refuses and disconnects', (tester) async {
    final (:store, :explorer, :kit, :service, :account, :addresses) =
        await _connected(tester);

    // Addresses are public: answered without a prompt.
    final asked = kit.ask('getAccountAddresses', {'account': account.address});
    await tester.pumpAndSettle();
    expect(kit.answer(asked).result, addresses);

    // A message, signed with the PIN.
    final message = kit.ask('signMessage', {
      'account': account.address,
      'message': 'Войти в Bitcoin dApp',
    });
    await tester.pumpAndSettle();
    await _tap(tester, find.text('Подпись сообщения'));
    expect(find.text('Войти в Bitcoin dApp'), findsOneWidget);
    await _tap(tester, find.text('Подписать'));
    await _confirmWithPin(tester, 'Сообщение подписано.');
    final signed = kit.answer(message).result as Map;
    expect(signed['address'], account.address);
    expect(signed['signature'], matches(RegExp(r'^2[789a][0-9a-f]{128}$')));

    // A PSBT, reviewed like AirGap and signed without broadcasting.
    final psbt = kit.ask('signPsbt', {
      'account': account.address,
      'psbt': _dappPsbt(account),
      'signInputs': [
        {
          'address': account.address,
          'index': 0,
          'sighashTypes': [1],
        },
      ],
    });
    await tester.pumpAndSettle();
    await _tap(tester, find.text('Подпись PSBT'));
    expect(find.text('С вашего адреса: 0.0005 tBTC'), findsOneWidget);
    expect(find.text('0.000198 tBTC · сдача на ваш адрес'), findsOneWidget);
    await _tap(tester, find.text('Подписать'));
    await _confirmWithPin(tester, 'PSBT подписан.');
    final psbtResult = kit.answer(psbt).result as Map;
    expect(psbtResult.containsKey('txid'), isFalse);
    expect(
      BitcoinPsbt.finalize(psbtResult['psbt'] as String).rawHex,
      startsWith('02000000000101'),
    );
    expect(explorer.broadcasts, isEmpty);

    // A transfer the wallet plans itself: fee at the normal speed.
    final transfer = kit.ask('sendTransfer', {
      'account': account.address,
      'recipientAddress': _recipient,
      'amount': '40000',
    });
    await tester.pumpAndSettle();
    await _tap(tester, find.text('Перевод по запросу dApp'));
    expect(find.text(_recipient), findsOneWidget);
    expect(find.text('Сумма: 0.0004 tBTC'), findsOneWidget);
    expect(find.text('Комиссия: 0.00000282 tBTC (2.0 сат/vB)'), findsOneWidget);
    await _tap(tester, find.text('Подписать и отправить'));
    await _confirmWithPin(tester, 'Перевод отправлен.');
    expect(kit.answer(transfer).result, {'txid': explorer.txid});
    expect(explorer.broadcasts.single, startsWith('02000000000101'));
    expect(kit.events, hasLength(2), reason: 'addresses announced again');

    // A PSBT the dApp asks to broadcast: sent, and waiting on the Bitcoin
    // page in place of the transfer; with no RBF signal it is never bumped.
    final broadcast = kit.ask('signPsbt', {
      'account': account.address,
      'psbt': _dappPsbt(account),
      'signInputs': [
        {'address': account.address, 'index': 0},
      ],
      'broadcast': true,
    });
    await tester.pumpAndSettle();
    await _tap(tester, find.text('Подпись PSBT'));
    expect(
      find.text('После подписи перевод сразу уйдёт в сеть.'),
      findsOneWidget,
    );
    await _tap(tester, find.text('Подписать и отправить'));
    await _confirmWithPin(tester, 'Перевод отправлен.');
    expect((kit.answer(broadcast).result as Map)['txid'], explorer.txid);
    expect(explorer.broadcasts, hasLength(2));
    expect(kit.events, hasLength(3));
    expect(
      jsonDecode(
        (await store.read(
          'wallet.bitcoin.pending.v1.testnet4.${account.address}',
        ))!,
      ),
      {'txid': explorer.txid},
    );

    // Refused before review, and rejected by the user.
    final bip322 = kit.ask('signMessage', {
      'account': account.address,
      'message': 'x',
      'protocol': 'bip322',
    });
    await tester.pumpAndSettle();
    await _tap(tester, find.text('Подпись сообщения'));
    expect(kit.answer(bip322).error?.code, -32602);
    expect(
      find.textContaining('protocol bip322 is not supported'),
      findsOneWidget,
    );
    final rejected = kit.ask('signMessage', {
      'account': account.address,
      'message': 'no',
    });
    await tester.pumpAndSettle();
    await _tap(tester, find.byTooltip('Отклонить запрос'));
    expect(kit.answer(rejected).error?.code, 5000);

    await _tap(tester, find.byTooltip('Отключить'));
    expect(kit.open, isEmpty);
    expect(find.text('Подключений и запросов нет.'), findsOneWidget);

    // The dApp's last send is tracked on the Bitcoin page like its own.
    await _tap(tester, find.byType(BackButton));
    expect(find.text('Последний перевод ждёт подтверждения.'), findsOneWidget);
    expect(find.text('Ускорить'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
    await service.dispose();
  });

  testWidgets('Bitcoin WalletConnect: a request waits in Связи, counted on '
      'the tab, and opens on its own network', (tester) async {
    final (:store, :kit, :service, :account, explorer: _, addresses: _) =
        await _connected(tester);

    // The page is left on Mainnet: the next opening would show Mainnet.
    await _tap(tester, find.byType(BackButton));
    await _tap(tester, find.text('Bitcoin testnet4'));
    await _tap(tester, find.text('Bitcoin Mainnet'));
    await _tap(tester, find.byType(BackButton));
    expect(_shownBadges, findsNothing);

    final asked = kit.ask('signMessage', {
      'account': account.address,
      'message': 'Из Связей',
    });
    await tester.pumpAndSettle();
    expect(
      find.descendant(of: _shownBadges, matching: find.text('1')),
      findsOneWidget,
    );

    await _tap(tester, find.text('Связи'));
    expect(find.text('Запросы TON и Bitcoin'), findsOneWidget);
    expect(find.text('Ждут ответа: 1'), findsOneWidget);
    await _tap(tester, find.widgetWithText(ListTile, 'Bitcoin'));
    // Straight on the connections of the request's network, testnet4,
    // without changing the remembered one.
    expect(find.text('Подпись сообщения'), findsOneWidget);
    expect(find.text(account.address), findsOneWidget);
    expect(await store.read(BitcoinChainPreference.storageKey), 'mainnet');

    await _tap(tester, find.byTooltip('Отклонить запрос'));
    expect(kit.answer(asked).error?.code, 5000);
    await _tap(tester, find.byType(BackButton));
    expect(find.text('Bitcoin testnet4'), findsOneWidget);
    await _tap(tester, find.byType(BackButton));
    expect(find.text('Запросы TON и Bitcoin'), findsNothing);
    expect(_shownBadges, findsNothing);

    await tester.pumpWidget(const SizedBox.shrink());
    await service.dispose();
  });
}
