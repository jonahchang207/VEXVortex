// VEX Vortex — browser demo server.
//
// Serves the Flutter web build (build/web) and proxies /api/v2/* to the VEX
// Events API with the bearer key injected SERVER-side (the API sends no CORS
// headers, so the browser can't call it directly — and this keeps the key
// out of the client bundle entirely; the bundled rotator key is a dummy).
//
//   flutter build web --release --dart-define=VEX_API_BASE_URL=/api/v2 ...
//   dart run tool/demo_server.dart [--port=8787]     (key via VEX_KEY env)

import 'dart:io';

const _types = {
  '.html': 'text/html; charset=utf-8',
  '.js': 'application/javascript',
  '.mjs': 'application/javascript',
  '.css': 'text/css',
  '.json': 'application/json',
  '.wasm': 'application/wasm',
  '.png': 'image/png',
  '.jpg': 'image/jpeg',
  '.gif': 'image/gif',
  '.svg': 'image/svg+xml',
  '.ico': 'image/x-icon',
  '.otf': 'font/otf',
  '.ttf': 'font/ttf',
  '.woff': 'font/woff',
  '.woff2': 'font/woff2',
};

Future<void> main(List<String> args) async {
  final argMap = {
    for (final a in args.where((a) => a.startsWith('--') && a.contains('=')))
      a.split('=')[0]: a.split('=').sublist(1).join('='),
  };
  final port = int.tryParse(argMap['--port'] ?? '') ?? 8787;
  final key = argMap['--key'] ?? Platform.environment['VEX_KEY'] ?? '';
  final webRoot = Directory('build/web');
  if (!webRoot.existsSync()) {
    stderr.writeln('build/web not found — run flutter build web first.');
    exit(1);
  }
  if (key.isEmpty) {
    stderr.writeln('WARNING: no VEX_KEY — API proxy will return 401s.');
  }

  final upstream = HttpClient();
  final server = await HttpServer.bind(InternetAddress.anyIPv4, port);
  stdout.writeln('Demo serving build/web on port $port '
      '(API proxy → events.vex.com)');

  await for (final req in server) {
    try {
      if (req.uri.path.startsWith('/api/v2/')) {
        // ---- Authenticated proxy (GET only) ----
        if (req.method != 'GET') {
          req.response.statusCode = HttpStatus.methodNotAllowed;
          await req.response.close();
          continue;
        }
        final target = Uri.https('events.vex.com', req.uri.path,
            req.uri.queryParametersAll.map((k, v) => MapEntry(k, v.join(','))));
        final proxied = await upstream.getUrl(Uri.parse(
            'https://events.vex.com${req.uri.path}?${req.uri.query}'));
        proxied.headers.set('Authorization', 'Bearer $key');
        proxied.headers.set('Accept', 'application/json');
        final res = await proxied.close();
        req.response.statusCode = res.statusCode;
        req.response.headers.contentType = res.headers.contentType;
        await res.pipe(req.response);
        assert(target.host.isNotEmpty);
        continue;
      }

      // ---- Static files with SPA fallback ----
      var path = req.uri.path == '/' ? '/index.html' : req.uri.path;
      var file = File('${webRoot.path}$path');
      if (!file.existsSync()) {
        file = File('${webRoot.path}/index.html'); // SPA routes
      }
      final ext = path.contains('.')
          ? path.substring(path.lastIndexOf('.')).toLowerCase()
          : '.html';
      req.response.headers.set(
          'Content-Type', _types[ext] ?? 'application/octet-stream');
      if (ext == '.html') {
        req.response.headers.set('Cache-Control', 'no-store');
      }
      await file.openRead().pipe(req.response);
    } catch (e) {
      try {
        req.response.statusCode = HttpStatus.internalServerError;
        await req.response.close();
      } catch (_) {}
    }
  }
}
