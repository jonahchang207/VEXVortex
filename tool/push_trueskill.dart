// VEX Vortex — precompute TrueSkill → Supabase, one board per season.
//
// Fetches EVERY event of the newest N seasons (disk-cached, resumable),
// replays each season's matches chronologically with standard Microsoft
// TrueSkill parameters (comparable with community sites; seasons never mix),
// and upserts one row per team per season into `trueskill_ratings`.
//
//   dart run tool/push_trueskill.dart                 (newest 5 seasons)
//   dart run tool/push_trueskill.dart --last=2
//   dart run tool/push_trueskill.dart --season=197    (one specific season)
//   dart run tool/push_trueskill.dart --push-pending  (retry queued uploads)
//
// Keys: round-robin pool (see tool/key_pool.dart) loaded from
// %LOCALAPPDATA%\VexVortexLab\keys.csv, --keys=<file>, or a single VEX_KEY.
// Events are fetched by several workers sharing the pool, so every key carries
// an equal share and a rate-limited key is simply skipped.
//
// Also mirrors the raw data into the MacServer's Supabase (public.* cache
// tables from docs/SUPABASE_MACSERVER.sql): seasons, all VRC teams, every
// event, every match of every round, and every event's skills runs.
//   --no-mirror            skip the cache mirror, TrueSkill only
//   --no-teams             skip the (global) teams pass
//   --mirror-matches=N     only mirror matches+skills for the N newest seasons
//                          with matches (default: all)
//   --workers=N --gap-ms=N pacing (defaults 6 workers, 2000 ms per key)
//   --rps=N                total request cap (default 2.2/s — Cloudflare
//                          rate-limits the source IP, see key_pool.dart)
//   --local-db             run on the MacServer itself (docker exec, no ssh)
//   VEXLAB_DIR / --keys    cache+queue dir / key file (Linux defaults ~/vexvortex-lab)
//
// Writes that fail are queued to %LOCALAPPDATA%\VexVortexLab\pending*.json and
// replayed with --push-pending.

import 'dart:convert';
import 'dart:io';

import 'package:vex_vortex/models/event.dart';
import 'package:vex_vortex/models/match.dart';
import 'package:vex_vortex/models/season.dart';
import 'package:vex_vortex/models/skill.dart';
import 'package:vex_vortex/models/team.dart';
import 'package:vex_vortex/utils/trueskill.dart';

import 'key_pool.dart';

// Write target: the self-hosted Supabase on the MacServer (the cloud project is
// retired). Rows are bulk-upserted straight into Postgres through
//   ssh <MACSERVER_SSH> docker exec -i supabase-db psql ...
// over Tailscale SSH. That needs NO API key or password — the admin login is
// already in the docker group — so no service_role secret ever leaves the Mac.
//   MACSERVER_SSH   default admin@macserver-1
String get _sshTarget =>
    Platform.environment['MACSERVER_SSH'] ?? 'admin@macserver-1';

/// `--local-db`: this process runs ON the MacServer, so talk to Postgres with
/// `docker exec` directly instead of ssh-ing to ourselves.
var _localDb = false;

late KeyPool _pool;
var _workers = 6;
var _mirror = true;
var _mirrorSeasonsLeft = 1 << 30; // seasons-with-matches allowed to mirror

/// Working dir for the disk cache + pending queues. Forward slashes work on
/// Windows and Linux alike.
String get _labBase {
  final e = Platform.environment;
  if (e['VEXLAB_DIR'] != null) return e['VEXLAB_DIR']!;
  if (e['LOCALAPPDATA'] != null) {
    return '${e['LOCALAPPDATA']!.replaceAll(r'\', '/')}/VexVortexLab';
  }
  return '${e['HOME'] ?? '.'}/vexvortex-lab';
}

// ── Postgres upsert over SSH (buffered, with a pending-queue fallback) ─────

const _pk = {
  'seasons': ['id'],
  'events': ['id'],
  'teams': ['id'],
  'event_matches': ['id'],
  'team_skills': ['id'],
  'trueskill_ratings': ['season_id', 'team_id'],
};

