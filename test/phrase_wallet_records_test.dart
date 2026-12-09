import 'package:convert/convert.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mobile_wallet_demo/src/bitcoin/bitcoin_hd.dart';
import 'package:mobile_wallet_demo/src/bitcoin/bitcoin_network.dart';
import 'package:mobile_wallet_demo/src/key_storage/bitcoin_key_store.dart';
import 'package:mobile_wallet_demo/src/key_storage/secure_key_value_store.dart';
import 'package:mobile_wallet_demo/src/phrase/phrase_discovery.dart';
import 'package:mobile_wallet_demo/src/phrase/phrase_keys.dart';
import 'package:mobile_wallet_demo/src/phrase/phrase_wallet_records.dart';
import 'package:mobile_wallet_demo/src/ton/ton_account.dart';
import 'package:mobile_wallet_demo/src/ton/ton_network.dart';
import 'package:mobile_wallet_demo/src/ton/ton_wallet_versions.dart';

import 'fixtures/phone_wallet_fixture.dart';

void main() {
  final keys = PhraseKeys.deriveSync(phoneTestPhrase);
  final address = keys.ethereumAddress!;

  BitcoinAccountDiscovery account(
    BitcoinPurpose purpose, {
    bool used = false,
  }) => BitcoinAccountDiscovery(
    account: keys.bitcoinAccount(purpose, BitcoinChain.testnet4)!,
    used: [
      if (used)
        DiscoveredBitcoinAddress(
          change: false,
          index: 0,
          address: 'tb1q',
          confirmed: BigInt.one,
          pending: BigInt.zero,
        ),
    ],
    nextReceiveIndex: used ? 1 : 0,
    nextChangeIndex: 0,
  );

  TonWalletDiscovery ton(TonKeyScheme scheme, TonWalletVersion version) =>
      TonWalletDiscovery(
        wallet: keys.tonWallets.singleWhere(
          (wallet) => wallet.scheme == scheme && wallet.version == version,
        ),
        status: 'active',
        balance: BigInt.one,
        hasJettons: false,
      );

  test('keeps the Bitcoin keys, what BIP-44 held and the chosen key\'s TON '
      'versions', () async {
    final store = InMemorySecureKeyValueStore();
    await PhraseWalletRecords(store).save(
      walletAddress: address,
      keys: keys,
      tonScheme: TonKeyScheme.native,
      discovery: PhraseDiscovery(
        keys: keys,
        bitcoinChain: BitcoinChain.testnet4,
        tonNetwork: TonNetwork.testnet,
        bitcoin: [
          account(BitcoinPurpose.bip84),
          account(BitcoinPurpose.bip44, used: true),
        ],
        ton: [
          ton(TonKeyScheme.native, TonWalletVersion.v4r2),
          ton(TonKeyScheme.slip10, TonWalletVersion.v3r2),
        ],
      ),
    );

    final bitcoin = (await BitcoinKeyStore(
      store: store,
    ).read(walletAddress: address))!;
    expect(
      bitcoin.accounts.map((account) => account.toJson()),
      keys.bitcoinAccounts.map((account) => account.toJson()),
    );
    expect(bitcoin.legacyUsed, {BitcoinChain.testnet4: true});

    final versions = TonWalletVersionStore(store);
    expect(await versions.read(TonNetwork.testnet, phoneTonPublicKey), {
      TonWalletVersion.v4r2,
    });
    // The scheme not chosen keeps nothing; the network not searched
    // neither.
    expect(
      await versions.read(TonNetwork.testnet, phoneTonSlip10PublicKey),
      isNull,
    );
    expect(await versions.read(TonNetwork.mainnet, phoneTonPublicKey), isNull);
  });

  test('a chain the search could not read keeps no result', () async {
    final store = InMemorySecureKeyValueStore();
    await PhraseWalletRecords(store).save(
      walletAddress: address,
      keys: keys,
      tonScheme: TonKeyScheme.native,
      discovery: PhraseDiscovery(
        keys: keys,
        bitcoinChain: BitcoinChain.testnet4,
        tonNetwork: TonNetwork.testnet,
        bitcoin: null,
        ton: null,
      ),
    );
    final bitcoin = (await BitcoinKeyStore(
      store: store,
    ).read(walletAddress: address))!;
    expect(bitcoin.legacyUsed, isEmpty);
    expect(
      await TonWalletVersionStore(
        store,
      ).read(TonNetwork.testnet, hex.encode(keys.tonPublicKeys.values.first)),
      isNull,
    );
  });
}
