import 'package:bip32/bip32.dart' as bip32;
import 'package:bip39/bip39.dart' as bip39;
import 'package:bitcoin_base/bitcoin_base.dart' as btc;
import 'package:blockchain_utils/blockchain_utils.dart'
    show StringUtils, StringEncoding;
import 'package:convert/convert.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mobile_wallet_demo/src/bitcoin/bitcoin_dapp.dart';
import 'package:mobile_wallet_demo/src/bitcoin/bitcoin_explorer_client.dart';
import 'package:mobile_wallet_demo/src/bitcoin/bitcoin_hd.dart';
import 'package:mobile_wallet_demo/src/bitcoin/bitcoin_network.dart';
import 'package:mobile_wallet_demo/src/bitcoin/bitcoin_psbt.dart';
import 'package:mobile_wallet_demo/src/bitcoin/bitcoin_wallet_reader.dart';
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

/// The session's address: the Ethereum-key address the vectors above were
/// signed with, as one the wallet owns.
final _owned = BitcoinOwnedAddress(
  chain: BitcoinChain.testnet4,
  publicKeyHex: _publicKey,
  path: "m/44'/60'/0'/0/0",
);

final _wallet = BitcoinWalletState(
  chain: BitcoinChain.testnet4,
  addresses: const [],
  receive: _owned,
  change: _owned,
  activity: const [],
  source: 'test',
);

/// Every signature is the Ethereum key's.
Future<String> _signer(
  BitcoinOwnedAddress owner,
  List<int> digest,
  int sighash,
) async {
  expect(owner, _owned);
  return btc.ECPrivate.fromHex(_privateKey).signECDSA(digest, sighash: sighash);
}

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
      scriptPubKey: _owned.baseAddress.toScriptPubKey(),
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
      address: _owned.baseAddress,
    ),
  );
  return StringUtils.decode(builder.toBytes(), encoding: StringEncoding.base64);
}

BitcoinDappRequest _parse(
  String method,
  Map<String, Object?> params, {
  BitcoinWalletState? wallet,
}) => BitcoinDappRequest.parse(
  session: _owned,
  wallet: wallet ?? _wallet,
  method: method,
  params: {'account': _ours, ...params},
);

Matcher _refused(String detail) => isA<TransactionFailure>()
    .having((e) => e.errorCode, 'code', AppErrorCode.bitcoinRequestInvalid)
    .having((e) => e.errorArgs['detail'], 'detail', contains(detail));