/// One bulk upsert: a single `insert … select … from jsonb_populate_recordset`
/// statement per call. Returns null on success, else Postgres' own words.
Future<String?> _sqlUpsert(
    String table, List<Map<String, dynamic>> rows) async {
  if (rows.isEmpty) return null;
  final pk = _pk[table]!;
  // De-dupe on the key (last wins): ON CONFLICT cannot touch a row twice.
  final byKey = <String, Map<String, dynamic>>{
    for (final r in rows) pk.map((k) => '${r[k]}').join('|'): r,
  };
  final list = byKey.values.toList();
  final cols = {for (final r in list) ...r.keys}.toList();
  final colList = cols.map((c) => '"$c"').join(', ');
  final set = cols
      .where((c) => !pk.contains(c))
      .map((c) => '"$c" = excluded."$c"')
      .join(', ');
  // Dollar-quoted with a tag no VEX payload will contain; the JSON travels as
  // data, never as SQL syntax.
  final json = jsonEncode(list);
  if (json.contains(r'$vxq9$')) return 'payload contains the quote tag';
  final sql = 'insert into public.$table ($colList) '
      'select $colList from jsonb_populate_recordset('
      'null::public.$table, \$vxq9\$$json\$vxq9\$::jsonb) '
      'on conflict (${pk.map((k) => '"$k"').join(', ')}) do update set $set;\n';
  for (var attempt = 0; attempt < 3; attempt++) {
    final p = _localDb
        ? await Process.start('docker', [
            'exec', '-i', 'supabase-db', 'psql', '-U', 'postgres', '-d',
            'postgres', '-v', 'ON_ERROR_STOP=1', '-q', '-f', '-',
          ])
        : await Process.start('ssh', [
            '-o', 'BatchMode=yes', '-o', 'ConnectTimeout=20', _sshTarget,
            'docker exec -i supabase-db psql -U postgres -d postgres '
                '-v ON_ERROR_STOP=1 -q -f -',
          ]);
    p.stdin.write(sql);
    await p.stdin.close();
    final err = p.stderr.transform(utf8.decoder).join();
    p.stdout.drain<void>();
    final code = await p.exitCode;
    final msg = (await err).trim();
    if (code == 0) return null;
    if (attempt == 2) {
      return 'psql exit $code: ${msg.length > 300 ? msg.substring(0, 300) : msg}';
    }
    await Future.delayed(Duration(seconds: 5 * (attempt + 1)));
  }
  return 'unreachable';
}

/// Per-table write buffer, flushed at [_flushAt] rows — one ssh round-trip per
/// ~thousands of rows instead of one per event.
final _buffers = <String, List<Map<String, dynamic>>>{};
final _flushAt = {'event_matches': 4000, 'team_skills': 4000, 'teams': 4000};
var _rowsWritten = <String, int>{};

Future<void> _queueToDisk(String table, List<Map<String, dynamic>> rows) async {
  File('$_labBase/pending2_${table}_${DateTime.now().microsecondsSinceEpoch}.json')
    ..createSync(recursive: true)
    ..writeAsStringSync(jsonEncode({'table': table, 'rows': rows}));
}

Future<String?> _upsertTable(
    String table, List<Map<String, dynamic>> rows) async {
  final err = await _sqlUpsert(table, rows);
  if (err == null) {
    _rowsWritten[table] = (_rowsWritten[table] ?? 0) + rows.length;
  } else {
    await _queueToDisk(table, rows);
  }
  return err;
}

/// Add rows to [table]'s buffer; write when it is full. Safe with concurrent
/// workers (single isolate): the buffer is swapped out before the await.
Future<void> _buffered(String table, List<Map<String, dynamic>> rows) async {
  if (!_mirror || rows.isEmpty) return;
  final buf = _buffers.putIfAbsent(table, () => []);
  buf.addAll(rows);
  if (buf.length >= (_flushAt[table] ?? 1000)) await _flush(table);
}

Future<void> _flush(String table) async {
  final buf = _buffers[table];
  if (buf == null || buf.isEmpty) return;
  final take = List<Map<String, dynamic>>.of(buf);
  buf.clear();
  final err = await _upsertTable(table, take);
  if (err != null) {
    stdout.writeln('  ⚠ ${take.length} $table rows queued to disk: $err');
  }
}

Future<void> _flushAll() async {
  for (final t in _buffers.keys.toList()) {
    await _flush(t);
  }
}

/// Immediate (unbuffered) mirror write: never fatal, never silent.
Future<void> _mirrorWrite(
    String table, List<Map<String, dynamic>> rows, String what) async {
  if (!_mirror || rows.isEmpty) return;
  final err = await _upsertTable(table, rows);
  stdout.writeln(err == null
      ? '  ↳ mirrored ${rows.length} $what → $table'
      : '  ⚠ mirror of $what → $table failed (queued): $err');
}

