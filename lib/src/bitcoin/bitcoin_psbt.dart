import 'dart:typed_data';

import 'package:bitcoin_base/bitcoin_base.dart' as btc;
import 'package:blockchain_utils/blockchain_utils.dart';

import '../errors/app_error.dart';
import '../transactions/transaction_service.dart';
import 'bitcoin_explorer_client.dart';
import 'bitcoin_hd.dart';
import 'bitcoin_network.dart';
import 'bitcoin_transfer.dart';
import 'bitcoin_wallet_reader.dart';

/// One input of a PSBT as the wallet shows it.
class BitcoinPsbtInput {
  const BitcoinPsbtInput({
    required this.index,
    required this.txid,
    required this.vout,
    this.owner,
    this.address,
    this.amount,
  });

  final int index;

  /// The spent transaction, in the explorers' (display) byte order.
  final String txid;
  final int vout;

  /// The wallet's address this input spends from, which signs it; null for
  /// someone else's input.
  final BitcoinOwnedAddress? owner;

  bool get ours => owner != null;

  /// Null when the PSBT does not say what the input spends.
  final String? address;
  final BigInt? amount;
}

/// One output of a PSBT.
class BitcoinPsbtOutput {
  const BitcoinPsbtOutput({required this.amount, this.owner, this.address});

  final BigInt amount;

  /// The wallet's address this output pays back to (change), if any.
  final BitcoinOwnedAddress? owner;

  bool get ours => owner != null;

  /// Null for a script with no address form (for example `OP_RETURN`).
  final String? address;
}

/// A PSBT read for one wallet: what it spends, where it pays, and the fee.
///
/// The wallet signs its own addresses with `SIGHASH_ALL` when the amounts
/// are known. BIP143 signs the amount, and the review shows what leaves
/// the wallet.
class BitcoinPsbtReview {
  BitcoinPsbtReview._({
    required this.chain,
    required BitcoinOwnedAddress fallbackChange,
    required this.inputs,
    required this.outputs,
    required this.signalsReplacement,
    required btc.PsbtBuilder builder,
  }) : _fallbackChange = fallbackChange,
       _builder = builder;

  final BitcoinChain chain;
  final BitcoinOwnedAddress _fallbackChange;
  final List<BitcoinPsbtInput> inputs;
  final List<BitcoinPsbtOutput> outputs;

  /// Some input's sequence is below 0xfffffffe: replace-by-fee (BIP125).
  final bool signalsReplacement;
  final btc.PsbtBuilder _builder;

  /// What the wallet's own inputs put in.
  BigInt get spent => inputs
      .where((input) => input.ours)
      .fold(BigInt.zero, (sum, input) => sum + input.amount!);

  /// What comes back to the wallet.
  BigInt get change => outputs
      .where((output) => output.ours)
      .fold(BigInt.zero, (sum, output) => sum + output.amount);

  /// What leaves the wallet's addresses, fee included: spent less change.
  BigInt get leaves => spent - change;

  /// Inputs less outputs; null while any input's amount is unknown.
  BigInt? get fee {
    if (inputs.any((input) => input.amount == null)) return null;
    final paidIn = inputs.fold(BigInt.zero, (sum, i) => sum + i.amount!);
    final paidOut = outputs.fold(BigInt.zero, (sum, o) => sum + o.amount);
    return paidIn - paidOut;
  }

  /// Every input is the wallet's: once signed, the transaction is complete.
  bool get onlyOurs => inputs.every((input) => input.ours);

