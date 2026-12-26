import '../errors/app_error.dart';
import '../key_storage/key_storage_backend.dart';

/// The one rule for the PIN of the wallet kept on this phone: what a new PIN
/// may be, and so what the keypad has to be able to type. A card's PIN is the
/// card's own business.
///
/// Up to v1.70.0 only the length from below was checked, so a stored PIN may
/// still break the rule; it opens the wallet until it is changed
/// (`PhoneSecureVault.changePin`).
abstract final class PhonePin {
  static const int minLength = 4;
  static const int maxLength = 12;

  static final RegExp _digits = RegExp(r'^[0-9]*$');

  static bool isValid(String pin) => pin.length >= minLength && canBegin(pin);

  /// Whether [pin] can still become valid by typing on.
  static bool canBegin(String pin) =>
      pin.length <= maxLength && _digits.hasMatch(pin);

  /// Throws the coded failure when [pin] breaks the rule.
  static void check(String pin) {
    if (!isValid(pin)) {
      throw const VaultFailure.coded(AppErrorCode.pinFormat);
    }
  }
}