Future<void> _pushOrQueue(
    int seasonId, String name, List<Map<String, dynamic>> rows) async {
  // _upsertTable already queues a failed batch to disk for --push-pending.
  final err = await _upsertTable('trueskill_ratings', rows);
  stdout.writeln(err == null
      ? '  ✔ $name: ${rows.length} team ratings live on the MacServer'
      : '  ⚠ $name: write failed, ${rows.length} rows queued ($err)');
}

Future<void> _pushPending() async {
  final dir = Directory(_labBase);
  if (!dir.existsSync()) return;
  final files = dir
      .listSync()
      .whereType<File>()
      .where((f) =>
          f.path.contains('pending_') || f.path.contains('pending2_'))
      .toList();
  if (files.isEmpty) {
    stdout.writeln('No pending uploads.');
    return;
  }
  for (final f in files) {
    final decoded = jsonDecode(f.readAsStringSync());
    // pending2_*: {table, rows} (any table). pending_*: bare TrueSkill rows.
    final table =
        decoded is Map ? decoded['table'] as String : 'trueskill_ratings';
    final rows = ((decoded is Map ? decoded['rows'] : decoded) as List)
        .whereType<Map<String, dynamic>>()
        .toList();
    if (await _sqlUpsert(table, rows) == null) {
      stdout.writeln('✔ uploaded ${rows.length} rows from ${f.path}');
      f.deleteSync();
    } else {
      stdout.writeln('⚠ still failing for ${f.path}');
    }
  }
}

// ── per-season compute ─────────────────────────────────────────────────────

class TeamAgg {
  String number;
  TrueSkillRating rating;
  int played = 0;
  TeamAgg(this.number, this.rating);
}

