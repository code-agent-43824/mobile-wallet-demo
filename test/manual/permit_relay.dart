// Run only with qa170/local_relay.sh permit on the repository test wallets.
import 'dart:convert';
import 'dart:math';

// Flutter 3.50 migration is tracked in docs/PLAN.md.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mobile_wallet_demo/src/app.dart';
import 'package:mobile_wallet_demo/src/blockchain/evm_network_preference.dart';
import 'package:mobile_wallet_demo/src/blockchain/network_config.dart';
import 'package:mobile_wallet_demo/src/key_storage/phone_secure_vault.dart';
import 'package:mobile_wallet_demo/src/key_storage/secure_key_value_store.dart';
import 'package:mobile_wallet_demo/src/walletconnect/reown_wallet_connect_service.dart';
import 'package:mobile_wallet_demo/src/walletconnect/wallet_connect_service.dart';

import 'relay_support.dart';

const _chain = 'eip155:11155111';
const _contract = '0x0000000000000000000000000000000000000000';
const _spender = '0x2222222222222222222222222222222222222222';
const _method = 'eth_signTypedData_v4';

// Reconstruct the entire expected payload independently BEFORE touching the PIN.
Map<String, Object> _permit(String owner, String challenge) {
  final nonce = RegExp(
    r'^Wallet QA 170 ([0-9a-f]{24})$',
  ).firstMatch(challenge)!.group(1)!;
  return {
    'types': {
      'EIP712Domain': [
        {'name': 'name', 'type': 'string'},
        {'name': 'chainId', 'type': 'uint256'},
        {'name': 'verifyingContract', 'type': 'address'},
      ],
      'Permit': [
        {'name': 'owner', 'type': 'address'},
        {'name': 'spender', 'type': 'address'},
        {'name': 'value', 'type': 'uint256'},
        {'name': 'nonce', 'type': 'uint256'},
        {'name': 'deadline', 'type': 'uint256'},
      ],
    },
    'primaryType': 'Permit',
    'domain': {
      'name': 'Wallet QA',
      'chainId': 11155111,
      'verifyingContract': _contract,
    },
    'message': {
      'owner': owner.toLowerCase(),
      'spender': _spender,
      'value': '170',
      'nonce': BigInt.parse(nonce, radix: 16).toString(),
      'deadline': 1767225600,
    },
  };
}

Future<void> _check(WidgetTester t, ReownWalletConnectService service) async {
  final ui = RelayUi(t);
  final (:words, :address) = relayFixture(RegExp(r'(0x[0-9a-fA-F]{40})'));
  final pin = (100000 + Random.secure().nextInt(900000)).toString();
  final store = InMemorySecureKeyValueStore();
  final vault = PhoneSecureVault(store: store);
  final wallet = await vault.importWallet(mnemonic: words, pin: pin);
  vault.lock();
  checkRelay(wallet.address.toLowerCase() == address.toLowerCase());
  await EvmNetworkPreference(store).save(EvmNetwork.ethereumSepolia);
  final proposals = <WalletConnectSessionProposal>[];
  final requests = <WalletConnectRequest>[];
  final p = service.sessionProposals.listen(proposals.add);
  final r = service.requests.listen(requests.add);
  addTearDown(p.cancel);
  addTearDown(r.cancel);
  await t.pumpWidget(
    MobileWalletDemoApp(
      locale: const Locale('ru'),
      store: store,
      blockchainProvider: OfflineEth(),
      walletConnectService: service,
    ),
  );
  await ui.press('Связи');
  debugPrint('LOCAL_PERMIT_PAIR');
  final pair = await relayPeer(t, 'pair');
  final field = find.byType(TextField).last;
  await t.enterText(field, pair['uri'] as String);
  FocusManager.instance.primaryFocus?.unfocus();
  await pumpRelay(t);
  checkRelay(t.widget<TextField>(field).controller!.text == pair['uri']);
  await ui.press('Подключить');
  await ui.waitFor(() => proposals.isNotEmpty);
  checkRelay(
    proposals.single.requiredChains.single == _chain &&
        proposals.single.requiredMethods.single == _method &&
        proposals.single.peer.name == 'QA170',
  );
  await ui.press('Одобрить');
  debugPrint('LOCAL_PERMIT_ACCOUNT');
  final session = await relayPeer(t, 'request');
  final account = session['account'] as String;
  checkRelay(
    account.toLowerCase() == address.toLowerCase() &&
        session['message'] == pair['message'],
  );
  await ui.waitFor(() => requests.isNotEmpty);
  final request = requests.single;
  checkRelay(
    request.method == _method &&
        request.chainId == _chain &&
        service.activeSessions.single.topic == request.topic &&
        request.params.length == 2 &&
        request.params.first == account &&
        request.params.last ==
            jsonEncode(_permit(account, session['message'] as String)),
  );
  debugPrint('LOCAL_PERMIT_REVIEW');
  for (final label in [
    'позволит другому адресу тратить',
    'Тип данных: Permit',
    'Контракт: $_contract',
    'Кому разрешено тратить: $_spender',
    'Количество токенов: 170 в минимальных единицах',
    'Действует до (deadline): 2026-01-01 00:00 UTC',
    'Приложение: Wallet QA',
  ]) {
    await ui.waitFor(() => find.textContaining(label).evaluate().isNotEmpty);
  }
  checkRelay(
    requests.length == 1 &&
        find.textContaining('Данные предназначены для сети').evaluate().isEmpty,
  );
  debugPrint('LOCAL_PERMIT_SIGN');
  await ui.press('Одобрить и подписать');
  for (final digit in pin.split('')) {
    await ui.tap(find.byKey(ValueKey<String>('pin-key-$digit')));
  }
  await ui.press('Подтвердить');
  await ui.press('Продолжить');
  debugPrint('LOCAL_PERMIT_REPLY');
  final verified = await relayPeer(t, 'reply');
  checkRelay(
    verified['message'] == session['message'] && verified['account'] == account,
  );
  debugPrint('LOCAL_PERMIT_DISCONNECT');
  await relayPeer(t, 'done');
  await ui.waitFor(() => service.activeSessions.isEmpty);
  checkRelay(requests.length == 1);
  await t.pumpWidget(const SizedBox.shrink());
}

void main() => runRelayTest(
  'Sepolia EIP-712 Permit signed over WalletConnect v2',
  'PERMIT',
  _check,
);
