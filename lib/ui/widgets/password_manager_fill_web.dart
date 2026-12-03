import 'dart:js_interop';
import 'dart:ui' show VoidCallback;

import 'package:web/web.dart' as web;

/// Reports every value written into one of the engine's own text inputs (the
/// `<input>`s Flutter keeps under `flt-text-editing-host`, one per field of an
/// autofill group) as (autocomplete token, value). A password manager fills
/// by setting `value` and dispatching `input`/`change`, which is what this
/// hears; Flutter setting a value itself dispatches nothing.
VoidCallback listen(void Function(String autocomplete, String value) onFill) {
  void handle(web.Event event) {
    final target = event.target;
    if (target == null || !target.isA<web.HTMLInputElement>()) return;
    final input = target as web.HTMLInputElement;
    // Only Flutter's inputs, never an extension's own UI.
    if (input.closest('flt-text-editing-host') == null) return;
    final token = input.getAttribute('autocomplete') ?? '';
    if (token.isEmpty || token == 'off') return;
    onFill(token, input.value);
  }

  final listener = handle.toJS;
  // Capture phase, on the document: hears the event even if something on the
  // way stops it. The inputs live in the light DOM, so it reaches here.
  web.document.addEventListener('input', listener, true.toJS);
  web.document.addEventListener('change', listener, true.toJS);
  return () {
    web.document.removeEventListener('input', listener, true.toJS);
    web.document.removeEventListener('change', listener, true.toJS);
  };
}