  /// This PSBT's send as the plan a replacement starts from
  /// ([BitcoinTransferBuilder.bump]), with [vsize] of the signed transaction
  /// for its fee rate. Only when the wallet can rebuild it: every input its
  /// own, one payee with an address, at most one output back to the wallet
  /// (the bump takes its fee from there) and the replace-by-fee signal.
  /// Null otherwise.
  BitcoinTransferPlan? replaceablePlan({required int vsize}) {
    final fee = this.fee;
    final payees = outputs.where((output) => !output.ours).toList();
    final back = outputs.where((output) => output.ours).toList();
    if (!onlyOurs ||
        !signalsReplacement ||
        fee == null ||
        payees.length != 1 ||
        back.length > 1) {
      return null;
    }
    final recipient = payees.single.address;
    if (recipient == null) return null;
    return BitcoinTransferPlan(
      chain: chain,
      changeAddress: back.isEmpty ? _fallbackChange : back.single.owner!,
      recipient: recipient,
      amount: payees.single.amount,
      fee: fee,
      change: back.isEmpty ? BigInt.zero : back.single.amount,
      feeRate: fee.toDouble() / vsize,
      inputs: [
        for (final input in inputs)
          BitcoinCoin(
            BitcoinUtxo(
              txid: input.txid,
              vout: input.vout,
              value: input.amount!,
              confirmed: true,
            ),
            input.owner!,
          ),
      ],
    );
  }
}

/// PSBT (BIP174) for the wallet's addresses, P2WPKH and P2PKH: read, sign
/// the wallet's inputs, finalise. Built on `bitcoin_base`; the wallet's own
/// [BitcoinInputSigner] signs each input with its address's key, so the
/// phone and a card work alike.
abstract final class BitcoinPsbt {
  /// Reads [base64] for [wallet]. Throws a coded [TransactionFailure] when
  /// it is not a PSBT, spends nothing of [wallet], or asks for what the
  /// wallet does not sign.
  ///
  /// An address [wallet] has not read is still the wallet's when the
  /// PSBT's BIP-32 derivation records name it under one of [accounts], as
  /// a watching wallet such as Sparrow writes them ([_derivedOwner]).
  static BitcoinPsbtReview read(
    String base64,
    BitcoinWalletState wallet, {
    List<BitcoinAccountKey> accounts = const [],
  }) => _read(
    base64,
    chain: wallet.chain,
    fallbackChange: wallet.change,
    knownOwner: wallet.owner,
    accounts: accounts,
  );

  /// Uses account keys and PSBT derivation records before any explorer read.
  static BitcoinPsbtReview readOffline(
    String base64, {
    required BitcoinChain chain,
    required BitcoinWalletKeys keys,
  }) => _read(
    base64,
    chain: chain,
    fallbackChange: keys.segwit(chain).owned(change: true, index: 0),
    accounts: keys.accounts,
  );

