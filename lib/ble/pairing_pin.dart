abstract final class PairingPin {
  // For recovery instructions and validation only. Android collects the
  // pairing PIN, and CHANGE_PIN uses the values entered in Settings.
  static const factoryDefault = '123456';

  static final _format = RegExp(r'^[0-9]{6}$');

  static bool isValid(String value) =>
      value.length == 6 && _format.hasMatch(value);

  static String? validateNew(String current, String next) {
    if (!isValid(next)) return 'Enter a six-digit new PIN.';
    if (next == current) return 'Choose a PIN different from the current PIN.';
    if (next == factoryDefault) return 'Choose a PIN other than the default.';
    return null;
  }
}
