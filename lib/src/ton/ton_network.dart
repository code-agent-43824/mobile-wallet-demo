import 'package:ton_dart/ton_dart.dart';

enum TonNetwork {
  testnet(TonChainId.testnet, 'testnet.toncenter.com', 'testnet.tonapi.io'),
  mainnet(TonChainId.mainnet, 'toncenter.com', 'tonapi.io');

  const TonNetwork(this.chainId, this.tonCenterHost, this.tonApiHost);

  final TonChainId chainId;
  final String tonCenterHost;
  final String tonApiHost;

  bool get isTestnet => this == testnet;

  String get globalId => chainId.id.toString();

  String get caipId => 'ton:$globalId';

  bool accepts(TonAddress address) =>
      !address.isFriendly || address.isTestOnly == isTestnet;

  String friendly(TonAddress address) =>
      address.toFriendly(testOnly: isTestnet).address;
}

TonAddress? parseTonAddress(Object? value) {
  if (value is! String || value.isEmpty || value.length > 70) return null;
  try {
    return TonAddress(value);
  } catch (_) {
    return null;
  }
}

String rawTonAddress(TonAddress address) => TonAddress.fromBytes(
  hash: address.hash,
  config: TonAddressConfing.raw(address.workchain),
).address;
