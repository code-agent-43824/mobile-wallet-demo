import 'dart:isolate';

import 'encrypted_mnemonic_vault.dart';

/// Runs CPU-heavy key work (TON's 100 000 PBKDF2 rounds, generating a phrase
/// valid for BIP-39 and TON) off the UI isolate; inline under a test's
/// iteration override ([EncryptedMnemonicVault.debugIterationsOverride]),
/// where an isolate would stall the fake clock. Build [work] in a static
/// context, so that it holds nothing but sendable values.
Future<T> runKeyDerivation<T>(T Function() work) =>
    EncryptedMnemonicVault.debugIterationsOverride == null
    ? Isolate.run(work)
    : Future.value(work());
