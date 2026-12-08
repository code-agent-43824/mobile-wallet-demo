import 'package:bitcoin_base/bitcoin_base.dart' as btc;
import 'package:blockchain_utils/blockchain_utils.dart'
    show StringUtils, StringEncoding;
import 'package:convert/convert.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mobile_wallet_demo/src/bitcoin/bitcoin_dapp.dart';
import 'package:mobile_wallet_demo/src/bitcoin/bitcoin_key_access.dart';
import 'package:mobile_wallet_demo/src/bitcoin/bitcoin_network.dart';
import 'package:mobile_wallet_demo/src/bitcoin/bitcoin_psbt.dart';
import 'package:mobile_wallet_demo/src/errors/app_error.dart';
import 'package:mobile_wallet_demo/src/transactions/transaction_service.dart';
import 'package:web3dart/web3dart.dart' show MsgSignature, ecRecover;

// The Ethereum key m/44'/60'/0'/0/0 of "abandon … about" (see
// bitcoin_psbt_test.dart). Message signatures (scratch scripts,
// 2026-12-08): `_reference…` were made with bitcoinjs-message 2.2.0,
// `segwitType: 'p2wpkh'` — what Reown's reference wallet answers signMessage
// with. bitcoin_base grinds for a low R, so where the reference R is high
// the wallet's signature differs: `_appHello`, which bitcoinjs-message's
// verify accepted for this address and refused for an altered message.
// Where it is low (`_referenceCyrillic`) the two are the same bytes.
const _privateKey =
    '1ab42cc412b618bdea3a599e3c9bae199ebf030895b039e9db1e30dafb12b727';
const _publicKey =
    '0237b0bb7a8288d38ed49a524b5dc98cff3eb5ca824c9f9dc0dfdb3d9cd600f299';
const _ours = 'tb1qgsvdpdxec8hsu57lhxg5xem7refr233zqds492';
const _theirs = 'tb1qw508d6qejxtdg4y5r3zarvary0c5xw7kxpjzsx';
const _hello = 'Hello, Bitcoin';
const _referenceHello =
    '278e9ba6b981d6c3cd337edb44478e0105a2c9116e1bac12c8009950a3fc817cfa'
    '6b5b66fe749eba005fe97b4502e4a861444336b2f3bc56f3e786d1812acaa260';
const _appHello =
    '2768e103c1a6658c650870fa6c4e821a220c82f1c87ab9976684885f232c54e707'
    '49a95a343dadb53af23934a17bcf52677756c365bf21b1ddc567f92dbae0b493';
const _cyrillic = 'Привет, мир — подписываю на WalletConnect';
const _referenceCyrillic =
    '286655504878b15d3c45dfbcc3f114b8cf9ad93a60756c782fd51a728c1dfdffa3'
    '7527f4dbf3c58a37c8f1f6b66c8ff22e8364fd08f41d203e8a991248e47e912f';

/// The compressed key [signature] (BIP-137, P2WPKH header) recovers for
/// [message] under the wallet's hashing.
String _recovered(String message, String signature) {
  final bytes = hex.decode(signature);
  expect(bytes.first, inInclusiveRange(39, 42));
  BigInt read(List<int> part) =>
      part.fold(BigInt.zero, (value, byte) => (value << 8) | BigInt.from(byte));
  final point = ecRecover(
    BitcoinMessage.hash(message),
    MsgSignature(
      read(bytes.sublist(1, 33)),
      read(bytes.sublist(33)),
      bytes.first - 39 + 27,
    ),
  );
  return hex.encode([if (point[63].isOdd) 3 else 2, ...point.sublist(0, 32)]);
}

final _account = BitcoinAccount(
  chain: BitcoinChain.testnet4,
  publicKeyHex: _publicKey,
);

