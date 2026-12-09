import 'dart:typed_data';

import 'package:bip32/bip32.dart' as bip32;
import 'package:bip39/bip39.dart' as bip39;
import 'package:convert/convert.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mobile_wallet_demo/src/bitcoin/bitcoin_explorer_client.dart';
import 'package:mobile_wallet_demo/src/bitcoin/bitcoin_key_access.dart';
import 'package:mobile_wallet_demo/src/bitcoin/bitcoin_local_data.dart';
import 'package:mobile_wallet_demo/src/bitcoin/bitcoin_network.dart';
import 'package:mobile_wallet_demo/src/bitcoin/bitcoin_transfer.dart';
import 'package:mobile_wallet_demo/src/key_storage/bitcoin_key_store.dart';
import 'package:mobile_wallet_demo/src/key_storage/custody_backend.dart';
import 'package:mobile_wallet_demo/src/key_storage/key_storage_backend.dart';
import 'package:mobile_wallet_demo/src/key_storage/secure_key_value_store.dart';
import 'package:web3dart/web3dart.dart';

const _mnemonic =
    'abandon abandon abandon abandon abandon abandon abandon abandon abandon '
    'abandon abandon about';

/// The Ethereum key of [_mnemonic], m/44'/60'/0'/0/0 — the key Bitcoin uses
/// (owner decisions, docs/JOURNAL.md 2026-12-08).
final Uint8List _ethKey = bip32.BIP32
    .fromSeed(bip39.mnemonicToSeed(_mnemonic))
    .derivePath("m/44'/60'/0'/0/0")
    .privateKey!;

/// Its well-known Ethereum address.
const _ethAddress = '0x9858EfFD232B4033E47d90003D41EC34EcaEda94';

/// Cross-checked with embit (docs/JOURNAL.md 2026-12-08).
const _publicKey =
    '0237b0bb7a8288d38ed49a524b5dc98cff3eb5ca824c9f9dc0dfdb3d9cd600f299';

final _secp256k1Order = BigInt.parse(
  'fffffffffffffffffffffffffffffffebaaedce6af48a03bbfd25e8cd0364141',
  radix: 16,
);

/// A card holding [_ethKey]. With [highS] it returns the other, high-s form
/// of each signature, as a card may.
class _FakeCardSession implements CustodySigningSession {
  _FakeCardSession({this.highS = false});

  final bool highS;
  int signatures = 0;

  @override
  WalletAccountDescriptor get account => const WalletAccountDescriptor(
    backendId: 'rutoken_nfc',
    address: _ethAddress,
    derivationPath: "m/44'/60'/0'/0/0",
  );

  @override
  Future<RawEcdsaSignature> signDigest(Uint8List digest) async {
    signatures++;
    final signature = sign(digest, _ethKey);
    final s = highS ? _secp256k1Order - signature.s : signature.s;
    return RawEcdsaSignature(r: _bytes(signature.r), s: _bytes(s));
  }

  @override
  Future<void> close() async {}

  static Uint8List _bytes(BigInt value) =>
      Uint8List.fromList(hex.decode(value.toRadixString(16).padLeft(64, '0')));
}

