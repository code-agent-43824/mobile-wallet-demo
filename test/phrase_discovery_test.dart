import 'dart:convert';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:mobile_wallet_demo/src/bitcoin/bitcoin_explorer_client.dart';
import 'package:mobile_wallet_demo/src/bitcoin/bitcoin_hd.dart';
import 'package:mobile_wallet_demo/src/bitcoin/bitcoin_network.dart';
import 'package:mobile_wallet_demo/src/phrase/phrase_discovery.dart';
import 'package:mobile_wallet_demo/src/phrase/phrase_keys.dart';
import 'package:mobile_wallet_demo/src/phrase/wallet_phrase.dart';
import 'package:mobile_wallet_demo/src/ton/ton_account.dart';
import 'package:mobile_wallet_demo/src/ton/ton_center_client.dart';
import 'package:mobile_wallet_demo/src/ton/ton_network.dart';

const _abandonAbout =
    'abandon abandon abandon abandon abandon abandon '
    'abandon abandon abandon abandon abandon about';

/// Esplora `/address/{a}` answers: [used] maps an address to its balance.
http.Response _esplora(http.Request request, Map<String, int> used) {
  final address = request.url.pathSegments.last;
  final balance = used[address];
  return http.Response(
    jsonEncode({
      'chain_stats': {
        'tx_count': balance == null ? 0 : 1,
        'funded_txo_sum': balance ?? 0,
        'spent_txo_sum': 0,
      },
      'mempool_stats': {'tx_count': 0, 'funded_txo_sum': 0, 'spent_txo_sum': 0},
    }),
    200,
  );
}

/// TON Center states by raw address (default `uninitialized`, as TON Center
/// reports an untouched address), TonAPI Jettons by raw owner (default none).
http.Response _ton(
  http.Request request, {
  Map<String, String> states = const {},
  Map<String, String> balances = const {},
  Set<String> jettons = const {},
}) {
  final uri = request.url;
  if (uri.path == '/api/v2/getAddressInformation') {
    final address = uri.queryParameters['address'];
    final state = states[address] ?? 'uninitialized';
    return http.Response(
      jsonEncode({
        'ok': true,
        'result': {
          'state': state,
          'balance':
              balances[address] ?? (state == 'uninitialized' ? '0' : '7'),
        },
      }),
      200,
    );
  }
  if (uri.path.endsWith('/jettons')) {
    final owner = Uri.decodeComponent(uri.pathSegments[2]);
    return http.Response(
      jsonEncode({
        'balances': [
          if (jettons.contains(owner))
            {
              'balance': '1000',
              'jetton': {
                'address': '0:${'22' * 32}',
                'symbol': 'JET',
                'name': 'Demo jetton',
                'decimals': 6,
              },
            },
        ],
      }),
      200,
    );
  }
  return http.Response('{}', 503);
}

PhraseDiscoverer _discoverer({
  required MockClient bitcoin,
  required MockClient ton,
}) => PhraseDiscoverer(
  bitcoin: BitcoinExplorerClient(client: bitcoin),
  ton: TonCenterClient(client: ton, requestInterval: Duration.zero),
  pause: Duration.zero,
  retryPause: Duration.zero,
);

final _noTon = MockClient((request) async => _ton(request));

