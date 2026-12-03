// Round-robin VEX API key pool for the command-line tools.
//
// The same idea as lib/services/api_key_rotator.dart (the app's "ADT" engine),
// but async-aware so several workers can share one pool:
//
//   • strict round-robin cursor — every key carries an equal share of traffic
//   • per-key pacing (`gap`) — a key is never hit twice inside the gap, so 20
//     keys sustain ~20/gap requests per second without any one key being hot
//   • global pacing (`--rps`, default ~2.2/s) — events.vex.com sits behind
//     Cloudflare, which rate-limits by SOURCE IP ("error code: 1015", also an
//     HTTP 429). Rotating keys cannot get around that, so total throughput is
//     capped no matter how many keys there are; on a Cloudflare block EVERY
//     worker pauses (90 s, doubling to 15 min) instead of burning retries
//   • 429 from the API itself (JSON) → that key cools down (Retry-After if
//     sent, else 90 s) and the request retries on the NEXT key
//   • 401/403 → the key is revoked for the run; the tool carries on without it
//
// Key sources, first hit wins:
//   --keys=<file>   |   VEX_KEYS_FILE   |   %LOCALAPPDATA%\VexVortexLab\keys.csv
//   --key=<token>   |   VEX_KEY          (single-key fallback)
//
// A keys file may be one token per line, or `label,token` rows (the format the
// keys sheet exports: `Key_1,eyJ…`), with an optional `key` header. The file is
// deliberately OUTSIDE the repo — real keys never go in git.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

class _Slot {
  final String key;
  final int index;
  int uses = 0;
  int rateLimited = 0;
  bool revoked = false;
  DateTime nextFree = DateTime.fromMillisecondsSinceEpoch(0);
  _Slot(this.key, this.index);
}

class KeyPool {
  KeyPool._(this._slots, this.gap, this.globalGap) : _baseGap = globalGap;

  final List<_Slot> _slots;
  final Duration gap;
  Duration globalGap; // adaptive: widens on Cloudflare blocks, recovers slowly
  final Duration _baseGap;
  int _okStreak = 0;
  int _cursor = 0;
  int requests = 0;
  int cfBlocks = 0;
  int _diag = 0;
  final Map<String, int> codes = {}; // HTTP status (or 'timeout'/'socket') -> count
  int _cfStrikes = 0;
  DateTime _nextGlobal = DateTime.fromMillisecondsSinceEpoch(0);
  DateTime _pausedUntil = DateTime.fromMillisecondsSinceEpoch(0);
  final HttpClient _http = HttpClient();

  int get size => _slots.length;
  int get live => _slots.where((s) => !s.revoked).length;

  /// Parse key text (see file header for accepted shapes). Never logs a token.
  static List<String> parse(String raw) {
    final seen = <String>{};
    final out = <String>[];
    for (final line in raw.split(RegExp(r'[\r\n]+'))) {
      var t = line.trim();
      if (t.isEmpty) continue;
      if (t.contains(',')) t = t.split(',').last; // `label,token` → token
      t = t.trim().replaceAll('"', '');
      if (t.isEmpty || t.toLowerCase() == 'key') continue;
      if (t.startsWith('REPLACE_ME')) continue;
      if (seen.add(t)) out.add(t);
    }
    return out;
  }

  static KeyPool load(
    Map<String, String> argMap, {
    Duration gap = const Duration(milliseconds: 2000),
  }) {
    final env = Platform.environment;
    final lab = env['VEXLAB_DIR'] ??
        (env['LOCALAPPDATA'] != null
            ? '${env['LOCALAPPDATA']!.replaceAll(r'\', '/')}/VexVortexLab'
            : '${env['HOME'] ?? '.'}/vexvortex-lab');
    final path = argMap['--keys'] ?? env['VEX_KEYS_FILE'] ?? '$lab/keys.csv';
    var keys = <String>[];
    final f = File(path);
    if (f.existsSync()) keys = parse(f.readAsStringSync());
    if (keys.isEmpty) {
      final single = argMap['--key'] ?? env['VEX_KEY'] ?? '';
      if (single.isNotEmpty) keys = [single];
    }
    if (keys.isEmpty) {
      stderr.writeln('No VEX API keys found. Put them in $path, pass '
          '--keys=<file>, or set VEX_KEY.');
      exit(1);
    }
    final ms = int.tryParse(argMap['--gap-ms'] ?? '');
    final rps = double.tryParse(argMap['--rps'] ?? '') ?? 1.0;
    return KeyPool._(
      [for (final (i, k) in keys.indexed) _Slot(k, i)],
      ms == null ? gap : Duration(milliseconds: ms),
      Duration(microseconds: (1000000 / rps).round()),
    );
  }

  /// Reserve the next usable key in round-robin order, waiting if every key is
  /// pacing or cooling. Reservation is synchronous with the choice, so two
  /// concurrent callers can never be handed the same key inside the gap.
  Future<_Slot> _acquire() async {
    // Global gate first: a Cloudflare pause, then the shared request cadence.
    while (_pausedUntil.isAfter(DateTime.now())) {
      await Future.delayed(_pausedUntil.difference(DateTime.now()));
    }
    final t0 = DateTime.now();
    final at = _nextGlobal.isAfter(t0) ? _nextGlobal : t0;
    _nextGlobal = at.add(globalGap);
    if (at.isAfter(t0)) await Future.delayed(at.difference(t0));
    while (true) {
      final now = DateTime.now();
      DateTime? soonest;
      for (var i = 0; i < _slots.length; i++) {
        final s = _slots[(_cursor + i) % _slots.length];
        if (s.revoked) continue;
        if (!s.nextFree.isAfter(now)) {
          _cursor = (s.index + 1) % _slots.length;
          s.nextFree = now.add(gap);
          s.uses++;
          return s;
        }
        if (soonest == null || s.nextFree.isBefore(soonest)) {
          soonest = s.nextFree;
        }
      }
      if (soonest == null) {
        throw StateError('every API key has been revoked (401/403)');
      }
      final wait = soonest.difference(now);
      await Future.delayed(
          wait.isNegative ? const Duration(milliseconds: 25) : wait);
    }
  }