Future<void> pushSeason(int seasonId, String seasonName) async {
  stdout.writeln('════ $seasonName (id $seasonId) ════');
  final cacheDir = Directory('$_labBase/cache/$seasonId')
    ..createSync(recursive: true);

  // V5 Robotics Competition only (program 1). VEX IQ / VEX U / AI are never
  // requested, and anything that comes back tagged otherwise is dropped.
  final events = (await _pool
          .getAll('/events', {'season[]': '$seasonId', 'program[]': '1'}))
      .where((e) {
    final p = (e['program'] as Map<String, dynamic>?)?['id'];
    return p == null || p == 1;
  }).toList();
  events.sort((a, b) =>
      (a['start'] as String? ?? '').compareTo(b['start'] as String? ?? ''));
  stdout.writeln('  ${events.length} events');

  // Cache mirror, part 1: events (their season row was written in main()).
  // Must land before any event_matches row — that table has an FK to events.
  await _mirrorWrite(
      'events',
      [for (final e in events) VexEvent.fromJson(e).toSupabaseRow()],
      'events');
  final mirrorMatches = _mirror && _mirrorSeasonsLeft > 0;

  final all =
      <({int time, List<int> red, List<int> blue, int rs, int bs})>[];
  final numbers = <int, String>{};
  var done = 0;

  // Per-event work shared by [_workers] concurrent workers. Dart is
  // single-threaded, so mutating `all`/`numbers`/`done` between awaits is safe.
  Future<void> processEvent(Map<String, dynamic> e) async {
    final id = (e['id'] as num).toInt();
    // An event that hasn't started has no matches and no skills — don't spend
    // two API calls (of a Cloudflare-capped budget) finding that out.
    final startsAt = DateTime.tryParse(e['start'] as String? ?? '');
    if (startsAt != null && startsAt.isAfter(DateTime.now())) {
      done++;
      return;
    }
    final cacheFile = File('${cacheDir.path}/ts_$id.json');
    // A cache entry is trustworthy only if it was written AFTER the event
    // ended (+1 day for late score corrections). One fetched mid-event, or for
    // an upcoming event, is refetched — otherwise a live event would stay
    // frozen at whatever it looked like the first time we saw it.
    final endsAt = DateTime.tryParse(e['end'] as String? ?? '');
    bool cacheFresh(File f) =>
        f.existsSync() &&
        (endsAt == null ||
            f.lastModifiedSync().isAfter(endsAt.add(const Duration(days: 1))));
    List<Map<String, dynamic>> rows;
    try {
      if (cacheFresh(cacheFile)) {
        rows = (jsonDecode(cacheFile.readAsStringSync()) as List)
            .whereType<Map<String, dynamic>>()
            .toList();
      } else {
        rows = <Map<String, dynamic>>[];
        final divisions = (e['divisions'] as List? ?? const [])
            .whereType<Map<String, dynamic>>();
        for (final d in divisions) {
          rows.addAll(await _pool.getAll(
              '/events/$id/divisions/${(d['id'] as num?)?.toInt() ?? 1}/matches'));
        }
        cacheFile.writeAsStringSync(jsonEncode(rows));
      }
    } catch (err) {
      stdout.writeln('  skip event $id: $err');
      done++;
      return;
    }
    if (mirrorMatches && rows.isNotEmpty) {
      // Every round (practice/qual/elim) — consumers filter with
      // VexMatch.isQualification; the corpus keeps the raw truth.
      await _buffered('event_matches',
          [for (final r in rows) VexMatch.fromJson(r).toSupabaseRow()]);
    }
    if (mirrorMatches) {
      // Skills runs for the same event (feeds the Skills leaderboard offline).
      try {
        final skFile = File('${cacheDir.path}/sk_$id.json');
        List<Map<String, dynamic>> sk;
        if (cacheFresh(skFile)) {
          sk = (jsonDecode(skFile.readAsStringSync()) as List)
              .whereType<Map<String, dynamic>>()
              .toList();
        } else {
          sk = await _pool.getAll('/events/$id/skills');
          skFile.writeAsStringSync(jsonEncode(sk));
        }
        await _buffered('team_skills', [
          for (final r in sk)
            SkillRun.fromJson(r).toSupabaseRow()..['season_id'] ??= seasonId,
        ]);
      } catch (err) {
        stdout.writeln('  skills for event $id not mirrored: $err');
      }
    }
    for (final row in rows) {
      final m = VexMatch.fromJson(row);
      // Qualifications only — see VexMatch.isQualification. Ratings seeded
      // before this filter existed included practice + elimination matches
      // and are therefore wrong; re-run this tool to replace them.
      if (!m.isQualification) continue;
      if (!m.hasResult) continue;
      final red = m.red, blue = m.blue;
      if (red == null || blue == null) continue;
      final rs = red.score, bs = blue.score;
      if (rs == null || bs == null) continue;
      if (red.teams.isEmpty || blue.teams.isEmpty) continue;
      for (final t in [...red.teams, ...blue.teams]) {
        if (t.team.name.isNotEmpty) numbers[t.team.id] = t.team.name;
      }
      all.add((
        time: (m.started ?? m.scheduled ?? DateTime.now())
                .millisecondsSinceEpoch ~/
            60000,
        red: red.teams.map((t) => t.team.id).toList(),
        blue: blue.teams.map((t) => t.team.id).toList(),
        rs: rs,
        bs: bs,
      ));
    }
    done++;
    if (done % 50 == 0) {
      stdout.writeln('  $done/${events.length} events · ${all.length} '
          'matches · ${_pool.requests} requests total · ${_pool.codes}');
    }
  }

  var nextEvent = 0;
  Future<void> worker() async {
    while (true) {
      final i = nextEvent++;
      if (i >= events.length) return;
      await processEvent(events[i]);
    }
  }

  await Future.wait([for (var w = 0; w < _workers; w++) worker()]);
  await _flushAll();
  if (mirrorMatches && all.isNotEmpty) _mirrorSeasonsLeft--;
  all.sort((a, b) => a.time.compareTo(b.time));
  stdout.writeln('  replaying ${all.length} matches…');

  final teams = <int, TeamAgg>{};
  for (final m in all) {
    List<TrueSkillRating> of(List<int> ids) => [
          for (final id in ids)
            (teams[id] ??=
                    TeamAgg(numbers[id] ?? '#$id', const TrueSkillRating()))
                .rating,
        ];
    final (List<TrueSkillRating> upA, List<TrueSkillRating> upB) =
        m.rs >= m.bs
            ? TrueSkill.rateTwoTeams(of(m.red), of(m.blue), draw: m.rs == m.bs)
            : TrueSkill.rateTwoTeams(of(m.blue), of(m.red));
    final newRed = m.rs >= m.bs ? upA : upB;
    final newBlue = m.rs >= m.bs ? upB : upA;
    for (final (i, id) in m.red.indexed) {
      teams[id]!
        ..rating = newRed[i]
        ..played += 1;
    }
    for (final (i, id) in m.blue.indexed) {
      teams[id]!
        ..rating = newBlue[i]
        ..played += 1;
    }
  }

  final rows = [
    for (final e in teams.entries)
      {
        'season_id': seasonId,
        'team_id': e.key,
        'team_number': e.value.number,
        'mu': double.parse(e.value.rating.mu.toStringAsFixed(3)),
        'sigma': double.parse(e.value.rating.sigma.toStringAsFixed(3)),
        'played': e.value.played,
        'updated_at': DateTime.now().toUtc().toIso8601String(),
      },
  ];
  stdout.writeln('  ${teams.length} teams rated');
  await _pushOrQueue(seasonId, seasonName, rows);
}

