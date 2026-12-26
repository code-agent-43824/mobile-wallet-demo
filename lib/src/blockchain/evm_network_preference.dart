import '../key_storage/secure_key_value_store.dart';
import 'network_config.dart';

/// Stores the app's Ethereum network choice independently of wallet key
/// material, as `TonNetworkPreference` does for TON.
final class EvmNetworkPreference {
  EvmNetworkPreference(this._store);

  static const storageKey = 'settings.ethereum.network';
  static const defaultNetwork = EvmNetwork.ethereumMainnet;

  final SecureKeyValueStore _store;
  Future<void> _pendingWrite = Future<void>.value();

  Future<EvmNetwork> read() async {
    final stored = await _store.read(storageKey);
    return EvmNetwork.values.firstWhere(
      (network) => network.name == stored,
      orElse: () => defaultNetwork,
    );
  }

  /// Choices are written in the order they were made.
  Future<void> save(EvmNetwork network) {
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