  static BitcoinPsbtReview _read(
    String base64, {
    required BitcoinChain chain,
    required BitcoinOwnedAddress fallbackChange,
    required List<BitcoinAccountKey> accounts,
    BitcoinOwnedAddress? Function(String)? knownOwner,
  }) {
    final btc.PsbtBuilder builder;
    try {
      builder = btc.PsbtBuilder.fromBase64<btc.PsbtBuilder>(base64.trim());
    } on Object catch (failure) {
      throw TransactionFailure.coded(AppErrorCode.bitcoinPsbtMalformed, {
        'detail': '$failure',
      });
    }
    final network = chain.network;
    final chainAccounts = [
      for (final account in accounts)
        if (account.chain == chain) account,
    ];
    BitcoinOwnedAddress? ownerOf(
      btc.Script script,
      List<_Derivation> records,
      String where,
    ) {
      final address = _address(script, network);
      if (address == null) return null;
      // Checked even for a known address: a record naming the wallet's
      // path with another key is refused either way.
      final derived = _derivedOwner(records, chainAccounts, address, where);
      return knownOwner?.call(address) ?? derived;
    }

    final List<btc.TxInput> txInputs;
    final List<btc.TxOutput> txOutputs;
    try {
      txInputs = builder.txInputs();
      txOutputs = builder.txOutputs();
    } on Object catch (failure) {
      throw TransactionFailure.coded(AppErrorCode.bitcoinPsbtMalformed, {
        'detail': '$failure',
      });
    }
    final inputs = <BitcoinPsbtInput>[];
    for (var index = 0; index < txInputs.length; index++) {
      final txInput = txInputs[index];
      btc.PsbtTransactionInput? data;
      try {
        data = builder.psbtInput(index);
      } on Object {
        // Says nothing of what it spends: someone else's input.
      }
      final owner = data == null
          ? null
          : ownerOf(data.scriptPubKey, [
              for (final record in data.bip32derivationPath ?? const [])
                _Derivation.of(
                  record.fingerprint,
                  record.indexes,
                  record.publicKey,
                ),
            ], 'input $index');
      BigInt? amount = data?.witnessUtxo?.amount;
      final previous = data?.nonWitnessUtxo?.transaction;
      if (previous != null) {
        // The full previous transaction must be the one the input spends.
        if (previous.txId() != txInput.txId ||
            txInput.txIndex >= previous.outputs.length) {
          throw TransactionFailure.coded(AppErrorCode.bitcoinPsbtMalformed, {
            'detail': 'input $index: previous transaction does not match',
          });
        }
        amount = previous.outputs[txInput.txIndex].amount;
      }
      if (data != null && owner != null) {
        final sighash = data.sigHashType?.sighash;
        if (sighash != null && sighash != btc.BitcoinOpCodeConst.sighashAll) {
          throw const TransactionFailure.coded(
            AppErrorCode.bitcoinPsbtSighashUnsupported,
          );
        }
        if (amount == null) {
          throw TransactionFailure.coded(AppErrorCode.bitcoinPsbtMalformed, {
            'detail': 'input $index: amount unknown',
          });
        }
      }
      inputs.add(
        BitcoinPsbtInput(
          index: index,
          txid: txInput.txId,
          vout: txInput.txIndex,
          owner: owner,
          address: data == null ? null : _address(data.scriptPubKey, network),
          amount: amount,
        ),
      );
    }
    if (!inputs.any((input) => input.ours)) {
      throw const TransactionFailure.coded(
        AppErrorCode.bitcoinPsbtNothingToSign,
      );
    }
    final outputs = [
      for (var index = 0; index < txOutputs.length; index++)
        BitcoinPsbtOutput(
          amount: txOutputs[index].amount,
          owner: ownerOf(
            txOutputs[index].scriptPubKey,
            _outputRecords(builder, index),
            'output $index',
          ),
          address: _address(txOutputs[index].scriptPubKey, network),
        ),
    ];
    return BitcoinPsbtReview._(
      chain: chain,
      fallbackChange: fallbackChange,
      inputs: List.unmodifiable(inputs),
      outputs: List.unmodifiable(outputs),
      signalsReplacement: txInputs.any(
        (input) =>
            IntUtils.fromBytes(input.sequence, byteOrder: Endian.little) <
            0xfffffffe,
      ),
      builder: builder,
    );
  }

  static List<_Derivation> _outputRecords(btc.PsbtBuilder builder, int index) {
    final List<btc.PsbtOutputBip32DerivationPath>? records;
    try {
      records = builder.psbtOutput(index).bip32derivationPath;
    } on Object {
      // Says nothing of where it goes: not change the wallet can name.
      return const [];
    }
    return [
      for (final record
          in records ?? const <btc.PsbtOutputBip32DerivationPath>[])
        _Derivation.of(record.fingerprint, record.indexes, record.publicKey),
    ];
  }

  static const _hardened = 0x80000000;

  /// The wallet's address that BIP-32 derivation records
  /// (`PSBT_IN_BIP32_DERIVATION`, `PSBT_OUT_BIP32_DERIVATION`) name for
  /// [address]: the master fingerprint of one of [accounts], its path, then
  /// `change/index`. The key is derived from the account key, never taken
  /// from the record, and the address must be the one it makes. A record
  /// that names the wallet's path with another key is refused: whoever
  /// wrote it is wrong about the wallet.
  static BitcoinOwnedAddress? _derivedOwner(
    List<_Derivation> records,
    List<BitcoinAccountKey> accounts,
    String address,
    String where,
  ) {
    BitcoinOwnedAddress? found;
    for (final record in records) {
      final path = record.path;
      if (path.length != 5) continue;
      for (final account in accounts) {
        if (account.masterFingerprint != record.fingerprint ||
            path[0] != _hardened + account.purpose.number ||
            path[1] != _hardened + account.chain.coinType ||
            path[2] != _hardened ||
            path[3] > 1 ||
            path[4] >= _hardened) {
          continue;
        }
        final owned = account.owned(change: path[3] == 1, index: path[4]);
        if (owned.publicKeyHex != record.publicKeyHex) {
          throw TransactionFailure.coded(AppErrorCode.bitcoinPsbtMalformed, {
            'detail':
                '$where: BIP-32 derivation ${owned.path} names another key',
          });
        }
        if (owned.address == address) found ??= owned;
      }
    }
    return found;
  }

