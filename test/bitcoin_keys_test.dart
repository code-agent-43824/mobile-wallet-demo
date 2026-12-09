import 'dart:typed_data';

import 'package:bip32/bip32.dart' as bip32;
import 'package:bip39/bip39.dart' as bip39;
import 'package:convert/convert.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mobile_wallet_demo/src/auth/external_digest_signer.dart';
import 'package:mobile_wallet_demo/src/bitcoin/bitcoin_explorer_client.dart';
import 'package:mobile_wallet_demo/src/bitcoin/bitcoin_hd.dart';
import 'package:mobile_wallet_demo/src/bitcoin/bitcoin_key_access.dart';
import 'package:mobile_wallet_demo/src/bitcoin/bitcoin_local_data.dart';
import 'package:mobile_wallet_demo/src/bitcoin/bitcoin_network.dart';
import 'package:mobile_wallet_demo/src/bitcoin/bitcoin_transfer.dart';
import 'package:mobile_wallet_demo/src/errors/app_error.dart';
import 'package:mobile_wallet_demo/src/key_storage/bitcoin_key_store.dart';
import 'package:mobile_wallet_demo/src/key_storage/custody_backend.dart';
import 'package:mobile_wallet_demo/src/key_storage/key_storage_backend.dart';
import 'package:mobile_wallet_demo/src/key_storage/secure_key_value_store.dart';
import 'package:pointycastle/export.dart'
    show
        ECCurve_secp256k1,
        ECDSASigner,
        ECPublicKey,
        ECSignature,
        PublicKeyParameter;
import 'package:web3dart/web3dart.dart';

const _mnemonic =
    'abandon abandon abandon abandon abandon abandon abandon abandon abandon '
    'abandon abandon about';

/// The Ethereum key of [_mnemonic], m/44'/60'/0'/0/0 — the key Bitcoin uses
/// (owner decisions, docs/JOURNAL.md 2026-12-08).
final Uint8List _ethKey = _root.derivePath("m/44'/60'/0'/0/0").privateKey!;

final bip32.BIP32 _root = bip32.BIP32.fromSeed(bip39.mnemonicToSeed(_mnemonic));

/// Its well-known Ethereum address.
const _ethAddress = '0x9858EfFD232B4033E47d90003D41EC34EcaEda94';

/// Cross-checked with embit (docs/JOURNAL.md 2026-12-08).
const _publicKey =
    '0237b0bb7a8288d38ed49a524b5dc98cff3eb5ca824c9f9dc0dfdb3d9cd600f299';

final _secp256k1Order = BigInt.parse(
  'fffffffffffffffffffffffffffffffebaaedce6af48a03bbfd25e8cd0364141',
  radix: 16,
);

/// A card holding the master key of [_mnemonic]: it signs with the key it
/// derives at the path asked, [account]'s path for [signDigest]. With
/// [highS] it returns the other, high-s form of each signature, as a card
/// may.
class _FakeCardSession implements CustodySigningSession {
  _FakeCardSession({this.highS = false});

  final bool highS;
  final List<String> paths = <String>[];
  int get signatures => paths.length;

  @override
  WalletAccountDescriptor get account => const WalletAccountDescriptor(
    backendId: 'rutoken_nfc',
    address: _ethAddress,
    derivationPath: "m/44'/60'/0'/0/0",
  );

  @override
  Future<RawEcdsaSignature> signDigest(Uint8List digest) =>
      signDigestAt(account.derivationPath, digest);

