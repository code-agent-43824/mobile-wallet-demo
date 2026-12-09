import 'package:bitcoin_base/bitcoin_base.dart' as btc;

import '../errors/app_error.dart';
import '../transactions/transaction_service.dart';
import 'bitcoin_hd.dart';
import 'bitcoin_network.dart';

/// Signs one digest and returns the DER signature with the sighash byte,
/// hex.
typedef BitcoinDigestSigner =
    Future<String> Function(List<int> digest, int sighash);

/// Signs one input's digest with the key of the address that owns it: the
/// phone derives that key from the phrase, a card signs on its path.
typedef BitcoinInputSigner =
    Future<String> Function(
      BitcoinOwnedAddress owner,
      List<int> digest,
      int sighash,
    );

/// What a send will do, shown before signing: who gets what, the fee, the
/// change and where it goes, and the coins spent.
class BitcoinTransferPlan {
  const BitcoinTransferPlan({
    required this.chain,
    required this.recipient,
    required this.amount,
    required this.fee,
    required this.change,
    required this.changeAddress,
    required this.feeRate,
    required this.inputs,
  });

  final BitcoinChain chain;
  final String recipient;

  /// In satoshi, as are [fee] and [change].
  final BigInt amount;
  final BigInt fee;

  /// Zero when it would be dust; then it went to [fee].
  final BigInt change;

  /// Where [change] goes; unused when it is zero.
  final BitcoinOwnedAddress changeAddress;
  final double feeRate;
  final List<BitcoinCoin> inputs;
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

/// Plans and signs a send from the wallet's addresses: Native SegWit and
/// legacy coins alike, each signed with its own key, change to
/// [BitcoinTransferPlan.changeAddress].
///
/// Only confirmed coins are spent, largest first. The fee comes from the
/// transaction's size by BIP141 with the largest low-s signatures, so it
/// never falls below the rate (`bitcoin_base`'s estimate can be 1 vB short,
/// docs/JOURNAL.md 2026-12-08). Replace-by-fee is signalled so a stuck send
/// can be bumped later.
abstract final class BitcoinTransferBuilder {
  /// The smallest P2WPKH output nodes relay (Bitcoin Core's dust limit): the
  /// change, which goes to a Native SegWit address, is never below it.
  static final BigInt dust = BigInt.from(294);

  /// Bitcoin Core's dust limit for an output to [address]: three times the
  /// size of the output and of the input that would spend it.
  static BigInt dustFor(btc.BitcoinBaseAddress address) {
    final output = _outputSize(address);
    final spend = address.type.isSegwit ? 67 : 148;
    return BigInt.from((output + spend) * 3);
  }

  static BitcoinTransferPlan plan({
    required BitcoinChain chain,
    required String recipient,
    required BigInt amount,
    required double feeRate,
    required List<BitcoinCoin> coins,
    required BitcoinOwnedAddress changeAddress,
    bool sendAll = false,
  }) {
    final to = _parse(recipient.trim(), chain);
    final minimum = dustFor(to);
    if (sendAll) {
      return _planAll(
        chain,
        recipient.trim(),
        to,
        feeRate,
        coins,
        changeAddress,
        minimum,
      );
    }
    if (amount < minimum) {
      throw const TransactionFailure.coded(AppErrorCode.bitcoinAmountTooSmall);
    }
    final spendable = coins.where((coin) => coin.confirmed).toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    final chosen = <BitcoinCoin>[];
    var total = BigInt.zero;
    for (final coin in spendable) {
      chosen.add(coin);
      total += coin.value;
      final withChange = _fee(chosen, to, changeAddress, feeRate);
      if (total < amount + withChange) continue;
      final change = total - amount - withChange;
      if (change >= dust) {
        return BitcoinTransferPlan(
          chain: chain,
          recipient: recipient.trim(),
          amount: amount,
          fee: withChange,
          change: change,
          changeAddress: changeAddress,
          feeRate: feeRate,
          inputs: List.unmodifiable(chosen),
        );
      }
      // Change too small to send back: it joins the fee.
      return BitcoinTransferPlan(
        chain: chain,
        recipient: recipient.trim(),
        amount: amount,
        fee: total - amount,
        change: BigInt.zero,
        changeAddress: changeAddress,
        feeRate: feeRate,
        inputs: List.unmodifiable(chosen),
      );
    }
    throw const TransactionFailure.coded(AppErrorCode.bitcoinInsufficientFunds);
  }

  /// Every confirmed coin to [recipient], less the fee; no change.
  static BitcoinTransferPlan _planAll(
    BitcoinChain chain,
    String recipient,
    btc.BitcoinBaseAddress to,
    double feeRate,
    List<BitcoinCoin> coins,
    BitcoinOwnedAddress changeAddress,
    BigInt minimum,
  ) {
    final spendable = coins.where((coin) => coin.confirmed).toList();
    final total = spendable.fold(BigInt.zero, (sum, coin) => sum + coin.value);
    if (spendable.isEmpty) {
      throw const TransactionFailure.coded(
        AppErrorCode.bitcoinInsufficientFunds,
      );
    }
    final fee = _fee(spendable, to, null, feeRate);
    final amount = total - fee;
    if (amount < minimum) {
      throw const TransactionFailure.coded(AppErrorCode.bitcoinAmountTooSmall);
    }
    return BitcoinTransferPlan(
      chain: chain,
      recipient: recipient,
      amount: amount,
      fee: fee,
      change: BigInt.zero,
      changeAddress: changeAddress,
      feeRate: feeRate,
      inputs: List.unmodifiable(spendable),
    );
  }