  static String? _address(btc.Script script, btc.BitcoinNetwork network) {
    try {
      return btc.BitcoinScriptUtils.generateAddressFromScriptPubKey(
        script,
      ).toAddress(network);
    } on Object {
      return null;
    }
  }

  /// Signs the wallet's inputs of [review] with [signer], each with its
  /// address's key, and returns the PSBT, base64, with their partial
  /// signatures. [review] is not changed.
  static Future<String> sign(
    BitcoinPsbtReview review,
    BitcoinInputSigner signer, {
    Set<int>? only,
  }) async {
    final builder = review._builder.clone();
    for (final input in review.inputs) {
      final owner = input.owner;
      if (owner == null || (only != null && !only.contains(input.index))) {
        continue;
      }
      final psbtSigner = _DigestSigner(
        btc.ECPublic.fromHex(owner.publicKeyHex),
        (digest, sighash) => signer(owner, digest, sighash),
      );
      await builder.signInputAsync(
        index: input.index,
        signer: (_) async => btc.PsbtSignerResponse(signers: [psbtSigner]),
      );
    }
    return StringUtils.decode(
      builder.toBytes(),
      encoding: StringEncoding.base64,
    );
  }

  /// Finalises a fully signed PSBT and returns the raw transaction, hex,
  /// with its txid and virtual size.
  static ({String rawHex, String txid, int vsize}) finalize(String base64) {
    try {
      final builder = btc.PsbtBuilder.fromBase64<btc.PsbtBuilder>(base64);
      final tx = builder.finalizeAll();
      // BIP141 weight: the stripped size counts four times, the segwit
      // marker, flag and witnesses once. `getVSize` leaves out the marker
      // and flag, one vbyte short of embit and Bitcoin Core.
      final weight = tx.toBytes(allowWitness: false).length * 3 + tx.getSize();
      return (
        rawHex: tx.serialize(),
        txid: tx.txId(),
        vsize: (weight + 3) ~/ 4,
      );
    } on Object catch (failure) {
      throw TransactionFailure.coded(AppErrorCode.bitcoinPsbtMalformed, {
        'detail': '$failure',
      });
    }
  }
}

/// Adapts the wallet's signer for one input — the phone's key or a card —
/// to `bitcoin_base`'s PSBT signer.
class _DigestSigner
    implements
        btc.PsbtBtcSigner<btc.SignInputResponse, btc.PsbtSigningInputDigest> {
  _DigestSigner(this.signerPublicKey, this._sign);

  @override
  final btc.ECPublic signerPublicKey;
  final Future<String> Function(List<int> digest, int sighash) _sign;

  @override
  btc.SignInputResponse btcSignInput(btc.PsbtSigningInputDigest digest) =>
      throw UnsupportedError('The wallet signs asynchronously.');

  @override
  Future<btc.SignInputResponse> btcSignInputAsync(
    btc.PsbtSigningInputDigest digest,
  ) async {
    if (digest.isTaproot) {
      throw const TransactionFailure.coded(
        AppErrorCode.bitcoinPsbtSighashUnsupported,
      );
    }
    final signature = await _sign(digest.digest, digest.sighash);
    return btc.SignInputResponse(
      signature: BytesUtils.fromHexString(signature),
      signerPublicKey: signerPublicKey,
    );
  }
}

/// A BIP-32 derivation record of a PSBT input or output: the master
/// fingerprint (big-endian), the path's indexes and the key.
final class _Derivation {
  _Derivation.of(
    List<int> fingerprint,
    List<Bip32KeyIndex> indexes,
    List<int> publicKey,
  ) : fingerprint = IntUtils.fromBytes(fingerprint),
      path = [for (final index in indexes) index.index],
      publicKeyHex = BytesUtils.toHexString(publicKey);

  final int fingerprint;
  final List<int> path;
  final String publicKeyHex;
}
