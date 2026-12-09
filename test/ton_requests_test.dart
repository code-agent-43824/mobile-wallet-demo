import 'dart:convert';
import 'dart:typed_data';

import 'package:convert/convert.dart';
import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mobile_wallet_demo/src/phrase/phrase_keys.dart';
import 'package:mobile_wallet_demo/src/errors/app_error.dart';
import 'package:mobile_wallet_demo/src/ton/keeper_sign_request.dart';
import 'package:mobile_wallet_demo/src/ton/ton_account.dart';
import 'package:mobile_wallet_demo/src/ton/ton_network.dart';
import 'package:mobile_wallet_demo/src/ton/ton_requests.dart';
import 'package:mobile_wallet_demo/src/transactions/transaction_service.dart';
import 'package:ton_dart/ton_dart.dart' hide TonAccount;

import 'fixtures/ton_test_vectors.dart';

final _account = TonAccount(
  hex.decode(
    'f6c450a16bb1c514e22f1977e390a3025599aa1e7b00068a6aacf2119484c1bd',
  ),
  network: TonNetwork.mainnet,
);
const _timestamp = 1796000000;
const _domain = 'demo.example';

// Unsigned request captured by the signer callback of @ton/ton WalletContractV5R1.
const _keeperBody =
    'b5ee9c724101060100a40001217369676e7fffff116b0cc9b400000007a001020a0ec3c86d030205020a'
    '0ec3c86d0303040000007a62000888888888888888888888888888888888888888888888888888888888'
    '888888a03aa6a600000000000000000000000000000000000068656c6c6f007662001111111111111111'
    '111111111111111111111111111111111111111111111111161a80000000000000000000000000000000'
    '0000776f726c6407e2e764';

