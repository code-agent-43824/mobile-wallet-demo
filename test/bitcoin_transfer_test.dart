import 'package:convert/convert.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mobile_wallet_demo/src/bitcoin/bitcoin_explorer_client.dart';
import 'package:mobile_wallet_demo/src/bitcoin/bitcoin_network.dart';
import 'package:mobile_wallet_demo/src/bitcoin/bitcoin_transfer.dart';
import 'package:mobile_wallet_demo/src/errors/app_error.dart';
import 'package:mobile_wallet_demo/src/key_storage/phone_bitcoin_keys.dart';
import 'package:mobile_wallet_demo/src/transactions/transaction_service.dart';

const _mnemonic =
    'abandon abandon abandon abandon abandon abandon abandon abandon abandon '
    'abandon abandon about';

/// BIP173's test address, valid on every test network.
const _recipient = 'tb1qw508d6qejxtdg4y5r3zarvary0c5xw7kxpjzsx';

final _account = BitcoinAccount(
  chain: BitcoinChain.testnet4,
  publicKeyHex: hex.encode(
    PhoneBitcoinKeys.derive(_mnemonic, BitcoinChain.testnet4).publicKey,
  ),
);

BitcoinUtxo _coin(String fill, int sats, {bool confirmed = true}) =>
    BitcoinUtxo(
      txid: fill * 64,
      vout: 0,
      value: BigInt.from(sats),
      confirmed: confirmed,
    );

Matcher _fails(AppErrorCode code) =>
    throwsA(isA<TransactionFailure>().having((f) => f.errorCode, 'code', code));

void main() {
  test('signs a P2WPKH send that an independent library verifies', () async {
    final plan = BitcoinTransferBuilder.plan(
      account: _account,
      recipient: _recipient,
      amount: BigInt.from(40000),
      feeRate: 2,
      utxos: [_coin('a', 100000)],
    );
    expect(plan.fee, BigInt.from(280));
    expect(plan.change, BigInt.from(59720));

    final signed = await BitcoinTransferBuilder.sign(
      plan,
      PhoneBitcoinKeys.signer(_mnemonic, BitcoinChain.testnet4),
    );
    // RFC 6979 signatures are deterministic. These bytes were checked with
    // embit (docs/JOURNAL.md 2026-12-08): version 2, sequence 0xfffffffd
    // (replace-by-fee), 40000 sat to the recipient, 59720 sat back to
    // tb1q6rz28…, the witness key of m/84'/1'/0'/0/0 and a valid BIP143
    // signature with SIGHASH_ALL.
    expect(
      signed.rawHex,
      '02000000000101aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa'
      'aaaaaaaaaaaaaa0000000000fdffffff02409c000000000000160014751e76e8'
      '199196d454941c45d1b3a323f1433bd648e9000000000000160014d0c4a3ef09'
      'e997b6e99e397e518fe3e41a118ca10247304402205f18453022c6fcff9461f9'
      '64695d7d9f13c70549a5397ec7a03333fe148d013702206a764a9cdafde63cbc'
      '0cfd20d109af97e6f494ef908b6cbaaf7c1315f30355aa012102e7ab2537b5d4'
      '9e970309aae06e9e49f36ce1c9febbd44ec8e0d1cca0b4f9c31900000000',
    );
    expect(
      signed.txid,
      '7f612946da0d335019fb020a522eb45372d65f7178985636d2dcea7f1cbd3881',
    );
  });

  test('change below the dust limit goes to the fee', () {
    final plan = BitcoinTransferBuilder.plan(
      account: _account,
      recipient: _recipient,
      amount: BigInt.from(40000),
      feeRate: 2,
      utxos: [_coin('a', 40300)],
    );
    expect(plan.change, BigInt.zero);
    expect(plan.fee, BigInt.from(300));
  });

  test('spends confirmed coins only, largest first', () {
    final plan = BitcoinTransferBuilder.plan(
      account: _account,
      recipient: _recipient,
      amount: BigInt.from(50000),
      feeRate: 1,
      utxos: [
        _coin('b', 30000),
        _coin('c', 90000, confirmed: false),
        _coin('d', 60000),
      ],
    );
    expect(plan.inputs.map((coin) => coin.txid[0]), ['d']);
  });

  test('refuses what cannot be sent', () {
    BitcoinTransferPlan plan({
      String recipient = _recipient,
      int amount = 40000,
      List<BitcoinUtxo>? utxos,
    }) => BitcoinTransferBuilder.plan(
      account: _account,
      recipient: recipient,
      amount: BigInt.from(amount),
      feeRate: 2,
      utxos: utxos ?? [_coin('a', 100000)],
    );
    // A Mainnet address on testnet4, and no address at all.
    expect(
      () => plan(recipient: 'bc1qcr8te4kr609gcawutmrza0j4xv80jy8z306fyu'),
      _fails(AppErrorCode.bitcoinAddressInvalid),
    );
    expect(
      () => plan(recipient: 'hello'),
      _fails(AppErrorCode.bitcoinAddressInvalid),
    );
    expect(() => plan(amount: 293), _fails(AppErrorCode.bitcoinAmountTooSmall));
    expect(
      () => plan(amount: 99900),
      _fails(AppErrorCode.bitcoinInsufficientFunds),
    );
    expect(
      () => plan(utxos: [_coin('a', 100000, confirmed: false)]),
      _fails(AppErrorCode.bitcoinInsufficientFunds),
    );
  });
}
