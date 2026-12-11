import 'dart:io';
import 'dart:math';

import 'package:convert/convert.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mobile_wallet_demo/src/bitcoin/bitcoin_hd.dart';
import 'package:mobile_wallet_demo/src/bitcoin/bitcoin_network.dart';
import 'package:mobile_wallet_demo/src/key_storage/key_storage_backend.dart';
import 'package:mobile_wallet_demo/src/phrase/phrase_keys.dart';
import 'package:mobile_wallet_demo/src/phrase/wallet_phrase.dart';
import 'package:mobile_wallet_demo/src/ton/ton_account.dart';
import 'package:mobile_wallet_demo/src/ton/ton_network.dart';

// Expected values come from independent code (2026-12-09): embit for BIP-32
// and Bitcoin addresses (the BIP-84 and BIP-44 vectors match the BIPs),
// pycryptodome Keccak for the Ethereum address, Python HMAC/PBKDF2 with
// PyNaCl for the TON keys, and tonsdk for v3R2/v4R2 addresses.
const _abandonAbout =
    'abandon abandon abandon abandon abandon abandon '
    'abandon abandon abandon abandon abandon about';

const _tonOnly =
    'skate achieve plate stereo noise scrub aspect online winter figure beef '
    'prison crunch release expire senior record twenty federal turn bone junk '
    'kick gun';

