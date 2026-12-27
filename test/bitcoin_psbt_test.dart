import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:bip32/bip32.dart' as bip32;
import 'package:bip39/bip39.dart' as bip39;
import 'package:bitcoin_base/bitcoin_base.dart' as btc;
import 'package:blockchain_utils/blockchain_utils.dart'
    show Bip32KeyIndex, BytesUtils, StringEncoding, StringUtils;
import 'package:mobile_wallet_demo/src/bitcoin/bitcoin_explorer_client.dart';
import 'package:mobile_wallet_demo/src/bitcoin/bitcoin_hd.dart';
import 'package:mobile_wallet_demo/src/bitcoin/bitcoin_key_access.dart';
import 'package:mobile_wallet_demo/src/bitcoin/bitcoin_network.dart';
import 'package:mobile_wallet_demo/src/bitcoin/bitcoin_psbt.dart';
import 'package:mobile_wallet_demo/src/bitcoin/bitcoin_psbt_ur.dart';
import 'package:mobile_wallet_demo/src/bitcoin/bitcoin_transfer.dart';
import 'package:mobile_wallet_demo/src/bitcoin/bitcoin_wallet_reader.dart';
import 'package:mobile_wallet_demo/src/errors/app_error.dart';
import 'package:mobile_wallet_demo/src/key_storage/key_storage_backend.dart';
import 'package:mobile_wallet_demo/src/qr/file_qr_scanner.dart';
import 'package:mobile_wallet_demo/src/qr/qr_scanner.dart';
import 'package:mobile_wallet_demo/src/qr/ur_qr.dart';
import 'package:mobile_wallet_demo/src/transactions/transaction_service.dart';

import 'fixtures/qr_png.dart';

// The Ethereum key m/44'/60'/0'/0/0 of "abandon … about" and its testnet4
// P2WPKH address. Every PSBT below was built and signed with embit
// (scratch script, 2026-12-08); RFC6979 makes signatures deterministic, so
// the wallet's signed PSBT must equal embit's byte for byte.
const _privateKey =
    '1ab42cc412b618bdea3a599e3c9bae199ebf030895b039e9db1e30dafb12b727';
const _publicKey =
    '0237b0bb7a8288d38ed49a524b5dc98cff3eb5ca824c9f9dc0dfdb3d9cd600f299';
const _ours = 'tb1qgsvdpdxec8hsu57lhxg5xem7refr233zqds492';
const _theirs = 'tb1qthklh702txwafc72d2qtxv7ywt7sk0mfwhqaph';

// Input 0 (60 000 sat) is the wallet's, input 1 (40 000 sat) someone
// else's; 30 000 sat to them, 69 000 sat back to the wallet.
const _mixedUnsigned =
    'cHNidP8BAJoCAAAAAqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqAQAAAAD9'
    '////u7u7u7u7u7u7u7u7u7u7u7u7u7u7u7u7u7u7u7u7u7sAAAAAAP3///8CMHUAAAAA'
    'AAAWABRd7fv56lmd1OPKaoCzM8Ry/Qs/aYgNAQAAAAAAFgAURBjQtNnB7w5T37mRQ2d+'
    'HlI1RiIAAAAAAAEBH2DqAAAAAAAAFgAURBjQtNnB7w5T37mRQ2d+HlI1RiIAAQEfQJwA'
    'AAAAAAAWABRd7fv56lmd1OPKaoCzM8Ry/Qs/aQAAAA==';
const _mixedSigned =
    'cHNidP8BAJoCAAAAAqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqAQAAAAD9'
    '////u7u7u7u7u7u7u7u7u7u7u7u7u7u7u7u7u7u7u7u7u7sAAAAAAP3///8CMHUAAAAA'
    'AAAWABRd7fv56lmd1OPKaoCzM8Ry/Qs/aYgNAQAAAAAAFgAURBjQtNnB7w5T37mRQ2d+'
    'HlI1RiIAAAAAAAEBH2DqAAAAAAAAFgAURBjQtNnB7w5T37mRQ2d+HlI1RiIiAgI3sLt6'
    'gojTjtSaUktdyYz/PrXKgkyfncDf2z2c1gDymUcwRAIgV+vvg/Kq8BV/15mwvCyjWQsL'
    'ttakkl58FY6bcv1WOfoCIFRrdivN3hEl0QvPRPAKejVcrKy+UDyspHoaA/3K0tdwAQAB'
    'AR9AnAAAAAAAABYAFF3t+/nqWZ3U48pqgLMzxHL9Cz9pAAAA';

