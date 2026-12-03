// Browser window chrome (the `theme-color` meta). A no-op everywhere but
// the web; the implementation is picked at compile time so the iOS build
// never sees `package:web`.
export 'web_chrome_stub.dart' if (dart.library.js_interop) 'web_chrome_web.dart';
