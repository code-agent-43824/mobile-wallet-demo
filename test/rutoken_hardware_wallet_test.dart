import 'package:bip32/bip32.dart' as bip32;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mobile_wallet_demo/src/airgap/account_export.dart';
import 'package:mobile_wallet_demo/src/bitcoin/bitcoin_hd.dart';
import 'package:mobile_wallet_demo/src/bitcoin/bitcoin_network.dart';
import 'package:mobile_wallet_demo/src/errors/app_error.dart';
import 'package:mobile_wallet_demo/src/key_storage/bitcoin_key_store.dart';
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
              'publicKey': ton,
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

  test(
    'a fresh phone reads ETH export, all Bitcoin accounts and TON in one tap',
    () async {
      final descriptor = await service.adoptExisting(pin: '1234');
      expect(calls, [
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
