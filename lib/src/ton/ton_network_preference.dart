import '../key_storage/secure_key_value_store.dart';
import 'ton_network.dart';

/// Stores the app's TON network choice independently of wallet key material.
final class TonNetworkPreference {
  TonNetworkPreference(this._store);

  static const storageKey = 'settings.ton.network';
  static const defaultNetwork = TonNetwork.mainnet;

  final SecureKeyValueStore _store;
  Future<void> _pendingWrite = Future<void>.value();

  Future<TonNetwork> read() async {
    // The TON page can reopen while the previous page's choice is being saved.
    await _pendingWrite;
    final stored = await _store.read(storageKey);
    return stored == TonNetwork.testnet.name
        ? TonNetwork.testnet
        : defaultNetwork;
  }

  Future<void> save(TonNetwork network) {
    final write = _pendingWrite.then(
      (_) => _store.write(storageKey, network.name),
    );
    _pendingWrite = write.then<void>(
      (_) {},
      onError: (Object _, StackTrace _) {},
    );
    return write;
  }
}
