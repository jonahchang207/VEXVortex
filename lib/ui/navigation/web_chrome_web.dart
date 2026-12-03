import 'dart:ui' show Color;

import 'package:web/web.dart' as web;

/// Keeps `<meta name="theme-color">` (the browser/PWA title-bar tint) and the
/// page background on the board's own background. The app is dark-only, so
/// this no longer tracks any appearance setting or the OS scheme.
abstract final class WebChrome {
  static String? _last;

  static void setThemeColor(Color color) {
    final hex = '#${(color.toARGB32() & 0xFFFFFF).toRadixString(16).padLeft(6, '0')}';
    if (hex == _last) return;
    _last = hex;
    final metas = web.document.querySelectorAll('meta[name="theme-color"]');
    if (metas.length == 0) {
      final meta = web.document.createElement('meta') as web.HTMLMetaElement
        ..name = 'theme-color'
        ..content = hex;
      web.document.head?.append(meta);
    } else {
      for (var i = 0; i < metas.length; i++) {
        final meta = metas.item(i) as web.HTMLMetaElement;
        // Drop the OS-scheme media query: the app's own choice wins now.
        meta.removeAttribute('media');
        meta.content = hex;
      }
    }
    web.document.body?.style.backgroundColor = hex;
  }
}
