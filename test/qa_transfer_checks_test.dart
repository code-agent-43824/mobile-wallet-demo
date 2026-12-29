// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../qa170/transfer_checks.dart';

void main() {
  test('only explicit blockers in the right context are incomplete', () {
    const funds = ['Не хватает средств на сумму и комиссию сети.'];
    const cache = ['Данные из локального кэша — сеть недоступна'];
    const rpc = ['Сеть Bitcoin временно недоступна. Повторите попытку.'];
    expect(transferBlocker(funds, onForm: true), 'LOW_FUNDS');
    expect(transferBlocker(funds, onForm: false), isNull);
    expect(transferBlocker(rpc, onForm: true), 'RPC_UNAVAILABLE');
    expect(transferBlocker(cache, onForm: false), 'RPC_UNAVAILABLE');
    expect(transferBlocker(cache, onForm: true), isNull);
    for (final message in [
      '',
      'Не хватает',
      'Сумма должна быть больше нуля.',
      'Балансы и история Jetton временно недоступны.',
    ]) {
      expect(transferBlocker([message], onForm: true), isNull);
    }
  });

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