// One wallet input with its full previous transaction: 30 000 sat away,
// 19 800 sat change, 200 sat fee.
const _soloUnsigned =
    'cHNidP8BAHECAAAAAWOf+zwfFUZ6KmgOrblyU5VBeAW0ozjkMJFBWO9MLInuAAAAAAD9'
    '////AjB1AAAAAAAAFgAUXe37+epZndTjymqAszPEcv0LP2lYTQAAAAAAABYAFEQY0LTZ'
    'we8OU9+5kUNnfh5SNUYiAAAAAAABAHECAAAAAczMzMzMzMzMzMzMzMzMzMzMzMzMzMzM'
    'zMzMzMzMzMzMAAAAAAD/////AlDDAAAAAAAAFgAURBjQtNnB7w5T37mRQ2d+HlI1RiLo'
    'AwAAAAAAABYAFF3t+/nqWZ3U48pqgLMzxHL9Cz9pAAAAAAEBH1DDAAAAAAAAFgAURBjQ'
    'tNnB7w5T37mRQ2d+HlI1RiIAAAA=';
const _soloSigned =
    'cHNidP8BAHECAAAAAWOf+zwfFUZ6KmgOrblyU5VBeAW0ozjkMJFBWO9MLInuAAAAAAD9'
    '////AjB1AAAAAAAAFgAUXe37+epZndTjymqAszPEcv0LP2lYTQAAAAAAABYAFEQY0LTZ'
    'we8OU9+5kUNnfh5SNUYiAAAAAAABAHECAAAAAczMzMzMzMzMzMzMzMzMzMzMzMzMzMzM'
    'zMzMzMzMzMzMAAAAAAD/////AlDDAAAAAAAAFgAURBjQtNnB7w5T37mRQ2d+HlI1RiLo'
    'AwAAAAAAABYAFF3t+/nqWZ3U48pqgLMzxHL9Cz9pAAAAAAEBH1DDAAAAAAAAFgAURBjQ'
    'tNnB7w5T37mRQ2d+HlI1RiIiAgI3sLt6gojTjtSaUktdyYz/PrXKgkyfncDf2z2c1gDy'
    'mUcwRAIgRtccL7HmSzNi/AVzvNk0W0Yfob2S3KZkDPhkjy8efDkCIEM29iKN30d/fB4J'
    'l4UdSirzZu8La8X1L2wLoS+S7x4sAQAAAA==';
const _soloRaw =
    '02000000000101639ffb3c1f15467a2a680eadb9725395417805b4a338e430914158'
    'ef4c2c89ee0000000000fdffffff0230750000000000001600145dedfbf9ea599dd4'
    'e3ca6a80b333c472fd0b3f69584d0000000000001600144418d0b4d9c1ef0e53dfb9'
    '9143677e1e5235462202473044022046d71c2fb1e64b3362fc0573bcd9345b461fa1'
    'bd92dca6640cf8648f2f1e7c3902204336f6228ddf477f7c1e0997851d4a2af366ef'
    '0b6bc5f52f6c0ba12f92ef1e2c01210237b0bb7a8288d38ed49a524b5dc98cff3eb5'
    'ca824c9f9dc0dfdb3d9cd600f29900000000';
const _hdRaw =
    '02000000000102aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa'
    'aaaaaaaaaaaa0100000000fdffffffe7faf40eba74c477e1f7947c8ba92688430d'
    '2ea66229ae867b12293841ca5732000000006a473044022021ea379535eae367a1'
    '96e7c4b75d0262edc5827f1bb37f2d5c7f943dfc1227b502206e9bae130d0527f7'
    '69492273fc31c65e747009d216849771011c1467ea947f7b012102a74513957353'
    '69f2ecdfc829c0f774e88ef1303dfe5b2f04dbaab30a535dfdd6fdffffff027011'
    '0100000000001600145dedfbf9ea599dd4e3ca6a80b333c472fd0b3f6948710000'
    '000000001600142f34aa1cf00a53b055a291a03a7d45f0a6988b52024730440220'
    '11e323dfcf8895e759342f4710f1ed3f556acc5212105c7fa9fe3e0e3d8da73002'
    '203bb42f68aeb7562faecb23ba959a85dca4733e13e6928615a494a2fa112a3850'
    '012102e7ab2537b5d49e970309aae06e9e49f36ce1c9febbd44ec8e0d1cca0b4f9'
    'c3190000000000';