  /// A replacement for [sent] at [feeRate] (BIP125): the same coins, the
  /// same recipient and amount, a higher fee taken from the change. The fee
  /// rises by at least 1 sat/vB of the new size, the relay's increment.
  static BitcoinTransferPlan bump(BitcoinTransferPlan sent, double feeRate) {
    final to = _parse(sent.recipient, sent.chain);
    final total = sent.inputs.fold(
      BigInt.zero,
      (sum, coin) => sum + coin.value,
    );
    final size = vsize(sent.inputs, [to, sent.changeAddress.baseAddress]);
    final byRate = BigInt.from((size * feeRate).ceil());
    final floor = sent.fee + BigInt.from(size);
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
      chain: sent.chain,
      recipient: sent.recipient,
      amount: sent.amount,
      fee: finalFee,
      change: change,
      changeAddress: sent.changeAddress,
      feeRate: feeRate,
      inputs: sent.inputs,
    );
  }

  static Future<BitcoinSignedTransfer> sign(
    BitcoinTransferPlan plan,
    BitcoinInputSigner signer,
  ) async {
    final owners = {
      for (final coin in plan.inputs) coin.owner.publicKeyHex: coin.owner,
    };
    final builder = btc.BitcoinTransactionBuilder(
      outPuts: <btc.BitcoinOutput>[
        btc.BitcoinOutput(
          address: _parse(plan.recipient, plan.chain),
          value: plan.amount,
        ),
        if (plan.change > BigInt.zero)
          btc.BitcoinOutput(
            address: plan.changeAddress.baseAddress,
            value: plan.change,
          ),
      ],
      fee: plan.fee,
      network: plan.chain.network,
      utxos: <btc.UtxoWithAddress>[
        for (final coin in plan.inputs)
          btc.UtxoWithAddress(
            utxo: btc.BitcoinUtxo(
              txHash: coin.txid,
              value: coin.value,
              vout: coin.vout,
              scriptType: coin.owner.scriptType,
              blockHeight: 0,
            ),
            ownerDetails: btc.UtxoAddressDetails(
              publicKey: coin.owner.publicKeyHex,
              address: coin.owner.baseAddress,
            ),
          ),
      ],
      enableRBF: true,
    );
    final transaction = await builder.buildTransactionAsync(
      (digest, utxo, publicKey, sighash) =>
          signer(owners[publicKey]!, digest, sighash),
    );
    return BitcoinSignedTransfer(
      plan: plan,
      rawHex: transaction.serialize(),
      txid: transaction.txId(),
    );
  }

  /// The virtual size by BIP141 of a transaction spending [inputs] to
  /// [outputs], with 72-byte signatures (DER with low s and the sighash
  /// byte): an upper bound of the signed size.
  static int vsize(
    List<BitcoinCoin> inputs,
    List<btc.BitcoinBaseAddress> outputs,
  ) {
    final segwit = inputs.any((coin) => !coin.owner.legacy);
    var base = 4 + 4 + _varIntSize(inputs.length) + _varIntSize(outputs.length);
    var witness = segwit ? 2 : 0;
    for (final coin in inputs) {
      if (coin.owner.legacy) {
        // Outpoint, script length, <signature> <public key>, sequence.
        base += 32 + 4 + 1 + (1 + 72 + 1 + 33) + 4;
        if (segwit) witness += 1;
      } else {
        base += 32 + 4 + 1 + 4;
        witness += 1 + (1 + 72) + (1 + 33);
      }
    }
    for (final output in outputs) {
      base += _outputSize(output);
    }
    return (base * 4 + witness + 3) ~/ 4;
  }

  static int _outputSize(btc.BitcoinBaseAddress address) {
    final script = address.toScriptPubKey().toBytes().length;
    return 8 + _varIntSize(script) + script;
  }

  static int _varIntSize(int value) => value < 0xfd ? 1 : 3;

  static btc.BitcoinBaseAddress _parse(String address, BitcoinChain chain) {
    try {
      return btc.BitcoinAddress(address, network: chain.network).baseAddress;
    } on Object {
      throw const TransactionFailure.coded(AppErrorCode.bitcoinAddressInvalid);
    }
  }

  static BigInt _fee(
    List<BitcoinCoin> inputs,
    btc.BitcoinBaseAddress to,
    BitcoinOwnedAddress? change,
    double feeRate,
  ) =>
      BigInt.from((vsize(inputs, [to, ?change?.baseAddress]) * feeRate).ceil());
}
