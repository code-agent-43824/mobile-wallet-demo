import 'package:bitcoin_base/bitcoin_base.dart' as btc;

import '../errors/app_error.dart';
import '../transactions/transaction_service.dart';
import 'bitcoin_explorer_client.dart';
import 'bitcoin_network.dart';

/// Signs one input's digest and returns the DER signature with the sighash
/// byte, hex. The phone derives its key for it; a card will sign the same
/// digest.
typedef BitcoinDigestSigner =
    Future<String> Function(List<int> digest, int sighash);

/// What a send will do, shown before signing: who gets what, the fee, the
/// change coming back to the same address and the coins spent.
class BitcoinTransferPlan {
  const BitcoinTransferPlan({
    required this.account,
    required this.recipient,
    required this.amount,
    required this.fee,
    required this.change,
    required this.feeRate,
    required this.inputs,
  });

  final BitcoinAccount account;
  final String recipient;

  /// In satoshi, as are [fee] and [change].
  final BigInt amount;
  final BigInt fee;

  /// Zero when it would be dust; then it went to [fee].
  final BigInt change;
  final double feeRate;
  final List<BitcoinUtxo> inputs;
}

class BitcoinSignedTransfer {
  const BitcoinSignedTransfer({
    required this.plan,
    required this.rawHex,
    required this.txid,
  });

  final BitcoinTransferPlan plan;
  final String rawHex;
  final String txid;
}

/// Plans and signs a Native SegWit send from the wallet's single address
/// (owner decision, docs/JOURNAL.md 2026-12-08: change returns to it).
///
/// Only confirmed coins are spent, largest first, and the fee comes from the
/// exact size of the transaction being built. Replace-by-fee is signalled so
/// a stuck send can be bumped later.
abstract final class BitcoinTransferBuilder {
  /// The smallest P2WPKH output nodes relay (Bitcoin Core's dust limit).
  static final BigInt dust = BigInt.from(294);

  static BitcoinTransferPlan plan({
    required BitcoinAccount account,
    required String recipient,
    required BigInt amount,
    required double feeRate,
    required List<BitcoinUtxo> utxos,
    bool sendAll = false,
  }) {
    final to = _parse(recipient.trim(), account.chain);
    if (sendAll) return _planAll(account, recipient.trim(), to, feeRate, utxos);
    if (amount < dust) {
      throw const TransactionFailure.coded(AppErrorCode.bitcoinAmountTooSmall);
    }
    final coins = utxos.where((utxo) => utxo.confirmed).toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    final chosen = <BitcoinUtxo>[];
    var total = BigInt.zero;
    for (final coin in coins) {
      chosen.add(coin);
      total += coin.value;
      final withChange = _fee(account, chosen, to, amount, true, feeRate);
      if (total < amount + withChange) continue;
      final change = total - amount - withChange;
      if (change >= dust) {
        return BitcoinTransferPlan(
          account: account,
          recipient: recipient.trim(),
          amount: amount,
          fee: withChange,
          change: change,
          feeRate: feeRate,
          inputs: List.unmodifiable(chosen),
        );
      }
      // Change too small to send back: it joins the fee.
      return BitcoinTransferPlan(
        account: account,
        recipient: recipient.trim(),
        amount: amount,
        fee: total - amount,
        change: BigInt.zero,
        feeRate: feeRate,
        inputs: List.unmodifiable(chosen),
      );
    }
    throw const TransactionFailure.coded(AppErrorCode.bitcoinInsufficientFunds);
  }

  /// Every confirmed coin to [recipient], less the fee; no change.
  static BitcoinTransferPlan _planAll(
    BitcoinAccount account,
    String recipient,
    btc.BitcoinBaseAddress to,
    double feeRate,
    List<BitcoinUtxo> utxos,
  ) {
    final coins = utxos.where((utxo) => utxo.confirmed).toList();
    final total = coins.fold(BigInt.zero, (sum, coin) => sum + coin.value);
    if (coins.isEmpty) {
      throw const TransactionFailure.coded(
        AppErrorCode.bitcoinInsufficientFunds,
      );
    }
    final fee = _fee(account, coins, to, dust, false, feeRate);
    final amount = total - fee;
    if (amount < dust) {
      throw const TransactionFailure.coded(AppErrorCode.bitcoinAmountTooSmall);
    }
    return BitcoinTransferPlan(
      account: account,
      recipient: recipient,
      amount: amount,
      fee: fee,
      change: BigInt.zero,
      feeRate: feeRate,
      inputs: List.unmodifiable(coins),
    );
  }

