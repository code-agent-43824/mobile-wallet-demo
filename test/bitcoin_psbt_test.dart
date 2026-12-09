import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:mobile_wallet_demo/src/bitcoin/bitcoin_key_access.dart';
import 'package:mobile_wallet_demo/src/bitcoin/bitcoin_network.dart';
import 'package:mobile_wallet_demo/src/bitcoin/bitcoin_psbt.dart';
import 'package:mobile_wallet_demo/src/bitcoin/bitcoin_psbt_ur.dart';
import 'package:mobile_wallet_demo/src/bitcoin/bitcoin_transfer.dart';
import 'package:mobile_wallet_demo/src/errors/app_error.dart';
import 'package:mobile_wallet_demo/src/qr/ur_qr.dart';
import 'package:mobile_wallet_demo/src/transactions/transaction_service.dart';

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

final _account = BitcoinAccount(
  chain: BitcoinChain.testnet4,
  publicKeyHex: _publicKey,
);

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

Matcher _failsWith(AppErrorCode code) =>
    throwsA(isA<TransactionFailure>().having((f) => f.errorCode, 'code', code));

void main() {
  test('reads the wallet\'s and someone else\'s inputs, outputs and fee', () {
    final review = BitcoinPsbt.read(_mixedUnsigned, _account);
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
    final review = BitcoinPsbt.read(_mixedUnsigned, _account);
    final signed = await BitcoinPsbt.sign(
      review,
      privateKeySigner(_privateKey),
    );
    expect(signed, _mixedSigned);
    // The review itself stays unsigned: a second signing starts afresh.
    expect(
      await BitcoinPsbt.sign(review, privateKeySigner(_privateKey)),
      _mixedSigned,
    );
  });

  test('checks the full previous transaction, signs and finalises', () async {
    final review = BitcoinPsbt.read(_soloUnsigned, _account);
    expect(review.onlyOurs, isTrue);
    expect(review.fee, BigInt.from(200));
    expect(review.leaves, BigInt.from(30200));
    final signed = await BitcoinPsbt.sign(
      review,
      privateKeySigner(_privateKey),
    );
    expect(signed, _soloSigned);
    final finalTx = BitcoinPsbt.finalize(signed);
    expect(finalTx.rawHex, _soloRaw);
    expect(finalTx.txid, _soloTxid);
  });

  test('a PSBT the wallet can rebuild waits as a replaceable send', () async {
    final review = BitcoinPsbt.read(_soloUnsigned, _account);
    expect(review.signalsReplacement, isTrue);
    final signed = await BitcoinPsbt.sign(
      review,
      privateKeySigner(_privateKey),
    );
    final finalTx = BitcoinPsbt.finalize(signed);
    expect(finalTx.vsize, 141);
    final plan = review.replaceablePlan(vsize: finalTx.vsize)!;
    expect(plan.chain, _account.chain);
    expect(plan.changeAddress, _account.owned);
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
      BitcoinPsbt.read(_mixedUnsigned, _account).replaceablePlan(vsize: 208),
      isNull,
    );
    // No replace-by-fee signal: nodes may refuse a replacement.
    final unsigned = base64Encode(
      _replaceOnce(base64Decode(_soloUnsigned), 'fdffffff', 'ffffffff'),
    );
    final noSignal = BitcoinPsbt.read(unsigned, _account);
    expect(noSignal.signalsReplacement, isFalse);
    expect(noSignal.replaceablePlan(vsize: 141), isNull);
  });

  test('refuses what the wallet does not sign', () {
    expect(
      () => BitcoinPsbt.read(_foreignOnly, _account),
      _failsWith(AppErrorCode.bitcoinPsbtNothingToSign),
    );
    expect(
      () => BitcoinPsbt.read(_soloSighashSingle, _account),
      _failsWith(AppErrorCode.bitcoinPsbtSighashUnsupported),
    );
    expect(
      () => BitcoinPsbt.read(_soloWrongPrevious, _account),
      _failsWith(AppErrorCode.bitcoinPsbtMalformed),
    );
    expect(
      () => BitcoinPsbt.read('not a psbt', _account),
      _failsWith(AppErrorCode.bitcoinPsbtMalformed),
    );
    // The same key on Mainnet is another address: nothing of it here.
    expect(
      () => BitcoinPsbt.read(
        _mixedUnsigned,
        BitcoinAccount(chain: BitcoinChain.mainnet, publicKeyHex: _publicKey),
      ),
      returnsNormally,
      reason: 'a PSBT carries scripts, not networks',
    );
  });

  test('describes the single address for watch-only coordinators', () {
    // BIP-380's example and embit's checksum of the wallet's descriptor.
    expect(debugDescriptorChecksum('raw(deadbeef)'), 'raw(deadbeef)#89f8spxm');
    expect(bitcoinDescriptor(_account), 'wpkh($_publicKey)#hxmqgut4');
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