void main() {
  group('BIP-39 phrase', () {
    late PhraseKeys keys;
    setUpAll(() => keys = PhraseKeys.deriveSync(_abandonAbout));

    test('Ethereum address and master fingerprint', () {
      expect(
        keys.ethereumAddress,
        '0x9858EfFD232B4033E47d90003D41EC34EcaEda94',
      );
      expect(hex.encode(keys.masterFingerprint!), '73c5da0a');
    });

    test('Bitcoin accounts: BIP-84 and BIP-44 on both networks', () {
      expect(keys.bitcoinAccounts, hasLength(4));
      final expected = {
        (BitcoinPurpose.bip84, BitcoinChain.mainnet): [
          "m/84'/0'/0'",
          'bc1qcr8te4kr609gcawutmrza0j4xv80jy8z306fyu',
          'bc1qnjg0jd8228aq7egyzacy8cys3knf9xvrerkf9g',
          'bc1q8c6fshw2dlwun7ekn9qwf37cu2rn755upcp6el',
        ],
        (BitcoinPurpose.bip84, BitcoinChain.testnet4): [
          "m/84'/1'/0'",
          'tb1q6rz28mcfaxtmd6v789l9rrlrusdprr9pqcpvkl',
          'tb1qd7spv5q28348xl4myc8zmh983w5jx32cjhkn97',
          'tb1q9u62588spffmq4dzjxsr5l297znf3z6j5p2688',
        ],
        (BitcoinPurpose.bip44, BitcoinChain.mainnet): [
          "m/44'/0'/0'",
          '1LqBGSKuX5yYUonjxT5qGfpUsXKYYWeabA',
          '1Ak8PffB2meyfYnbXZR9EGfLfFZVpzJvQP',
          '1J3J6EvPrv8q6AC3VCjWV45Uf3nssNMRtH',
        ],
        (BitcoinPurpose.bip44, BitcoinChain.testnet4): [
          "m/44'/1'/0'",
          'mkpZhYtJu2r87Js3pDiWJDmPte2NRZ8bJV',
          'mzpbWabUQm1w8ijuJnAof5eiSTep27deVH',
          'mi8nhzZgGZQthq6DQHbru9crMDerUdTKva',
        ],
      };
      for (final MapEntry(key: (purpose, chain), value: want)
          in expected.entries) {
        final account = keys.bitcoinAccount(purpose, chain)!;
        expect(account.path, want[0]);
        expect(account.address(index: 0), want[1]);
        expect(account.address(index: 1), want[2]);
        expect(account.address(change: true, index: 0), want[3]);
      }
    });

    test('TON: SLIP-10 only, no native key from 12 words', () {
      expect(keys.tonPublicKeys.keys, [TonKeyScheme.slip10]);
      expect(
        hex.encode(keys.tonPublicKeys[TonKeyScheme.slip10]!),
        '7952e94118f34607c75e23258dd9220d66ccac5a3ee074125c25068e8107bfbf',
      );
      final wallets = {
        for (final wallet in keys.tonWallets) wallet.version: wallet,
      };
      expect(wallets.keys, TonWalletVersion.values);
      expect(
        wallets[TonWalletVersion.v3r2]!.address(TonNetwork.mainnet),
        'UQC9LJL69GjPHMTyZ_9_P2QKTGnQhMWs2eRk6MVDiDina88a',
      );
      expect(
        wallets[TonWalletVersion.v3r2]!.address(TonNetwork.testnet),
        '0QC9LJL69GjPHMTyZ_9_P2QKTGnQhMWs2eRk6MVDiDina3SQ',
      );
      expect(
        wallets[TonWalletVersion.v4r2]!.address(TonNetwork.mainnet),
        'UQAzWZa6nM5mJev91wGc7VCSfBoIsYRqKJpV78N8Add9-RKY',
      );
      expect(
        wallets[TonWalletVersion.v4r2]!.address(TonNetwork.testnet),
        '0QAzWZa6nM5mJev91wGc7VCSfBoIsYRqKJpV78N8Add9-akS',
      );
      // v5R1 is the contract the wallet already uses, verified live.
      for (final network in TonNetwork.values) {
        expect(
          wallets[TonWalletVersion.v5r1]!.address(network),
          TonAccount(
            keys.tonPublicKeys[TonKeyScheme.slip10]!,
            network: network,
          ).address,
        );
      }
    });

    test('a BIP-39 password changes every BIP-39 key', () {
      final protected = PhraseKeys.deriveSync(
        _abandonAbout,
        passphrase: 'TREZOR',
      );
      expect(
        protected.ethereumAddress,
        '0x9c32F71D4DB8Fb9e1A58B0a80dF79935e7256FA6',
      );
      expect(hex.encode(protected.masterFingerprint!), 'b4e3f5ed');
      expect(
        protected
            .bitcoinAccount(BitcoinPurpose.bip84, BitcoinChain.mainnet)!
            .address(index: 0),
        'bc1qv5rmq0kt9yz3pm36wvzct7p3x6mtgehjul0feu',
      );
      expect(
        hex.encode(protected.tonPublicKeys[TonKeyScheme.slip10]!),
        '3a2da797ef192099b8d918e55e5e2c54ea228637fdec66d77264ac22e447db4a',
      );
    });
  });

  test('a TON-only phrase has the native key and nothing else', () {
    final keys = PhraseKeys.deriveSync(_tonOnly);
    expect(keys.ethereumAddress, isNull);
    expect(keys.masterFingerprint, isNull);
    expect(keys.bitcoinAccounts, isEmpty);
    expect(keys.tonPublicKeys.keys, [TonKeyScheme.native]);
    expect(
      hex.encode(keys.tonPublicKeys[TonKeyScheme.native]!),
      '9e12827bc6feee943496e413ab044f6d1696dc58162ee161443668ac187332d2',
    );
    final v3 = keys.tonWallets.firstWhere(
      (w) => w.version == TonWalletVersion.v3r2,
    );
    final v4 = keys.tonWallets.firstWhere(
      (w) => w.version == TonWalletVersion.v4r2,
    );
    expect(
      v3.address(TonNetwork.mainnet),
      'UQBQFTH74nYRhOq9xZY4Ur08xrbuRa5iQG4usB6uGx6ByHvl',
    );
    expect(
      v4.address(TonNetwork.testnet),
      '0QAyCpHCDf39FEIbBriz2FDHrJT65T6SXAI2WXcwXqKcYEru',
    );
  });

  test('a phrase valid for both schemes has both TON keys', () {
    final phrase = WalletPhrase.generateWith(Random(1));
    final keys = PhraseKeys.deriveSync(phrase);
    expect(keys.ethereumAddress, isNotNull);
    expect(keys.bitcoinAccounts, hasLength(4));
    expect(keys.tonPublicKeys.keys, unorderedEquals(TonKeyScheme.values));
    expect(
      keys.tonPublicKeys[TonKeyScheme.native],
      isNot(keys.tonPublicKeys[TonKeyScheme.slip10]),
    );
    expect(keys.tonWallets, hasLength(6));
  });

  test('a phrase the wallet cannot use is refused', () {
    expect(
      () => PhraseKeys.deriveSync(List.filled(12, 'abandon').join(' ')),
      throwsA(isA<InvalidMnemonicFailure>()),
    );
  });

  test('derive runs in an isolate and returns the same keys', () async {
    final keys = await PhraseKeys.derive(_abandonAbout);
    expect(keys.ethereumAddress, '0x9858EfFD232B4033E47d90003D41EC34EcaEda94');
    expect(
      keys
          .bitcoinAccount(BitcoinPurpose.bip84, BitcoinChain.mainnet)!
          .address(index: 0),
      'bc1qcr8te4kr609gcawutmrza0j4xv80jy8z306fyu',
    );
  });

  // The recorded test wallets: Ethereum addresses, TON Wallet V5R1 over
  // SLIP-10 and the first BIP-44 and BIP-84 receive addresses on both networks.
  test('the test wallets in testwallets-sepolia.md derive as recorded', () {
    final text = File('testwallets-sepolia.md').readAsStringSync();
    final phrases = RegExp(
      r'```\n([a-z]+(?: [a-z]+){11,23})\n```',
    ).allMatches(text).map((m) => m.group(1)!).toList();
    final ethereum = RegExp(
      r'- Адрес: `(0x[0-9a-fA-F]{40})`',
    ).allMatches(text).map((m) => m.group(1)!).toList();
    final tonAddresses =
        {
          TonNetwork.testnet: RegExp(r'`(0Q[A-Za-z0-9_-]{46})`'),
          TonNetwork.mainnet: RegExp(r'`(UQ[A-Za-z0-9_-]{46})`'),
        }.map(
          (network, pattern) =>
              MapEntry(network, pattern.allMatches(text).toList()),
        );
    final bitcoinAddresses = {
      BitcoinChain.testnet4: RegExp(
        r'\| Кошелёк \d \| `([mn][1-9A-HJ-NP-Za-km-z]{25,34})` \| `(tb1q[a-z0-9]{38})`',
      ),
      BitcoinChain.mainnet: RegExp(
        r'\| Кошелёк \d \| `(1[1-9A-HJ-NP-Za-km-z]{25,34})` \| `(bc1q[a-z0-9]{38})`',
      ),
    }.map((chain, pattern) => MapEntry(chain, pattern.allMatches(text).toList()));
    expect(phrases, hasLength(2));
    expect(ethereum, hasLength(2));
    for (final matches in [
      ...tonAddresses.values,
      ...bitcoinAddresses.values,
    ]) {
      expect(matches, hasLength(2));
    }
    for (var i = 0; i < phrases.length; i++) {
      final keys = PhraseKeys.deriveSync(phrases[i]);
      expect(keys.ethereumAddress!.toLowerCase(), ethereum[i].toLowerCase());
      final tonWallet = keys.tonWallets.firstWhere(
        (w) =>
            w.scheme == TonKeyScheme.slip10 &&
            w.version == TonWalletVersion.v5r1,
      );
      for (final MapEntry(key: network, value: matches)
          in tonAddresses.entries) {
        expect(tonWallet.address(network), matches[i].group(1));
      }
      for (final MapEntry(key: chain, value: matches)
          in bitcoinAddresses.entries) {
        expect(
          keys.bitcoinAccount(BitcoinPurpose.bip44, chain)!.address(index: 0),
          matches[i].group(1),
        );
        expect(
          keys.bitcoinAccount(BitcoinPurpose.bip84, chain)!.address(index: 0),
          matches[i].group(2),
        );
      }
    }
  });
}