void main() {
  final material = WalletMaterial(
    address: _ethAddress,
    mnemonic: _mnemonic,
    privateKeyHex: hex.encode(_ethKey),
  );

  test('the phone uses its Ethereum key on every network', () async {
    expect(
      EthPrivateKey(_ethKey).address.with0x.toLowerCase(),
      _ethAddress.toLowerCase(),
    );
    final publicKey = await PhoneBitcoinAccess(material).publicKey();
    expect(publicKey, _publicKey);
    expect(
      BitcoinAccount(
        chain: BitcoinChain.testnet4,
        publicKeyHex: publicKey,
      ).address,
      'tb1qgsvdpdxec8hsu57lhxg5xem7refr233zqds492',
    );
    expect(
      BitcoinAccount(
        chain: BitcoinChain.mainnet,
        publicKeyHex: publicKey,
      ).address,
      'bc1qgsvdpdxec8hsu57lhxg5xem7refr233z2ttx7e',
    );
  });

  test('a card reveals the same key from one signature', () async {
    final session = _FakeCardSession();
    expect(await CardBitcoinAccess(session).publicKey(), _publicKey);
    expect(session.signatures, 1);
  });

  test(
    'a card signs like the phone, low-s even when it returns high-s',
    () async {
      final digest = List<int>.generate(32, (i) => i * 7);
      final phone = await PhoneBitcoinAccess(material).signer()(digest, 1);
      for (final highS in [false, true]) {
        final card = await CardBitcoinAccess(
          _FakeCardSession(highS: highS),
        ).signer()(digest, 1);
        // RFC 6979 on both sides: the same DER signature and sighash byte.
        expect(card, phone, reason: 'highS: $highS');
      }
    },
  );

  test('a card that signs with another key is refused', () async {
    final other = _FakeCardSession();
    final wrong = CardBitcoinAccess(_WrongAddressSession(other));
    await expectLater(wrong.publicKey(), throwsA(anything));
  });

  test('keys are filed by wallet and forgotten with what was kept', () async {
    final store = InMemorySecureKeyValueStore();
    final keys = BitcoinKeyStore(store: store);
    expect(await keys.read(walletAddress: _ethAddress), isNull);

    final accounts = await keys.remember(
      walletAddress: _ethAddress,
      publicKeyHex: _publicKey,
    );
    final account = accounts[BitcoinChain.testnet4]!;
    expect(
      (await keys.read(
        walletAddress: _ethAddress.toLowerCase(),
      ))![BitcoinChain.testnet4]!.address,
      account.address,
    );
    expect(
      await store.read(BitcoinKeyStore.storageKey),
      isNot(contains(hex.encode(_ethKey))),
    );

    final local = BitcoinLocalData(store);
    await local.saveState(
      account,
      BitcoinAddressState(
        confirmed: BigInt.one,
        pending: BigInt.zero,
        utxos: const [],
        activity: const [],
        source: 'mempool.space',
      ),
    );
    expect((await local.cachedState(account))!.fromCache, isTrue);

    // A waiting send keeps its plan; one the wallet cannot rebuild (a PSBT
    // with several payees) only its txid. A planned record is laid out as
    // before, so a send saved by an earlier version stays replaceable.
    final plan = BitcoinTransferPlan(
      chain: account.chain,
      changeAddress: account.owned,
      recipient: account.address,
      amount: BigInt.from(1000),
      fee: BigInt.from(200),
      change: BigInt.from(500),
      feeRate: 1.5,
      inputs: account.coins([
        BitcoinUtxo(
          txid: 'a' * 64,
          vout: 1,
          value: BigInt.from(1700),
          confirmed: true,
        ),
      ]),
    );
    await local.savePending(
      BitcoinPendingSend.planned(txid: 'b' * 64, plan: plan, account: account),
    );
    final planned = (await local.pending(account))!;
    expect(planned.txid, 'b' * 64);
    expect(planned.account, same(account));
    expect(planned.plan!.change, BigInt.from(500));
    expect(planned.plan!.inputs.single.value, BigInt.from(1700));
    await local.savePending(
      BitcoinPendingSend(txid: 'c' * 64, account: account),
    );
    final tracked = (await local.pending(account))!;
    expect(tracked.txid, 'c' * 64);
    expect(tracked.plan, isNull);

    await keys.forget(walletAddress: _ethAddress);
    expect(await keys.read(walletAddress: _ethAddress), isNull);
    expect(await local.cachedState(account), isNull);
  });
}

/// A session whose card answers for another address than its key's.
class _WrongAddressSession implements CustodySigningSession {
  _WrongAddressSession(this._inner);

  final _FakeCardSession _inner;

  @override
  WalletAccountDescriptor get account => const WalletAccountDescriptor(
    backendId: 'rutoken_nfc',
    address: '0x0000000000000000000000000000000000000001',
    derivationPath: "m/44'/60'/0'/0/0",
  );

  @override
  Future<RawEcdsaSignature> signDigest(Uint8List digest) =>
      _inner.signDigest(digest);

  @override
  Future<void> close() async {}
}