void main() {
  test(
    'assembles Keeper QR frames and returns the original cell signature',
    () async {
      final link = Uri(
        scheme: 'tonsign',
        host: 'v1',
        path: '/',
        queryParameters: {
          'network': 'ton',
          'pk': _account.publicKeyHex,
          'tn': '-239',
          'v': 'v5r1',
          'body': _keeperBody,
        },
      ).toString();
      final assembler = KeeperQrAssembler();
      expect(assembler.add('orphan frame'), isNull);
      expect(assembler.add(link.substring(0, 256)), isNull);
      expect(assembler.add(link.substring(0, 256)), isNull);
      expect(assembler.add(link.substring(256, 400)), isNull);
      expect(assembler.add(link.substring(400)), link);
      final request = KeeperSignRequest.parse(link, _account);
      final seed = PhraseKeys.tonPrivateSeed(
        tonTestMnemonic,
        TonKeyScheme.native,
      );
      final algorithm = Ed25519();
      final key = await algorithm.newKeyPairFromSeed(seed);
      seed.fillRange(0, seed.length, 0);
      addTearDown(key.destroy);
      final result = await request.approve(
        (hash) async => Uint8List.fromList(
          (await algorithm.sign(hash, keyPair: key)).bytes,
        ),
        nowSeconds: () => _timestamp,
      );
      expect(result.scheme, 'tonkeeper');
      expect(result.host, 'publish');
      expect(
        await _account.verify(
          request.transaction.hash,
          hex.decode(result.queryParameters['sign']!),
        ),
        isTrue,
      );
      expect(
        () => KeeperSignRequest.parse(
          link.replaceFirst('tn=-239', 'tn=-3'),
          _account,
        ),
        _failsWith(AppErrorCode.tonOtherNetwork),
      );
      expect(
        () => KeeperSignRequest.parse(
          '$link&pk=${_account.publicKeyHex}',
          _account,
        ),
        _failsWith(AppErrorCode.tonRequestInvalid),
      );
      // Tonkeeper's signer builds W5 bodies; an older wallet sends in the app.
      for (final version in [TonWalletVersion.v3r2, TonWalletVersion.v4r2]) {
        expect(
          () => KeeperSignRequest.parse(link, _account.withVersion(version)),
          _failsWith(AppErrorCode.tonAirGapW5Only),
        );
      }
    },
  );

  test(
    'proof and each SignData variant match independent TON vectors',
    () async {
      final seed = PhraseKeys.tonPrivateSeed(
        tonTestMnemonic,
        TonKeyScheme.native,
      );
      final Ed25519 algorithm = Ed25519();
      final key = await algorithm.newKeyPairFromSeed(seed);
      seed.fillRange(0, seed.length, 0);
      addTearDown(key.destroy);
      TonHashSigner matching(String expected) => (hash) async {
        expect(hex.encode(hash), expected);
        return Uint8List.fromList(
          (await algorithm.sign(hash, keyPair: key)).bytes,
        );
      };
      final proof = await buildTonProof(
        account: _account,
        domain: _domain,
        payload: 'challenge',
        timestamp: _timestamp,
        sign: matching(
          '7a9ea7271d35a1c1078b0a1ae478827248eed585ca7a9a28bfde5dbfd37d646a',
        ),
      );
      expect(proof['domain'], {'lengthBytes': 12, 'value': _domain});
      expect(proof['timestamp'], _timestamp);
      expect(base64Decode(proof['signature'] as String), hasLength(64));
      for (final (payload, digest) in [
        (
          {'type': 'text', 'text': 'Проверка TON'},
          '9731ab5d3af2df394031bc8b4ebadcbf8da3d0a2065440b12ae58e652300be51',
        ),
        (
          {'type': 'binary', 'bytes': 'AP8q'},
          '1fd2b6e22f905d0f1ae95f75dc8af3deca293a559fa1125de0e31542c339b909',
        ),
        (
          {
            'type': 'cell',
            'schema': 'demo#11223344 = Demo;',
            'cell': 'te6cckEBAQEABgAACBEiM0TGgu1n',
          },
          '8eacb72d0f3d60b4d3a35f31b2a383356444ab27a1e6d78bf413a0953a2aec67',
        ),
      ]) {
        final request = TonSignData.parse(
          account: _account,
          domain: _domain,
          payload: payload,
        );
        final response = await request.approve(
          matching(digest),
          timestamp: _timestamp,
        );
        expect(response['address'], _account.rawAddress);
        expect(response['payload'], payload);
        expect(response['domain'], _domain);
      }
    },
  );

  test('keeps exact Keeper bytes and encodes the same dApp messages', () {
    final offline = TonWalletRequest.fromKeeperBody(_account, _keeperBody);
    expect(offline.seqno, 7);
    expect(offline.validUntil, _timestamp + 180);
    expect(offline.messages.map((m) => m.comment), ['hello', 'world']);
    expect(offline.messages.map((m) => m.amount), [
      BigInt.from(123000000),
      BigInt.from(50000),
    ]);
    expect(
      hex.encode(offline.hash),
      '8a19474bd8aea1648197ccac09f9bd24804aaf6c498fe94fc327154bf1ae6d61',
    );
    final dapp = TonTransactionRequest.parse(
      account: _account,
      payload: {
        'network': '-239',
        'from': _account.address,
        'valid_until': _timestamp + 180,
        'messages': [
          for (final (digit, value, comment) in [
            ('11', '123000000', 'hello'),
            ('22', '50000', 'world'),
          ])
            {
              'address': TonAddress(
                '0:${digit * 32}',
              ).toFriendly(bounceable: true).address,
              'amount': value,
              'payload': beginCell()
                  .storeUint32(0)
                  .storeStringTail(comment)
                  .endCell()
                  .toBase64(),
            },
        ],
      },
    );
    final same = TonWalletRequest.create(
      account: _account,
      seqno: 7,
      validUntil: dapp.validUntil!,
      messages: dapp.messages,
    );
    final parsed = TonWalletRequest.fromKeeperBody(_account, same.body.toHex());
    expect(
      parsed.messages.map((message) => message.bodyHash),
      offline.messages.map((message) => message.bodyHash),
    );
    expect(
      parsed.messages.map(
        (message) => [
          message.destination.toRawAddress(),
          message.amount,
          message.bounce,
        ],
      ),
      offline.messages.map(
        (message) => [
          message.destination.toRawAddress(),
          message.amount,
          message.bounce,
        ],
      ),
    );
    expect(
      () => offline.checkDeadline(_timestamp + 180),
      _failsWith(AppErrorCode.tonQuoteExpired),
    );
    expect(
      () => TonWalletRequest.fromKeeperBody(
        _account.onNetwork(TonNetwork.testnet),
        _keeperBody,
      ),
      _failsWith(AppErrorCode.tonOtherNetwork),
    );
  });

  test('rejects different sender, wrong network, and unreviewable actions', () {
    expect(
      () => TonSignData.parse(
        account: _account,
        domain: _domain,
        payload: {'type': 'text', 'text': 'demo', 'from': '0:${'11' * 32}'},
      ),
      _failsWith(AppErrorCode.txSenderMismatch),
    );
    expect(
      () => TonTransactionRequest.parse(
        account: _account,
        payload: {'network': '-3'},
      ),
      _failsWith(AppErrorCode.tonOtherNetwork),
    );
    final original = TonWalletRequest.fromKeeperBody(_account, _keeperBody);
    final drain = TonWalletRequest.create(
      account: _account,
      seqno: 7,
      validUntil: _timestamp + 180,
      messages: [TonOutgoingMessage(original.messages.first.message, 130)],
    );
    expect(
      () => TonWalletRequest.fromKeeperBody(
        _account,
        hex.encode(drain.body.toBoc()),
      ),
      _failsWith(AppErrorCode.tonRequestInvalid),
    );
  });
}

Matcher _failsWith(AppErrorCode code) => throwsA(
  isA<TransactionFailure>().having(
    (failure) => failure.errorCode,
    'code',
    code,
  ),
);
