// A cold start without a connection, with Sepolia chosen before: the app asks
// and shows Sepolia only.
import 'dart:io' show SocketException;

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mobile_wallet_demo/src/app.dart';
import 'package:mobile_wallet_demo/src/blockchain/blockchain_provider.dart';
import 'package:mobile_wallet_demo/src/blockchain/evm_network_preference.dart';
import 'package:mobile_wallet_demo/src/blockchain/network_config.dart';
import 'package:mobile_wallet_demo/src/blockchain/snapshot_cache.dart';
import 'package:mobile_wallet_demo/src/key_storage/phone_secure_vault.dart';
import 'package:mobile_wallet_demo/src/key_storage/secure_key_value_store.dart';
import 'package:mobile_wallet_demo/src/phrase/phrase_keys.dart';

import 'fixtures/phone_wallet_fixture.dart';

class _NoConnection implements JsonRpcTransport, JsonApiTransport {
  final asked = <Uri>[];

  @override
  dynamic noSuchMethod(Invocation invocation) {
    asked.add(
      [
        ...invocation.positionalArguments,
        ...invocation.namedArguments.values,
      ].whereType<Uri>().single,
    );
    return Future<Map<String, dynamic>>.error(
      const SocketException('Failed host lookup'),
    );
  }
}

void main() {
  setUp(() => PhoneSecureVault.debugIterationsOverride = 2);
  tearDown(() => PhoneSecureVault.debugIterationsOverride = null);

  for (final cached in [true, false]) {
    testWidgets('offline cold start on Sepolia, '
        '${cached ? 'with' : 'without'} saved data', (tester) async {
      await tester.binding.setSurfaceSize(const Size(430, 1100));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final store = InMemorySecureKeyValueStore();
      await seedPhoneWallet(tester, store);
      await EvmNetworkPreference(store).save(EvmNetwork.ethereumSepolia);
      final address = PhraseKeys.deriveSync(phoneTestPhrase).ethereumAddress!;
      for (final (network, balance) in [
        (EvmNetwork.ethereumMainnet, '7'),
        if (cached) (EvmNetwork.ethereumSepolia, '0.25'),
      ]) {
        await SnapshotCache(store).write(
          WalletChainSnapshot(
            network: network,
            address: address,
            nativeBalanceWei: BigInt.one,
            nativeBalanceFormatted: balance,
            baseFeeGwei: 1,
            providerLabel: 'rpc',
            fetchedAtUtc: DateTime.utc(2026, 12, 26),
            tokenBalances: const [],
            recentTransactions: const [],
          ),
        );
      }
      final network = _NoConnection();
      await tester.pumpWidget(
        MobileWalletDemoApp(
          locale: const Locale('ru'),
          store: store,
          blockchainProvider: PublicRpcBlockchainProvider(
            rpcTransport: network,
            apiTransport: network,
            cacheStore: store,
          ),
        ),
      );
      await tester.pumpAndSettle();

      final sepolia = evmNetworkConfigs[EvmNetwork.ethereumSepolia]!;
      expect(network.asked, isNotEmpty);
      expect(
        sepolia.rpcUrls.map(Uri.parse),
        containsAll(network.asked.toSet()),
      );
      expect(find.text('Тестовая сеть Sepolia'), findsOneWidget);
      // Mainnet's saved balance is never shown in its place.
      expect(find.text('7'), findsNothing);
      if (cached) {
        expect(find.text('0.25'), findsWidgets);
        expect(find.text('SepoliaETH'), findsWidgets);
        expect(
          find.text('Данные из локального кэша — сеть недоступна'),
          findsOneWidget,
        );
      } else {
        expect(find.text('Повторить'), findsOneWidget);
      }
    });
  }
}