  Future<Map<String, dynamic>> get(String path,
      [Map<String, Object> query = const {}]) async {
    final uri = Uri.https(
        'events.vex.com', '/api/v2$path', {...query, 'per_page': '250'});
    Object? lastErr;
    var cfWaits = 0;
    for (var attempt = 0; attempt < 12; attempt++) {
      final slot = await _acquire();
      try {
        final req = await _http.getUrl(uri);
        req.headers.set('Authorization', 'Bearer ${slot.key}');
        req.headers.set('Accept', 'application/json');
        final res = await req.close().timeout(const Duration(seconds: 30));
        final body = await res.transform(utf8.decoder).join();
        requests++;
        final code = res.statusCode;
        codes[code.toString()] = (codes[code.toString()] ?? 0) + 1;
        if (code != 200 && _diag < 25) {
          _diag++;
          stderr.writeln('  [diag] HTTP $code key#${slot.index + 1} '
              'retry-after=${res.headers.value('retry-after')} '
              'remaining=${res.headers.value('x-ratelimit-remaining')} '
              'body=${body.length > 140 ? body.substring(0, 140) : body}');
        }
        if (code == 200) {
          if (_cfStrikes > 0 && requests % 25 == 0) _cfStrikes--;
          if (++_okStreak % 40 == 0 && globalGap > _baseGap) {
            final next = Duration(
                microseconds: (globalGap.inMicroseconds * 85 ~/ 100));
            globalGap = next < _baseGap ? _baseGap : next;
          }
          return jsonDecode(body) as Map<String, dynamic>;
        }
        final cloudflare = code == 429 &&
            (body.contains('cloudflare') ||
                body.contains('1015') ||
                !body.trimLeft().startsWith('{'));
        if (cloudflare) {
          // Cloudflare (1015) — an IP-level block, nothing to do with this key.
          // NB it is JSON (problem+json) when we send Accept: application/json,
          // so "not JSON" alone does NOT identify it.
          _okStreak = 0;
          globalGap = Duration(
              microseconds: (globalGap.inMicroseconds * 3 ~/ 2).clamp(0, 3000000));
          cfBlocks++;
          _cfStrikes++;
          final pause = Duration(
              seconds: (90 * (1 << (_cfStrikes - 1).clamp(0, 4))).clamp(90, 900));
          _pausedUntil = DateTime.now().add(pause);
          slot.nextFree = DateTime.now(); // the key was not at fault
          stderr.writeln('  Cloudflare rate limit (IP) — all workers pause '
              '${pause.inSeconds}s');
          attempt--; // a Cloudflare pause must not eat the retry budget
          if (++cfWaits > 400) throw Exception('Cloudflare keeps blocking $path');
          continue;
        }
        if (code == 429) {
          slot.rateLimited++;
          final ra = int.tryParse(res.headers.value('retry-after') ?? '');
          slot.nextFree =
              DateTime.now().add(Duration(seconds: ra == null ? 90 : ra + 1));
          lastErr = 'HTTP 429';
          continue; // straight to the next key
        }
        if (code == 401 || code == 403) {
          slot.revoked = true;
          stderr.writeln('  key #${slot.index + 1} rejected (HTTP $code) — '
              'dropped; $live keys left');
          lastErr = 'HTTP $code';
          continue;
        }
        if (code == 404) throw StateError('HTTP 404 on $path');
        lastErr = 'HTTP $code';
        await Future.delayed(Duration(seconds: 2 * (attempt + 1)));
      } on StateError {
        rethrow;
      } on SocketException catch (e) {
        codes['socket'] = (codes['socket'] ?? 0) + 1;
        lastErr = e;
        await Future.delayed(Duration(seconds: 3 * (attempt + 1)));
      } on TimeoutException catch (e) {
        codes['timeout'] = (codes['timeout'] ?? 0) + 1;
        lastErr = e;
      } on HttpException catch (e) {
        lastErr = e;
        await Future.delayed(Duration(seconds: 3 * (attempt + 1)));
      }
    }
    throw Exception('gave up on $path after retries: $lastErr');
  }

  /// Walk every page of a list endpoint.
  Future<List<Map<String, dynamic>>> getAll(String path,
      [Map<String, Object> query = const {}]) async {
    final out = <Map<String, dynamic>>[];
    var page = 1;
    while (page <= 40) {
      final json = await get(path, {...query, 'page': '$page'});
      out.addAll((json['data'] as List).whereType<Map<String, dynamic>>());
      final last =
          ((json['meta'] as Map<String, dynamic>?)?['last_page'] as num?)
                  ?.toInt() ??
              1;
      if (page >= last) break;
      page++;
    }
    return out;
  }

  /// One line per key — usage only, never the token.
  String summary() {
    final b = StringBuffer(
        'Key pool: $requests requests across $size keys ($live live)\n');
    for (final s in _slots) {
      b.writeln('  key #${(s.index + 1).toString().padLeft(2)}  '
          '${s.uses.toString().padLeft(6)} uses'
          '${s.rateLimited > 0 ? '  ${s.rateLimited}× rate-limited' : ''}'
          '${s.revoked ? '  REVOKED' : ''}');
    }
    return b.toString();
  }

  void close() => _http.close(force: true);
}
