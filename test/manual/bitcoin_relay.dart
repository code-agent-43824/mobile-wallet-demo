// Manual only, via qa170/local_btc.sh. The UI, WalletKit, relay and Node
// dApp are real. No native plugins or blockchain services are needed.
import 'dart:math';

// Flutter 3.50 migration is tracked in docs/PLAN.md.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mobile_wallet_demo/src/app.dart';
import 'package:mobile_wallet_demo/src/bitcoin/bitcoin_hd.dart';
import 'package:mobile_wallet_demo/src/bitcoin/bitcoin_network.dart';
import 'package:mobile_wallet_demo/src/bitcoin/bitcoin_psbt.dart';
import 'package:mobile_wallet_demo/src/key_storage/bitcoin_key_store.dart';
import 'package:mobile_wallet_demo/src/key_storage/phone_secure_vault.dart';
import 'package:mobile_wallet_demo/src/key_storage/secure_key_value_store.dart';
import 'package:mobile_wallet_demo/src/phrase/phrase_keys.dart';
import 'package:mobile_wallet_demo/src/walletconnect/reown_wallet_connect_service.dart';

import '../../qa_upgrade/verified_paste.dart';
import '../fixtures/bitcoin_dapp_kit.dart' show BitcoinDappKit;
import '../fixtures/bitcoin_explorer_fake.dart' show FakeBitcoinExplorer;
import 'relay_support.dart';