  @override
  Future<RawEcdsaSignature> signDigestAt(String path, Uint8List digest) async {
    paths.add(path);
    final signature = sign(digest, _root.derivePath(path).privateKey!);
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

  test('the phone keeps BIP-84 and BIP-44 accounts on both networks', () async {
    final accounts = await PhoneBitcoinAccess(material).accountKeys();
    String first(BitcoinPurpose purpose, BitcoinChain chain) => accounts
        .singleWhere((a) => a.purpose == purpose && a.chain == chain)
        .address(index: 0);
    // Cross-checked with embit; the Mainnet BIP-84 address is the BIP-84
    // test vector.
    expect(accounts, hasLength(4));
    expect(
      first(BitcoinPurpose.bip84, BitcoinChain.mainnet),
      'bc1qcr8te4kr609gcawutmrza0j4xv80jy8z306fyu',
    );
    expect(
      first(BitcoinPurpose.bip84, BitcoinChain.testnet4),
      'tb1q6rz28mcfaxtmd6v789l9rrlrusdprr9pqcpvkl',
    );
    expect(
      first(BitcoinPurpose.bip44, BitcoinChain.mainnet),
      '1LqBGSKuX5yYUonjxT5qGfpUsXKYYWeabA',
    );
    expect(
      first(BitcoinPurpose.bip44, BitcoinChain.testnet4),
      'mkpZhYtJu2r87Js3pDiWJDmPte2NRZ8bJV',
    );
    expect(
      accounts
          .singleWhere(
            (a) =>
                a.purpose == BitcoinPurpose.bip84 &&
                a.chain == BitcoinChain.testnet4,
          )
          .address(change: true, index: 0),
      'tb1q9u62588spffmq4dzjxsr5l297znf3z6j5p2688',
    );
  });

  test('a card signs each input with its own key, low-s', () async {
    final accounts = BitcoinAccountKey.allFromRoot(_root);
    final owners = <BitcoinOwnedAddress>[
      accounts.first.owned(index: 3),
      accounts.first.owned(change: true, index: 1),
      accounts
          .singleWhere(
            (a) =>
                a.purpose == BitcoinPurpose.bip44 &&
                a.chain == BitcoinChain.testnet4,
          )
          .owned(index: 0),
    ];
    final digest = List<int>.generate(32, (i) => 255 - i);
    final phone = PhoneBitcoinAccess(material).inputSigner();
    for (final highS in [false, true]) {
      final session = _FakeCardSession(highS: highS);
      final card = CardBitcoinAccess(session, accounts: accounts);
      expect(await card.accountKeys(), same(accounts));
      for (final owner in owners) {
        // The phone grinds for a short R and the card cannot, so the two
        // may differ; each must be the owner's low-s signature.
        for (final signature in [
          await card.inputSigner()(owner, digest, 1),
          await phone(owner, digest, 1),
        ]) {
          expect(
            _isLowSSignatureBy(owner, digest, signature),
            isTrue,
            reason: '${owner.path}, highS: $highS',
          );
        }
      }
      expect(session.paths, [for (final owner in owners) owner.path]);
    }
  });

  test("a signature by another key than the owner's is refused", () async {
    final accounts = BitcoinAccountKey.allFromRoot(_root);
    final owner = accounts.first.owned(index: 0);
    // The key of index 1 filed under the path of index 0.
    final forged = BitcoinOwnedAddress(
      chain: owner.chain,
      publicKeyHex: accounts.first.owned(index: 1).publicKeyHex,
      path: owner.path,
    );
    final digest = List<int>.filled(32, 7);
    await expectLater(
      CardBitcoinAccess(_FakeCardSession()).inputSigner()(forged, digest, 1),
      throwsA(isA<ExternalSignatureFailure>()),
    );
    await expectLater(
      PhoneBitcoinAccess(material).inputSigner()(forged, digest, 1),
      throwsA(isA<ExternalSignatureFailure>()),
    );
  });

  test('a card written without the phrase has no Bitcoin keys', () async {
    await expectLater(
      CardBitcoinAccess(_FakeCardSession()).accountKeys(),
      throwsA(
        isA<VaultFailure>().having(
          (e) => e.errorCode,
          'errorCode',
          AppErrorCode.bitcoinCardNeedsPhrase,
        ),
      ),
    );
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

/// Whether [signature], DER with a SIGHASH_ALL byte, is a low-s signature of
/// [digest] by [owner]'s key.
bool _isLowSSignatureBy(
  BitcoinOwnedAddress owner,
  List<int> digest,
  String signature,
) {
  final der = hex.decode(signature);
  if (der.last != 1) return false;
  BigInt integer(int at) => BigInt.parse(
    hex.encode(der.sublist(at + 2, at + 2 + der[at + 1])),
    radix: 16,
  );
  final r = integer(2);
  final s = integer(4 + der[3]);
  if (s > _secp256k1Order >> 1) return false;
  final curve = ECCurve_secp256k1();
  final key = ECPublicKey(
    curve.curve.decodePoint(hex.decode(owner.publicKeyHex)),
    curve,
  );
  return (ECDSASigner()..init(false, PublicKeyParameter<ECPublicKey>(key)))
      .verifySignature(Uint8List.fromList(digest), ECSignature(r, s));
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
  Future<RawEcdsaSignature> signDigestAt(String path, Uint8List digest) =>
      _inner.signDigestAt(path, digest);

  @override
  Future<void> close() async {}
}
