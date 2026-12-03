import 'package:flutter/foundation.dart';

import 'password_manager_fill_stub.dart'
    if (dart.library.js_interop) 'password_manager_fill_web.dart' as platform;

/// Receives what a password manager wrote into a form field, as the field's
/// `autocomplete` token ("username", "current-password", "new-password") and
/// the new value.
typedef PasswordManagerFillHandler = void Function(
    String autocomplete, String value);

/// Values that in-page password managers write into the login form while
/// Flutter is not listening.
///
/// Bitwarden's inline menu (and 1Password's) is part of the page. Clicking a
/// login in it moves focus off the Flutter field, and the web engine then
/// closes its text connection: it parks the form's `<input>`s offscreen,
/// unhooks their listeners, and the framework ignores autofill without a
/// connection. The manager fills those parked inputs a moment later and the
/// values go nowhere — the flyout closes and the form stays empty. Measured
/// on the sign-in page: the email sometimes survived (the manager's `focus()`
/// re-woke that one field), the password never did.
///
/// On the web this listens to those inputs directly; elsewhere it does nothing
/// (native autofill goes through the OS, which Flutter already handles).
abstract final class PasswordManagerFill {
  /// Starts listening; call the returned function to stop.
  static VoidCallback listen(PasswordManagerFillHandler onFill) =>
      debugListen?.call(onFill) ?? platform.listen(onFill);

  /// Replaces the platform listener in tests.
  @visibleForTesting
  static VoidCallback Function(PasswordManagerFillHandler onFill)? debugListen;
}
