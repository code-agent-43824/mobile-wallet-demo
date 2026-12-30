import 'dart:async';
import 'dart:io';

// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mobile_wallet_demo/src/blockchain/blockchain_provider.dart';
import 'package:mobile_wallet_demo/src/blockchain/network_config.dart';
import 'package:mobile_wallet_demo/src/chain_data_controller.dart';

import '../qa170/transfer_checks.dart';

class _FailingTransport implements JsonRpcTransport {
  _FailingTransport(this.error);
  final Object error;
  @override
  Future<Map<String, dynamic>> post({
    required Uri uri,
    required Map<String, dynamic> payload,
  }) async => throw error;
}

void main() {
  test(
    'only transport errors from Sepolia can explain a disabled send button',
    () async {
      for (final error in [
        HandshakeException('certificate'),
        const SocketException('network'),
        TimeoutException('timeout'),
        const FormatException('bad response'),
      ]) {
        final controller = ChainDataController(
          blockchainProvider: PublicRpcBlockchainProvider(
            rpcTransport: _FailingTransport(error),
          ),
        );
        addTearDown(controller.dispose);
        await controller.selectNetwork(EvmNetwork.ethereumSepolia);
        await controller.setAddress('0x${'1' * 40}');
        expect(controller.snapshot, isNull);
        final messages = [controller.errorMessage!];
        expect(
          transferBlocker(messages, id: 'ETH', onForm: false),
          error is FormatException ? isNull : 'RPC_UNAVAILABLE',
        );
        expect(transferBlocker(messages, id: 'ETH', onForm: true), isNull);
        expect(transferBlocker(messages, id: 'TON', onForm: false), isNull);
      }
      final host = Uri.parse(
        evmNetworkConfigs[EvmNetwork.ethereumSepolia]!.rpcUrls.first,
      ).host;
      String? classify(String error) =>
          transferBlocker([error], id: 'ETH', onForm: false);
      expect(
        classify('RPC endpoint $host returned HTTP 429.'),
        'RPC_UNAVAILABLE',
      );
      expect(classify('RPC endpoint $host returned HTTP 400.'), isNull);
      expect(
        classify('RPC endpoint unknown.invalid returned HTTP 503.'),
        isNull,
      );
      expect(
        classify('RPC endpoint $host failed: StateError: timeout'),
        isNull,
      );
    },
  );

  test('only explicit blockers in the right context are incomplete', () {
    const funds = ['Не хватает подтверждённых средств на сумму и комиссию.'];
    const cache = ['Данные из локального кэша — сеть недоступна'];
    const rpc = ['Сеть Bitcoin временно недоступна. Повторите попытку.'];
    expect(transferBlocker(funds, id: 'BTC', onForm: true), 'LOW_FUNDS');
    expect(transferBlocker(funds, id: 'BTC', onForm: false), isNull);
    expect(transferBlocker(rpc, id: 'BTC', onForm: true), 'RPC_UNAVAILABLE');
    expect(transferBlocker(cache, id: 'BTC', onForm: false), 'RPC_UNAVAILABLE');
    expect(transferBlocker(cache, id: 'BTC', onForm: true), isNull);
    for (final message in [
      '',
      'Не хватает',
      'Сумма должна быть больше нуля.',
      'Балансы и история Jetton временно недоступны.',
    ]) {
      expect(transferBlocker([message], id: 'BTC', onForm: true), isNull);
    }
  });

  test('a different chain or an ERC-20 cannot explain a missing review', () {
    const cases = {
      'Недостаточно SepoliaETH для такой суммы.': {'ETH'},
      'Не хватает средств на сумму и комиссию сети.': {'ETH', 'TON'},
      'Не хватает подтверждённых средств на сумму и комиссию.': {'BTC'},
      'Не хватает средств на комиссию сети.': <String>{},
    };
    for (final id in ['ETH', 'BTC', 'TON']) {
      for (final MapEntry(key: message, value: networks) in cases.entries) {
        expect(
          transferBlocker([message], id: id, onForm: true),
          networks.contains(id) ? 'LOW_FUNDS' : isNull,
          reason: '$id / $message',
        );
        expect(transferBlocker([message], id: id, onForm: false), isNull);
      }
      expect(
        transferBlocker(['Нет данных о сети'], id: id, onForm: false),
        id == 'ETH' ? 'RPC_UNAVAILABLE' : isNull,
      );
    }
  });

  for (final id in ['BTC', 'TON']) {
    testWidgets('$id checks the complete address, amount and network fee', (
      t,
    ) async {
      final btc = id == 'BTC';
      final payee = btc ? 'tb1qexample' : '0QExample';
      final symbol = btc ? 'tBTC' : 'GRAM';
      final fee = btc
          ? 'Комиссия: 0.000002 tBTC (1.5 сат/vB)'
          : 'Комиссия сети (оценка) · 0.03 GRAM';
      Widget tile(String label, String value) =>
          Column(children: [Text(label), SelectableText(value)]);

      Future<void> check({
        String? recipient,
        String? amount,
        String? networkFee,
        String? error,
      }) async {
        final value = amount ?? '0.000001 $symbol';
        await t.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: BottomSheet(
                onClosing: () {},
                builder: (_) => Column(
                  children: [
                    const Text('Проверьте перевод'),
                    tile(
                      btc ? 'Адрес получателя' : 'Получатель',
                      recipient ?? payee,
                    ),
                    if (btc)
                      tile('Сумма, tBTC', value)
                    else
                      Text('Сумма: $value'),
                    Text(networkFee ?? fee),
                    const Text('Подписать и отправить'),
                  ],
                ),
              ),
            ),
          ),
        );
        void verify() => verifyTransferPreview(
          t,
          id: id,
          recipient: payee,
          amount: '0.000001',
        );
        if (error == null) {
          verify();
        } else {
          expect(
            verify,
            throwsA(
              isA<TransferCheckError>().having((e) => e.code, 'code', error),
            ),
          );
        }
      }

      await check();
      await check(recipient: payee.toUpperCase(), error: 'PAYEE');
      await check(amount: '0.000002 $symbol', error: 'AMOUNT');
      await check(amount: '0.000001 ETH', error: 'AMOUNT');
      await check(amount: '0.0000010000 $symbol', error: 'AMOUNT');
      await check(networkFee: fee.replaceFirst(symbol, 'ETH'), error: 'FEE');
      await check(
        networkFee: fee.replaceFirst(btc ? '0.000002' : '0.03', '0'),
        error: 'FEE',
      );
      if (btc) {
        await check(networkFee: fee.replaceFirst('1.5', '0'), error: 'RATE');
        await check(
          networkFee: fee.replaceFirst('сат/vB', 'сат'),
          error: 'FEE',
        );
      }
    });
  }

  testWidgets('a background match or a changed review cannot pass', (t) async {
    const payee = '0xABC';
    Widget tile(String label, String value) =>
        Column(children: [Text(label), SelectableText(value)]);
    Future<void> show({
      String? title = 'Проверьте перевод',
      String? action = 'Подписать и отправить',
      String recipient = '0xabc',
      String amount = '0.000001 SepoliaETH',
      String? fee = '0.000021 SepoliaETH',
      String total = '0.000022 SepoliaETH',
    }) async {
      await t.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Stack(
              children: [
                const Text(payee),
                BottomSheet(
                  onClosing: () {},
                  builder: (_) => Column(
                    children: [
                      if (title != null) Text(title),
                      tile('Получатель', recipient),
                      tile('Актив и сумма', amount),
                      if (fee != null) tile('Комиссия сети (оценка)', fee),
                      tile('Спишется всего', total),
                      if (action != null) Text(action),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    }

    void check() => verifyTransferPreview(
      t,
      id: 'ETH',
      recipient: payee,
      amount: '0.000001',
    );
    void rejects(String code) => expect(
      check,
      throwsA(isA<TransferCheckError>().having((e) => e.code, 'code', code)),
    );
    await t.pumpWidget(const SizedBox());
    rejects('SHEET');
    await show();
    check();
    await show(title: null);
    rejects('NO_PREVIEW');
    await show(action: null);
    rejects('NO_ACTION');
    await show(recipient: '0xABC0');
    rejects('PAYEE');
    await show(amount: '0.000001 ETH');
    rejects('AMOUNT');
    await show(amount: '0.000001000000000001 SepoliaETH');
    rejects('AMOUNT');
    await show(fee: null);
    rejects('FEE');
    for (final fee in ['0', '-0.01', 'NaN', '0.0000000000000000001']) {
      await show(fee: '$fee SepoliaETH');
      rejects('FEE');
    }
    await show(total: '0.000021 SepoliaETH');
    rejects('TOTAL');
  });
}