void main() {
  test('chain ids are the CAIP-2 genesis prefixes', () {
    expect(_owned.address, _ours);
    expect(
      BitcoinChain.mainnet.caipId,
      'bip122:000000000019d6689c085ae165831e93',
    );
    expect(
      BitcoinChain.testnet4.caipId,
      'bip122:00000000da84f2bafbbc53dee25a72ae',
    );
  });

  test('getAccountAddresses lists the session, receive and coin addresses', () {
    final session = {
      'address': _ours,
      'publicKey': _publicKey,
      'path': "m/44'/60'/0'/0/0",
      'intention': 'payment',
    };
    final request =
        _parse('getAccountAddresses', {}) as BitcoinAddressesRequest;
    expect(request.result, [session]);
    // Before the first read only the session's address is known.
    final unread =
        BitcoinDappRequest.parse(
              session: _owned,
              wallet: null,
              method: 'getAccountAddresses',
              params: {'account': _ours},
            )
            as BitcoinAddressesRequest;
    expect(unread.result, [session]);
    final holder = BitcoinOwnedAddress(
      chain: BitcoinChain.testnet4,
      publicKeyHex:
          '02a7451395735369f2ecdfc829c0f774e88ef1303dfe5b2f04dbaab30a535dfdd6',
      path: "m/44'/1'/0'/0/0",
      legacy: true,
    );
    BitcoinOwnedAddressState holding(BitcoinOwnedAddress owned, int coins) =>
        BitcoinOwnedAddressState(
          owned: owned,
          change: false,
          index: 0,
          state: BitcoinAddressState(
            confirmed: BigInt.from(coins),
            pending: BigInt.zero,
            utxos: [
              for (var i = 0; i < coins; i++)
                BitcoinUtxo(
                  txid: 'f' * 64,
                  vout: i,
                  value: BigInt.one,
                  confirmed: true,
                ),
            ],
            activity: const [],
            source: 'test',
          ),
        );
    final read =
        _parse(
              'getAccountAddresses',
              {
                'intentions': ['payment'],
              },
              wallet: BitcoinWalletState(
                chain: BitcoinChain.testnet4,
                addresses: [holding(_owned, 0), holding(holder, 1)],
                receive: _owned,
                change: _owned,
                activity: const [],
                source: 'test',
              ),
            )
            as BitcoinAddressesRequest;
    expect(read.result, [
      session,
      {
        'address': 'mkpZhYtJu2r87Js3pDiWJDmPte2NRZ8bJV',
        'publicKey': holder.publicKeyHex,
        'path': "m/44'/1'/0'/0/0",
        'intention': 'payment',
      },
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
        session: _owned,
        wallet: _wallet,
        method: 'signMessage',
        params: {'account': _theirs, 'message': 'x'},
      ),
      throwsA(_refused('account is not $_ours')),
    );
    // Anything but the addresses waits for the wallet to be read.
    expect(
      () => BitcoinDappRequest.parse(
        session: _owned,
        wallet: null,
        method: 'signMessage',
        params: {'account': _ours, 'message': 'x'},
      ),
      throwsA(
        isA<TransactionFailure>().having(
          (e) => e.errorCode,
          'code',
          AppErrorCode.bitcoinApiUnavailable,
        ),
      ),
    );
    expect(
      () => _parse('signTransaction', {}),
      throwsA(_refused('signTransaction is not supported')),
    );
    expect(
      () => BitcoinDappRequest.parse(
        session: _owned,
        wallet: _wallet,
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

    const signer = _signer;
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
      await BitcoinMessage.sign(_owned, cyrillic.message, signer),
      _referenceCyrillic,
    );
  });

  test('signMessage signs with the address the dApp names', () async {
    final root = bip32.BIP32.fromSeed(
      bip39.mnemonicToSeed(
        'abandon abandon abandon abandon abandon abandon abandon abandon '
        'abandon abandon abandon about',
      ),
    );
    final legacy = BitcoinAccountKey.fromRoot(
      root,
      BitcoinPurpose.bip44,
      BitcoinChain.testnet4,
    ).owned(index: 0);
    final wallet = BitcoinWalletState(
      chain: BitcoinChain.testnet4,
      addresses: [
        BitcoinOwnedAddressState(
          owned: legacy,
          change: false,
          index: 0,
          state: BitcoinAddressState(
            confirmed: BigInt.zero,
            pending: BigInt.zero,
            utxos: const [],
            activity: const [],
            source: 'test',
          ),
        ),
      ],
      receive: _owned,
      change: _owned,
      activity: const [],
      source: 'test',
    );
    final request =
        _parse('signMessage', {
              'message': _hello,
              'address': legacy.address,
            }, wallet: wallet)
            as BitcoinMessageRequest;
    expect(request.signer, legacy);
    final answer = await request.approve(
      (owner, digest, sighash) async => btc.ECPrivate.fromBytes(
        root.derivePath(owner.path).privateKey!,
      ).signECDSA(digest, sighash: sighash),
    );
    expect(answer['address'], 'mkpZhYtJu2r87Js3pDiWJDmPte2NRZ8bJV');
    // BIP-137: a compressed P2PKH key is headed 31 to 34.
    final signature = hex.decode(answer['signature']! as String);
    expect(signature.first, inInclusiveRange(31, 34));
    expect(
      _recovered(
        _hello,
        hex.encode([signature.first + 8, ...signature.sublist(1)]),
      ),
      legacy.publicKeyHex,
    );
  });

  test('signMessage refuses BIP-322 and other addresses', () {
    expect(
      () => _parse('signMessage', {'message': 'x', 'protocol': 'bip322'}),
      throwsA(_refused('protocol bip322 is not supported')),
    );
    expect(
      () => _parse('signMessage', {'message': 'x', 'address': _theirs}),
      throwsA(_refused("address $_theirs is not the wallet's")),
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
    final signed = BitcoinPsbt.read(await request.sign(_signer), _wallet);
    expect(signed.inputs.map((input) => input.ours), [true, false]);

    final all = _parse('signPsbt', {'psbt': _psbt()}) as BitcoinPsbtRequest;
    expect(all.signing, {0});
    final broadcast =
        _parse('signPsbt', {'psbt': _psbt(), 'broadcast': true})
            as BitcoinPsbtRequest;
    expect(broadcast.broadcast, isTrue);
    final raw = BitcoinPsbt.finalize(await broadcast.sign(_signer));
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
      throwsA(_refused('signInputs address of input 0 is not $_ours')),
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
    expect(request.changeAddress, _owned);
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
      throwsA(_refused("changeAddress $_theirs is not the wallet's")),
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
