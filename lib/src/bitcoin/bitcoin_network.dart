import 'package:bitcoin_base/bitcoin_base.dart' as btc;

import 'bitcoin_explorer_client.dart';
import 'bitcoin_hd.dart';

/// The Bitcoin networks the wallet speaks: testnet4, where the pilot started
/// (owner decision, docs/JOURNAL.md 2026-12-08), and Mainnet.
///
/// Each network has one Native SegWit (P2WPKH) address of the wallet's
/// Ethereum key — the same key on the phone and on a card — and two
/// Esplora-compatible explorers, the first preferred.
enum BitcoinChain {
  testnet4(
    explorers: <String>[
      'https://mempool.space/testnet4/api',
      // mempool.emzy.de answers testnet4 blocks but not addresses (404).
      'https://blockstream.info/testnet4/api',
    ],
  ),
  mainnet(
    explorers: <String>[
      'https://mempool.space/api',
      'https://blockstream.info/api',
    ],
  );

  const BitcoinChain({required this.explorers});

  final List<String> explorers;

  /// The unit shown with amounts: test coins are marked as such.
  String get symbol => switch (this) {
    BitcoinChain.testnet4 => 'tBTC',
    BitcoinChain.mainnet => 'BTC',
  };

  /// The CAIP-2 id WalletConnect `bip122` names the network by: the first 32
  /// hex characters of its genesis block hash. CAIP-2 lists Mainnet but not
  /// testnet4, so that one follows the rule (docs/JOURNAL.md 2026-12-08).
  String get caipId => switch (this) {
    BitcoinChain.testnet4 => 'bip122:00000000da84f2bafbbc53dee25a72ae',
    BitcoinChain.mainnet => 'bip122:000000000019d6689c085ae165831e93',
  };

  /// The SLIP-44 coin type in BIP-44 and BIP-84 paths: 1 on test networks.
  int get coinType => switch (this) {
    BitcoinChain.testnet4 => 1,
    BitcoinChain.mainnet => 0,
  };

  btc.BitcoinNetwork get network => switch (this) {
    BitcoinChain.testnet4 => btc.BitcoinNetwork.testnet4,
    BitcoinChain.mainnet => btc.BitcoinNetwork.mainnet,
  };
}

/// One Bitcoin address: a compressed secp256k1 public key on one network.
class BitcoinAccount {
  BitcoinAccount({required this.chain, required this.publicKeyHex});

  final BitcoinChain chain;

  /// 33-byte compressed public key, hex.
  final String publicKeyHex;

  late final btc.P2wpkhAddress segwitAddress = btc.ECPublic.fromHex(
    publicKeyHex,
  ).toSegwitAddress();

  /// `tb1q…` on testnet4, `bc1q…` on Mainnet.
  String get address => segwitAddress.toAddress(chain.network);

  /// The CAIP-10 account WalletConnect sessions carry.
  String get caipAccount => '${chain.caipId}:$address';

  /// This address as one the wallet signs for, on the Ethereum key's path.
  late final BitcoinOwnedAddress owned = BitcoinOwnedAddress(
    chain: chain,
    publicKeyHex: publicKeyHex,
    path: "m/44'/60'/0'/0/0",
  );

  List<BitcoinCoin> coins(List<BitcoinUtxo> utxos) => <BitcoinCoin>[
    for (final utxo in utxos) BitcoinCoin(utxo, owned),
  ];
}

/// The output descriptor of [account]'s single address, with its BIP-380
/// checksum: `wpkh(<public key>)#xxxxxxxx`. A watch-only coordinator that
/// takes single keys (Bitcoin Core's `importdescriptors`) builds PSBTs from
/// it; the descriptor names no network, so it is the same on both.
String bitcoinDescriptor(BitcoinAccount account) =>
    _withChecksum('wpkh(${account.publicKeyHex})');

String _withChecksum(String descriptor) {
  const inputCharset =
      '0123456789()[],\'/*abcdefgh@:\$%{}'
      'IJKLMNOPQRSTUVWXYZ&+-.;<=>?!^_|~'
      'ijklmnopqrstuvwxyzABCDEFGH`#"\\ ';
  const checksumCharset = 'qpzry9x8gf2tvdw0s3jn54khce6mua7l';
  const generator = [
    0xf5dee51989,
    0xa9fdca3312,
    0x1bab10e32d,
    0x3706b1677a,
    0x644d626ffd,
  ];
  var check = 1;
  void feed(int value) {
    final top = check >> 35;
    check = ((check & 0x7ffffffff) << 5) ^ value;
    for (var bit = 0; bit < 5; bit++) {
      if ((top >> bit) & 1 == 1) check ^= generator[bit];
    }
  }

  final groups = <int>[];
  for (final char in descriptor.split('')) {
    final position = inputCharset.indexOf(char);
    if (position < 0) throw ArgumentError.value(descriptor, 'descriptor');
    feed(position & 31);
    groups.add(position >> 5);
    if (groups.length == 3) {
      feed(groups[0] * 9 + groups[1] * 3 + groups[2]);
      groups.clear();
    }
  }
  if (groups.length == 1) feed(groups[0]);
  if (groups.length == 2) feed(groups[0] * 3 + groups[1]);
  for (var i = 0; i < 8; i++) {
    feed(0);
  }
  check ^= 1;
  final checksum = [
    for (var i = 0; i < 8; i++) checksumCharset[(check >> (5 * (7 - i))) & 31],
  ].join();
  return '$descriptor#$checksum';
}

/// [_withChecksum] for tests: the BIP-380 vectors are not wallet keys.
String debugDescriptorChecksum(String descriptor) => _withChecksum(descriptor);
