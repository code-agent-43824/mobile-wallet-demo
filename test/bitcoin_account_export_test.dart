import 'dart:convert';

import 'package:bip32/bip32.dart' as bip32;
import 'package:bip39/bip39.dart' as bip39;
import 'package:convert/convert.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mobile_wallet_demo/src/bitcoin/bitcoin_hd.dart';
import 'package:mobile_wallet_demo/src/bitcoin/bitcoin_network.dart';
import 'package:mobile_wallet_demo/src/key_storage/bitcoin_key_store.dart';
import 'package:mobile_wallet_demo/src/key_storage/secure_key_value_store.dart';

/// The seed of the BCR-2020-015 test vector (Blockchain Commons Research,
/// papers/bcr-2020-015-account.md): its accounts' keys, chain codes and
/// fingerprints are checked here as the spec lists them.
const _bcrSeed =
    'shield group erode awake lock sausage cash glare wave crew flame glove';

void main() {
  final root = bip32.BIP32.fromSeed(bip39.mnemonicToSeed(_bcrSeed));

  test('account keys carry the master and parent fingerprints of the '
      'BCR-2020-015 vector', () {
    final legacy = BitcoinAccountKey.fromRoot(
      root,
      BitcoinPurpose.bip44,
      BitcoinChain.mainnet,
    );
    expect(legacy.masterFingerprint, 934670036);
    expect(legacy.parentFingerprint, 2583285239);
    expect(
      hex.encode(legacy.publicKey),
      '03eb3e2863911826374de86c231a4b76f0b89dfa174afb78d7f478199884d9dd32',
    );
    expect(
      hex.encode(legacy.chainCode),
      '6456a5df2db0f6d9af72b2a1af4b25f45200ed6fcc29c3440b311d4796b70b5b',
    );

    final segwit = BitcoinAccountKey.fromRoot(
      root,
      BitcoinPurpose.bip84,
      BitcoinChain.mainnet,
    );
    expect(segwit.masterFingerprint, 934670036);
    expect(segwit.parentFingerprint, 224256471);
    expect(
      hex.encode(segwit.publicKey),
      '03fd433450b6924b4f7efdd5d1ed017d364be95ab2b592dc8bddb3b00c1c24f63f',
    );
    expect(
      hex.encode(segwit.chainCode),
      '72ede7334d5acf91c6fda622c205199c595a31f9218ed30792d301d5ee9e3a88',
    );

    final again = BitcoinAccountKey.fromJson(segwit.toJson());
    expect(again.masterFingerprint, segwit.masterFingerprint);
    expect(again.parentFingerprint, segwit.parentFingerprint);
  });

  test('a stored record without fingerprints reads as no keys', () async {
    final store = InMemorySecureKeyValueStore();
    final keys = BitcoinWalletKeys(
      accounts: BitcoinAccountKey.allFromRoot(root),
    );
    final json = keys.toJson();
    for (final account in json['accounts']! as List<Object>) {
      (account as Map<String, Object>)
        ..remove('masterFingerprint')
        ..remove('parentFingerprint');
    }
    const address = '0x0000000000000000000000000000000000000001';
    await store.write(
      BitcoinKeyStore.storageKey,
      '{"$address": ${_json(json)}}',
    );
    expect(
      await BitcoinKeyStore(store: store).read(walletAddress: address),
      isNull,
    );

    await BitcoinKeyStore(
      store: store,
    ).remember(walletAddress: address, keys: keys);
    expect(
      (await BitcoinKeyStore(store: store).read(
        walletAddress: address,
      ))?.segwit(BitcoinChain.mainnet).masterFingerprint,
      934670036,
    );
  });
}

String _json(Object value) => const JsonEncoder().convert(value);
