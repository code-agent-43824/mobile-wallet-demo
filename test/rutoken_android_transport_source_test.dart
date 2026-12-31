import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  test('Android Rutoken discovery listens for PC/SC slot events', () {
    final source = File(
      'android/app/src/main/kotlin/com/example/mobile_wallet_demo/rutoken/'
      'RutokenRuntime.kt',
    ).readAsStringSync();

    expect(source, contains('module.waitForSlotEvent(false)'));
    expect(source, contains('slotEventExecutor'));
    expect(source, contains('presentTokens = currentTokens()'));
    expect(source, isNot(contains('Thread.sleep(TOKEN_POLL_MILLIS)')));
  });

  test('Rutoken transport attaches from Application before MainActivity', () {
    final applicationSource = File(
      'android/app/src/main/kotlin/com/example/mobile_wallet_demo/'
      'WalletDemoApplication.kt',
    ).readAsStringSync();
    final activitySource = File(
      'android/app/src/main/kotlin/com/example/mobile_wallet_demo/'
      'MainActivity.kt',
    ).readAsStringSync();
    final runtimeSource = File(
      'android/app/src/main/kotlin/com/example/mobile_wallet_demo/rutoken/'
      'RutokenRuntime.kt',
    ).readAsStringSync();
    final manifest = File(
      'android/app/src/main/AndroidManifest.xml',
    ).readAsStringSync();

    final setContext = applicationSource.indexOf('RtPcscBridge.setAppContext');
    final attach = applicationSource.indexOf('attachToLifecycle');
    final createRuntime = applicationSource.indexOf(
      'RutokenRuntime.get(noBackupFilesDir)',
    );
    expect(setContext, greaterThanOrEqualTo(0));
    expect(attach, greaterThan(setContext));
    expect(createRuntime, greaterThan(attach));
    expect(manifest, contains('android:name=".WalletDemoApplication"'));
    expect(activitySource, contains('application as WalletDemoApplication'));
    expect(runtimeSource, isNot(contains('RtPcscBridge')));
  });

  test('Rutoken address derivation uses only the explicit EVM child path', () {
    final source = File(
      'android/app/src/main/kotlin/com/example/mobile_wallet_demo/rutoken/'
      'RutokenRuntime.kt',
    ).readAsStringSync();

    expect(source, contains('path: LongArray'));
    expect(source, isNot(contains('path: LongArray?')));
    expect(source, contains('longArrayOf(hardened(44), hardened(60)'));
    expect(source, contains('makeAttribute(CKA_KEY_TYPE, CKK_VENDOR_BIP32)'));
    expect(source, contains('no BIP32 ECDSA master key'));
  });

  test('Rutoken derives and reads the official EC public-key object type', () {
    final source = File(
      'android/app/src/main/kotlin/com/example/mobile_wallet_demo/rutoken/'
      'RutokenRuntime.kt',
    ).readAsStringSync();

    expect(source, contains('Pkcs11EcPublicKeyObject::class.java'));
    expect(source, contains('key.getEcPointAttributeValue(session)'));
    expect(
      source,
      isNot(contains('key.getByteArrayAttributeValue(session, CKA_EC_POINT)')),
    );
  });

  test('Rutoken signing mirrors the raw ECDSA reference flow only', () {
    final runtime = File(
      'android/app/src/main/kotlin/com/example/mobile_wallet_demo/rutoken/'
      'RutokenRuntime.kt',
    ).readAsStringSync();
    final channel = File(
      'android/app/src/main/kotlin/com/example/mobile_wallet_demo/rutoken/'
      'RutokenMethodChannel.kt',
    ).readAsStringSync();

    expect(runtime, contains('Pkcs11EcPrivateKeyObject::class.java'));
    expect(runtime, contains('makeAttribute(CKA_TOKEN, true)'));
    expect(runtime, contains('Pkcs11Mechanism.make(CKM_ECDSA)'));
    expect(runtime, contains('objectManager.destroyObject(derived)'));
    expect(
      runtime,
      contains('makeAttribute(CKA_VENDOR_BIP32_CHAINCODE, chainCode)'),
    );
    expect(channel, contains('"readAccountDescriptor"'));
    expect(channel, isNot(contains('"readPublicMaterial"')));
  });

  test('Rutoken provisioning mirrors reference C_CreateObject import', () {
    final runtime = File(
      'android/app/src/main/kotlin/com/example/mobile_wallet_demo/rutoken/'
      'RutokenRuntime.kt',
    ).readAsStringSync();
    final channel = File(
      'android/app/src/main/kotlin/com/example/mobile_wallet_demo/rutoken/'
      'RutokenMethodChannel.kt',
    ).readAsStringSync();

    expect(runtime, contains('fun importWallet('));
    final guard = runtime.indexOf(
      'requireEmptyMasterSlot && findMasterKeys(open.session).isNotEmpty()',
    );
    expect(guard, greaterThan(0));
    expect(
      runtime.indexOf('RutokenTonKeys(open.session).importKey'),
      greaterThan(guard),
    );
    final masterImport = runtime.substring(
      runtime.indexOf('private fun importWalletMaterial'),
    );
    expect(masterImport, contains('findMasterKeys(open.session).isNotEmpty()'));
    expect(runtime, contains('makeAttribute(CKA_VALUE, masterPrivateKey)'));
    expect(
      runtime,
      contains('makeAttribute(CKA_VENDOR_BIP32_CHAINCODE, chainCode)'),
    );
    expect(runtime, contains('createObject('));
    expect(runtime, contains('masterPrivateKey.fill(0)'));
    expect(runtime, contains('chainCode.fill(0)'));
    expect(
      runtime,
      isNot(contains('CKM_VENDOR_BIP32_WITH_BIP39_KEY_PAIR_GEN')),
    );
    expect(channel, contains('"importWallet"'));
  });

  test('Rutoken NFC wait is cancellable with stable sanitized errors', () {
    final runtime = File(
      'android/app/src/main/kotlin/com/example/mobile_wallet_demo/rutoken/'
      'RutokenRuntime.kt',
    ).readAsStringSync();
    final channel = File(
      'android/app/src/main/kotlin/com/example/mobile_wallet_demo/rutoken/'
      'RutokenMethodChannel.kt',
    ).readAsStringSync();

    expect(runtime, contains('fun cancelOperation(operationId: String)'));
    expect(runtime, contains('RutokenOperationCancelledException'));
    expect(runtime, contains('RutokenWaitTimeoutException'));
    expect(runtime, contains('RutokenNfcLostException'));
    final failures = File(
      'android/app/src/main/kotlin/com/example/mobile_wallet_demo/rutoken/'
      'RutokenFailures.kt',
    ).readAsStringSync();
    expect(channel, contains('RutokenFailures.classify('));
    expect(failures, isNot(contains('error.message')));
    expect(channel, contains('"cancelOperation"'));
    expect(channel, contains('"rutoken_cancelled"'));
    expect(channel, contains('"rutoken_timeout"'));
    expect(channel, contains('"rutoken_pin_invalid"'));
    expect(channel, contains('"rutoken_pin_locked"'));
    expect(channel, contains('"rutoken_nfc_lost"'));
    expect(channel, contains('"Rutoken native operation failed."'));
    expect(channel, isNot(contains('else -> error.message')));
    expect(channel, isNot(contains('mapOf("pin"')));
  });

  test('Android checks the same token before spending any PIN attempt', () {
    final source = File(
      'android/app/src/main/kotlin/com/example/mobile_wallet_demo/rutoken/'
      'RutokenRuntime.kt',
    ).readAsStringSync();
    final inspect = source.substring(
      source.indexOf('fun inspectCard('),
      source.indexOf('fun openSession('),
    );
    expect(inspect, contains('serial != expectedSerial'));
    expect(inspect, contains('token.tokenInfoExtended'));
    expect(inspect, contains('token.mechanismList'));
    expect(inspect, isNot(contains('session.login(')));
    final auth = source.substring(source.indexOf('fun openSession('));
    final guard = auth.indexOf('ticket.checkBinding(');
    final check = auth.indexOf('status.checkLogin(');
    expect(guard, greaterThan(0));
    expect(check, greaterThan(guard));
    expect(auth.indexOf('session.login('), greaterThan(check));
  });

  test(
    'Android gates recovery by login and tracks the private key until destruction',
    () {
      final runtime = File(
        'android/app/src/main/kotlin/com/example/mobile_wallet_demo/rutoken/'
        'RutokenRuntime.kt',
      ).readAsStringSync();
      final login = runtime.indexOf('session.login(CKU_USER, pin)');
      final recovery = runtime.indexOf('recoverInterruptedChild(it)');
      final opened = runtime.indexOf('"sessionId" to id');
      expect(login, greaterThan(0));
      expect(recovery, greaterThan(login));
      expect(opened, greaterThan(recovery));

      final sign = runtime.substring(
        runtime.indexOf('fun signDigest('),
        runtime.indexOf('fun readTonKeys('),
      );
      final operations = [
        'findSingleMasterKey(',
        'recovery.remember(',
        'derivePrivate(',
        'signAtOnce(',
        'finally {',
        'destroyObject(derived)',
        'recovery.forget(',
      ];
      var previous = -1;
      for (final operation in operations) {
        final current = sign.indexOf(operation);
        expect(current, greaterThan(previous), reason: operation);
        previous = current;
      }
      expect(sign, isNot(contains('CKA_VALUE')));
      expect(runtime, contains('master.handle != child.handle'));
      expect(runtime, contains('CKA_VENDOR_BIP32_ID'));
    },
  );

  test('Rutoken native sources do not log secret-bearing payloads', () {
    final sources = <String>[
      'android/app/src/main/kotlin/com/example/mobile_wallet_demo/rutoken/'
          'RutokenRuntime.kt',
      'android/app/src/main/kotlin/com/example/mobile_wallet_demo/rutoken/'
          'RutokenMethodChannel.kt',
      'android/app/src/main/kotlin/com/example/mobile_wallet_demo/rutoken/'
          'RutokenChildRecovery.kt',
      'android/app/src/main/kotlin/com/example/mobile_wallet_demo/rutoken/'
          'RutokenFailures.kt',
      'android/app/src/main/kotlin/com/example/mobile_wallet_demo/rutoken/'
          'RutokenCardStatus.kt',
    ].map((path) => File(path).readAsStringSync()).join('\n');

    expect(sources, isNot(contains('Log.')));
    expect(sources, isNot(contains('println(')));
    expect(sources, isNot(contains('printStackTrace(')));
    expect(sources, isNot(contains('"pin" to')));
    expect(sources, isNot(contains('"masterPrivateKey" to')));
    expect(sources, isNot(contains('"chainCode" to')));
    expect(sources, isNot(contains('result.error(error')));
  });
}