const _soloTxid =
    '5223847b9ad56afe067d0d87f50bd351ba5c1c85e6dfcbf54a25d303b4e6f4d9';

// The same PSBT asking for SIGHASH_SINGLE.
const _soloSighashSingle =
    'cHNidP8BAHECAAAAAWOf+zwfFUZ6KmgOrblyU5VBeAW0ozjkMJFBWO9MLInuAAAAAAD9'
    '////AjB1AAAAAAAAFgAUXe37+epZndTjymqAszPEcv0LP2lYTQAAAAAAABYAFEQY0LTZ'
    'we8OU9+5kUNnfh5SNUYiAAAAAAABAHECAAAAAczMzMzMzMzMzMzMzMzMzMzMzMzMzMzM'
    'zMzMzMzMzMzMAAAAAAD/////AlDDAAAAAAAAFgAURBjQtNnB7w5T37mRQ2d+HlI1RiLo'
    'AwAAAAAAABYAFF3t+/nqWZ3U48pqgLMzxHL9Cz9pAAAAAAEBH1DDAAAAAAAAFgAURBjQ'
    'tNnB7w5T37mRQ2d+HlI1RiIBAwQDAAAAAAAA';

// The same PSBT with a previous transaction that is not the spent one.
const _soloWrongPrevious =
    'cHNidP8BAHECAAAAAWOf+zwfFUZ6KmgOrblyU5VBeAW0ozjkMJFBWO9MLInuAAAAAAD9'
    '////AjB1AAAAAAAAFgAUXe37+epZndTjymqAszPEcv0LP2lYTQAAAAAAABYAFEQY0LTZ'
    'we8OU9+5kUNnfh5SNUYiAAAAAAABAFICAAAAAd3d3d3d3d3d3d3d3d3d3d3d3d3d3d3d'
    '3d3d3d3d3d3dAAAAAAD/////AZ+GAQAAAAAAFgAURBjQtNnB7w5T37mRQ2d+HlI1RiIA'
    'AAAAAQEfUMMAAAAAAAAWABREGNC02cHvDlPfuZFDZ34eUjVGIgAAAA==';

// Spends only someone else's coin.
const _foreignOnly =
    'cHNidP8BAFICAAAAAe7u7u7u7u7u7u7u7u7u7u7u7u7u7u7u7u7u7u7u7u7uAAAAAAD/'
    '////AegDAAAAAAAAFgAUXe37+epZndTjymqAszPEcv0LP2kAAAAAAAEBH9AHAAAAAAAA'
    'FgAUXe37+epZndTjymqAszPEcv0LP2kAAA==';

// BCR-2020-006 test vector: a PSBT as `ur:psbt`.
const _bcrPsbtHex =
    '70736274ff01009a020000000258e87a21b56daf0c23be8e7070456c336f7cbaa5c875'
    '7924f545887bb2abdd750000000000ffffffff838d0427d0ec650a68aa46bb0b098aea'
    '4422c071b2ca78352a077959d07cea1d0100000000ffffffff0270aaf0080000000016'
    '0014d85c2b71d0060b09c9886aeb815e50991dda124d00e1f505000000001600140'
    '0aea9a2e5f0f876a588df5546e8742d1d87008f000000000000000000';
const _bcrUr =
    'ur:psbt/hdosjojkidjyzmadaenyaoaeaeaeaohdvsknclrejnpebncnrnmnjojofejzeo'
    'jlkerdonspkpkkdkykfelokgprpyutkpaeaeaeaeaezmzmzmzmlslgaaditiwpihbkispk'
    'fgrkbdaslewdfycprtjsprsgksecdratkkhktikewdcaadaeaeaeaezmzmzmzmaojopkwt'
    'ayaeaeaeaecmaebbtphhdnjstiambdassoloimwmlyhygdnlcatnbggtaevyykahaeaeae'
    'aecmaebbaeplptoevwwtyakoonlourgofgvsjydpcaltaemyaeaeaeaeaeaeaeaeaebkgd'
    'carh';

