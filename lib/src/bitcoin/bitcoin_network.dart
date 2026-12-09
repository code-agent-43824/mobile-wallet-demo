import 'package:bitcoin_base/bitcoin_base.dart' as btc;

/// The Bitcoin networks the wallet speaks: testnet4, where the pilot started
/// (owner decision, docs/JOURNAL.md 2026-12-08), and Mainnet.
///
/// Each network has the wallet's HD accounts (`bitcoin_hd.dart`) and two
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
