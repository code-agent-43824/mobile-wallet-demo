import 'package:bip32/bip32.dart' as bip32;
import 'package:bip39/bip39.dart' as bip39;
import 'package:bitcoin_base/bitcoin_base.dart' as btc;
import 'package:convert/convert.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mobile_wallet_demo/src/bitcoin/bitcoin_explorer_client.dart';
import 'package:mobile_wallet_demo/src/bitcoin/bitcoin_hd.dart';
import 'package:mobile_wallet_demo/src/bitcoin/bitcoin_network.dart';
import 'package:mobile_wallet_demo/src/bitcoin/bitcoin_transfer.dart';
import 'package:mobile_wallet_demo/src/errors/app_error.dart';
import 'package:mobile_wallet_demo/src/transactions/transaction_service.dart';

const _mnemonic =
    'abandon abandon abandon abandon abandon abandon abandon abandon abandon '
    'abandon abandon about';

/// BIP173's test address, valid on every test network.
const _recipient = 'tb1qw508d6qejxtdg4y5r3zarvary0c5xw7kxpjzsx';

/// The key of the signed fixture below: [_mnemonic] at m/84'/1'/0'/0/0, as
/// the pilot first derived it. The fixture checks signing, whatever the path
/// a wallet's key comes from.
final String _privateKey = hex.encode(
  bip32.BIP32
      .fromSeed(bip39.mnemonicToSeed(_mnemonic))
      .derivePath("m/84'/1'/0'/0/0")
      .privateKey!,
);

final _owned = BitcoinOwnedAddress(
  chain: BitcoinChain.testnet4,
  publicKeyHex: btc.ECPrivate.fromHex(_privateKey).getPublic().toHex(),
  path: "m/84'/1'/0'/0/0",
);

List<BitcoinCoin> _coins(List<BitcoinUtxo> utxos) => [
  for (final utxo in utxos) BitcoinCoin(utxo, _owned),
];

/// Signs with one private key, hex.
BitcoinInputSigner _keySigner(String privateKeyHex) {
  final key = btc.ECPrivate.fromHex(privateKeyHex);
  return (owner, digest, sighash) async =>
      key.signECDSA(digest, sighash: sighash);
}

BitcoinUtxo _coin(String fill, int sats, {bool confirmed = true}) =>
    BitcoinUtxo(
      txid: fill * 64,
      vout: 0,
      value: BigInt.from(sats),
      confirmed: confirmed,
    );

/// Every input is the one test key's.
final BitcoinInputSigner _signer = _keySigner(_privateKey);

Matcher _fails(AppErrorCode code) =>
    throwsA(isA<TransactionFailure>().having((f) => f.errorCode, 'code', code));

