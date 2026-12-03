import 'dart:ui' show Color;

/// Non-web: there is no browser chrome to colour.
abstract final class WebChrome {
  static void setThemeColor(Color color) {}
}
