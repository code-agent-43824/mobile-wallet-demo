/// Phone vault records written by the code of tag v1.70.0, which took any PIN
/// of four characters or more. Made with that tag's `PhoneSecureVault`
/// (`debugIterationsOverride = 2`) from the BIP-39 test vector
/// "abandon … about", so they hold nothing of value.
library;

/// The phrase of both records.
const earlierPinPhrase =
    'abandon abandon abandon abandon abandon abandon abandon abandon abandon '
    'abandon abandon about';

/// The address both records open.
const earlierPinAddress = '0x9858EfFD232B4033E47d90003D41EC34EcaEda94';

/// The two PINs from the check report: one with a letter, one of 13 digits.
const earlierPinRecords = <String, String>{
  '12a4':
      r"""{"schemaVersion":3,"backendId":"phone_secure_vault","address":"0x9858EfFD232B4033E47d90003D41EC34EcaEda94","createdAtUtc":"2026-12-26T02:38:19.343623Z","derivationPath":"m/44'/60'/0'/0/0","pinSaltHex":"889ccf749bc8f3457e84098568cd5938","pinIterations":2,"mnemonicNonceHex":"1b3ccd3b1add82a502f246c1","mnemonicCipherTextHex":"7628967eb2c9048637baae308b1dd4821221f588ba9bde62f5ecf28709aaba52fa1559bebbe5cad363fea04711f7464b74adf9ce3774d631953756e141a4c1487f2cf997b29b8458297dd6326c8504ce0a6a98ea1bf5368c566325899b","mnemonicMacHex":"54e014a3b642f6d027c89a0c86654230","dekNonceHex":"8330cece50781e28082edf79","dekCipherTextHex":"a26239f2481fd94017b8073b85440fafb44852ca30010e84951efd073bb712f0","dekMacHex":"7a1cddeede8707f05e95e08ef5bccbbe","biometricEnabled":false,"failedUnlockAttempts":0,"lockoutUntilUtcIso":null}""",
  '1234567890123':
      r"""{"schemaVersion":3,"backendId":"phone_secure_vault","address":"0x9858EfFD232B4033E47d90003D41EC34EcaEda94","createdAtUtc":"2026-12-26T02:38:19.583671Z","derivationPath":"m/44'/60'/0'/0/0","pinSaltHex":"906464d51797c6a5e0faf8d994eb2993","pinIterations":2,"mnemonicNonceHex":"b54dcecde1dc9e55c9ace510","mnemonicCipherTextHex":"088cd10cafc924305592c0cf9239c5fa3595b820edfe9e21036918c5404e5d8c6d2f498a27f37d6d6a27ba6eb0896dbc261e40b6e7c061b00bcd3cae695d5889f76aea251b8a99740fe72f776f50e64ca31bb4e76484b8a974678c2198","mnemonicMacHex":"25981dafba04451fcf4e6ec56e0073a5","dekNonceHex":"d5b5550f1f2d616b9d99a301","dekCipherTextHex":"f40c238aa889a6eb4573a61bed88a2c7a56bca7533fca633d960c71a447f98fb","dekMacHex":"b6092f9de0d78b03ab68aa27703cec83","biometricEnabled":false,"failedUnlockAttempts":0,"lockoutUntilUtcIso":null}""",
};
