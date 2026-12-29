// Manual only, with the modules of a verified Sparrow release.
import 'dart:io';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:mobile_wallet_demo/src/bitcoin/bitcoin_account_export.dart';
import 'package:mobile_wallet_demo/src/bitcoin/bitcoin_hd.dart';
import 'package:mobile_wallet_demo/src/bitcoin/bitcoin_key_access.dart';
import 'package:mobile_wallet_demo/src/bitcoin/bitcoin_network.dart';
import 'package:mobile_wallet_demo/src/bitcoin/bitcoin_psbt.dart';
import 'package:mobile_wallet_demo/src/bitcoin/bitcoin_psbt_ur.dart';
import 'package:mobile_wallet_demo/src/bitcoin/bitcoin_wallet_reader.dart';
import 'package:mobile_wallet_demo/src/key_storage/phone_secure_vault.dart';
import 'package:mobile_wallet_demo/src/key_storage/secure_key_value_store.dart';
import 'package:mobile_wallet_demo/src/phrase/phrase_keys.dart';

Future<void> _sparrow(Directory work, String phase) async {
  final result = await Process.run(Platform.environment['SPARROW_JAVA']!, [
    '--add-modules=com.sparrowwallet.sparrow',
    '--enable-native-access=com.sparrowwallet.drongo,com.sun.jna,com.sparrowwallet.merged.module',
    '--add-reads=com.sparrowwallet.merged.module=co.nstant.in.cbor',
    '--add-reads=com.sparrowwallet.merged.module=org.slf4j',
    '-cp',
    Platform.environment['SPARROW_CLASSES']!,
    'SparrowRoundTrip',
    work.path,
    phase,
  ], workingDirectory: work.path);
  final checked = (result.stdout as String)
      .split('\n')
      .where((line) => line.trim() == 'SPARROW_OK');
  if (result.exitCode != 0 || checked.length != 4) {
    final frames = RegExp(
      r'SparrowRoundTrip.java:([0-9]+)',
    ).allMatches(result.stderr as String);
    throw StateError(
      'Sparrow $phase failed at lines ${frames.map((m) => m[1]).join(",")}',
    );
  }
}

void main() {
  test('Sparrow watch-only descriptors and BC-UR PSBT on testnet4', () async {
    final work = await Directory.systemTemp.createTemp('watch-only-');
    addTearDown(() => work.delete(recursive: true));
    PhoneSecureVault.debugIterationsOverride = 2;
    addTearDown(() => PhoneSecureVault.debugIterationsOverride = null);
    final source = File('testwallets-sepolia.md').readAsStringSync();
    final fixtures = RegExp(
      r'^```\n([a-z]+(?: [a-z]+){11})\n```',
      multiLine: true,
    ).allMatches(source).toList();
    expect(fixtures.length, 2);
    final cases =
        <
          ({
            List<BitcoinAccountKey> accounts,
            BitcoinAccountKey key,
            PhoneBitcoinAccess signer,
            Directory dir,
          })
        >[];
    for (final fixture in fixtures) {
      final words = fixture.group(1)!;
      final keys = PhraseKeys.deriveSync(words);
      final accounts = keys.bitcoinAccounts
          .where((a) => a.chain == BitcoinChain.testnet4)
          .toList();
      expect(accounts.length, 2);
      final vault = PhoneSecureVault(store: InMemorySecureKeyValueStore());
      final pin = (100000 + Random.secure().nextInt(900000)).toString();
      final signer = PhoneBitcoinAccess(
        await vault.importWallet(mnemonic: words, pin: pin),
      );
      vault.lock();
      for (final key in accounts) {
        final dir = Directory('${work.path}/${cases.length}')..createSync();
        void write(String name, String value) =>
            File('${dir.path}/$name').writeAsStringSync(value);
        write('receive', BitcoinAccountExport.descriptor(key));
        write('change', BitcoinAccountExport.descriptor(key, change: true));
        write('account', BitcoinAccountExport.ur(accounts));
        write('from', key.address(index: 7));
        write('to', key.address(change: true, index: 3));
        cases.add((accounts: accounts, key: key, signer: signer, dir: dir));
      }
    }
    await _sparrow(work, 'prepare');
    for (final item in cases) {
      final key = item.key;
      final state = BitcoinWalletState(
        chain: BitcoinChain.testnet4,
        addresses: const [],
        receive: key.owned(index: 0),
        change: key.owned(change: true, index: 0),
        activity: const [],
        source: 'fixture',
      );
      final req = BitcoinPsbtUr.decode(
        File('${item.dir.path}/request').readAsStringSync(),
      );
      final review = BitcoinPsbt.read(
        req.base64,
        state,
        accounts: item.accounts,
      );
      final input = review.inputs.single;
      expect(input.owner?.path, key.owned(index: 7).path);
      expect(input.amount, BigInt.from(50000));
      expect(review.outputs.length, 2);
      expect(
        review.outputs.first.address,
        'tb1qw508d6qejxtdg4y5r3zarvary0c5xw7kxpjzsx',
      );
      expect(review.outputs.first.amount, BigInt.from(30000));
      expect(
        review.outputs.last.owner?.path,
        key.owned(change: true, index: 3).path,
      );
      expect(review.change, BigInt.from(19800));
      expect(review.fee, BigInt.from(200));
      final signed = await BitcoinPsbt.sign(review, item.signer.inputSigner());
      File(
        '${item.dir.path}/response',
      ).writeAsStringSync(BitcoinPsbtUr.encode(signed, type: req.urType!));
      File(
        '${item.dir.path}/txid',
      ).writeAsStringSync(BitcoinPsbt.finalize(signed).txid);
    }
    await _sparrow(work, 'verify');
  }, timeout: const Timeout(Duration(minutes: 4)));
}