// Built with embit (2026-12-09) for the HD wallet of "abandon … about":
// input 0 spends 60 000 sat of m/84'/1'/0'/0/0 (P2WPKH, witness UTXO),
// input 1 spends 40 000 sat of m/44'/1'/0'/0/0 (P2PKH, full previous
// transaction); 70 000 sat to them, 29 000 sat of change to m/84'/1'/0'/1/0,
// 1 000 sat fee, replaceable.
const _hdUnsigned =
    'cHNidP8BAJoCAAAAAqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqAQAAAAD9'
    '////5/r0Drp0xHfh95R8i6kmiEMNLqZiKa6GexIpOEHKVzIAAAAAAP3///8CcBEBAAAA'
    'AAAWABRd7fv56lmd1OPKaoCzM8Ry/Qs/aUhxAAAAAAAAFgAULzSqHPAKU7BVopGgOn1F'
    '8KaYi1IAAAAAAAEBH2DqAAAAAAAAFgAU0MSj7wnpl7bpnjl+UY/j5BoRjKEAAQBVAgAA'
    'AAHMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzAAAAAAA/////wFAnAAAAAAA'
    'ABl2qRQ6LUFFpPCYUjs+gSfx2ofPxVuOeYisAAAAAAAAAA==';
const _hdMnemonic =
    'abandon abandon abandon abandon abandon abandon abandon abandon abandon '
    'abandon abandon about';

/// The Ethereum-key address as one the wallet owns: the vectors above were
/// signed with that key.
final _owned = BitcoinOwnedAddress(
  chain: BitcoinChain.testnet4,
  publicKeyHex: _publicKey,
  path: "m/44'/60'/0'/0/0",
);

BitcoinWalletState _walletOf(BitcoinOwnedAddress owned) => BitcoinWalletState(
  chain: owned.chain,
  addresses: const [],
  receive: owned,
  change: owned,
  activity: const [],
  source: 'test',
);

final _wallet = _walletOf(_owned);

/// Every input is the Ethereum key's.
Future<String> _signer(
  BitcoinOwnedAddress owner,
  List<int> digest,
  int sighash,
) async {
  expect(owner, _owned);
  return btc.ECPrivate.fromHex(_privateKey).signECDSA(digest, sighash: sighash);
}

/// [bytes] with the one occurrence of hex [from] changed to [to].
List<int> _replaceOnce(List<int> bytes, String from, String to) {
  final hex = bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
  expect(from.allMatches(hex), hasLength(1));
  final changed = hex.replaceFirst(from, to);
  return [
    for (var i = 0; i < changed.length; i += 2)
      int.parse(changed.substring(i, i + 2), radix: 16),
  ];
}

/// The BIP-32 derivation record of [owned] as Sparrow writes it: [master]
/// fingerprint, the path's indexes and [publicKeyHex] (the address's own
/// key unless given).
({List<int> fingerprint, List<Bip32KeyIndex> indexes, List<int> publicKey})
_record(BitcoinOwnedAddress owned, int master, {String? publicKeyHex}) => (
  fingerprint: [
    for (final shift in const [24, 16, 8, 0]) (master >> shift) & 0xff,
  ],
  indexes: [
    for (final part in owned.path.split('/').skip(1))
      part.endsWith("'")
          ? Bip32KeyIndex.hardenIndex(
              int.parse(part.substring(0, part.length - 1)),
            )
          : Bip32KeyIndex(int.parse(part)),
  ],
  publicKey: [
    for (var i = 0; i < (publicKeyHex ?? owned.publicKeyHex).length; i += 2)
      int.parse(
        (publicKeyHex ?? owned.publicKeyHex).substring(i, i + 2),
        radix: 16,
      ),
  ],
);

