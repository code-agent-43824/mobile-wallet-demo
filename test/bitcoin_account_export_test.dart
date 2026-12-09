import 'dart:convert';

import 'package:bip32/bip32.dart' as bip32;
import 'package:bc_ur/bc_ur.dart';
import 'package:bip39/bip39.dart' as bip39;
import 'package:convert/convert.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mobile_wallet_demo/src/bitcoin/bitcoin_account_export.dart';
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
  group('export for a watching wallet', () {
    final keys = BitcoinWalletKeys(
      accounts: BitcoinAccountKey.allFromRoot(root),
    );
    final mainnet = BitcoinAccountExport.accountsOf(keys, BitcoinChain.mainnet);

    test(
      'crypto-account carries wpkh and pkh as BCR-2020-015 encodes them',
      () {
        expect(mainnet.map((account) => account.purpose), [
          BitcoinPurpose.bip84,
          BitcoinPurpose.bip44,
        ]);
        // The vector's wpkh and pkh outputs, byte for byte, in an account of
        // two.
        expect(
          hex.encode(BitcoinAccountExport.cryptoAccount(mainnet)),
          'a2011a37b5eed40282'
          'd90134d90194d9012fa403582103fd433450b6924b4f7efdd5d1ed017d364be95ab2'
          'b592dc8bddb3b00c1c24f63f04582072ede7334d5acf91c6fda622c205199c595a31'
          'f9218ed30792d301d5ee9e3a8806d90130a201861854f500f500f5021a37b5eed408'
          '1a0d5de1d7'
          'd90134d90193d9012fa403582103eb3e2863911826374de86c231a4b76f0b89dfa17'
          '4afb78d7f478199884d9dd320458206456a5df2db0f6d9af72b2a1af4b25f45200ed'
          '6fcc29c3440b311d4796b70b5b06d90130a20186182cf500f500f5021a37b5eed408'
          '1a99f9cdf7',
        );
        final ur = BitcoinAccountExport.ur(mainnet);
        expect(ur, startsWith('ur:crypto-account/'));
        expect(
          BCUR.fromString(ur).getCbor(),
          BitcoinAccountExport.cryptoAccount(mainnet),
        );
      },
    );

    test('a test network names itself in use-info', () {
      final testnet = BitcoinAccountExport.accountsOf(
        keys,
        BitcoinChain.testnet4,
      );
      final encoded = hex.encode(BitcoinAccountExport.cryptoAccount(testnet));
      // use-info 305({2: 1}) after the chain code; coin type 1 in the origin.
      expect(encoded, contains('05d90131a10201'));
      expect(encoded, contains('a201861854f501f500f5'));
    });

    test('xpubs are the vector\'s, and a tpub decodes to the same key', () {
      expect(
        BitcoinAccountExport.xpub(mainnet[0]),
        'xpub6BkU445MSEBXbPjD3g2c2ch6mn8yy1SXXQUM7EwjgYiq6Wt1NDwDZ45npqWcV8uQ'
        'C5oi2gHuVukoCoZZyT4HKq8EpotPMqGqxdZRuapCQ23',
      );
      expect(
        BitcoinAccountExport.xpub(mainnet[1]),
        'xpub6CnQkivUEH9bSbWVWfDLCtigKKgnSWGaVSRyCbN2QNBJzuvHT1vUQpgSpY1NiVvo'
        'eNEuVwk748Cn9G3NtbQB1aGGsEL7aYEnjVWgjj9tefu',
      );
      final account = BitcoinAccountExport.accountsOf(
        keys,
        BitcoinChain.testnet4,
      ).first;
      final tpub = BitcoinAccountExport.xpub(account);
      expect(tpub, startsWith('tpub'));
      final decoded = bip32.BIP32.fromBase58(
        tpub,
        bip32.NetworkType(
          wif: 0xef,
          bip32: bip32.Bip32Type(public: 0x043587cf, private: 0x04358394),
        ),
      );
      expect(decoded.depth, 3);
      expect(decoded.index, 0x80000000);
      expect(decoded.parentFingerprint, account.parentFingerprint);
      expect(decoded.publicKey, account.publicKey);
      expect(decoded.chainCode, account.chainCode);
    });

    test('descriptor checksums match the drongo vectors', () {
      for (final (descriptor, checksum) in [
        (
          "sh(multi(2,[00000000/111'/222]xpub6ERApfZwUNrhLCkDtcHTcxd75RbzS1ed"
              '54G1LkBUHQVHQKqhMkhgbmJbZRkrgZw4koxb5JaHWkY4ALHY2grBGRjaDMzQLcg'
              'JvLJuZZvRcEL,xpub68NZiKmJWnxxS6aaHmn81bvJeTESw724CRDs6HbuccFQN9K'
              'u14VQrADWgqbhhTHBaohPX4CjNLf9fq9MYo6oDaPPLPxSb7gwQN3ih19Zm4Y/0))',
          'tjg09x5t',
        ),
        (
          'sh(sortedmulti(2,[00000000/111h/222]xpub6ERApfZwUNrhLCkDtcHTcxd75Rb'
              'zS1ed54G1LkBUHQVHQKqhMkhgbmJbZRkrgZw4koxb5JaHWkY4ALHY2grBGRjaDM'
              'zQLcgJvLJuZZvRcEL,xpub68NZiKmJWnxxS6aaHmn81bvJeTESw724CRDs6Hbucc'
              'FQN9Ku14VQrADWgqbhhTHBaohPX4CjNLf9fq9MYo6oDaPPLPxSb7gwQN3ih19Zm4'
              'Y/0))',
          'vqfgjk5v',
        ),
        (
          'tr([73c5da0a/86h/0h/0h]xpub6BgBgsespWvERF3LHQu6CnqdvfEvtMcQjYrcRzx5'
              '3QJjSxarj2afYWcLteoGVky7D3UKDP9QyrLprQ3VCECoY49yfdDEHGCtMMj92pR'
              'eUsQ/<0;1>/*,pk(68df03fc2c883065ee88fba337b713f30c1bc5366c586a58'
              '201a47d1540c3e8a))',
          'q6ck4urp',
        ),
      ]) {
        expect(BitcoinAccountExport.checksum(descriptor), checksum);
      }
    });

    test('descriptors name the origin, the branch and the checksum', () {
      final receive = BitcoinAccountExport.descriptor(mainnet[0]);
      final body = receive.substring(0, receive.indexOf('#'));
      expect(
        body,
        'wpkh([37b5eed4/84h/0h/0h]${BitcoinAccountExport.xpub(mainnet[0])}/0/*)',
      );
      expect(
        receive.substring(body.length + 1),
        BitcoinAccountExport.checksum(body),
      );
      expect(
        BitcoinAccountExport.descriptor(mainnet[1], change: true),
        startsWith('pkh([37b5eed4/44h/0h/0h]xpub6CnQ'),
      );
      expect(
        BitcoinAccountExport.descriptor(mainnet[1], change: true),
        contains('/1/*)#'),
      );
    });
  });
}

String _json(Object value) => const JsonEncoder().convert(value);
