import 'package:bitcoin_base/bitcoin_base.dart' as btc;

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
}