/// A watching wallet's PSBT: 60 000 sat of [spent] — an address the wallet
/// has not read — 40 000 sat to [_theirs] and 19 000 sat of change to
/// [change], each of the wallet's with the derivation record [input] and
/// [output] (the address's own unless given).
String _watcherPsbt(
  BitcoinOwnedAddress spent,
  BitcoinOwnedAddress change,
  int master, {
  String? inputKeyHex,
}) {
  final inputRecord = _record(spent, master, publicKeyHex: inputKeyHex);
  final outputRecord = _record(change, master);
  final builder = btc.PsbtBuilderV0.create();
  builder.addInput(
    btc.PsbtTransactionInput.witnessV0(
      outIndex: 0,
      txId: 'e' * 64,
      sequence: btc.BitcoinOpCodeConst.replaceByFeeSequence,
      amount: BigInt.from(60000),
      scriptPubKey: spent.baseAddress.toScriptPubKey(),
      bip32derivationPath: [
        btc.PsbtInputBip32DerivationPath(
          fingerprint: inputRecord.fingerprint,
          indexes: inputRecord.indexes,
          publicKey: inputRecord.publicKey,
        ),
      ],
    ),
  );
  builder.addOutput(
    btc.PsbtTransactionOutput(
      amount: BigInt.from(40000),
      address: btc.P2wpkhAddress.fromAddress(
        address: _theirs,
        network: btc.BitcoinNetwork.testnet4,
      ),
    ),
  );
  builder.addOutput(
    btc.PsbtTransactionOutput.witnessV0(
      amount: BigInt.from(19000),
      address: change.baseAddress,
      bip32derivationPath: [
        btc.PsbtOutputBip32DerivationPath(
          fingerprint: outputRecord.fingerprint,
          indexes: outputRecord.indexes,
          publicKey: outputRecord.publicKey,
        ),
      ],
    ),
  );
  return StringUtils.decode(builder.toBytes(), encoding: StringEncoding.base64);
}

Matcher _failsWith(AppErrorCode code) =>
    throwsA(isA<TransactionFailure>().having((f) => f.errorCode, 'code', code));

