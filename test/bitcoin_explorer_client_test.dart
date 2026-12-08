import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:mobile_wallet_demo/src/bitcoin/bitcoin_explorer_client.dart';
import 'package:mobile_wallet_demo/src/bitcoin/bitcoin_network.dart';
import 'package:mobile_wallet_demo/src/errors/app_error.dart';
import 'package:mobile_wallet_demo/src/transactions/transaction_service.dart';

final _account = BitcoinAccount(
  chain: BitcoinChain.testnet4,
  publicKeyHex:
      '02e7ab2537b5d49e970309aae06e9e49f36ce1c9febbd44ec8e0d1cca0b4f9c319',
);
const _me = 'tb1q6rz28mcfaxtmd6v789l9rrlrusdprr9pqcpvkl';
const _other = 'tb1qw508d6qejxtdg4y5r3zarvary0c5xw7kxpjzsx';
final _txIn = 'a' * 64;
final _txOut = 'b' * 64;

/// One explorer's answers for [_me]: 150 000 sat received, then a send of
/// 40 000 + fee 1 000 still in the mempool.
http.Response _esplora(http.Request request) {
  final path = request.url.path.replaceFirst(RegExp(r'^/testnet4/api'), '');
  final body = switch (path) {
    '/address/$_me' => {
      'chain_stats': {'funded_txo_sum': 150000, 'spent_txo_sum': 0},
      'mempool_stats': {'funded_txo_sum': 109000, 'spent_txo_sum': 150000},
    },
    '/address/$_me/utxo' => [
      {
        'txid': _txOut,
        'vout': 1,
        'value': 109000,
        'status': {'confirmed': false},
      },
    ],
    '/address/$_me/txs' => [
      {
        'txid': _txOut,
        'status': {'confirmed': false},
        'vin': [
          {
            'prevout': {'scriptpubkey_address': _me, 'value': 150000},
          },
        ],
        'vout': [
          {'scriptpubkey_address': _other, 'value': 40000},
          {'scriptpubkey_address': _me, 'value': 109000},
        ],
      },
      {
        'txid': _txIn,
        'status': {'confirmed': true, 'block_time': 1796706638},
        'vin': [
          {
            'prevout': {'scriptpubkey_address': _other, 'value': 200000},
          },
        ],
        'vout': [
          {'scriptpubkey_address': _me, 'value': 150000},
        ],
      },
    ],
    '/fee-estimates' => {'1': 12.5, '2': 9.0, '6': 4.2, '144': 0.4},
    _ => null,
  };
  if (body == null) return http.Response('not found', 404);
  // mempool.space answers fee estimates with 203 on Mainnet.
  return http.Response(jsonEncode(body), path == '/fee-estimates' ? 203 : 200);
}

void main() {
  test('reads balance, coins and history of the address', () async {
    final client = BitcoinExplorerClient(
      client: MockClient((request) async => _esplora(request)),
    );
    final state = await client.addressState(_account);

    expect(_account.address, _me);
    expect(state.confirmed, BigInt.from(150000));
    expect(state.pending, BigInt.from(-41000));
    expect(state.utxos.single.value, BigInt.from(109000));
    expect(state.utxos.single.confirmed, isFalse);
    expect(state.activity.map((entry) => entry.amount), <BigInt>[
      BigInt.from(-41000),
      BigInt.from(150000),
    ]);
    expect(state.activity.first.time, isNull);
    expect(state.activity.last.time, DateTime.utc(2026, 12, 8, 5, 10, 38));
    expect(state.source, 'mempool.space');
  });

  test('asks the next explorer when the first is down', () async {
    final hosts = <String>[];
    final client = BitcoinExplorerClient(
      client: MockClient((request) async {
        hosts.add(request.url.host);
        if (request.url.host == 'mempool.space') {
          return http.Response('upstream', 502);
        }
        return _esplora(request);
      }),
    );
    final state = await client.addressState(_account);
    expect(state.source, 'blockstream.info');
    expect(hosts, contains('blockstream.info'));
  });

  test('says Bitcoin is unavailable when every explorer fails', () async {
    final client = BitcoinExplorerClient(
      client: MockClient((request) async => http.Response('down', 503)),
    );
    await expectLater(
      client.addressState(_account),
      throwsA(
        isA<TransactionFailure>().having(
          (failure) => failure.errorCode,
          'code',
          AppErrorCode.bitcoinApiUnavailable,
        ),
      ),
    );
  });

  test('takes the fee for the first target at or after three blocks', () async {
    final client = BitcoinExplorerClient(
      client: MockClient((request) async => _esplora(request)),
    );
    expect(await client.feeRate(BitcoinChain.testnet4), 4.2);
    expect(await client.feeRate(BitcoinChain.testnet4, targetBlocks: 1), 12.5);
    // Below the relay minimum the rate is raised to 1 sat/vB.
    expect(await client.feeRate(BitcoinChain.testnet4, targetBlocks: 100), 1.0);
  });

  test('a refused transaction is not sent to the next explorer', () async {
    final hosts = <String>[];
    final client = BitcoinExplorerClient(
      client: MockClient((request) async {
        hosts.add(request.url.host);
        return http.Response(
          'sendrawtransaction RPC error: {"code":-26,"message":"dust"}',
          400,
        );
      }),
    );
    await expectLater(
      client.broadcast(BitcoinChain.testnet4, '00'),
      throwsA(
        isA<TransactionFailure>().having(
          (failure) => failure.message,
          'message',
          contains('dust'),
        ),
      ),
    );
    expect(hosts, <String>['mempool.space']);
  });

  test('broadcast falls back on a server error and returns the txid', () async {
    final client = BitcoinExplorerClient(
      client: MockClient((request) async {
        if (request.url.host == 'mempool.space') {
          return http.Response('busy', 503);
        }
        expect(request.method, 'POST');
        expect(request.body, 'deadbeef');
        return http.Response(_txOut, 200);
      }),
    );
    expect(await client.broadcast(BitcoinChain.testnet4, 'deadbeef'), _txOut);
  });

  test('a transaction the explorer does not know reads as unknown', () async {
    final client = BitcoinExplorerClient(
      client: MockClient((request) async {
        if (request.url.path.endsWith('/$_txIn/status')) {
          return http.Response('{"confirmed":true}', 200);
        }
        return http.Response('Transaction not found', 404);
      }),
    );
    expect(await client.isConfirmed(BitcoinChain.testnet4, _txIn), isTrue);
    expect(await client.isConfirmed(BitcoinChain.testnet4, _txOut), isNull);
  });
}
