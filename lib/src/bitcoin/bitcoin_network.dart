import 'package:bitcoin_base/bitcoin_base.dart' as btc;

/// The Bitcoin networks the wallet speaks. The pilot runs on testnet4
/// (owner decision, docs/JOURNAL.md 2026-12-08); Mainnet comes after it.
///
/// Each network has one Native SegWit (P2WPKH) address, at the first BIP84
/// receiving path, and two Esplora-compatible explorers, the first preferred.
enum BitcoinChain {
  testnet4(
    derivationPath: "m/84'/1'/0'/0/0",
    explorers: <String>[
      'https://mempool.space/testnet4/api',
      // mempool.emzy.de answers testnet4 blocks but not addresses (404).
      'https://blockstream.info/testnet4/api',
    ],
  ),
  mainnet(
    derivationPath: "m/84'/0'/0'/0/0",
    explorers: <String>[
      'https://mempool.space/api',
      'https://blockstream.info/api',
    ],
  );

  const BitcoinChain({required this.derivationPath, required this.explorers});

  final String derivationPath;
  final List<String> explorers;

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