void main() {
  test('reads the wallet\'s and someone else\'s inputs, outputs and fee', () {
    final review = BitcoinPsbt.read(_mixedUnsigned, _wallet);
    expect(review.inputs.map((i) => (i.ours, i.address, i.amount?.toInt())), [
      (true, _ours, 60000),
      (false, _theirs, 40000),
    ]);
    expect(review.inputs.first.txid, 'aa' * 32);
    expect(review.inputs.first.vout, 1);
    expect(review.outputs.map((o) => (o.ours, o.address, o.amount.toInt())), [
      (false, _theirs, 30000),
      (true, _ours, 69000),
    ]);
    expect(review.fee, BigInt.from(1000));
    expect(review.spent, BigInt.from(60000));
    expect(review.change, BigInt.from(69000));
    expect(review.onlyOurs, isFalse);
  });

  test('signs only the wallet\'s input, exactly as embit does', () async {
    final review = BitcoinPsbt.read(_mixedUnsigned, _wallet);
    final signed = await BitcoinPsbt.sign(review, _signer);
    expect(signed, _mixedSigned);
    // The review itself stays unsigned: a second signing starts afresh.
    expect(await BitcoinPsbt.sign(review, _signer), _mixedSigned);
  });

  test('checks the full previous transaction, signs and finalises', () async {
    final review = BitcoinPsbt.read(_soloUnsigned, _wallet);
    expect(review.onlyOurs, isTrue);
    expect(review.fee, BigInt.from(200));
    expect(review.leaves, BigInt.from(30200));
    final signed = await BitcoinPsbt.sign(review, _signer);
    expect(signed, _soloSigned);
    final finalTx = BitcoinPsbt.finalize(signed);
    expect(finalTx.rawHex, _soloRaw);
    expect(finalTx.txid, _soloTxid);
  });

  test('a PSBT the wallet can rebuild waits as a replaceable send', () async {
    final review = BitcoinPsbt.read(_soloUnsigned, _wallet);
    expect(review.signalsReplacement, isTrue);
    final signed = await BitcoinPsbt.sign(review, _signer);
    final finalTx = BitcoinPsbt.finalize(signed);
    expect(finalTx.vsize, 141);
    final plan = review.replaceablePlan(vsize: finalTx.vsize)!;
    expect(plan.chain, BitcoinChain.testnet4);
    expect(plan.changeAddress, _owned);
    expect(plan.recipient, _theirs);
    expect(plan.amount, BigInt.from(30000));
    expect(plan.change, BigInt.from(19800));
    expect(plan.fee, BigInt.from(200));
    expect(plan.feeRate, closeTo(200 / 141, 1e-9));
    expect(
      plan.inputs.map((coin) => (coin.txid, coin.vout, coin.value.toInt())),
      [(review.inputs.single.txid, 0, 50000)],
    );
    // The replacement: same coin and payee, the fee taken from the change.
    final bump = BitcoinTransferBuilder.bump(plan, 5);
    expect(bump.amount, plan.amount);
    expect(bump.fee > plan.fee, isTrue);
    expect(bump.change, plan.change - (bump.fee - plan.fee));
  });

  test('a PSBT the wallet cannot rebuild is tracked only', () {
    // Someone else's input: the wallet cannot spend it again.
    expect(
      BitcoinPsbt.read(_mixedUnsigned, _wallet).replaceablePlan(vsize: 208),
      isNull,
    );
    // No replace-by-fee signal: nodes may refuse a replacement.
    final unsigned = base64Encode(
      _replaceOnce(base64Decode(_soloUnsigned), 'fdffffff', 'ffffffff'),
    );
    final noSignal = BitcoinPsbt.read(unsigned, _wallet);
    expect(noSignal.signalsReplacement, isFalse);
    expect(noSignal.replaceablePlan(vsize: 141), isNull);
  });

  test('refuses what the wallet does not sign', () {
    expect(
      () => BitcoinPsbt.read(_foreignOnly, _wallet),
      _failsWith(AppErrorCode.bitcoinPsbtNothingToSign),
    );
    expect(
      () => BitcoinPsbt.read(_soloSighashSingle, _wallet),
      _failsWith(AppErrorCode.bitcoinPsbtSighashUnsupported),
    );
    expect(
      () => BitcoinPsbt.read(_soloWrongPrevious, _wallet),
      _failsWith(AppErrorCode.bitcoinPsbtMalformed),
    );
    expect(
      () => BitcoinPsbt.read('not a psbt', _wallet),
      _failsWith(AppErrorCode.bitcoinPsbtMalformed),
    );
    // The same key on Mainnet is another address: nothing of it here.
    expect(
      () => BitcoinPsbt.read(
        _mixedUnsigned,
        _walletOf(
          BitcoinOwnedAddress(
            chain: BitcoinChain.mainnet,
            publicKeyHex: _publicKey,
            path: _owned.path,
          ),
        ),
      ),
      returnsNormally,
      reason: 'a PSBT carries scripts, not networks',
    );
  });

  test('signs P2WPKH and P2PKH inputs, each with its own key', () async {
    final root = bip32.BIP32.fromSeed(bip39.mnemonicToSeed(_hdMnemonic));
    final accounts = BitcoinAccountKey.allFromRoot(root);
    final segwit = accounts.singleWhere(
      (a) =>
          a.chain == BitcoinChain.testnet4 && a.purpose == BitcoinPurpose.bip84,
    );
    final legacy = accounts.singleWhere(
      (a) =>
          a.chain == BitcoinChain.testnet4 && a.purpose == BitcoinPurpose.bip44,
    );
    BitcoinOwnedAddressState used(BitcoinOwnedAddress owned) =>
        BitcoinOwnedAddressState(
          owned: owned,
          change: false,
          index: 0,
          state: BitcoinAddressState(
            confirmed: BigInt.zero,
            pending: BigInt.zero,
            utxos: const [],
            activity: const [],
            source: 'test',
          ),
        );
    final wallet = BitcoinWalletState(
      chain: BitcoinChain.testnet4,
      addresses: [used(segwit.owned(index: 0)), used(legacy.owned(index: 0))],
      receive: segwit.owned(index: 1),
      change: segwit.owned(change: true, index: 0),
      activity: const [],
      source: 'test',
    );
    final review = BitcoinPsbt.read(_hdUnsigned, wallet);
    expect(review.inputs.map((i) => (i.owner?.path, i.amount?.toInt())), [
      ("m/84'/1'/0'/0/0", 60000),
      ("m/44'/1'/0'/0/0", 40000),
    ]);
    expect(review.outputs.map((o) => (o.owner?.path, o.amount.toInt())), [
      (null, 70000),
      ("m/84'/1'/0'/1/0", 29000),
    ]);
    expect(review.fee, BigInt.from(1000));
    expect(review.onlyOurs, isTrue);

    final phone = PhoneBitcoinAccess(
      const WalletMaterial(
        address: '0x9858EfFD232B4033E47d90003D41EC34EcaEda94',
        mnemonic: _hdMnemonic,
        privateKeyHex: '00',
      ),
    );
    final signed = await BitcoinPsbt.sign(review, phone.inputSigner());
    final finalTx = BitcoinPsbt.finalize(signed);
    // Checked with embit (2026-12-09): the P2WPKH signature (BIP143) and
    // the P2PKH one (legacy sighash) are both valid.
    expect(finalTx.rawHex, _hdRaw);
    expect(
      finalTx.txid,
      'd1a397bd088980f3c325d050de229ef014bd3ebe690b9baff4625d9f1764cfbe',
    );
    expect(finalTx.vsize, 288);
    final plan = review.replaceablePlan(vsize: finalTx.vsize)!;
    expect(plan.changeAddress, segwit.owned(change: true, index: 0));
    expect(plan.inputs.map((coin) => coin.owner.path), [
      "m/84'/1'/0'/0/0",
      "m/44'/1'/0'/0/0",
    ]);
  });

  group('a watching wallet\'s PSBT', () {
    final root = bip32.BIP32.fromSeed(bip39.mnemonicToSeed(_hdMnemonic));
    final accounts = BitcoinAccountKey.allFromRoot(root);
    final segwit = accounts.singleWhere(
      (a) =>
          a.chain == BitcoinChain.testnet4 && a.purpose == BitcoinPurpose.bip84,
    );
    final master = segwit.masterFingerprint;
    // The wallet has read only its first addresses; Sparrow spends a later
    // one and sends change further along the change branch.
    final wallet = BitcoinWalletState(
      chain: BitcoinChain.testnet4,
      addresses: const [],
      receive: segwit.owned(index: 0),
      change: segwit.owned(change: true, index: 0),
      activity: const [],
      source: 'test',
    );
    final spent = segwit.owned(index: 7);
    final change = segwit.owned(change: true, index: 3);

    final phone = PhoneBitcoinAccess(
      const WalletMaterial(
        address: '0x9858EfFD232B4033E47d90003D41EC34EcaEda94',
        mnemonic: _hdMnemonic,
        privateKeyHex: '00',
      ),
    );

    for (final type in [BitcoinPsbtUr.current, BitcoinPsbtUr.legacy]) {
      test(
        'BIP-84: review, sign and recover a PSBT from shuffled $type PNGs',
        () async {
          Future<BitcoinPsbtQr> scan(String base64) async {
            final frames = const UrQrEncoder().encode(
              BitcoinPsbtUr.encode(base64, type: type),
            );
            expect(frames.length, greaterThan(1));
            final pngs = frames.reversed
                .map((s) => monochromeQrPng(s.toUpperCase()))
                .toList();
            // A duplicate must not make an incomplete selection look complete.
            final incomplete = FileQrScanner(
              pickManyImageBytes: () async => [
                pngs.first,
                ...pngs.take(pngs.length - 1),
              ],
            );
            await expectLater(
              incomplete.loadUrFromFiles(expectedType: type),
              throwsA(
                isA<QrScannerException>().having(
                  (error) => error.errorCode,
                  'code',
                  AppErrorCode.urFramesIncomplete,
                ),
              ),
            );
            final complete = FileQrScanner(
              pickManyImageBytes: () async => [pngs.first, ...pngs],
            );
            final ur = await complete.loadUrFromFiles(expectedType: type);
            final decoded = BitcoinPsbtUr.decode(ur!);
            expect(decoded, (base64: base64, urType: type));
            return decoded;
          }

          final request = await scan(_watcherPsbt(spent, change, master));
          final review = BitcoinPsbt.read(
            request.base64,
            wallet,
            accounts: accounts,
          );
          expect(review.inputs.single.owner, spent);
          expect(review.outputs.last.owner, change);
          expect(review.fee, BigInt.from(1000));
          final signed = await BitcoinPsbt.sign(review, phone.inputSigner());
          final response = await scan(signed);
          expect(response.urType, request.urType);
          final tx = BitcoinPsbt.finalize(response.base64);
          expect(tx.txid, BitcoinPsbt.finalize(signed).txid);
          expect(tx.rawHex, contains(spent.publicKeyHex));
        },
      );
    }

    test('finds the wallet\'s input and change by their derivation', () async {
      final psbt = _watcherPsbt(spent, change, master);
      // Without the account keys the input is no one's.
      expect(
        () => BitcoinPsbt.read(psbt, wallet),
        _failsWith(AppErrorCode.bitcoinPsbtNothingToSign),
      );
      final review = BitcoinPsbt.read(psbt, wallet, accounts: accounts);
      expect(review.inputs.single.owner, spent);
      expect(review.outputs.map((o) => (o.owner?.path, o.amount.toInt())), [
        (null, 40000),
        ("m/84'/1'/0'/1/3", 19000),
      ]);
      expect(review.fee, BigInt.from(1000));
      expect(review.onlyOurs, isTrue);

      // The phone signs it with the key at that path.
      final sign = phone.inputSigner();
      var verified = 0;
      final signed = await BitcoinPsbt.sign(review, (
        owner,
        digest,
        sighash,
      ) async {
        expect(owner, spent);
        final signature = await sign(owner, digest, sighash);
        // DER, then the sighash byte: valid for the address's own key.
        final der = BytesUtils.fromHexString(signature);
        expect(
          btc.ECPublic.fromHex(spent.publicKeyHex).verifyDerSignature(
            digest: digest,
            signature: der.sublist(0, der.length - 1),
          ),
          isTrue,
        );
        verified++;
        return signature;
      });
      expect(verified, 1);
      expect(BitcoinPsbt.finalize(signed).rawHex, contains(spent.publicKeyHex));
    });

    test('ignores another wallet\'s fingerprint', () {
      expect(
        () => BitcoinPsbt.read(
          _watcherPsbt(spent, change, master ^ 1),
          wallet,
          accounts: accounts,
        ),
        _failsWith(AppErrorCode.bitcoinPsbtNothingToSign),
      );
    });

    test('refuses the wallet\'s path with another key', () {
      expect(
        () => BitcoinPsbt.read(
          _watcherPsbt(
            spent,
            change,
            master,
            inputKeyHex: segwit.owned(index: 8).publicKeyHex,
          ),
          wallet,
          accounts: accounts,
        ),
        _failsWith(AppErrorCode.bitcoinPsbtMalformed),
      );
    });
  });

  group('QR', () {
    test('reads and writes the BCR-2020-006 ur:psbt vector', () {
      final read = BitcoinPsbtUr.decode(_bcrUr.toUpperCase());
      expect(read.urType, 'psbt');
      expect(base64ToHex(read.base64), _bcrPsbtHex);
      expect(BitcoinPsbtUr.encode(read.base64, type: 'psbt'), _bcrUr);
    });

    test('answers crypto-psbt in crypto-psbt and passes base64 through', () {
      final ur = BitcoinPsbtUr.encode(_soloSigned);
      expect(ur, startsWith('ur:crypto-psbt/'));
      expect(BitcoinPsbtUr.decode(ur), (
        base64: _soloSigned,
        urType: 'crypto-psbt',
      ));
      expect(BitcoinPsbtUr.decode(' $_soloUnsigned\n'), (
        base64: _soloUnsigned,
        urType: null,
      ));
      // A long PSBT goes out as an animated multipart QR and comes back whole.
      final frames = const UrQrEncoder().encode(ur);
      expect(frames.length, greaterThan(1));
      final assembler = UrQrAssembler();
      for (final frame in frames) {
        assembler.add(frame);
      }
      expect(BitcoinPsbtUr.decode(assembler.result!).base64, _soloSigned);
    });

    test('names a UR of another kind', () {
      expect(
        () => BitcoinPsbtUr.decode(
          BitcoinPsbtUr.encode(_soloUnsigned, type: 'bytes'),
        ),
        throwsA(
          isA<UrQrException>().having(
            (e) => e.errorCode,
            'code',
            AppErrorCode.urWrongType,
          ),
        ),
      );
    });
  });
}

String base64ToHex(String value) => [
  for (final byte in base64Decode(value))
    byte.toRadixString(16).padLeft(2, '0'),
].join();