/// Input 0 is the wallet's (50 000 sat); input 1, when [foreign], someone
/// else's (40 000 sat).
String _psbt({bool foreign = false}) {
  final builder = btc.PsbtBuilderV0.create();
  final theirs = btc.P2wpkhAddress.fromAddress(
    address: _theirs,
    network: btc.BitcoinNetwork.testnet4,
  );
  builder.addInput(
    btc.PsbtTransactionInput.witnessV0(
      outIndex: 0,
      txId: 'd' * 64,
      amount: BigInt.from(50000),
      scriptPubKey: _account.segwitAddress.toScriptPubKey(),
    ),
  );
  if (foreign) {
    builder.addInput(
      btc.PsbtTransactionInput.witnessV0(
        outIndex: 1,
        txId: 'e' * 64,
        amount: BigInt.from(40000),
        scriptPubKey: theirs.toScriptPubKey(),
      ),
    );
  }
  builder.addOutput(
    btc.PsbtTransactionOutput(amount: BigInt.from(30000), address: theirs),
  );
  builder.addOutput(
    btc.PsbtTransactionOutput(
      amount: BigInt.from(19800),
      address: _account.segwitAddress,
    ),
  );
  return StringUtils.decode(builder.toBytes(), encoding: StringEncoding.base64);
}

BitcoinDappRequest _parse(String method, Map<String, Object?> params) =>
    BitcoinDappRequest.parse(
      account: _account,
      method: method,
      params: {'account': _ours, ...params},
    );

Matcher _refused(String detail) => isA<TransactionFailure>()
    .having((e) => e.errorCode, 'code', AppErrorCode.bitcoinRequestInvalid)
    .having((e) => e.errorArgs['detail'], 'detail', contains(detail));