void main() {
  late PhraseKeys abandon;
  late PhraseKeys dual;
  setUpAll(() {
    abandon = PhraseKeys.deriveSync(_abandonAbout);
    dual = PhraseKeys.deriveSync(WalletPhrase.generateWith(Random(1)));
  });

  test('Bitcoin: reads each branch until 20 unused in a row', () async {
    final bip84 = abandon.bitcoinAccount(
      BitcoinPurpose.bip84,
      BitcoinChain.testnet4,
    )!;
    final used = {
      bip84.address(index: 0): 1000,
      bip84.address(index: 3): 2000,
      bip84.address(change: true, index: 0): 500,
    };
    final asked = <String>[];
    final discovery =
        await _discoverer(
          bitcoin: MockClient((request) async {
            asked.add(request.url.pathSegments.last);
            return _esplora(request, used);
          }),
          ton: _noTon,
        ).discover(
          abandon,
          bitcoinChain: BitcoinChain.testnet4,
          tonNetwork: TonNetwork.testnet,
        );

    // BIP-84: receive 0..23, change 0..20; BIP-44: 0..19 on both branches.
    expect(asked, hasLength(24 + 21 + 20 + 20));
    expect(asked.toSet(), hasLength(asked.length));
    final account = discovery.bitcoinAccount(BitcoinPurpose.bip84)!;
    expect(account.found, isTrue);
    expect(account.used.map((a) => (a.change, a.index)), [
      (false, 0),
      (false, 3),
      (true, 0),
    ]);
    expect(account.confirmed, BigInt.from(3500));
    expect(account.nextReceiveIndex, 1);
    expect(account.nextChangeIndex, 1);
    expect(discovery.bitcoinAccount(BitcoinPurpose.bip44)!.found, isFalse);
    expect(discovery.bitcoinAccounts, [bip84]);
    expect(discovery.anythingFound, isTrue);
    expect(discovery.complete, isTrue);
  });

  test(
    'Bitcoin: a legacy account used only on the change branch is kept',
    () async {
      final bip44 = abandon.bitcoinAccount(
        BitcoinPurpose.bip44,
        BitcoinChain.mainnet,
      )!;
      final discovery =
          await _discoverer(
            bitcoin: MockClient(
              (request) async =>
                  _esplora(request, {bip44.address(change: true, index: 0): 9}),
            ),
            ton: _noTon,
          ).discover(
            abandon,
            bitcoinChain: BitcoinChain.mainnet,
            tonNetwork: TonNetwork.mainnet,
          );
      expect(discovery.bitcoinAccounts.map((a) => a.purpose), [
        BitcoinPurpose.bip84,
        BitcoinPurpose.bip44,
      ]);
      expect(
        discovery.bitcoinAccounts.every((a) => a.chain == BitcoinChain.mainnet),
        isTrue,
      );
    },
  );

  test('Bitcoin: one failed read is retried', () async {
    var failures = 2; // both explorers, once
    final discovery =
        await _discoverer(
          bitcoin: MockClient((request) async {
            if (failures > 0) {
              failures--;
              return http.Response('busy', 429);
            }
            return _esplora(request, const {});
          }),
          ton: _noTon,
        ).discover(
          abandon,
          bitcoinChain: BitcoinChain.testnet4,
          tonNetwork: TonNetwork.testnet,
        );
    expect(discovery.bitcoin, isNotNull);
    expect(discovery.anythingFound, isFalse);
  });

  test('offline: nothing known, the main set is kept', () async {
    final down = MockClient((request) async => http.Response('down', 503));
    final discovery = await _discoverer(bitcoin: down, ton: down).discover(
      abandon,
      bitcoinChain: BitcoinChain.testnet4,
      tonNetwork: TonNetwork.testnet,
    );
    expect(discovery.bitcoin, isNull);
    expect(discovery.ton, isNull);
    expect(discovery.complete, isFalse);
    expect(discovery.anythingFound, isFalse);
    expect(discovery.bitcoinAccounts.single.purpose, BitcoinPurpose.bip84);
    expect(discovery.tonDefaultScheme, TonKeyScheme.slip10);
    expect(discovery.tonSchemeQuestion, isFalse);
    expect(
      discovery.tonWallets(TonKeyScheme.slip10).single.version,
      TonWalletVersion.v5r1,
    );
  });

  test('TON: a found older version is kept beside v5R1', () async {
    final v4 = dual.tonWallets.firstWhere(
      (w) =>
          w.scheme == TonKeyScheme.native && w.version == TonWalletVersion.v4r2,
    );
    final asked = <String>[];
    final discovery =
        await _discoverer(
          bitcoin: MockClient((request) async => _esplora(request, const {})),
          ton: MockClient((request) async {
            asked.add(request.url.path);
            return _ton(
              request,
              states: {v4.rawAddress(TonNetwork.testnet): 'active'},
            );
          }),
        ).discover(
          dual,
          bitcoinChain: BitcoinChain.testnet4,
          tonNetwork: TonNetwork.testnet,
        );
    // Six contracts; the five untouched ones are also asked for Jettons.
    expect(asked.where((p) => p.endsWith('getAddressInformation')).length, 6);
    expect(asked.where((p) => p.endsWith('/jettons')).length, 5);
    expect(discovery.tonSchemesFound, {TonKeyScheme.native});
    expect(discovery.tonSchemeQuestion, isFalse);
    expect(discovery.tonDefaultScheme, TonKeyScheme.native);
    expect(discovery.tonWallets(TonKeyScheme.native).map((w) => w.version), [
      TonWalletVersion.v4r2,
      TonWalletVersion.v5r1,
    ]);
    final found = discovery.ton!.singleWhere((w) => w.found);
    expect(found.balance, BigInt.from(7));
  });

  test('TON: Jettons on an untouched address count as found', () async {
    final slip10 = dual.tonWallets.firstWhere(
      (w) =>
          w.scheme == TonKeyScheme.slip10 && w.version == TonWalletVersion.v5r1,
    );
    final discovery =
        await _discoverer(
          bitcoin: MockClient((request) async => _esplora(request, const {})),
          ton: MockClient(
            (request) async =>
                _ton(request, jettons: {slip10.rawAddress(TonNetwork.mainnet)}),
          ),
        ).discover(
          dual,
          bitcoinChain: BitcoinChain.mainnet,
          tonNetwork: TonNetwork.mainnet,
        );
    expect(discovery.tonSchemesFound, {TonKeyScheme.slip10});
    expect(discovery.tonDefaultScheme, TonKeyScheme.slip10);
    expect(discovery.tonSchemeQuestion, isFalse);
  });

  test(
    'TON: coins on an undeployed address count, an empty one does not',
    () async {
      final v5 = dual.tonWallets.firstWhere(
        (w) =>
            w.scheme == TonKeyScheme.slip10 &&
            w.version == TonWalletVersion.v5r1,
      );
      var jettonReads = 0;
      final discovery =
          await _discoverer(
            bitcoin: MockClient((request) async => _esplora(request, const {})),
            ton: MockClient((request) async {
              if (request.url.path.endsWith('/jettons')) jettonReads++;
              return _ton(
                request,
                balances: {v5.rawAddress(TonNetwork.testnet): '1000000000'},
              );
            }),
          ).discover(
            dual,
            bitcoinChain: BitcoinChain.testnet4,
            tonNetwork: TonNetwork.testnet,
          );
      final found = discovery.ton!.where((w) => w.found).toList();
      expect(found.single.wallet.scheme, TonKeyScheme.slip10);
      expect(found.single.wallet.version, TonWalletVersion.v5r1);
      expect(found.single.status, 'uninitialized');
      expect(jettonReads, 5);
      expect(discovery.tonDefaultScheme, TonKeyScheme.slip10);
    },
  );

  test('TON: traces under both schemes, or none, mean asking', () async {
    final both = {
      for (final w in dual.tonWallets)
        if (w.version == TonWalletVersion.v3r2)
          w.rawAddress(TonNetwork.testnet): 'frozen',
    };
    for (final states in [both, <String, String>{}]) {
      final discovery =
          await _discoverer(
            bitcoin: MockClient((request) async => _esplora(request, const {})),
            ton: MockClient((request) async => _ton(request, states: states)),
          ).discover(
            dual,
            bitcoinChain: BitcoinChain.testnet4,
            tonNetwork: TonNetwork.testnet,
          );
      expect(discovery.tonSchemeQuestion, isTrue);
      expect(discovery.tonDefaultScheme, TonKeyScheme.native);
    }
  });

  test('a TON-only phrase has no Bitcoin to read', () async {
    const tonOnly =
        'skate achieve plate stereo noise scrub aspect online winter figure '
        'beef prison crunch release expire senior record twenty federal turn '
        'bone junk kick gun';
    var bitcoinAsked = false;
    final discovery =
        await _discoverer(
          bitcoin: MockClient((request) async {
            bitcoinAsked = true;
            return http.Response('down', 503);
          }),
          ton: _noTon,
        ).discover(
          PhraseKeys.deriveSync(tonOnly),
          bitcoinChain: BitcoinChain.testnet4,
          tonNetwork: TonNetwork.testnet,
        );
    expect(bitcoinAsked, isFalse);
    expect(discovery.bitcoin, isEmpty);
    expect(discovery.bitcoinAccounts, isEmpty);
    expect(discovery.complete, isTrue);
    expect(discovery.tonDefaultScheme, TonKeyScheme.native);
    expect(discovery.tonSchemeQuestion, isFalse);
  });
}
