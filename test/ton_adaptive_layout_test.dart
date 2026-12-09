// The TON wallet page and its sheets in every iPhone Duo pose, at the default
// and at double text size. Sizes and insets are the same Somnio measurements
// as in adaptive_layout_test.dart (docs/JOURNAL.md, 2026-11-25). A RenderFlex
// overflow anywhere fails the test, so walking the screens is the check.
// Flutter 3.50 migration is tracked in docs/PLAN.md.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:mobile_wallet_demo/src/app.dart';
import 'package:mobile_wallet_demo/src/blockchain/blockchain_provider.dart';
import 'package:mobile_wallet_demo/src/blockchain/network_config.dart';
import 'package:mobile_wallet_demo/src/key_storage/secure_key_value_store.dart';
import 'package:mobile_wallet_demo/src/ton/ton_center_client.dart';

import 'fixtures/phone_wallet_fixture.dart';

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
  await _tapShown(tester, find.text('Ethereum Mainnet'));
  await _tapShown(tester, find.text('TON'));
}

const List<(String, Size, EdgeInsets)> _duoPoses = [
  ('closed, portrait', Size(466, 678), EdgeInsets.only(right: 84, bottom: 34)),
  ('closed, landscape', Size(678, 466), EdgeInsets.only(left: 84, bottom: 34)),
  ('open, portrait', Size(669, 951), EdgeInsets.only(top: 82, bottom: 34)),
  ('open, landscape', Size(951, 669), EdgeInsets.only(right: 84, bottom: 34)),
  ('open, Split View', Size(469, 669), EdgeInsets.only(bottom: 34)),
];

void _setPose(WidgetTester tester, Size size, EdgeInsets padding) {
  const ratio = 3.0;
  tester.view.devicePixelRatio = ratio;
  tester.view.physicalSize = size * ratio;
  final insets = FakeViewPadding(
    left: padding.left * ratio,
    top: padding.top * ratio,
    right: padding.right * ratio,
    bottom: padding.bottom * ratio,
  );
  tester.view.padding = insets;
  tester.view.viewPadding = insets;
  addTearDown(tester.view.reset);
}

TonCenterClient _client() => TonCenterClient(
  requestInterval: Duration.zero,
  client: MockClient((request) async {
    final path = request.url.path;
    if (path.endsWith('/getAddressInformation')) {
      return http.Response(
        '{"ok":true,"result":{"state":"active","balance":"1500000000"}}',
        200,
      );
    }
    if (path.endsWith('/jettons/history')) {
      return http.Response('{"operations":[]}', 200);
    }
    if (path.endsWith('/jettons')) {
      return http.Response('{"balances":[]}', 200);
    }
    return http.Response('{"ok":true,"result":[]}', 200);
  }),
);

Future<void> _tapShown(WidgetTester tester, Finder finder) async {
  final target = finder.last;
  await tester.ensureVisible(target);
  await tester.pumpAndSettle();
  await tester.tap(target);
  await tester.pumpAndSettle();
}

/// Opens a sheet from the TON page and closes it again.
Future<void> _visitSheet(WidgetTester tester, String opener) async {
  await _tapShown(tester, find.text(opener));
  await _tapShown(tester, find.text('Закрыть'));
}

void main() {
  for (final textScale in <double>[1, 2]) {
    for (final (name, size, padding) in _duoPoses) {
      testWidgets(
        'iPhone Duo $name, text ×$textScale: the TON page and sheets fit',
        (tester) async {
          _setPose(tester, size, padding);
          tester.platformDispatcher.textScaleFactorTestValue = textScale;
          addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
          final store = InMemorySecureKeyValueStore();
          await seedPhoneWallet(tester, store);
          final client = _client();
          addTearDown(client.close);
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

          await _visitSheet(tester, 'Получить');
          await _visitSheet(tester, 'Отправить');
          await _visitSheet(tester, 'Подключения TON');
          await _visitSheet(tester, 'TON AirGap');

          // A phone wallet without TON yet offers turning it on.
          await tester.pumpWidget(const SizedBox.shrink());
          final fresh = InMemorySecureKeyValueStore();
          await seedPhoneWallet(tester, fresh, ton: false);
          await tester.pumpWidget(
            MobileWalletDemoApp(
              store: fresh,
              tonClient: client,
              blockchainProvider: _FakeBlockchainProvider(),
              locale: const Locale('ru'),
            ),
          );
          await tester.pumpAndSettle();
          await _openTon(tester);
          await _visitSheet(tester, 'Включить TON');
          await tester.pumpWidget(const SizedBox.shrink());
        },
        variant: TargetPlatformVariant.only(TargetPlatform.iOS),
      );
    }
  }
}