/// Every VRC team ever registered, page by page (a global list — ~hundreds of
/// pages — so it is streamed into the write buffer instead of held in memory).
Future<void> _mirrorTeams() async {
  stdout.writeln('════ teams (all VRC) ════');
  var page = 1, last = 1, total = 0;
  while (page <= last) {
    final json = await _pool.get('/teams', {'program[]': '1', 'page': '$page'});
    last = ((json['meta'] as Map<String, dynamic>?)?['last_page'] as num?)
            ?.toInt() ??
        1;
    final data = (json['data'] as List).whereType<Map<String, dynamic>>();
    await _buffered(
        'teams', [for (final t in data) Team.fromJson(t).toSupabaseRow()]);
    total += data.length;
    if (page % 25 == 0) stdout.writeln('  teams page $page/$last · $total rows');
    page++;
  }
  await _flush('teams');
  stdout.writeln('  $total teams mirrored');
}

// ── main ───────────────────────────────────────────────────────────────────

Future<void> main(List<String> args) async {
  final argMap = {
    for (final a in args.where((a) => a.startsWith('--') && a.contains('=')))
      a.split('=')[0]: a.split('=').sublist(1).join('='),
  };
  if (args.contains('--push-pending')) {
    await _pushPending();
    return;
  }
  _localDb = args.contains('--local-db');
  _pool = KeyPool.load(argMap);
  _workers = int.tryParse(argMap['--workers'] ?? '') ?? 6;
  _mirror = !args.contains('--no-mirror');
  _mirrorSeasonsLeft =
      int.tryParse(argMap['--mirror-matches'] ?? '') ?? (1 << 30);
  stdout.writeln('Key pool: ${_pool.size} keys, $_workers workers, '
      '${_pool.gap.inMilliseconds} ms per-key gap, '
      '${_pool.globalGap.inMilliseconds} ms global gap → '
      '${_localDb ? 'local docker' : _sshTarget}');

  // Verify the write path BEFORE spending thousands of API requests on it.
  final ping = _localDb
      ? await Process.run('docker', [
          'exec', 'supabase-db', 'psql', '-U', 'postgres', '-d', 'postgres',
          '-Atc', 'select count(*) from public.events',
        ])
      : await Process.run('ssh', [
          '-o', 'BatchMode=yes', '-o', 'ConnectTimeout=20', _sshTarget,
          'docker exec supabase-db psql -U postgres -d postgres -Atc '
              '"select count(*) from public.events"',
        ]);
  if (ping.exitCode != 0) {
    stderr.writeln('Cannot reach the MacServer database over ssh '
        '($_sshTarget): ${ping.stderr}'
        'If Tailscale asked for a browser check, approve it and retry.');
    exit(2);
  }
  stdout.writeln('MacServer DB reachable; public.events has '
      '${(ping.stdout as String).trim()} rows.');

  List<(int, String)> targets;
  if (argMap.containsKey('--season')) {
    targets = [(int.parse(argMap['--season']!), 'season ${argMap['--season']}')];
  } else {
    final seasons = await _pool.getAll('/seasons', {'program[]': '1'});
    seasons.sort((a, b) => ((b['years_start'] as num?) ?? 0)
        .compareTo(((a['years_start'] as num?) ?? 0)));
    await _mirrorWrite('seasons',
        [for (final s in seasons) Season.fromJson(s).toSupabaseRow()], 'seasons');
    if (_mirror && !args.contains('--no-teams')) await _mirrorTeams();
    // --all = every season in the program's history (newest first, so the
    // boards people actually look at land earliest). Otherwise --last=N.
    final lastN = args.contains('--all')
        ? seasons.length
        : int.tryParse(argMap['--last'] ?? '') ?? 5;
    targets = [
      for (final s in seasons.take(lastN))
        ((s['id'] as num).toInt(), s['name'] as String),
    ];
  }
  stdout.writeln('Seasons to compute (each independent): '
      '${targets.map((t) => t.$2).join(' · ')}');

  for (final (id, name) in targets) {
    try {
      await pushSeason(id, name);
    } catch (e) {
      stdout.writeln('  ✖ $name failed: $e — continuing with next season');
    }
  }
  await _flushAll();
  stdout.writeln('Rows written to the MacServer this run: $_rowsWritten');
  stdout.write(_pool.summary());
  stdout.writeln('ALL DONE (${_pool.requests} API requests this run).');
  _pool.close();
  exit(0);
}
