import 'package:convert/convert.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mobile_wallet_demo/src/bitcoin/bitcoin_network.dart';
import 'package:mobile_wallet_demo/src/key_storage/key_storage_backend.dart';
import 'package:mobile_wallet_demo/src/key_storage/phone_bitcoin_keys.dart';
import 'package:mobile_wallet_demo/src/key_storage/secure_key_value_store.dart';

const _mnemonic =
    'abandon abandon abandon abandon abandon abandon abandon abandon abandon '
    'abandon abandon about';

void main() {
  test('derives the BIP84 test vector on Mainnet', () {
    // bitcoin/bips bip-0084.mediawiki, "Account 0, first receiving address".
    final keys = PhoneBitcoinKeys.derive(_mnemonic, BitcoinChain.mainnet);
    final account = BitcoinAccount(
      chain: BitcoinChain.mainnet,
      publicKeyHex: hex.encode(keys.publicKey),
    );
    expect(
      account.publicKeyHex,
      '0330d54fd0dd420a6e5f8d3624f5f3482cae350f79d5f0753bf5beef9c2d91af3c',
    );
    expect(account.address, 'bc1qcr8te4kr609gcawutmrza0j4xv80jy8z306fyu');
  });

  test('derives the testnet4 address at coin type 1', () {
    // m/84'/1'/0'/0/0, cross-checked with embit (docs/JOURNAL.md 2026-12-08).
    final keys = PhoneBitcoinKeys.derive(_mnemonic, BitcoinChain.testnet4);
    final account = BitcoinAccount(
      chain: BitcoinChain.testnet4,
      publicKeyHex: hex.encode(keys.publicKey),
    );
    expect(
      account.publicKeyHex,
      '02e7ab2537b5d49e970309aae06e9e49f36ce1c9febbd44ec8e0d1cca0b4f9c319',
    );
    expect(account.address, 'tb1q6rz28mcfaxtmd6v789l9rrlrusdprr9pqcpvkl');
  });

  test('keeps public keys only, bound to the Ethereum wallet', () async {
    final store = InMemorySecureKeyValueStore();
    final keys = PhoneBitcoinKeys(store: store);
    const material = WalletMaterial(
      address: '0x9858EfFD232B4033E47d90003D41EC34EcaEda94',
      mnemonic: _mnemonic,
      privateKeyHex: '00',
    );

    expect(await keys.read(walletAddress: material.address), isNull);
    await keys.remember(material);

    final stored = await store.read(PhoneBitcoinKeys.storageKey);
    expect(stored, isNot(contains('abandon')));
    expect(
      stored,
      isNot(
        contains(
          hex.encode(
            PhoneBitcoinKeys.derive(
              _mnemonic,
              BitcoinChain.testnet4,
            ).privateKey,
          ),
        ),
      ),
    );

    final accounts = await keys.read(
      walletAddress: material.address.toLowerCase(),
    );
    expect(
      accounts![BitcoinChain.testnet4]!.address,
      'tb1q6rz28mcfaxtmd6v789l9rrlrusdprr9pqcpvkl',
    );
    expect(
      accounts[BitcoinChain.mainnet]!.address,
      'bc1qcr8te4kr609gcawutmrza0j4xv80jy8z306fyu',
    );

    // Another wallet in the vault does not inherit these addresses.
    expect(
      await keys.read(
        walletAddress: '0x0000000000000000000000000000000000000001',
      ),
      isNull,
    );
    await keys.delete();
    expect(await keys.read(walletAddress: material.address), isNull);
  });
}