void main() {
  test('signs a P2WPKH send that an independent library verifies', () async {
    final plan = BitcoinTransferBuilder.plan(
      chain: BitcoinChain.testnet4,
      changeAddress: _owned,
      recipient: _recipient,
      amount: BigInt.from(40000),
      feeRate: 2,
      coins: _coins([_coin('a', 100000)]),
    );
    expect(plan.fee, BigInt.from(282));
    expect(plan.change, BigInt.from(59718));

    final signed = await BitcoinTransferBuilder.sign(plan, _signer);
    // RFC 6979 signatures are deterministic. These bytes were checked with
    // embit (2026-12-09): version 2, sequence 0xfffffffd
    // (replace-by-fee), 40000 sat to the recipient, 59718 sat back to
    // tb1q6rz28…, the witness key of m/84'/1'/0'/0/0 and a valid BIP143
    // signature with SIGHASH_ALL.
    expect(
      signed.rawHex,
      '02000000000101aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa'
      'aaaaaaaaaaaaaa0000000000fdffffff02409c000000000000160014751e76e8'
      '199196d454941c45d1b3a323f1433bd646e9000000000000160014d0c4a3ef09'
      'e997b6e99e397e518fe3e41a118ca1024730440220327f2dde0d0d709a2aa5e4'
      '3aa15b9b1af577864ce601b0d8fd004c98774a0d8502207472611ea519749ca9'
      'a55338721999d79d06efd17f87141bd3efd82154afe902012102e7ab2537b5d4'
      '9e970309aae06e9e49f36ce1c9febbd44ec8e0d1cca0b4f9c31900000000',
    );
    expect(
      signed.txid,
      'b0c14a84b53db79741b252e4ef3f330817e8d629c4b83b4e5a81deb1f72854d9',
    );
  });

  test('change below the dust limit goes to the fee', () {
    final plan = BitcoinTransferBuilder.plan(
      chain: BitcoinChain.testnet4,
      changeAddress: _owned,
      recipient: _recipient,
      amount: BigInt.from(40000),
      feeRate: 2,
      coins: _coins([_coin('a', 40300)]),
    );
    expect(plan.change, BigInt.zero);
    expect(plan.fee, BigInt.from(300));
  });

  test('spends confirmed coins only, largest first', () {
    final plan = BitcoinTransferBuilder.plan(
      chain: BitcoinChain.testnet4,
      changeAddress: _owned,
      recipient: _recipient,
      amount: BigInt.from(50000),
      feeRate: 1,
      coins: _coins([
        _coin('b', 30000),
        _coin('c', 90000, confirmed: false),
        _coin('d', 60000),
      ]),
    );
    expect(plan.inputs.map((coin) => coin.txid[0]), ['d']);
  });

  test('refuses what cannot be sent', () {
    BitcoinTransferPlan plan({
      String recipient = _recipient,
      int amount = 40000,
      List<BitcoinUtxo>? utxos,
    }) => BitcoinTransferBuilder.plan(
      chain: BitcoinChain.testnet4,
      changeAddress: _owned,
      recipient: recipient,
      amount: BigInt.from(amount),
      feeRate: 2,
      coins: _coins(utxos ?? [_coin('a', 100000)]),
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

  test('sends everything confirmed, less the fee, with no change', () {
    final plan = BitcoinTransferBuilder.plan(
      chain: BitcoinChain.testnet4,
      changeAddress: _owned,
      recipient: _recipient,
      amount: BigInt.zero,
      feeRate: 2,
      coins: _coins([
        _coin('a', 100000),
        _coin('b', 50000),
        _coin('c', 9, confirmed: false),
      ]),
      sendAll: true,
    );
    expect(plan.inputs, hasLength(2));
    expect(plan.change, BigInt.zero);
    expect(plan.amount + plan.fee, BigInt.from(150000));
  });

  test(
    'a replacement keeps coins and amount and pays more from change',
    () async {
      final sent = BitcoinTransferBuilder.plan(
        chain: BitcoinChain.testnet4,
        changeAddress: _owned,
        recipient: _recipient,
        amount: BigInt.from(40000),
        feeRate: 2,
        coins: _coins([_coin('a', 100000)]),
      );
      final bumped = BitcoinTransferBuilder.bump(sent, 5);
      expect(bumped.inputs, sent.inputs);
      expect(bumped.amount, sent.amount);
      expect(bumped.recipient, sent.recipient);
      expect(bumped.fee, BigInt.from(705));
      expect(bumped.change, sent.change - (bumped.fee - sent.fee));
      // The fee must grow by at least 1 sat/vB of the new size (BIP125).
      final barely = BitcoinTransferBuilder.bump(sent, 2.1);
      expect(barely.fee, sent.fee + BigInt.from(141));
      final signed = await BitcoinTransferBuilder.sign(bumped, _signer);
      expect(signed.rawHex, contains('fdffffff'));
      expect(
        () => BitcoinTransferBuilder.bump(sent, 1000),
        _fails(AppErrorCode.bitcoinInsufficientFunds),
      );
    },
  );

  test(
    'spends legacy and Native SegWit coins, each with its own key',
    () async {
      final root = bip32.BIP32.fromSeed(bip39.mnemonicToSeed(_mnemonic));
      BitcoinAccountKey account(BitcoinPurpose purpose) {
        final node = root.derivePath("m/${purpose.number}'/1'/0'");
        return BitcoinAccountKey(
          purpose: purpose,
          chain: BitcoinChain.testnet4,
          publicKey: node.publicKey,
          chainCode: node.chainCode,
        );
      }

      final segwit = account(BitcoinPurpose.bip84).owned(index: 0);
      final legacy = account(BitcoinPurpose.bip44).owned(index: 0);
      final change = account(
        BitcoinPurpose.bip84,
      ).owned(change: true, index: 0);
      final plan = BitcoinTransferBuilder.plan(
        chain: BitcoinChain.testnet4,
        recipient: _recipient,
        amount: BigInt.from(120000),
        feeRate: 2,
        coins: [
          BitcoinCoin(_coin('b', 100000), segwit),
          BitcoinCoin(_coin('c', 50000), legacy),
        ],
        changeAddress: change,
      );
      expect(plan.inputs.map((coin) => coin.owner), [segwit, legacy]);
      // BIP141: 261 bytes without witness, 111 of witness, so 289 vB.
      expect(plan.fee, BigInt.from(578));
      expect(plan.change, BigInt.from(150000 - 120000 - 578));

      final signedPaths = <String>[];
      final signed = await BitcoinTransferBuilder.sign(plan, (
        owner,
        digest,
        sighash,
      ) {
        signedPaths.add(owner.path);
        final key = root.derivePath(owner.path).privateKey!;
        return _keySigner(hex.encode(key))(owner, digest, sighash);
      });
      expect(
        signedPaths,
        unorderedEquals(["m/84'/1'/0'/0/0", "m/44'/1'/0'/0/0"]),
      );
      // Checked with embit (2026-12-09): both signatures valid (BIP143 for the
      // P2WPKH input, legacy for the P2PKH one), 29422 sat of change to
      // m/84'/1'/0'/1/0, a real size of 288 vB under the 289 paid for.
      expect(
        signed.rawHex,
        '02000000000102bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb'
        'bbbbbbbbbbbbbb0000000000fdffffffcccccccccccccccccccccccccccccccc'
        'cccccccccccccccccccccccccccccccc000000006a47304402203a4806ac055a'
        'bfe5f13d90d00471ae6f032415156a6ddf81af1d87874e4190120220462d42b9'
        '96a7cdd0f3f4239fd936d077f4d4b9f4de607785a2f2273b84f02be1012102a7'
        '451395735369f2ecdfc829c0f774e88ef1303dfe5b2f04dbaab30a535dfdd6fd'
        'ffffff02ee720000000000001600142f34aa1cf00a53b055a291a03a7d45f0a6'
        '988b52c0d4010000000000160014751e76e8199196d454941c45d1b3a323f143'
        '3bd60247304402200cc5e450dfc1ba05651fae36076f331908ff58ce483ad55e'
        '8f50bc6c2b007ac502200b08ae473cd7fd686bf2b8475e19890b86d25ffe2c02'
        '40d8583e6633c844f016012102e7ab2537b5d49e970309aae06e9e49f36ce1c9'
        'febbd44ec8e0d1cca0b4f9c3190000000000',
      );
      expect(
        signed.txid,
        'b46cbf8649f4f54eec52f74afd09e4e2f3cb74d6e32c36e8b53741ecd6e7379d',
      );
    },
  );

  test('legacy-only spends carry no witness; dust follows the output', () {
    BitcoinCoin coin(String fill) => BitcoinCoin(
      _coin(fill, 1000),
      BitcoinOwnedAddress(
        chain: BitcoinChain.testnet4,
        publicKeyHex: _owned.publicKeyHex,
        path: "m/44'/1'/0'/0/0",
        legacy: true,
      ),
    );
    final p2wpkh = btc.BitcoinAddress(
      _recipient,
      network: btc.BitcoinNetwork.testnet4,
    ).baseAddress;
    // 10 + 148 + 31 bytes, no marker or flag.
    expect(BitcoinTransferBuilder.vsize([coin('a')], [p2wpkh]), 189);
    expect(BitcoinTransferBuilder.dustFor(p2wpkh), BigInt.from(294));
    expect(
      BitcoinTransferBuilder.dustFor(coin('a').owner.baseAddress),
      BigInt.from(546),
    );
  });
}