  /// A replacement for [sent] at [feeRate] (BIP125): the same coins, the
  /// same recipient and amount, a higher fee taken from the change. The fee
  /// rises by at least 1 sat/vB of the new size, the relay's increment.
  static BitcoinTransferPlan bump(BitcoinTransferPlan sent, double feeRate) {
    final account = sent.account;
    final to = _parse(sent.recipient, account.chain);
    final total = sent.inputs.fold(
      BigInt.zero,
      (sum, coin) => sum + coin.value,
    );
    final vsize = _vsize(account, sent.inputs, to, sent.amount, true);
    final byRate = BigInt.from((vsize * feeRate).ceil());
    // The size estimate rounds weight / 4 down; one vbyte more keeps the
    // increment at or above 1 sat/vB of the real size.
    final floor = sent.fee + BigInt.from(vsize + 1);
    final fee = byRate > floor ? byRate : floor;
    if (total < sent.amount + fee) {
      throw const TransactionFailure.coded(
        AppErrorCode.bitcoinInsufficientFunds,
      );
    }
    var change = total - sent.amount - fee;
    var finalFee = fee;
    if (change < dust) {
      finalFee += change;
      change = BigInt.zero;
    }
    return BitcoinTransferPlan(
      account: account,
      recipient: sent.recipient,
      amount: sent.amount,
      fee: finalFee,
      change: change,
      feeRate: feeRate,
      inputs: sent.inputs,
    );
  }

  static Future<BitcoinSignedTransfer> sign(
    BitcoinTransferPlan plan,
    BitcoinDigestSigner signer,
  ) async {
    final account = plan.account;
    final builder = btc.BitcoinTransactionBuilder(
      outPuts: _outputs(
        account,
        _parse(plan.recipient, account.chain),
        plan.amount,
        plan.change > BigInt.zero ? plan.change : null,
      ),
      fee: plan.fee,
      network: account.chain.network,
      utxos: _inputs(account, plan.inputs),
      enableRBF: true,
    );
    final transaction = await builder.buildTransactionAsync(
      (digest, utxo, publicKey, sighash) => signer(digest, sighash),
    );
    return BitcoinSignedTransfer(
      plan: plan,
      rawHex: transaction.serialize(),
      txid: transaction.txId(),
    );
  }

  static btc.BitcoinBaseAddress _parse(String address, BitcoinChain chain) {
    try {
      return btc.BitcoinAddress(address, network: chain.network).baseAddress;
    } on Object {
      throw const TransactionFailure.coded(AppErrorCode.bitcoinAddressInvalid);
    }
  }

  static BigInt _fee(
    BitcoinAccount account,
    List<BitcoinUtxo> inputs,
    btc.BitcoinBaseAddress to,
    BigInt amount,
    bool withChange,
    double feeRate,
  ) => BigInt.from(
    (_vsize(account, inputs, to, amount, withChange) * feeRate).ceil(),
  );

  static int _vsize(
    BitcoinAccount account,
    List<BitcoinUtxo> inputs,
    btc.BitcoinBaseAddress to,
    BigInt amount,
    bool withChange,
  ) => btc.BitcoinTransactionBuilder.estimateTransactionSize(
    utxos: _inputs(account, inputs),
    outputs: _outputs(account, to, amount, withChange ? dust : null),
    network: account.chain.network,
    enableRBF: true,
  );

  static List<btc.BitcoinOutput> _outputs(
    BitcoinAccount account,
    btc.BitcoinBaseAddress to,
    BigInt amount,
    BigInt? change,
  ) => <btc.BitcoinOutput>[
    btc.BitcoinOutput(address: to, value: amount),
    if (change != null)
      btc.BitcoinOutput(address: account.segwitAddress, value: change),
  ];

  static List<btc.UtxoWithAddress> _inputs(
    BitcoinAccount account,
    List<BitcoinUtxo> coins,
  ) => <btc.UtxoWithAddress>[
    for (final coin in coins)
      btc.UtxoWithAddress(
        utxo: btc.BitcoinUtxo(
          txHash: coin.txid,
          value: coin.value,
          vout: coin.vout,
          scriptType: btc.SegwitAddressType.p2wpkh,
          blockHeight: 0,
        ),
        ownerDetails: btc.UtxoAddressDetails(
          publicKey: account.publicKeyHex,
          address: account.segwitAddress,
        ),
      ),
  ];
}
