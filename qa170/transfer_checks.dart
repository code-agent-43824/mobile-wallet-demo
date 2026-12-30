// Shared by the release emulator and tests of the real transfer sheets.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mobile_wallet_demo/src/blockchain/network_config.dart';

/// Only fixed codes may go to the log, never the contents of the sheet.
class TransferCheckError implements Exception {
  const TransferCheckError(this.code);
  final String code;
  @override
  String toString() => code;
}

// PublicRpcBlockchainProvider includes the endpoint in its failure message.
// Match transport outages only. A bad response or invalid request is a failure.
final _sepoliaHosts = evmNetworkConfigs[EvmNetwork.ethereumSepolia]!.rpcUrls
    .map((url) => Uri.parse(url).host)
    .toSet();
final _transport = RegExp(
  r'^RPC endpoint (\S+) (?:returned HTTP (?:408|429|5\d\d)\.$|'
  r'failed: (?:HandshakeException|HttpException|SocketException|TimeoutException)(?=[: (]|$))',
);

bool _sepoliaOutage(String message) {
  final failure = _transport.firstMatch(message);
  return failure != null && _sepoliaHosts.contains(failure[1]);
}

String? transferBlocker(
  Iterable<String> messages, {
  required String id,
  required bool onForm,
}) {
  const cached = 'Данные из локального кэша — сеть недоступна';
  const noBalance = {
    'Нет данных о сети',
    'Не удалось получить баланс. Проверьте связь и повторите.',
  };
  const rpc = {
    'TON': 'Сеть TON временно недоступна. Повторите попытку.',
    'BTC': 'Сеть Bitcoin временно недоступна. Повторите попытку.',
  };
  // These scenarios send native coins only. An ERC-20 fee error or a
  // balance warning for a different chain must fail the current check.
  const amountAndFee = 'Не хватает средств на сумму и комиссию сети.';
  const funds = {
    'ETH': {amountAndFee, 'Недостаточно SepoliaETH для такой суммы.'},
    'TON': {amountAndFee},
    'BTC': {'Не хватает подтверждённых средств на сумму и комиссию.'},
  };
  final allowed = funds[id];
  if (allowed == null) return null;
  if (onForm && messages.any(allowed.contains)) return 'LOW_FUNDS';
  if (messages.contains(rpc[id])) return 'RPC_UNAVAILABLE';
  if (onForm) return null;
  if (messages.contains(cached) ||
      (id == 'ETH' &&
          (messages.any(noBalance.contains) || messages.any(_sepoliaOutage)))) {
    return 'RPC_UNAVAILABLE';
  }
  return null;
}

BigInt _units(String value, int decimals, String code) {
  final match = RegExp(r'^([0-9]+)(?:\.([0-9]+))?$').firstMatch(value);
  final fraction = match?.group(2) ?? '';
  if (match == null || fraction.length > decimals) {
    throw TransferCheckError(code);
  }
  final units = BigInt.parse(match[1]! + fraction.padRight(decimals, '0'));
  if (units <= BigInt.zero) throw TransferCheckError(code);
  return units;
}

void verifyTransferPreview(
  WidgetTester tester, {
  required String id,
  required String recipient,
  required String amount,
}) {
  final (symbol, precision) = switch (id) {
    'ETH' => ('SepoliaETH', 18),
    'BTC' => ('tBTC', 8),
    'TON' => ('GRAM', 9),
    _ => throw const TransferCheckError('NETWORK'),
  };

  final sheet = find.byType(BottomSheet);
  if (sheet.evaluate().length != 1) throw const TransferCheckError('SHEET');
  Finder inside(Finder finder) => find.descendant(of: sheet, matching: finder);
  Finder unique(Finder finder, String code) {
    if (finder.evaluate().length != 1) throw TransferCheckError(code);
    return finder;
  }

  String line(String prefix, String code) {
    final text = inside(
      find.byWidgetPredicate(
        (w) => w is Text && (w.data?.startsWith(prefix) ?? false),
      ),
    );
    return tester
        .widget<Text>(unique(text, code))
        .data!
        .substring(prefix.length);
  }

  // Bind each selectable value to its own label. A matching string elsewhere
  // (including the background wallet or the input field) proves nothing.
  String tile(String label, String code) {
    final title = unique(inside(find.text(label)), code);
    final columns = find.ancestor(of: title, matching: find.byType(Column));
    if (columns.evaluate().isEmpty) throw TransferCheckError(code);
    final value = find.descendant(
      of: columns.first,
      matching: find.byType(SelectableText),
    );
    return tester.widget<SelectableText>(unique(value, code)).data ?? '';
  }

  BigInt money(String text, String code) {
    final suffix = ' $symbol';
    if (!text.endsWith(suffix)) throw TransferCheckError(code);
    return _units(
      text.substring(0, text.length - suffix.length),
      precision,
      code,
    );
  }

  unique(inside(find.text('Проверьте перевод')), 'NO_PREVIEW');
  unique(inside(find.text('Подписать и отправить')), 'NO_ACTION');
  final payee = tile(id == 'BTC' ? 'Адрес получателя' : 'Получатель', 'PAYEE');
  final same = id == 'ETH'
      ? payee.toLowerCase() == recipient.toLowerCase()
      : payee == recipient;
  if (!same) throw const TransferCheckError('PAYEE');

  final value = switch (id) {
    'TON' => line('Сумма: ', 'AMOUNT'),
    'BTC' => tile('Сумма, tBTC', 'AMOUNT'),
    _ => tile('Актив и сумма', 'AMOUNT'),
  };
  final sent = money(value, 'AMOUNT');
  if (sent != _units(amount, precision, 'AMOUNT')) {
    throw const TransferCheckError('AMOUNT');
  }
  const feeLabel = 'Комиссия сети (оценка)';
  if (id == 'ETH') {
    // The test amounts fit the six decimal places shown by the ETH preview.
    final fee = money(tile(feeLabel, 'FEE'), 'FEE');
    if (money(tile('Спишется всего', 'TOTAL'), 'TOTAL') != sent + fee) {
      throw const TransferCheckError('TOTAL');
    }
  } else if (id == 'TON') {
    money(line('$feeLabel · ', 'FEE'), 'FEE');
  } else {
    final fee = line('Комиссия: ', 'FEE');
    final parts = RegExp(
      r'^(.+) \(([0-9]+(?:\.[0-9])?) сат/vB\)$',
    ).firstMatch(fee);
    if (parts == null) throw const TransferCheckError('FEE');
    money(parts[1]!, 'FEE');
    _units(parts[2]!, 1, 'RATE');
  }
}
