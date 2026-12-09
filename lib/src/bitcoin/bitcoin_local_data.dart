import 'dart:convert';

import '../key_storage/secure_key_value_store.dart';
import 'bitcoin_explorer_client.dart';
import 'bitcoin_network.dart';
import 'bitcoin_psbt.dart';
import 'bitcoin_transfer.dart';

/// A send that waits for a block: tracked across restarts, and the plan a
/// replacement starts from.
class BitcoinPendingSend {
  const BitcoinPendingSend({
    required this.txid,
    required this.account,
    this.plan,
  });

  /// The wallet's own send, which it can always replace.
  BitcoinPendingSend.planned({
    required this.txid,
    required BitcoinTransferPlan this.plan,
    required this.account,
  });

  final String txid;
  final BitcoinAccount account;

  /// Null for a PSBT the wallet signed but cannot rebuild
  /// ([BitcoinPsbtReview.replaceablePlan]): tracked, never replaced.
  final BitcoinTransferPlan? plan;
}

/// What the Bitcoin page keeps for one address between visits: the last
/// explorer answer, shown with a mark while every explorer is down, and the
/// send awaiting confirmation. Public data only; [forget] drops it all with
/// the wallet.
final class BitcoinLocalData {
  BitcoinLocalData(this._store);

  final SecureKeyValueStore _store;

  static String _stateKey(BitcoinAccount account) =>
      'wallet.bitcoin.state.v1.${account.chain.name}.${account.address}';

  static String _pendingKey(BitcoinAccount account) =>
      'wallet.bitcoin.pending.v1.${account.chain.name}.${account.address}';

  Future<void> saveState(BitcoinAccount account, BitcoinAddressState state) =>
      _store.write(
        _stateKey(account),
        jsonEncode(<String, Object?>{
          'confirmed': '${state.confirmed}',
          'pending': '${state.pending}',
          'utxos': [
            for (final utxo in state.utxos)
              {
                'txid': utxo.txid,
                'vout': utxo.vout,
                'value': '${utxo.value}',
                'confirmed': utxo.confirmed,
              },
          ],
          'activity': [
            for (final entry in state.activity)
              {
                'txid': entry.txid,
                'amount': '${entry.amount}',
                'confirmed': entry.confirmed,
                'time': entry.time?.toIso8601String(),
              },
          ],
          'source': state.source,
        }),
      );

  Future<BitcoinAddressState?> cachedState(BitcoinAccount account) async {
    final raw = await _store.read(_stateKey(account));
    if (raw == null) return null;
    try {
      final data = jsonDecode(raw) as Map<String, dynamic>;
      return BitcoinAddressState(
        confirmed: BigInt.parse(data['confirmed'] as String),
        pending: BigInt.parse(data['pending'] as String),
        utxos: [
          for (final utxo in data['utxos'] as List<dynamic>)
            _utxo(utxo as Map<String, dynamic>),
        ],
        activity: [
          for (final entry in data['activity'] as List<dynamic>)
            BitcoinActivity(
              txid: (entry as Map<String, dynamic>)['txid'] as String,
              amount: BigInt.parse(entry['amount'] as String),
              confirmed: entry['confirmed'] as bool,
              time: entry['time'] == null
                  ? null
                  : DateTime.parse(entry['time'] as String),
            ),
        ],
        source: data['source'] as String,
        fromCache: true,
      );
    } on Object {
      return null;
    }
  }

  /// Without a plan only the txid is kept; a record with a plan reads as
  /// before, so a send saved by an earlier version stays replaceable.
  Future<void> savePending(BitcoinPendingSend send) {
    final plan = send.plan;
    return _store.write(
      _pendingKey(send.account),
      jsonEncode(<String, Object>{
        'txid': send.txid,
        if (plan != null) ...{
          'recipient': plan.recipient,
          'amount': '${plan.amount}',
          'fee': '${plan.fee}',
          'change': '${plan.change}',
          'feeRate': plan.feeRate,
          'inputs': [
            for (final coin in plan.inputs)
              {'txid': coin.txid, 'vout': coin.vout, 'value': '${coin.value}'},
          ],
        },
      }),
    );
  }

  Future<BitcoinPendingSend?> pending(BitcoinAccount account) async {
    final raw = await _store.read(_pendingKey(account));
    if (raw == null) return null;
    try {
      final data = jsonDecode(raw) as Map<String, dynamic>;
      return BitcoinPendingSend(
        txid: data['txid'] as String,
        account: account,
        plan: data['recipient'] == null
            ? null
            : BitcoinTransferPlan(
                chain: account.chain,
                changeAddress: account.owned,
                recipient: data['recipient'] as String,
                amount: BigInt.parse(data['amount'] as String),
                fee: BigInt.parse(data['fee'] as String),
                change: BigInt.parse(data['change'] as String),
                feeRate: (data['feeRate'] as num).toDouble(),
                inputs: account.coins([
                  for (final coin in data['inputs'] as List<dynamic>)
                    _utxo({...coin as Map<String, dynamic>, 'confirmed': true}),
                ]),
              ),
      );
    } on Object {
      return null;
    }
  }

  Future<void> clearPending(BitcoinAccount account) =>
      _store.delete(_pendingKey(account));

  /// Drops everything kept for these accounts, for a deleted wallet.
  Future<void> forget(Iterable<BitcoinAccount> accounts) async {
    for (final account in accounts) {
      await _store.delete(_stateKey(account));
      await _store.delete(_pendingKey(account));
    }
  }

  static BitcoinUtxo _utxo(Map<String, dynamic> data) => BitcoinUtxo(
    txid: data['txid'] as String,
    vout: data['vout'] as int,
    value: BigInt.parse(data['value'] as String),
    confirmed: data['confirmed'] as bool,
  );
}