Future<void> checkBitcoinRelay(
  WidgetTester t,
  ReownWalletConnectService service, {
  required ({String words, String address}) walletFixture,
  int port = 18374,
}) async {
  Future<Map> peer(String step) => relayPeer(t, step, port: port);
  final live = t.binding is LiveTestWidgetsFlutterBinding;
  debugPrint('LOCAL_BTC_FIXTURE');
  final ui = RelayUi(t);
  final waitFor = ui.waitFor, tap = ui.tap, press = ui.press;
  final (:words, :address) = walletFixture;
  final pin = (100000 + Random.secure().nextInt(900000)).toString();
  final keys = PhraseKeys.deriveSync(words);
  final seg = keys.bitcoinAccount(BitcoinPurpose.bip84, BitcoinChain.testnet4)!;
  checkRelay(seg.address(index: 0) == address);
  final store = InMemorySecureKeyValueStore();
  final vault = PhoneSecureVault(store: store);
  final wallet = await vault.importWallet(mnemonic: words, pin: pin);
  vault.lock();
  await BitcoinKeyStore(store: store).remember(
    walletAddress: wallet.address,
    keys: BitcoinWalletKeys(accounts: keys.bitcoinAccounts),
  );
  final explorer = FakeBitcoinExplorer()
    ..coins[address] = [(txid: 'a' * 64, vout: 0, value: 100000)];
  final client = explorer.client();
  addTearDown(client.close);
  await t.pumpWidget(
    MobileWalletDemoApp(
      locale: const Locale('ru'),
      store: store,
      blockchainProvider: OfflineEth(),
      bitcoinClient: client,
      bitcoinReader: FakeBitcoinExplorer.reader(client),
      walletConnectService: service,
    ),
  );
  await press('Ethereum Mainnet');
  await press('Bitcoin');
  await press('Подключения WalletConnect');
  debugPrint('LOCAL_BTC_PAIR');
  final pair = await peer('pair');
  final field = find.byType(TextField);
  await waitFor(() => field.evaluate().isNotEmpty);
  checkRelay(field.evaluate().length == 1);
  final link = pair['uri'] as String;
  if (live) {
    await tap(field);
    await pasteVerifiedText(t, field, previous: '', next: link);
  } else {
    await t.enterText(field, link);
    FocusManager.instance.primaryFocus?.unfocus();
    await pumpRelay(t);
  }
  checkRelay(t.widget<TextField>(field).controller!.text == pair['uri']);
  await press('Подключить dApp');
  await waitFor(() => service.bitcoinProposals.isNotEmpty);
  final proposal = service.bitcoinProposals.single;
  checkRelay(
    proposal.requiredChains.single == BitcoinDappKit.testnet4 &&
        proposal.requiredMethods.length == 2 &&
        proposal.requiredMethods.contains('signMessage') &&
        proposal.requiredMethods.contains('signPsbt'),
  );
  await press('QA170');
  await press('Подключить dApp');
  debugPrint('LOCAL_BTC_ACCOUNT');
  final pending = await peer('request');
  final message = pending['message'] as String;
  checkRelay(pending['account'] == address && message == pair['message']);
  await waitFor(() => service.bitcoinSessions.isNotEmpty);
  final session = service.bitcoinSessions.single;
  checkRelay(session.accounts.single == '${BitcoinDappKit.testnet4}:$address');
  debugPrint('LOCAL_BTC_REQUEST');
  await waitFor(() => service.bitcoinRequests.isNotEmpty);
  final request = service.bitcoinRequests.single;
  checkRelay(request.topic == session.topic);
  checkRelay(
    request.chainId == BitcoinDappKit.testnet4 &&
        request.method == 'signMessage',
  );
  final params = request.params.single as Map;
  checkRelay(params['account'] == address && params['message'] == message);
  debugPrint('LOCAL_BTC_REVIEW');
  Future<void> openRequest(String label) async {
    await tap(
      find.byWidgetPredicate(
        (w) =>
            w is ListTile &&
            w.enabled &&
            w.title is Text &&
            (w.title as Text).data == label,
      ),
    );
  }

  await openRequest('Подпись сообщения');
  await waitFor(() => find.text(message).evaluate().isNotEmpty);
  checkRelay(service.bitcoinRequests.single.id == request.id);
  Future<void> confirm(String label) async {
    await press('Подписать');
    for (final digit in pin.split('')) {
      await tap(find.byKey(ValueKey<String>('pin-key-$digit')));
    }
    await press('Подтвердить');
    final done = find.byKey(const ValueKey<String>('confirm-done'));
    await waitFor(
      () => find
          .descendant(of: done, matching: find.text(label))
          .evaluate()
          .isNotEmpty,
    );
    await tap(find.descendant(of: done, matching: find.text('Продолжить')));
    await waitFor(() => done.evaluate().isEmpty);
  }

  debugPrint('LOCAL_BTC_SIGN');
  await confirm('Сообщение подписано.');
  debugPrint('LOCAL_BTC_REPLY');
  // The peer requests a PSBT only after verifying the BIP-137 signature.
  final next = await peer('psbt');
  checkRelay(next['message'] == message && next['account'] == address);
  await waitFor(
    () =>
        service.bitcoinRequests.length == 1 &&
        service.bitcoinRequests.single.id != request.id,
  );
  debugPrint('LOCAL_BTC_PSBT_REVIEW');
  final second = service.bitcoinRequests.single;
  checkRelay(
    second.chainId == BitcoinDappKit.testnet4 &&
        second.method == 'signPsbt' &&
        second.topic == request.topic,
  );
  final fields = second.params.single as Map;
  final signing = (fields['signInputs'] as List).single as Map;
  checkRelay(
    fields['account'] == address &&
        fields['broadcast'] == false &&
        signing['index'] == 0 &&
        signing['address'] == address &&
        (signing['sighashTypes'] as List).single == 1,
  );
  // Never approve arbitrary relay input, even in this test-only wallet.
  const payee = 'tb1qw508d6qejxtdg4y5r3zarvary0c5xw7kxpjzsx';
  final state = await FakeBitcoinExplorer.reader(client).read([seg]);
  final review = BitcoinPsbt.read(fields['psbt'] as String, state);
  final input = review.inputs.single;
  checkRelay(
    input.txid == 'd' * 64 &&
        input.vout == 0 &&
        input.owner?.address == address &&
        input.amount == BigInt.from(50000) &&
        review.outputs.length == 2 &&
        review.outputs.first.address == payee &&
        !review.outputs.first.ours &&
        review.outputs.first.amount == BigInt.from(30000) &&
        review.outputs.last.owner?.address == address &&
        review.change == BigInt.from(19800) &&
        review.fee == BigInt.from(200),
  );
  await openRequest('Подпись PSBT');
  for (final label in [
    'С ваших адресов: 0.0005 tBTC',
    '0.0003 tBTC',
    payee,
    '0.000198 tBTC · сдача на ваш адрес',
    address,
    'Комиссия: 0.000002 tBTC',
  ]) {
    final text = find.text(label);
    await waitFor(() => text.evaluate().isNotEmpty);
    await t.ensureVisible(text.first);
    await pumpRelay(t);
  }
  checkRelay(
    service.bitcoinRequests.single.id == second.id &&
        find.text('Подписать и отправить').evaluate().isEmpty,
  );
  debugPrint('LOCAL_BTC_PSBT_SIGN');
  await confirm('PSBT подписан.');
  debugPrint('LOCAL_BTC_PSBT_REPLY');
  final verified = await peer('reply');
  checkRelay(verified['message'] == message && verified['account'] == address);
  debugPrint('LOCAL_BTC_DISCONNECT');
  await peer('done');
  await waitFor(
    () => service.bitcoinSessions.isEmpty && service.bitcoinRequests.isEmpty,
  );
  checkRelay(explorer.broadcasts.isEmpty);
  await t.pumpWidget(const SizedBox.shrink());
}

void main() => runRelayTest(
  'testnet4 signMessage and signPsbt via the public relay',
  'BTC',
  (t, service) => checkBitcoinRelay(
    t,
    service,
    walletFixture: relayFixture(RegExp(r'`(tb1q[a-z0-9]{38})`')),
  ),
);
