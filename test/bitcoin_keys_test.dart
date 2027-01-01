import 'dart:convert';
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
import 'package:mobile_wallet_demo/src/bitcoin/bitcoin_wallet_reader.dart';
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

  test('corrupt Bitcoin documents and entries are never overwritten', () async {
    final store = InMemorySecureKeyValueStore();
    final keyStore = BitcoinKeyStore(store: store);
    final keys = BitcoinWalletKeys(
      accounts: BitcoinAccountKey.allFromRoot(_root),
    );
    final address = _ethAddress.toLowerCase();
    for (final raw in [
      '{',
      '[]',
      'null',
      '{"$address": null}',
      '{"$address": {"accounts":[]}}',
    ]) {
      await store.write(BitcoinKeyStore.storageKey, raw);
      final corrupt = throwsA(
        isA<VaultFailure>().having(
          (e) => e.errorCode,
          'code',
          AppErrorCode.vaultCorrupt,
        ),
      );
      await expectLater(keyStore.read(walletAddress: address), corrupt);
      await expectLater(
        keyStore.remember(walletAddress: address, keys: keys),
        corrupt,
      );
      await expectLater(
        keyStore.rememberLegacyUse(
          walletAddress: address,
          scannedKeys: keys,
          chain: BitcoinChain.mainnet,
          used: false,
        ),
        corrupt,
      );
      expect(await store.read(BitcoinKeyStore.storageKey), raw);
    }
  });

  test('forgetting a wallet drops its damaged entry, and a document nobody '
      'can read only with the last wallet', () async {
    final store = InMemorySecureKeyValueStore();
    final keyStore = BitcoinKeyStore(store: store);
    final keys = BitcoinWalletKeys(
      accounts: BitcoinAccountKey.allFromRoot(_root),
    );
    final address = _ethAddress.toLowerCase();
    await keyStore.remember(walletAddress: '0xother', keys: keys);
    final other =
        jsonDecode((await store.read(BitcoinKeyStore.storageKey))!) as Map;
    for (final damaged in [
      null,
      <String, Object?>{'accounts': <Object?>[]},
    ]) {
      await store.write(
        BitcoinKeyStore.storageKey,
        jsonEncode({...other, address: damaged}),
      );
      await keyStore.forget(walletAddress: _ethAddress, lastWallet: false);
      expect(
        jsonDecode((await store.read(BitcoinKeyStore.storageKey))!),
        other,
      );
    }

    for (final raw in ['{', '[]', 'null']) {
      await store.write(BitcoinKeyStore.storageKey, raw);
      await keyStore.forget(walletAddress: _ethAddress, lastWallet: false);
      expect(await store.read(BitcoinKeyStore.storageKey), raw);

      await keyStore.forget(walletAddress: _ethAddress, lastWallet: true);
      await keyStore.remember(walletAddress: _ethAddress, keys: keys);
      expect(await keyStore.read(walletAddress: _ethAddress), isNotNull);
    }
  });

  test('simultaneous public updates preserve both wallets', () async {
    final store = InMemorySecureKeyValueStore();
    final keys = BitcoinWalletKeys(
      accounts: BitcoinAccountKey.allFromRoot(_root),
    );
    await Future.wait([
      for (final address in ['a', 'b'])
        BitcoinKeyStore(
          store: store,
        ).remember(walletAddress: address, keys: keys),
    ]);
    for (final address in ['a', 'b']) {
      expect(
        await BitcoinKeyStore(store: store).read(walletAddress: address),
        isNotNull,
      );
    }
  });

  test('keys are filed by wallet and forgotten with what was kept', () async {
    final store = InMemorySecureKeyValueStore();
    final keyStore = BitcoinKeyStore(store: store);
    expect(await keyStore.read(walletAddress: _ethAddress), isNull);

    await store.write('wallet.bitcoin.keys.v1', '{"0xold": "02aa"}');
    final keys = BitcoinWalletKeys(
      accounts: BitcoinAccountKey.allFromRoot(_root),
    );
    await keyStore.remember(walletAddress: _ethAddress, keys: keys);
    // The earlier single-key record goes; nothing private is written.
    expect(await store.read('wallet.bitcoin.keys.v1'), isNull);
    expect(
      await store.read(BitcoinKeyStore.storageKey),
      isNot(contains(hex.encode(_ethKey))),
    );
    const chain = BitcoinChain.testnet4;
    final read = (await keyStore.read(
      walletAddress: _ethAddress.toLowerCase(),
    ))!;
    expect(read.id(chain), keys.id(chain));
    expect(
      read.sessionAddress(chain).address,
      keys.sessionAddress(chain).address,
    );
    // BIP-44 is read until a first read finds it unused.
    expect(read.toRead(chain).map((a) => a.purpose), [
      BitcoinPurpose.bip84,
      BitcoinPurpose.bip44,
    ]);
    final checked = read.withLegacyUsed(chain, false);
    expect(checked.toRead(chain).map((a) => a.purpose), [BitcoinPurpose.bip84]);
    expect(checked.withLegacyUsed(chain, true), same(checked));
    await keyStore.remember(walletAddress: _ethAddress, keys: checked);
    expect((await keyStore.read(walletAddress: _ethAddress))!.legacyUsed, {
      chain: false,
    });

    final account = keys.segwit(chain);
    final legacy = keys.toRead(chain).last.owned(index: 0);
    final local = BitcoinLocalData(store);
    final id = keys.id(chain);
    final coin = BitcoinUtxo(
      txid: 'a' * 64,
      vout: 1,
      value: BigInt.from(1700),
      confirmed: true,
    );
    await local.saveState(
      id,
      BitcoinWalletState(
        chain: chain,
        addresses: [
          BitcoinOwnedAddressState(
            owned: legacy,
            change: false,
            index: 0,
            state: BitcoinAddressState(
              confirmed: BigInt.from(1700),
              pending: BigInt.zero,
              utxos: [coin],
              activity: const [],
              source: 'mempool.space',
            ),
          ),
        ],
        receive: account.owned(index: 0),
        change: account.owned(change: true, index: 0),
        activity: const [],
        source: 'mempool.space',
        olderAfter: {legacy.address: 'e' * 64},
      ),
    );
    final cached = (await local.cachedState(id))!;
    expect(cached.fromCache, isTrue);
    expect(cached.confirmed, BigInt.from(1700));
    expect(cached.coins.single.owner, legacy);
    expect(cached.change, account.owned(change: true, index: 0));
    expect(cached.olderAfter, {legacy.address: 'e' * 64});

    // A waiting send keeps its plan, with the owner of every coin; one the
    // wallet cannot rebuild (a PSBT with several payees) only its txid.
    final plan = BitcoinTransferPlan(
      chain: chain,
      changeAddress: account.owned(change: true, index: 2),
      recipient: account.address(index: 5),
      amount: BigInt.from(1000),
      fee: BigInt.from(200),
      change: BigInt.from(500),
      feeRate: 1.5,
      inputs: [BitcoinCoin(coin, legacy)],
    );
    await local.savePending(
      id,
      BitcoinPendingSend.planned(txid: 'b' * 64, plan: plan),
    );
    final planned = (await local.pending(id))!;
    expect(planned.txid, 'b' * 64);
    expect(planned.chain, chain);
    expect(planned.plan!.change, BigInt.from(500));
    expect(planned.plan!.changeAddress, plan.changeAddress);
    expect(planned.plan!.inputs.single.owner, legacy);
    expect(planned.plan!.inputs.single.value, BigInt.from(1700));
    await local.savePending(
      id,
      BitcoinPendingSend(txid: 'c' * 64, chain: chain),
    );
    final tracked = (await local.pending(id))!;
    expect(tracked.txid, 'c' * 64);
    expect(tracked.plan, isNull);

    await keyStore.forget(walletAddress: _ethAddress, lastWallet: false);
    expect(await keyStore.read(walletAddress: _ethAddress), isNull);
    expect(await local.cachedState(id), isNull);
    expect(await local.pending(id), isNull);
  });

  test(
    'negative BIP-44 results from before change was scanned are rechecked',
    () {
      final record = BitcoinWalletKeys(
        accounts: BitcoinAccountKey.allFromRoot(_root),
        legacyUsed: {BitcoinChain.mainnet: false, BitcoinChain.testnet4: true},
      ).toJson()..remove('scannedChange');
      final keys = BitcoinWalletKeys.fromJson(record);
      expect(keys.legacyUsed, {BitcoinChain.testnet4: true});
      expect(keys.toRead(BitcoinChain.mainnet).map((key) => key.purpose), [
        BitcoinPurpose.bip84,
        BitcoinPurpose.bip44,
      ]);
    },
  );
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