void main() {
  test('chain ids are the CAIP-2 genesis prefixes', () {
    expect(_account.address, _ours);
    expect(
      BitcoinChain.mainnet.caipId,
      'bip122:000000000019d6689c085ae165831e93',
    );
    expect(
      _account.caipAccount,
      'bip122:00000000da84f2bafbbc53dee25a72ae:$_ours',
    );
  });

  test('getAccountAddresses lists the one payment address', () {
    final request =
        _parse('getAccountAddresses', {}) as BitcoinAddressesRequest;
    expect(request.result, [
      {'address': _ours, 'publicKey': _publicKey, 'intention': 'payment'},
    ]);
    final ordinals =
        _parse('getAccountAddresses', {
              'intentions': ['ordinal'],
            })
            as BitcoinAddressesRequest;
    expect(ordinals.result, isEmpty);
  });

  test('requests for another account or method are refused', () {
    expect(
      () => BitcoinDappRequest.parse(
        account: _account,
        method: 'signMessage',
        params: {'account': _theirs, 'message': 'x'},
      ),
      throwsA(_refused('account is not $_ours')),
    );
    expect(
      () => _parse('signTransaction', {}),
      throwsA(_refused('signTransaction is not supported')),
    );
    expect(
      () => BitcoinDappRequest.parse(
        account: _account,
        method: 'signMessage',
        params: ['x'],
      ),
      throwsA(_refused('params must be an object')),
    );
  });

  test('signMessage hashes as bitcoinjs-message and signs BIP-137', () async {
    expect(_recovered(_hello, _referenceHello), _publicKey);
    expect(_recovered(_cyrillic, _referenceCyrillic), _publicKey);
    expect(_recovered('$_hello!', _referenceHello), isNot(_publicKey));

    final signer = privateKeySigner(_privateKey);
    final hello =
        _parse('signMessage', {'message': _hello}) as BitcoinMessageRequest;
    expect(await hello.approve(signer), {
      'address': _ours,
      'signature': _appHello,
    });
    final cyrillic =
        _parse('signMessage', {
              'message': _cyrillic,
              'address': _ours,
              'protocol': 'ecdsa',
            })
            as BitcoinMessageRequest;
    expect(
      await BitcoinMessage.sign(_account, cyrillic.message, signer),
      _referenceCyrillic,
    );
  });

  test('signMessage refuses BIP-322 and other addresses', () {
    expect(
      () => _parse('signMessage', {'message': 'x', 'protocol': 'bip322'}),
      throwsA(_refused('protocol bip322 is not supported')),
    );
    expect(
      () => _parse('signMessage', {'message': 'x', 'address': _theirs}),
      throwsA(_refused('address is not $_ours')),
    );
    expect(
      () => _parse('signMessage', {
        'message': 'x' * (BitcoinMessageRequest.maxBytes + 1),
      }),
      throwsA(_refused('longer than')),
    );
  });

  test('signPsbt signs the inputs asked for and only the wallet\'s', () async {
    final request =
        _parse('signPsbt', {
              'psbt': _psbt(foreign: true),
              'signInputs': [
                {
                  'address': _ours,
                  'index': 0,
                  'sighashTypes': [1],
                },
              ],
            })
            as BitcoinPsbtRequest;
    expect(request.signing, {0});
    expect(request.broadcast, isFalse);
    final signed = BitcoinPsbt.read(
      await request.sign(privateKeySigner(_privateKey)),
      _account,
    );
    expect(signed.inputs.map((input) => input.ours), [true, false]);

    final all = _parse('signPsbt', {'psbt': _psbt()}) as BitcoinPsbtRequest;
    expect(all.signing, {0});
    final broadcast =
        _parse('signPsbt', {'psbt': _psbt(), 'broadcast': true})
            as BitcoinPsbtRequest;
    expect(broadcast.broadcast, isTrue);
    final raw = BitcoinPsbt.finalize(
      await broadcast.sign(privateKeySigner(_privateKey)),
    );
    expect(raw.rawHex, startsWith('02000000000101'));
  });

  test('signPsbt refuses foreign inputs, other sighashes and partial '
      'broadcasts', () {
    final psbt = _psbt(foreign: true);
    expect(
      () => _parse('signPsbt', {
        'psbt': psbt,
        'signInputs': [
          {'address': _ours, 'index': 1},
        ],
      }),
      throwsA(_refused("input 1 is not the wallet's")),
    );
    expect(
      () => _parse('signPsbt', {
        'psbt': psbt,
        'signInputs': [
          {'address': _theirs, 'index': 0},
        ],
      }),
      throwsA(_refused('signInputs address is not $_ours')),
    );
    expect(
      () => _parse('signPsbt', {
        'psbt': psbt,
        'signInputs': [
          {
            'address': _ours,
            'index': 0,
            'sighashTypes': [0x83],
          },
        ],
      }),
      throwsA(_refused('only SIGHASH_ALL')),
    );
    expect(
      () => _parse('signPsbt', {'psbt': psbt, 'broadcast': true}),
      throwsA(_refused('broadcast needs every input')),
    );
    expect(
      () => _parse('signPsbt', {'psbt': 'not a psbt'}),
      throwsA(
        isA<TransactionFailure>().having(
          (e) => e.errorCode,
          'code',
          AppErrorCode.bitcoinPsbtMalformed,
        ),
      ),
    );
  });

  test('sendTransfer takes satoshis and keeps change on the address', () {
    final request =
        _parse('sendTransfer', {
              'recipientAddress': _theirs,
              'amount': '12345',
              'changeAddress': _ours,
            })
            as BitcoinTransferRequest;
    expect(request.recipient, _theirs);
    expect(request.amount, BigInt.from(12345));
    expect(
      () => _parse('sendTransfer', {
        'recipientAddress': _theirs,
        'amount': '0.1',
      }),
      throwsA(_refused('whole number of satoshis')),
    );
    expect(
      () => _parse('sendTransfer', {
        'recipientAddress': _theirs,
        'amount': '1000',
        'changeAddress': _theirs,
      }),
      throwsA(_refused('changeAddress is not $_ours')),
    );
    expect(
      () => _parse('sendTransfer', {
        'recipientAddress': _theirs,
        'amount': '1000',
        'memo': '68656c6c6f',
      }),
      throwsA(_refused('memo is not supported')),
    );
  });
}
