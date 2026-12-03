import 'dart:ui' show VoidCallback;

/// Non-web: password managers fill native fields through the OS autofill
/// service, which Flutter already handles. Nothing to listen to.
VoidCallback listen(void Function(String autocomplete, String value) onFill) =>
    () {};
