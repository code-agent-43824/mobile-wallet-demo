import 'dart:convert';

import '../key_storage/secure_key_value_store.dart';
import 'bitcoin_explorer_client.dart';
import 'bitcoin_hd.dart';
import 'bitcoin_network.dart';
import 'bitcoin_psbt.dart';
import 'bitcoin_transfer.dart';
import 'bitcoin_wallet_reader.dart';

/// A send that waits for a block: tracked across restarts, and the plan a
/// replacement starts from.
class BitcoinPendingSend {
  const BitcoinPendingSend({
    required this.txid,
    required this.chain,
    this.plan,
  });

  /// The wallet's own send, which it can always replace.
  BitcoinPendingSend.planned({
    required this.txid,
    required BitcoinTransferPlan this.plan,
  }) : chain = plan.chain;

  final String txid;
  final BitcoinChain chain;

  /// Null for a PSBT the wallet signed but cannot rebuild
  /// ([BitcoinPsbtReview.replaceablePlan]): tracked, never replaced.
  final BitcoinTransferPlan? plan;
}

/// What the Bitcoin page keeps for one wallet on one network between
/// visits, by [BitcoinWalletKeys.id]: the last read, shown with a mark
/// while every explorer is down, and the send awaiting confirmation. Public
/// data only; [forget] drops it all with the wallet.
final class BitcoinLocalData {
  BitcoinLocalData(this._store);

  final SecureKeyValueStore _store;

  static String _stateKey(String id) => 'wallet.bitcoin.state.v2.$id';

  static String _pendingKey(String id) => 'wallet.bitcoin.pending.v2.$id';

  Future<void> saveState(String id, BitcoinWalletState state) => _store.write(
    _stateKey(id),
    jsonEncode(<String, Object?>{
      'chain': state.chain.name,
      'addresses': [
        for (final address in state.addresses)
          {
            'owned': address.owned.toJson(),
            'change': address.change,
            'index': address.index,
            'state': _addressState(address.state),
          },
      ],
      'receive': state.receive.toJson(),
      'changeAddress': state.change.toJson(),
      'activity': [for (final entry in state.activity) _activity(entry)],
      'source': state.source,
      'olderAfter': state.olderAfter,
    }),
  );

  Future<BitcoinWalletState?> cachedState(String id) async {
    final raw = await _store.read(_stateKey(id));
    if (raw == null) return null;
    try {
      final data = jsonDecode(raw) as Map<String, dynamic>;
      final chain = BitcoinChain.values.byName(data['chain'] as String);
      BitcoinOwnedAddress owned(Object? json) =>
          BitcoinOwnedAddress.fromJson(chain, json as Map<String, dynamic>);
      return BitcoinWalletState(
        chain: chain,
        addresses: [
          for (final address in data['addresses'] as List<dynamic>)
            BitcoinOwnedAddressState(
              owned: owned((address as Map<String, dynamic>)['owned']),
              change: address['change'] as bool,
              index: address['index'] as int,
              state: _readAddressState(
                address['state'] as Map<String, dynamic>,
              ),
            ),
        ],
        receive: owned(data['receive']),
        change: owned(data['changeAddress']),
        activity: [
          for (final entry in data['activity'] as List<dynamic>)
            _readActivity(entry as Map<String, dynamic>),
        ],
        source: data['source'] as String,
        olderAfter: (data['olderAfter'] as Map<String, dynamic>)
            .cast<String, String>(),
        fromCache: true,
      );
    } on Object {
      return null;
    }
  }

  /// Without a plan only the txid is kept.
  Future<void> savePending(String id, BitcoinPendingSend send) {
    final plan = send.plan;
    return _store.write(
      _pendingKey(id),
      jsonEncode(<String, Object>{
        'txid': send.txid,
        'chain': send.chain.name,
        if (plan != null) ...{
          'recipient': plan.recipient,
          'amount': '${plan.amount}',
          'fee': '${plan.fee}',
          'change': '${plan.change}',
          'changeAddress': plan.changeAddress.toJson(),
          'feeRate': plan.feeRate,
          'inputs': [
            for (final coin in plan.inputs)
              {
                'txid': coin.txid,
                'vout': coin.vout,
                'value': '${coin.value}',
                'owner': coin.owner.toJson(),
              },
          ],
        },
      }),
    );
  }

  Future<BitcoinPendingSend?> pending(String id) async {
    final raw = await _store.read(_pendingKey(id));
    if (raw == null) return null;
    try {
      final data = jsonDecode(raw) as Map<String, dynamic>;
      final chain = BitcoinChain.values.byName(data['chain'] as String);
      BitcoinOwnedAddress owned(Object? json) =>
          BitcoinOwnedAddress.fromJson(chain, json as Map<String, dynamic>);
      return BitcoinPendingSend(
        txid: data['txid'] as String,
        chain: chain,
        plan: data['recipient'] == null
            ? null
            : BitcoinTransferPlan(
                chain: chain,
                changeAddress: owned(data['changeAddress']),
                recipient: data['recipient'] as String,
                amount: BigInt.parse(data['amount'] as String),
                fee: BigInt.parse(data['fee'] as String),
                change: BigInt.parse(data['change'] as String),
                feeRate: (data['feeRate'] as num).toDouble(),
                inputs: [
                  for (final coin in data['inputs'] as List<dynamic>)
                    BitcoinCoin(
                      _readUtxo({
                        ...coin as Map<String, dynamic>,
                        'confirmed': true,
                      }),
                      owned(coin['owner']),
                    ),
                ],
              ),
      );
    } on Object {
      return null;
    }
  }

  Future<void> clearPending(String id) => _store.delete(_pendingKey(id));

  /// Drops everything kept under these ids, for a deleted wallet.
  Future<void> forget(Iterable<String> ids) async {
    for (final id in ids) {
      await _store.delete(_stateKey(id));
      await _store.delete(_pendingKey(id));
    }
  }

  static Map<String, Object?> _addressState(BitcoinAddressState state) => {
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
    'activity': [for (final entry in state.activity) _activity(entry)],
    'source': state.source,
  };

  static BitcoinAddressState _readAddressState(Map<String, dynamic> data) =>
      BitcoinAddressState(
        confirmed: BigInt.parse(data['confirmed'] as String),
        pending: BigInt.parse(data['pending'] as String),
        utxos: [
          for (final utxo in data['utxos'] as List<dynamic>)
            _readUtxo(utxo as Map<String, dynamic>),
        ],
        activity: [
          for (final entry in data['activity'] as List<dynamic>)
            _readActivity(entry as Map<String, dynamic>),
        ],
        source: data['source'] as String,
        fromCache: true,
      );

  static Map<String, Object?> _activity(BitcoinActivity entry) => {
    'txid': entry.txid,
    'amount': '${entry.amount}',
    'confirmed': entry.confirmed,
    'time': entry.time?.toIso8601String(),
  };

  static BitcoinActivity _readActivity(Map<String, dynamic> entry) =>
      BitcoinActivity(
        txid: entry['txid'] as String,
        amount: BigInt.parse(entry['amount'] as String),
        confirmed: entry['confirmed'] as bool,
        time: entry['time'] == null
            ? null
            : DateTime.parse(entry['time'] as String),
      );

  static BitcoinUtxo _readUtxo(Map<String, dynamic> data) => BitcoinUtxo(
    txid: data['txid'] as String,
    vout: data['vout'] as int,
    value: BigInt.parse(data['value'] as String),
    confirmed: data['confirmed'] as bool,
  );
}
