import 'package:bip32/bip32.dart' as bip32;
import 'package:flutter/services.dart';
import 'package:web3dart/web3dart.dart' show hexToBytes;
import 'package:flutter_test/flutter_test.dart';
import 'package:mobile_wallet_demo/src/airgap/account_export.dart';
import 'package:mobile_wallet_demo/src/bitcoin/bitcoin_hd.dart';
import 'package:mobile_wallet_demo/src/bitcoin/bitcoin_network.dart';
import 'package:mobile_wallet_demo/src/errors/app_error.dart';
import 'package:mobile_wallet_demo/src/key_storage/bitcoin_key_store.dart';
import 'package:mobile_wallet_demo/src/key_storage/custody_backend.dart';
import 'package:mobile_wallet_demo/src/key_storage/key_storage_backend.dart';
import 'package:mobile_wallet_demo/src/key_storage/rutoken_method_channel_adapter.dart';
import 'package:mobile_wallet_demo/src/key_storage/rutoken_provisioning.dart';
import 'package:mobile_wallet_demo/src/key_storage/rutoken_ton_vault.dart';
import 'package:mobile_wallet_demo/src/key_storage/secure_key_value_store.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('wallet_demo/rutoken');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final root = bip32.BIP32.fromSeed(
    Uint8List.fromList(List.generate(32, (i) => i)),
  );
  final account = root.derivePath(RutokenProvisioningService.accountPath);
  final address = root.derivePath(RutokenProvisioningService.addressPath);
  final bitcoin = BitcoinAccountKey.allFromRoot(root);
  final btcReply = [
    for (final item in bitcoin)
      {
        'publicKey': item.publicKey,
        'accountChainCode': item.chainCode,
        'parentPublicKey': root
            .derivePath(item.path.substring(0, item.path.lastIndexOf('/')))
            .publicKey,
        'firstPublicKey': root.derivePath('${item.path}/0/0').publicKey,
      },
  ];
  final ethReply = {
    'masterPublicKey': root.publicKey,
    'publicKey': account.publicKey,
    'accountChainCode': account.chainCode,
    'parentPublicKey': root.derivePath("m/44'/60'").publicKey,
  };
  final ton = Uint8List.fromList(List.filled(32, 9));

  late InMemorySecureKeyValueStore store;
  late MethodChannelRutokenNativeAdapter adapter;
  late RutokenProvisioningService service;
  late List<String> calls;
  late String serial;
  String? failure;

  setUp(() {
    store = InMemorySecureKeyValueStore();
    adapter = MethodChannelRutokenNativeAdapter(channel: channel);
    service = RutokenProvisioningService(adapter: adapter, store: store);
    calls = [];
    serial = 'A';
    failure = null;
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call.method);
      if (call.method == 'inspectCard') {
        expect(call.arguments, isNot(contains('pin')));
        return {
          'inspectionId': 'current-tap',
          'tokenSerial': serial,
          'pinLocked': false,
          'pinFinalTry': false,
          'pinChangeRequired': false,
        };
      }
      if (call.method != 'openSession') {
        expect(call.arguments['sessionId'], 'handle');
      }
      switch (call.method) {
        case 'openSession':
          return {'sessionId': 'handle', 'tokenSerial': serial};
        case 'readAccountDescriptor':
          return {'addressPublicKey': address.publicKey};
        case 'readEthereumAccountKey':
          if (failure == 'legacy') {
            throw PlatformException(code: 'rutoken_unsupported');
          }
          return {
            ...ethReply,
            if (failure == 'eth') 'accountChainCode': Uint8List(32),
            if (failure == 'origin') 'masterPublicKey': account.publicKey,
          };
        case 'readBitcoinAccountKeys':
          if (failure == 'legacy') {
            throw PlatformException(code: 'rutoken_unsupported');
          }
          expect(call.arguments['readMasterPoint'], isFalse);
          expect(call.arguments['accountPaths'], [
            for (final item in bitcoin) RutokenDerivationPath.parse(item.path),
          ]);
          return {
            'accounts': [
              {
                ...btcReply.first,
                if (failure == 'btc') 'firstPublicKey': address.publicKey,
                if (failure == 'parent') 'parentPublicKey': address.publicKey,
              },
              ...btcReply.skip(1),
            ],
          };
        case 'readTonKeys':
          if (failure == 'nfc') {
            throw PlatformException(code: 'rutoken_nfc_lost');
          }
          return [
            {
              'keyId': Uint8List.fromList([serial == 'A' ? 1 : 2]),
              'publicKey': failure == 'ton'
                  ? hexToBytes(
                      'f6c450a16bb1c514e22f1977e390a3025599aa1e7b00068a6aacf2119484c1bd',
                    )
                  : ton,
              'generatedOnCard': true,
            },
          ];
        case 'closeSession':
          return null;
        default:
          fail('Unexpected card operation ${call.method}');
      }
    });
  });
  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  test('legacy bridge and invalid sizes cannot issue a set command', () async {
    await expectLater(
      service.beginSet(cardCount: 2, pin: '1234'),
      throwsA(isA<RutokenNativeException>()),
    );
    final hardware = _SetAdapter(channel: channel);
    final setup = RutokenProvisioningService(adapter: hardware, store: store);
    for (final count in [0, 1, 4]) {
      await expectLater(
        setup.beginSet(cardCount: count, pin: '1234'),
        throwsArgumentError,
      );
    }
    await expectLater(
      setup.beginSet(cardCount: 2, pin: ''),
      throwsA(isA<RutokenNativeException>()),
    );
    expect(calls, isEmpty);
    expect(hardware.starts, isEmpty);
    for (final state in [
      RutokenSetState.standalone,
      RutokenSetState.finalized,
    ]) {
      hardware.state = state;
      await expectLater(
        setup.beginSet(cardCount: 2, pin: '1234'),
        throwsA(isA<CodedError>()),
      );
    }
    expect(hardware.starts, isEmpty);
    expect(calls, [
      'inspectCard',
      'openSession',
      'closeSession',
      'inspectCard',
      'openSession',
      'closeSession',
    ]);
  });

  for (final size in [2, 3]) {
    test(
      'start a $size-card set without a phrase or activating an unfinished wallet',
      () async {
        final hardware = _SetAdapter(channel: channel);
        final setup = RutokenProvisioningService(
          adapter: hardware,
          store: store,
        );
        await setup.beginSet(cardCount: size, pin: '1234');
        expect(hardware.starts, [size]);
        expect(calls, ['inspectCard', 'openSession', 'closeSession']);
        expect(await store.read('rutoken.public_account.v1'), isNull);
        final unfinished = throwsA(
          isA<VaultFailure>().having(
            (e) => e.errorCode,
            'code',
            AppErrorCode.cardSetUnfinished,
          ),
        );
        await expectLater(
          setup.beginSet(cardCount: size, pin: '1234'),
          unfinished,
        );
        await expectLater(setup.adoptExisting(pin: '1234'), unfinished);
        await expectLater(
          RutokenCustodyBackend(
            adapter: hardware,
          ).openSigningSession(pin: '1234'),
          unfinished,
        );
        await expectLater(
          RutokenTonVault(adapter: hardware, store: store).adopt(pin: '1234'),
          unfinished,
        );
        expect(hardware.starts, [size]);
        expect(
          calls.where(
            (method) => ![
              'inspectCard',
              'openSession',
              'closeSession',
            ].contains(method),
          ),
          isEmpty,
        );
        expect(calls.where((method) => method == 'closeSession'), hasLength(5));
        expect(await setup.loadProfiles(), isEmpty);
        // The card is authoritative after restarting. This test simulates
        // completion by hardware, not an app-driven exchange protocol.
        hardware.state = RutokenSetState.finalized;
        failure = 'legacy';
        await expectLater(
          setup.adoptExisting(pin: '1234'),
          throwsA(isA<RutokenNativeException>()),
        );
        expect(await setup.loadProfiles(), isEmpty);
        failure = null;
        await RutokenProvisioningService(
          adapter: hardware,
          store: store,
        ).adoptExisting(pin: '1234');
        expect((await setup.loadProfiles()).single.cards.single.serial, 'A');
        expect(await setup.loadPublicAccount(), isNotNull);
        expect(hardware.starts, [size]);
      },
    );
  }

  test(
    'a finalized or incomplete card cannot be overwritten by phrase import',
    () async {
      final hardware = _SetAdapter(channel: channel);
      final setup = RutokenProvisioningService(adapter: hardware, store: store);
      for (final state in [
        RutokenSetState.unfinished,
        RutokenSetState.finalized,
      ]) {
        hardware.state = state;
        await expectLater(
          setup.provision(
            mnemonic:
                'abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon about',
            passphrase: '',
            pin: '1234',
          ),
          throwsA(
            isA<VaultFailure>().having(
              (e) => e.errorCode,
              'code',
              state == RutokenSetState.unfinished
                  ? AppErrorCode.cardSetUnfinished
                  : AppErrorCode.cardSetFinalized,
            ),
          ),
        );
      }
      expect(calls, [
        'inspectCard',
        'openSession',
        'closeSession',
        'inspectCard',
        'openSession',
        'closeSession',
      ]);
      expect(await store.read('rutoken.public_account.v1'), isNull);
    },
  );

  test(
    'a fresh phone reads ETH export, all Bitcoin accounts and TON in one tap',
    () async {
      final descriptor = await service.adoptExisting(pin: '1234');
      expect(calls, [
        'inspectCard',
        'openSession',
        'readAccountDescriptor',
        'readEthereumAccountKey',
        'readBitcoinAccountKeys',
        'readTonKeys',
        'closeSession',
      ]);
      final reopened = RutokenProvisioningService(
        adapter: adapter,
        store: store,
      );
      final eth = (await reopened.loadPublicAccount())!;
      final export = const AccountExportDeriver().deriveFromPublicAccount(
        publicAccount: eth,
      );
      expect(export.keyData, account.publicKey);
      expect(export.chainCode, account.chainCode);
      expect(
        eth.sourceFingerprint,
        ByteData.sublistView(root.fingerprint).getUint32(0),
      );
      expect(eth.parentFingerprint, account.parentFingerprint);
      final btc = BitcoinKeyStore(store: store);
      final keys = (await btc.read(walletAddress: descriptor.address))!;
      expect(
        keys.accounts.map((item) => item.toJson()),
        bitcoin.map((item) => item.toJson()),
      );
      await btc.rememberLegacyUse(
        walletAddress: descriptor.address,
        scannedKeys: keys,
        chain: BitcoinChain.values.first,
        used: true,
      );
      final vault = RutokenTonVault(adapter: adapter, store: store);
      expect((await vault.wallets()).single.serial, 'A');
      serial = 'B';
      await reopened.adoptExisting(pin: '2468');
      expect(
        (await reopened.loadProfiles()).single.cards.map((item) => item.serial),
        ['A', 'B'],
      );
      expect(
        (await btc.read(
          walletAddress: descriptor.address,
        ))!.legacyUsed[BitcoinChain.values.first],
        isTrue,
      );
      expect(await vault.wallets(), hasLength(1));
      expect((await vault.profiles()).map((p) => p.key.idHex), ['01', '02']);
      final unrelated = (await vault.profiles()).first.key;
      await vault.remember('other-card', unrelated);
      await reopened.forgetProfile((await reopened.loadProfiles()).single.id);
      expect((await vault.profiles()).single.serial, 'other-card');
      expect(await reopened.loadProfiles(), isEmpty);
    },
  );

  for (final kind in ['eth', 'btc', 'nfc']) {
    test(
      'bad read ($kind) closes the session without publishing any wallet',
      () async {
        failure = kind;
        await expectLater(
          service.adoptExisting(pin: '1234'),
          throwsA(
            isA<RutokenNativeException>().having(
              (error) => error.errorCode,
              'code',
              kind == 'nfc'
                  ? AppErrorCode.cardNfcLost
                  : AppErrorCode.cardAddressMismatch,
            ),
          ),
        );
        expect(calls.last, 'closeSession');
        expect(await service.loadProfiles(), isEmpty);
        expect(await store.read(BitcoinKeyStore.storageKey), isNull);
        expect(await store.read(RutokenTonVault.storageKey), isNull);
      },
    );
  }

  test(
    'each finalized card alone restores the same ETH and Bitcoin keys on a fresh phone',
    () async {
      final addresses = <String>{};
      for (final card in ['A', 'B', 'C']) {
        serial = card;
        final clean = InMemorySecureKeyValueStore();
        final hardware = _SetAdapter(channel: channel)
          ..state = RutokenSetState.finalized;
        final provision = RutokenProvisioningService(
          adapter: hardware,
          store: clean,
        );
        final restored = await provision.adoptExisting(pin: '1234');
        addresses.add(restored.address);
        final profile = (await provision.loadProfiles()).single;
        expect(profile.cards.single.serial, card);
        final eth = (await provision.loadPublicAccount())!;
        expect(eth.compressedPublicKey, account.publicKey);
        final keys = (await BitcoinKeyStore(
          store: clean,
        ).read(walletAddress: restored.address))!;
        expect(keys.accounts, hasLength(bitcoin.length));
        for (final key in keys.accounts) {
          final original = bitcoin.singleWhere((item) => item.path == key.path);
          for (final change in [false, true]) {
            final branch = change ? 1 : 0;
            expect(
              key.childPublicKey(change: change, index: 0),
              root.derivePath('${key.path}/$branch/0').publicKey,
            );
            expect(
              key.address(change: change, index: 0),
              original.address(change: change, index: 0),
            );
          }
        }
        final tonKey = (await RutokenTonVault(
          adapter: hardware,
          store: clean,
        ).profiles()).single;
        expect(tonKey.serial, card);
        expect(tonKey.key.account.publicKey, ton);
        expect(hardware.starts, isEmpty);
      }
      expect(addresses, hasLength(1));
    },
  );

  test(
    'a finalized set must agree on TON as well as ETH and Bitcoin',
    () async {
      final hardware = _SetAdapter(channel: channel)
        ..state = RutokenSetState.finalized;
      final setup = RutokenProvisioningService(adapter: hardware, store: store);
      await setup.adoptExisting(pin: '1234');
      serial = 'B';
      failure = 'ton';
      await expectLater(
        setup.adoptExisting(pin: '5678'),
        throwsA(
          isA<RutokenNativeException>().having(
            (error) => error.errorCode,
            'code',
            AppErrorCode.cardAddressMismatch,
          ),
        ),
      );
      expect((await setup.loadProfiles()).single.cards.single.serial, 'A');
      failure = null;
      await setup.adoptExisting(pin: '5678');
      expect(
        (await setup.loadProfiles()).single.cards.map((card) => card.serial),
        ['A', 'B'],
      );
    },
  );

  test(
    'a conflicting master or Bitcoin origin cannot overwrite a known wallet',
    () async {
      await service.adoptExisting(pin: '1234');
      serial = 'B';
      for (final kind in ['origin', 'parent']) {
        failure = kind;
        await expectLater(
          service.adoptExisting(pin: '5678'),
          throwsA(
            isA<RutokenNativeException>().having(
              (error) => error.errorCode,
              'code',
              AppErrorCode.cardAddressMismatch,
            ),
          ),
        );
      }
      expect((await service.loadProfiles()).single.cards.single.serial, 'A');
      expect(
        (await RutokenTonVault(
          adapter: adapter,
          store: store,
        ).profiles()).single.serial,
        'A',
      );
    },
  );

  test(
    'unsupported extended reads keep address-only adoption available',
    () async {
      failure = 'legacy';
      await service.adoptExisting(pin: '1234');
      expect(await service.loadAccountDescriptor(), isNotNull);
      expect(await service.loadPublicAccount(), isNull);
      expect(await store.read(BitcoinKeyStore.storageKey), isNull);
      expect(
        (await RutokenTonVault(
          adapter: adapter,
          store: store,
        ).profiles()).single.serial,
        'A',
      );
      failure = null;
      await service.adoptExisting(pin: '1234');
      expect(await service.loadPublicAccount(), isNotNull);
      expect(await store.read(BitcoinKeyStore.storageKey), isNotNull);
    },
  );
}

class _SetAdapter extends MethodChannelRutokenNativeAdapter
    implements RutokenSetAdapter {
  _SetAdapter({required super.channel});
  RutokenSetState state = RutokenSetState.canStart;
  final starts = <int>[];

  @override
  Future<RutokenSetState> readSetState(RutokenNativeSession session) async =>
      state;

  @override
  Future<void> startSetWithMasters(
    RutokenNativeSession session, {
    required int cardCount,
  }) async {
    expect(session.serial, 'A');
    starts.add(cardCount);
    state = RutokenSetState.unfinished;
  }
}
