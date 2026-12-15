// VEX Vortex — the predictor daemon (runs on the MacServer, unattended).
//
// Prices every match of every event in the CURRENT season with the same
// PredictionEngine + neural net the app uses (so a number here is the number a
// user sees), and keeps the answers in Postgres for anyone to read:
//
//   live events      re-predicted every minute from fresh API data
//   upcoming events  (starting within 3 days) polled every 30 min until a
//                    schedule exists, then priced as soon as it does
//   past events      replayed from the Mac's own database — no API calls —
//                    using only what was knowable before each match
//
// Tables (docs/SUPABASE_PREDICTIONS.sql): match_predictions (with a FROZEN
// pre-match probability so accuracy can be scored honestly), event_predictions
// (projected final ranks), prediction_status, view prediction_accuracy.
// Live polls also upsert the raw matches/skills they fetch into the mirror, so
// the database stays current without a separate resync.
//
//   vex_predictor --local-db            run forever (what cron starts)
//   vex_predictor --local-db --once     one pass over everything, then exit
//   vex_predictor --event=64926 --once  just one event (debugging)
//
// API budget: events.vex.com is Cloudflare-limited PER SOURCE IP (see
// key_pool.dart), so every call goes through the shared adaptive key pool
// (default 0.7 req/s). Live polls are scheduled by "how overdue", so when more
// events are live than the budget allows, every event slows down evenly
// instead of some going dark.

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;

import 'package:vex_vortex/models/event.dart';
import 'package:vex_vortex/models/match.dart';
import 'package:vex_vortex/models/ranking.dart';
import 'package:vex_vortex/models/skill.dart';
import 'package:vex_vortex/services/corpus_replay.dart';
import 'package:vex_vortex/services/engine_params.dart';
import 'package:vex_vortex/services/prediction_service.dart';
import 'package:vex_vortex/utils/nn.dart';
import 'package:vex_vortex/utils/trueskill.dart';

import 'package:vex_vortex/services/feed_key.dart';

import 'key_pool.dart';

// ───────────────────────────── configuration ────────────────────────────────

// The server is the apps' ONLY source of VEX data (lib/services/
// server_feed.dart): events running today are re-pulled every minute,
// everything else clients read is refreshed once it is 5 minutes old.
const _liveEvery = Duration(seconds: 60);
const _liveQuietEvery = Duration(minutes: 10); // live window but no schedule / long settled
const _liveIdleEvery = Duration(seconds: 60); // between rounds: still every minute
const _upcomingEvery = Duration(minutes: 30);
const _upcomingQuietEvery = Duration(hours: 3);
const _rankingsEveryLive = Duration(seconds: 60);
const _skillsEveryLive = Duration(minutes: 5);
const _extrasEveryLive = Duration(minutes: 5); // teams + awards of a live event
const _catalogReload = Duration(minutes: 10);
const _catalogApiSync = Duration(minutes: 5);
const _feedRefresh = Duration(minutes: 5); // what clients read, at most this old
const _feedLiveRefresh = Duration(seconds: 50); // today's events
const _prewarmTeams = Duration(hours: 6); // upcoming events' registered teams
const _seasonRefresh = Duration(minutes: 30); // the board's floor: rebuilt this often regardless
// ...and sooner than that whenever a poll sees new qualification results: the
// board (`trueskill_ratings`) is rebuilt at most this often while matches are
// being played. The rebuild replays the whole season in this isolate, so it is
// debounced rather than run per match.
const _boardDebounce = Duration(minutes: 5);
const _maxJobs = 2;
const _retroRebuildEvery = 4; // matches between engine rebuilds in a replay

var _local = false;
late KeyPool _pool;
String get _ssh => Platform.environment['MACSERVER_SSH'] ?? 'admin@macserver-1';
String get _labDir {
  final e = Platform.environment;
  if (e['VEXLAB_DIR'] != null) return e['VEXLAB_DIR']!;
  if (e['LOCALAPPDATA'] != null) {
    return '${e['LOCALAPPDATA']!.replaceAll(r'\', '/')}/VexVortexLab';
  }
  return '${e['HOME'] ?? '.'}/vexvortex-lab';
}

/// Identifies a set of weights (stable FNV-1a; Dart's String.hashCode is not
/// stable across runs). Every stored prediction carries the version that
/// made it, so live accuracy can be read per model.
String _versionOf(String? weights) {
  if (weights == null) return 'baseline';
  var h = 0x811c9dc5;
  for (final c in weights.codeUnits) {
    h = ((h ^ c) * 0x01000193) & 0xffffffff;
  }
  return 'nn-${h.toRadixString(16)}';
}

/// The net every prediction uses: the shipped weights until this season's
/// own results train a better one ([_maybeRetrain]), which then also loads
/// on restart ([_loadRelease]).
MatchNet _net = MatchNet.active();
String _modelVersion =
    _versionOf(MatchNet.isTrained ? MatchNet.trainedWeights : null);

void log(String m) {
  final t = DateTime.now().toIso8601String().substring(11, 19);
  stderr.writeln('[$t] $m'); // unbuffered: a daemon's log must survive a kill
}

// ───────────────────────────── Postgres access ──────────────────────────────

Future<Process> _psql() => _local
    ? Process.start('docker', [
        'exec', '-i', 'supabase-db', 'psql', '-U', 'postgres', '-d',
        'postgres', '-At', '-v', 'ON_ERROR_STOP=1', '-q', '-f', '-',
      ])
    : Process.start('ssh', [
        '-o', 'BatchMode=yes', '-o', 'ConnectTimeout=20', _ssh,
        'docker exec -i supabase-db psql -U postgres -d postgres -At '
            '-v ON_ERROR_STOP=1 -q -f -',
      ]);

/// Runs [sql]; returns (stdout, error). Error is null on success.
Future<(String, String?)> _run(String sql) async {
  for (var attempt = 0; attempt < 3; attempt++) {
    final p = await _psql();
    p.stdin.write(sql);
    await p.stdin.close();
    final out = p.stdout.transform(utf8.decoder).join();
    final err = p.stderr.transform(utf8.decoder).join();
    final code = await p.exitCode;
    final o = await out, e = (await err).trim();
    if (code == 0) return (o, null);
    if (attempt == 2) {
      return (o, 'psql exit $code: ${e.length > 300 ? e.substring(0, 300) : e}');
    }
    await Future.delayed(Duration(seconds: 3 * (attempt + 1)));
  }
  return ('', 'unreachable');
}

/// Rows as JSON maps from a query that selects `row_to_json(t)::text`.
Future<List<Map<String, dynamic>>> _query(String sql) async {
  final (out, err) = await _run(sql);
  if (err != null) throw Exception(err);
  return [
    for (final line in const LineSplitter().convert(out))
      if (line.trim().startsWith('{')) jsonDecode(line) as Map<String, dynamic>,
  ];
}

/// Bulk upsert via jsonb_populate_recordset. [setExpr] overrides how a column
/// is updated on conflict (SQL over `excluded.` and the table name).
Future<String?> _upsert(
  String table,
  List<Map<String, dynamic>> rows,
  List<String> pk, {
  Map<String, String> setExpr = const {},
}) async {
  if (rows.isEmpty) return null;
  for (var i = 0; i < rows.length; i += 1000) {
    final chunk = rows.sublist(i, i + 1000 > rows.length ? rows.length : i + 1000);
    final byKey = <String, Map<String, dynamic>>{
      for (final r in chunk) pk.map((k) => '${r[k]}').join('|'): r,
    };
    final list = byKey.values.toList();
    final cols = {for (final r in list) ...r.keys}.toList();
    final colList = cols.map((c) => '"$c"').join(', ');
    final set = cols.where((c) => !pk.contains(c)).map((c) {
      return '"$c" = ${setExpr[c] ?? 'excluded."$c"'}';
    }).join(', ');
    final json = jsonEncode(list);
    if (json.contains(r'$vxq9$')) return 'payload contains the quote tag';
    final sql = 'insert into public.$table ($colList) '
        'select $colList from jsonb_populate_recordset('
        'null::public.$table, \$vxq9\$$json\$vxq9\$::jsonb) '
        'on conflict (${pk.map((k) => '"$k"').join(', ')}) do update set $set;\n';
    final (_, err) = await _run(sql);
    if (err != null) return err;
  }
  return null;
}

// How match_predictions rows merge. The FIRST pre-match probability wins
// forever (coalesce keeps the existing one), and a played match keeps showing
// that frozen value instead of the post-hoc number.
//
// A 'live' pre value (recorded before the match was played) is frozen forever.
// A 'retro' value is a reconstruction, so a later replay with a better method
// may re-derive it -- but it never displaces a live one.
const _keepOld =
    "public.match_predictions.pre_source = 'live' or excluded.pre_red_win_prob is null";
const _matchPredSet = {
  'red_win_prob':
      'case when excluded.played then coalesce(public.match_predictions.pre_red_win_prob, excluded.red_win_prob) else excluded.red_win_prob end',
  'pre_red_win_prob':
      'case when $_keepOld then coalesce(public.match_predictions.pre_red_win_prob, excluded.pre_red_win_prob) else excluded.pre_red_win_prob end',
  'pre_source':
      'case when $_keepOld then coalesce(public.match_predictions.pre_source, excluded.pre_source) else excluded.pre_source end',
  'pre_predicted_at':
      'case when $_keepOld then coalesce(public.match_predictions.pre_predicted_at, excluded.pre_predicted_at) else excluded.pre_predicted_at end',
};

// ───────────────────────────── event catalog ────────────────────────────────

class Ev {
  final int id;
  final String name;
  final DateTime? start, end;
  final List<int> divisions;
  Ev(this.id, this.name, this.start, this.end, this.divisions);

  factory Ev.fromRow(Map<String, dynamic> r) {
    final divs = [
      for (final d in (r['divisions'] as List? ?? const []))
        if (d is Map && d['id'] is num) (d['id'] as num).toInt(),
    ];
    return Ev(
      (r['id'] as num).toInt(),
      (r['name'] as String?) ?? '',
      DateTime.tryParse('${r['start']}')?.toUtc(),
      DateTime.tryParse('${r['end']}')?.toUtc(),
      divs.isEmpty ? const [1] : divs,
    );
  }

  // `end` is local midnight at the START of the last day, so the window runs a
  // day past it, plus slack for time zones and late matches.
  bool isLive(DateTime now) =>
      start != null &&
      end != null &&
      now.isAfter(start!.subtract(const Duration(hours: 3))) &&
      now.isBefore(end!.add(const Duration(hours: 30)));

  bool isUpcoming(DateTime now) =>
      start != null &&
      now.isBefore(start!.subtract(const Duration(hours: 3))) &&
      start!.difference(now) < const Duration(hours: 72);

  bool isPast(DateTime now) =>
      end != null && now.isAfter(end!.add(const Duration(hours: 30)));
}

class EvState {
  DateTime lastPoll = DateTime.fromMillisecondsSinceEpoch(0);
  DateTime? lastSkills;
  DateTime? lastExtras; // teams + awards into the feed
  DateTime? lastTeamsPrewarm;
  final Map<int, DateTime> lastRankings = {};
  final Map<int, List<Ranking>> rankings = {};
  List<SkillRun> skills = const [];
  int emptyPolls = 0;
  bool busy = false;
  int playedCount = -1; // played matches seen at the last poll
  int qualsPlayed = -1; // ...of which qualification, as last mirrored
  DateTime lastChange = DateTime.now().toUtc(); // when that count last changed
  bool allPlayed = false; // every listed match has a result
  bool inSession = true; // a match was just played or one is about to start
  bool activeToday = true; // a result or a scheduled match within ±3 h
  bool backfilled = false; // live event: replayed the already-played matches once
  DateTime retryRetroAfter = DateTime.fromMillisecondsSinceEpoch(0);
}

final _events = <int, Ev>{};
final _state = <int, EvState>{};
final _retroDone = <int>{};
int _seasonId = 0;
var _jobsRun = 0, _predictionsWritten = 0;

/// New qualification results have been mirrored since the season board
/// (`trueskill_ratings`) was last rebuilt. Cleared when a rebuild starts, so
/// results that land during one flag the next.
var _boardDirty = false;

Future<void> _loadCatalog() async {
  final seasons = await _query(
      'select row_to_json(t)::text from (select id from public.seasons '
      'where program_id = 1 order by id desc limit 1) t;');
  if (seasons.isEmpty) throw Exception('no seasons in the database');
  _seasonId = (seasons.first['id'] as num).toInt();
  final rows = await _query(
      'select row_to_json(t)::text from (select id, name, start, "end", '
      'divisions from public.events where season_id = $_seasonId '
      'and program_id = 1) t;');
  _events
    ..clear()
    ..addEntries(rows.map(Ev.fromRow).map((e) => MapEntry(e.id, e)));
  for (final id in _events.keys) {
    _state.putIfAbsent(id, EvState.new);
  }
  final done = await _query(
      'select row_to_json(t)::text from (select event_id from '
      'public.prediction_status where retro_done) t;');
  _retroDone
    ..clear()
    ..addAll(done.map((r) => (r['event_id'] as num).toInt()));
}

/// Pull the season's event list from the API into the mirror (new events,
/// changed dates, divisions). A handful of requests every few hours.
Future<void> _syncCatalogFromApi() async {
  final raw = await _pool.getAll(
      '/events', {'season[]': '$_seasonId', 'program[]': '1'});
  final rows = [
    for (final e in raw)
      if (((e['program'] as Map?)?['id'] ?? 1) == 1)
        VexEvent.fromJson(e).toSupabaseRow(),
  ];
  final err = await _upsert('events', rows, ['id']);
  log(err == null
      ? 'catalog: refreshed ${rows.length} events of season $_seasonId from the API'
      : 'catalog: write failed: $err');
}

// ───────────────────────────── server feed ──────────────────────────────────
//
// api_cache holds every VEX API response the apps read, keyed by feedKey();
// api_requests is the queue clients write when they miss or find something
// stale. This process is the only VEX API client (docs/SUPABASE_FEED.sql).

var _feedFetches = 0, _feedServed = 0;

Future<String?> _feedPut(Map<String, Map<String, dynamic>> entries,
    {int status = 200}) {
  if (entries.isEmpty) return Future.value(null);
  final nowIso = DateTime.now().toUtc().toIso8601String();
  return _upsert('api_cache', [
    for (final e in entries.entries)
      {'key': e.key, 'body': e.value, 'status': status, 'fetched_at': nowIso},
  ], ['key']);
}

int? _eventOf(String key) {
  final m = RegExp(r'^/events/(\d+)').firstMatch(key);
  return m == null ? null : int.parse(m.group(1)!);
}

/// Whether a cached answer fetched at [at] is still good enough.
bool _feedFresh(String key, DateTime? at, DateTime now) {
  if (at == null) return false;
  final age = now.difference(at);
  final id = _eventOf(key);
  if (id != null) {
    final ev = _events[id];
    // Not in the current season's catalog: a past season — it can't change.
    if (ev == null) return true;
    // Finished, and fetched after it finished: final forever.
    if (ev.isPast(now) && ev.end != null &&
        at.isAfter(ev.end!.add(const Duration(hours: 30)))) {
      return true;
    }
    if (ev.isLive(now) && (_state[id]?.activeToday ?? true)) {
      return age < _feedLiveRefresh;
    }
    return age < _feedRefresh;
  }
  final (path, q) = parseFeedKey(key);
  final seasons = q['season[]'];
  if (seasons != null && seasons.isNotEmpty &&
      !seasons.contains('$_seasonId')) {
    return true; // a team's record in a past season is final
  }
  if (path == '/seasons' || path == '/programs') {
    return age < const Duration(hours: 12);
  }
  return age < _feedRefresh;
}

Future<void> _fetchKey(String key) async {
  final (path, q) = parseFeedKey(key);
  final query = <String, Object>{
    for (final e in q.entries)
      e.key: e.key.endsWith('[]') ? e.value : e.value.first,
  };
  try {
    final body = isObjectPath(path)
        ? await _pool.get(path, query)
        : {'data': await _pool.getAll(path, query)};
    await _feedPut({key: body});
  } on StateError catch (e) {
    if (!'$e'.contains('404')) rethrow;
    await _feedPut({key: const {}}, status: 404);
  }
  _feedFetches++;
}

/// Serves the request queue: fetch what is missing or stale, drop the rest.
/// Runs beside the event scheduler; both share the key pool's request budget.
Future<void> _demandLoop() async {
  while (true) {
    var worked = false;
    try {
      final reqs = await _query(
          'select row_to_json(t)::text from (select r.key, c.fetched_at '
          'from public.api_requests r left join public.api_cache c '
          'on c.key = r.key order by r.priority desc, r.requested_at '
          'limit 8) t;');
      final done = <String>[];
      final now = DateTime.now().toUtc();
      for (final r in reqs) {
        final key = r['key'] as String;
        final at = DateTime.tryParse('${r['fetched_at'] ?? ''}')?.toUtc();
        if (isFeedKey(key) && !_feedFresh(key, at, now)) {
          try {
            await _fetchKey(key);
            worked = true;
          } catch (e) {
            log('feed: $key FAILED ${'$e'.split('\n').first}');
          }
        } else {
          _feedServed++;
        }
        done.add(key);
      }
      if (done.isNotEmpty) {
        final list = done.map((k) => "'${k.replaceAll("'", "''")}'").join(',');
        await _run('delete from public.api_requests where key in ($list);');
      }
    } catch (e) {
      log('feed queue error (continuing): ${'$e'.split('\n').first}');
      await Future.delayed(const Duration(seconds: 5));
    }
    await Future.delayed(Duration(milliseconds: worked ? 150 : 1200));
  }
}

/// Upcoming events (next 14 days): keep their registered-team lists in the
/// feed, so a pre-schedule forecast or a Teams tab never waits on a miss.
Future<void> _prewarm(DateTime now) async {
  var n = 0;
  for (final ev in _events.values) {
    if (n >= 6) break;
    final st = _state[ev.id]!;
    if (st.busy || ev.start == null || ev.isLive(now)) continue;
    final until = ev.start!.difference(now);
    if (until.isNegative || until > const Duration(days: 14)) continue;
    if (st.lastTeamsPrewarm != null &&
        now.difference(st.lastTeamsPrewarm!) < _prewarmTeams) {
      continue;
    }
    st.lastTeamsPrewarm = now;
    try {
      await _fetchKey(feedKey('/events/${ev.id}/teams'));
      n++;
    } catch (e) {
      log('prewarm ${ev.id} FAILED ${'$e'.split('\n').first}');
    }
  }
}

// ───────────────────────────── season form ──────────────────────────────────

// Every team's season TrueSkill rating + qualification-match count from the
// events that have FINISHED (left the live window). Live and upcoming events
// are predicted from this -- never including their own results.
final _seasonNowR = <int, TrueSkillRating>{};
final _seasonNowN = <int, int>{};
// Past events: their strictly pre-event values (ratings from events that had
// ended before they started), so replays score honestly.
final _exactPriors = <int, (Map<int, TrueSkillRating>, Map<int, int>)>{};
var _publishedPastPriors = '';
var _publishedSeasonForm = '';

/// An event counts as finished for season form once its results are all in:
/// every listed match played and nothing new for three hours — instead of
/// waiting the 30 hours past its end date that [Ev.isPast] does, which kept a
/// Saturday tournament out of everyone's form until Monday. A multi-day event
/// that pauses overnight may count early and drop out again when day two
/// arrives; season form is rebuilt from scratch each time, so nothing is
/// counted twice.
bool _settled(int id, DateTime now) {
  final st = _state[id], ev = _events[id];
  return st != null &&
      ev != null &&
      st.allPlayed &&
      st.playedCount > 0 &&
      now.difference(st.lastChange) >= const Duration(hours: 3) &&
      (ev.start == null || now.isAfter(ev.start!));
}

/// Rebuild season form from the mirror in one pass over the season's
/// qualification matches. Also refreshes the season TrueSkill leaderboard
/// (`trueskill_ratings`, standard parameters so it stays comparable with
/// community sites) and publishes `event_priors` for the app and website.
Future<void> _refreshSeason() async {
  final sw = Stopwatch()..start();
  final rows = await _query(
      'select row_to_json(t)::text from (select m.* from public.event_matches m '
      'join public.events e on e.id = m.event_id where e.season_id = $_seasonId '
      'and m.round = 2) t;');
  final byEvent = <int, List<VexMatch>>{};
  for (final r in rows) {
    final m = VexMatch.fromSupabaseRow(r);
    byEvent.putIfAbsent(m.event.id, () => []).add(m);
  }
  final now = DateTime.now().toUtc();
  DateTime endOf(int id) =>
      _events[id]?.end ?? _events[id]?.start ?? DateTime.utc(1970);
  DateTime startOf(int id) => _events[id]?.start ?? DateTime.utc(1970);

  final ended = byEvent.keys
      .where((id) => (_events[id]?.isPast(now) ?? false) || _settled(id, now))
      .toList()
    ..sort((a, b) => endOf(a).compareTo(endOf(b)));
  final endedKey = ([...ended]..sort()).join(',');
  final targets = [...ended]..sort((a, b) => startOf(a).compareTo(startOf(b)));

  final r = <int, TrueSkillRating>{}, n = <int, int>{};
  final exact = <int, (Map<int, TrueSkillRating>, Map<int, int>)>{};
  var k = 0;
  for (final t in targets) {
    while (k < ended.length && endOf(ended[k]).isBefore(startOf(t))) {
      CorpusReplay.absorbSeason(byEvent[ended[k]]!, r, n, EngineParams.defaults);
      k++;
    }
    exact[t] = CorpusReplay.priorsFor(byEvent[t]!, r, n);
  }
  for (; k < ended.length; k++) {
    CorpusReplay.absorbSeason(byEvent[ended[k]]!, r, n, EngineParams.defaults);
  }
  _seasonNowR
    ..clear()
    ..addAll(r);
  _seasonNowN
    ..clear()
    ..addAll(n);
  _exactPriors
    ..clear()
    ..addAll(exact);

  // Past events' pre-event values only change when another event finishes, so
  // skip the write when nothing new was absorbed.
  final nowIso = now.toIso8601String();
  if (endedKey != _publishedPastPriors) {
    final out = <Map<String, dynamic>>[
      for (final e in exact.entries)
        for (final id in e.value.$1.keys)
          {
            'event_id': e.key,
            'team_id': id,
            'mu': double.parse(e.value.$1[id]!.mu.toStringAsFixed(4)),
            'sigma': double.parse(e.value.$1[id]!.sigma.toStringAsFixed(4)),
            'played': e.value.$2[id] ?? 0,
            'updated_at': nowIso,
          },
    ];
    final err = await _upsert('event_priors', out, ['event_id', 'team_id']);
    if (err == null) _publishedPastPriors = endedKey;
  }

  // Every team's season form as of now (finished events only) -- what the
  // apps use to forecast an event before its schedule is published.
  if (endedKey != _publishedSeasonForm) {
    final form = <Map<String, dynamic>>[
      for (final e in _seasonNowR.entries)
        {
          'season_id': _seasonId,
          'team_id': e.key,
          'mu': double.parse(e.value.mu.toStringAsFixed(4)),
          'sigma': double.parse(e.value.sigma.toStringAsFixed(4)),
          'played': _seasonNowN[e.key] ?? 0,
          'updated_at': nowIso,
        },
    ];
    final err = await _upsert('season_form', form, ['season_id', 'team_id']);
    if (err == null) _publishedSeasonForm = endedKey;
  }

  // Season leaderboard: every decided qualification match of the season (live
  // events included), standard TrueSkill parameters, chronological.
  const standard = EngineParams(
    beta: TrueSkill.beta,
    tau: TrueSkill.tau,
    priorScale: 0,
    interEventTau: 0,
  );
  final boardR = <int, TrueSkillRating>{}, boardN = <int, int>{};
  final numbers = <int, String>{};
  final all = [for (final l in byEvent.values) ...l];
  for (final m in all) {
    for (final a in m.alliances) {
      for (final t in a.teams) {
        if (t.team.name.isNotEmpty) numbers[t.team.id] = t.team.name;
      }
    }
  }
  CorpusReplay.absorbSeason(all, boardR, boardN, standard);
  final board = [
    for (final e in boardR.entries)
      {
        'season_id': _seasonId,
        'team_id': e.key,
        'team_number': numbers[e.key] ?? '#${e.key}',
        'mu': double.parse(e.value.mu.toStringAsFixed(3)),
        'sigma': double.parse(e.value.sigma.toStringAsFixed(3)),
        'played': boardN[e.key] ?? 0,
        'updated_at': nowIso,
      },
  ];
  final boardErr =
      await _upsert('trueskill_ratings', board, ['season_id', 'team_id']);
  log('season form: ${rows.length} qualification matches, ${ended.length} '
      'finished events, ${_seasonNowR.length} rated teams; board '
      '${board.length} teams${boardErr == null ? '' : ' (board write FAILED: $boardErr)'}; '
      '${sw.elapsed.inMilliseconds} ms');
  unawaited(_maybeRetrain(ended, byEvent));
}

// ───────────────────────────── retraining ───────────────────────────────────
//
// The net learns this season's game as events finish. Every
// [_retrainEveryEvents] newly finished events, a candidate is trained on
// the season's finished events (in an isolate, so polls keep running) and
// scored on the newest 20 % of them, which it never saw. It replaces the
// current net only if it beats BOTH that net and plain TrueSkill there --
// the same gate the app's on-device tuner uses -- by a small margin, so noise
// doesn't churn the model. Every attempt, kept or not, is recorded in
// `model_release` (deploy/migrations/0001_model_release.sql); the apps load
// the newest kept one.

const _retrainEveryEvents = 8;
const _retrainMinEvents = 20;
const _retrainSampleEvents = 60;
const _retrainMargin = 0.001; // log-loss
var _trainedAtFinished = -1; // finished events at the last attempt
var _training = false;
var _releaseTable = true; // false when the migration isn't applied yet
var _releaseLoaded = false;

/// On start: the newest kept net for this season, and where training left
/// off, so a restart neither forgets a learned net nor retrains at once.
Future<void> _loadRelease() async {
  _releaseLoaded = true;
  final (out, err) = await _run(
      "select coalesce((select row_to_json(t)::text from (select version, weights "
      'from public.model_release where season_id = $_seasonId and accepted '
      "order by trained_at desc limit 1) t), '{}') || '|' || "
      'coalesce((select max(finished_events) from public.model_release '
      "where season_id = $_seasonId), -1);\n");
  if (err != null) {
    _releaseTable = false;
    log('model_release unavailable (apply deploy/migrations) -- not retraining: '
        '${err.split('\n').first}');
    return;
  }
  final cut = out.trim().lastIndexOf('|');
  if (cut < 0) return;
  _trainedAtFinished = int.tryParse(out.trim().substring(cut + 1)) ?? -1;
  final row = jsonDecode(out.trim().substring(0, cut)) as Map<String, dynamic>;
  final net = MatchNet.deserialize(row['weights'] as String?);
  if (net != null) {
    _net = net;
    _modelVersion = row['version'] as String? ?? _versionOf(net.serialize());
    log('model: loaded $_modelVersion (trained on this season)');
  }
}

Future<void> _maybeRetrain(
    List<int> ended, Map<int, List<VexMatch>> byEvent) async {
  if (!_releaseTable || _training || ended.length < _retrainMinEvents) return;
  if (_trainedAtFinished >= 0 &&
      ended.length < _trainedAtFinished + _retrainEveryEvents) {
    return;
  }
  _training = true;
  final sw = Stopwatch()..start();
  try {
    final corpus = CorpusReplay.sampleEvents(
      CorpusReplay.clean([for (final id in ended) ...byEvent[id]!]),
      maxEvents: _retrainSampleEvents,
    );
    final eventIds = {for (final m in corpus) m.event.id};
    // Skills feed the prior feature exactly as they do when predicting.
    final skillRows = await _query(
        'select row_to_json(t)::text from (select id, team_id, event_id, type, '
        'rank, score, attempts from public.team_skills where event_id = any '
        '(array[${eventIds.join(',')}]::integer[])) t;');
    final skills = <int, List<SkillRun>>{};
    for (final r in skillRows) {
      final run = SkillRun.fromJson({
        'id': r['id'],
        'event': {'id': r['event_id'] ?? 0, 'name': ''},
        'team': {'id': r['team_id'] ?? 0, 'name': ''},
        'type': r['type'],
        'rank': r['rank'] ?? 0,
        'score': r['score'] ?? 0,
        'attempts': r['attempts'] ?? 0,
      });
      skills.putIfAbsent(run.event.id, () => []).add(run);
    }
    final incumbent = _net.serialize();
    final r = await Isolate.run(() => _trainOnce(corpus, skills, incumbent));
    _trainedAtFinished = ended.length;
    if (r == null) {
      log('retrain: not enough matches to validate on');
      return;
    }
    final accepted = r.candidateLoss < r.incumbentLoss - _retrainMargin &&
        r.candidateLoss < r.baselineLoss;
    final version = _versionOf(r.weights);
    final err = await _upsert('model_release', [
      {
        'version': version,
        'season_id': _seasonId,
        'weights': r.weights,
        'accepted': accepted,
        'finished_events': ended.length,
        'corpus_matches': corpus.length,
        'train_rows': r.trainRows,
        'held_out_rows': r.heldOutRows,
        'candidate_loss': r.candidateLoss,
        'incumbent_loss': r.incumbentLoss,
        'baseline_loss': r.baselineLoss,
        'candidate_accuracy': r.candidateAccuracy,
        'incumbent_accuracy': r.incumbentAccuracy,
        'incumbent_version': _modelVersion,
        'trained_at': DateTime.now().toUtc().toIso8601String(),
      },
    ], ['version']);
    String f(double v) => v.toStringAsFixed(4);
    log('retrain on ${ended.length} finished events (${corpus.length} quals, '
        '${r.heldOutRows} held out): candidate ${f(r.candidateLoss)} vs current '
        '${f(r.incumbentLoss)} vs TrueSkill ${f(r.baselineLoss)} -> '
        '${accepted ? 'ADOPTED $version' : 'kept $_modelVersion'}'
        '${err == null ? '' : ' (record FAILED: $err)'}; ${sw.elapsed.inSeconds} s');
    if (accepted && err == null) {
      _net = MatchNet.deserialize(r.weights) ?? _net;
      _modelVersion = version;
    }
  } catch (e) {
    log('retrain FAILED ${'$e'.split('\n').first}');
  } finally {
    _training = false;
  }
}

typedef _Trained = ({
  String weights,
  int trainRows,
  int heldOutRows,
  double candidateLoss,
  double incumbentLoss,
  double baselineLoss,
  double candidateAccuracy,
  double incumbentAccuracy,
});

/// Runs in an isolate: samples the corpus the way the app predicts (season
/// form carried in, the engine rebuilt as the event goes), trains a
/// candidate on the older 80 % and scores it, the current net and plain
/// TrueSkill on the newest 20 %.
_Trained? _trainOnce(
  List<VexMatch> corpus,
  Map<int, List<SkillRun>> skills,
  String incumbentWeights,
) {
  final all = CorpusReplay.samples(corpus, skillsByEvent: skills);
  final (train, heldOut) = CorpusReplay.split(all);
  if (train.length < 200 || heldOut.length < 50) return null;
  final candidate = const NetTrainer().train(
    train,
    validation: heldOut,
    rng: math.Random(corpus.length),
  );
  final incumbent = MatchNet.deserialize(incumbentWeights) ?? MatchNet.baseline();
  double accuracy(MatchNet net) {
    var right = 0;
    for (final s in heldOut) {
      if ((net.predict(s.features, s.anchorLogit) > 0.5) == (s.label > 0.5)) {
        right++;
      }
    }
    return right / heldOut.length;
  }

  return (
    weights: candidate.serialize(),
    trainRows: train.length,
    heldOutRows: heldOut.length,
    candidateLoss: NetTrainer.logLoss(candidate, heldOut),
    incumbentLoss: NetTrainer.logLoss(incumbent, heldOut),
    baselineLoss: NetTrainer.logLoss(MatchNet.baseline(), heldOut),
    candidateAccuracy: accuracy(candidate),
    incumbentAccuracy: accuracy(incumbent),
  );
}

// ───────────────────────────── prediction ───────────────────────────────────

Map<String, dynamic> _predRow(
  Ev ev,
  int division,
  VexMatch m,
  double p,
  String nowIso, {
  required bool freezePre,
  String source = 'live',
}) {
  final red = m.red!, blue = m.blue!;
  final played = m.hasResult;
  final pre = freezePre ? p : null;
  return {
    'match_id': m.id,
    'event_id': ev.id,
    'division_id': division,
    'round': m.round,
    'instance': m.instance,
    'matchnum': m.matchnum,
    'red_teams': red.teams.map((t) => t.team.id).toList(),
    'blue_teams': blue.teams.map((t) => t.team.id).toList(),
    'red_win_prob': double.parse(p.toStringAsFixed(5)),
    'pre_red_win_prob': pre == null ? null : double.parse(pre.toStringAsFixed(5)),
    'pre_source': pre == null ? null : source,
    'pre_predicted_at': pre == null ? null : nowIso,
    'played': played,
    'red_score': played ? red.score : null,
    'blue_score': played ? blue.score : null,
    'model_version': _modelVersion,
    'predicted_at': nowIso,
  };
}

bool _usable(VexMatch m) =>
    m.id != 0 &&
    m.red != null &&
    m.blue != null &&
    m.red!.teams.isNotEmpty &&
    m.blue!.teams.isNotEmpty;

Future<void> _setStatus(Ev ev, String state,
    {int matches = 0, int played = 0, String? error, bool? retro}) async {
  await _upsert(
    'prediction_status',
    [
      {
        'event_id': ev.id,
        'state': state,
        'matches': matches,
        'played': played,
        'last_run': DateTime.now().toUtc().toIso8601String(),
        'last_error': error,
        'model_version': _modelVersion,
        'retro_done': ?retro,
      },
    ],
    ['event_id'],
  );
}

/// The API is the authority on which matches an event has. Event software can
/// regenerate a schedule with brand-new match ids; the old rows would then sit
/// beside the new ones forever (one real event showed every qualification
/// match TWICE), double-counting results in any replay and duplicating cards
/// in mirror-first reads. After a fully successful fetch, drop this event +
/// division's rows the API no longer lists. Never runs on an empty list.
///
/// A match re-issued under a new id is still the same match, so before its
/// old row goes, the old row's frozen live probability moves to the new one
/// (same slot and the same alliances). Without that, every match whose id
/// changed when results were uploaded lost the prediction made before it was
/// played, and live accuracy could never be scored.
Future<void> _reconcile(Ev ev, int division, List<int> ids) async {
  if (ids.isEmpty) return;
  final list = ids.join(',');
  const sorted = 'array(select x from unnest(%s) x order by x)';
  String same(String col) =>
      '${sorted.replaceFirst('%s', 'o.$col')} = ${sorted.replaceFirst('%s', 'n.$col')}';
  final (out, err) = await _run(
      'with c as (update public.match_predictions n set '
      'pre_red_win_prob = o.pre_red_win_prob, pre_source = o.pre_source, '
      'pre_predicted_at = o.pre_predicted_at, '
      'red_win_prob = case when n.played then o.pre_red_win_prob else n.red_win_prob end '
      'from public.match_predictions o '
      'where n.event_id = ${ev.id} and n.division_id = $division '
      'and o.event_id = ${ev.id} and o.division_id = $division '
      'and n.match_id = any (array[$list]::integer[]) '
      'and o.match_id <> all (array[$list]::integer[]) '
      "and o.pre_source = 'live' and n.pre_source is distinct from 'live' "
      'and o.round = n.round and o.instance = n.instance and o.matchnum = n.matchnum '
      'and ${same('red_teams')} and ${same('blue_teams')} returning 1), '
      'a as (delete from public.event_matches where event_id = ${ev.id} '
      'and division_id = $division and id <> all (array[$list]::integer[]) returning 1), '
      'b as (delete from public.match_predictions where event_id = ${ev.id} '
      'and division_id = $division and match_id <> all (array[$list]::integer[]) returning 1) '
      "select (select count(*) from a) || '/' || (select count(*) from b) "
      "|| '/' || (select count(*) from c);\n");
  if (err != null) {
    log('reconcile ${ev.id}/$division FAILED $err');
    return;
  }
  final parts = out.trim().split('/');
  if (parts.length == 3 && parts.any((p) => p != '0')) {
    log('reconcile ${ev.id} d$division: removed ${parts[0]} stale matches and '
        '${parts[1]} stale predictions, carried ${parts[2]} live predictions '
        'to re-issued match ids');
  }
}

/// One poll of a live or upcoming event: fetch → mirror → predict → store.
Future<void> _poll(Ev ev, EvState st, String state) async {
  st.busy = true;
  final now = DateTime.now().toUtc();
  try {
    final nowIso = now.toIso8601String();
    final live = state == 'live';

    final skillsDue = st.lastSkills == null ||
        now.difference(st.lastSkills!) >=
            (live ? _skillsEveryLive : const Duration(minutes: 60));
    List<Map<String, dynamic>> skillRowsForMirror = const [];
    final feed = <String, Map<String, dynamic>>{};
    // Teams + awards: every 5 min for an event actually playing today; an
    // hour for one that is settled or between league weeks (most of the
    // "live" window of a months-long league), so they don't eat the budget.
    final playingNow = live && st.inSession && !st.allPlayed;
    final extrasDue = st.lastExtras == null ||
        now.difference(st.lastExtras!) >=
            (playingNow ? _extrasEveryLive : const Duration(hours: 1));
    if (extrasDue) {
      feed[feedKey('/events/${ev.id}/teams')] = {
        'data': await _pool.getAll('/events/${ev.id}/teams'),
      };
      if (live) {
        feed[feedKey('/events/${ev.id}/awards')] = {
          'data': await _pool.getAll('/events/${ev.id}/awards'),
        };
      }
      st.lastExtras = now;
    }
    if (skillsDue) {
      final raw = await _pool.getAll('/events/${ev.id}/skills');
      feed[feedKey('/events/${ev.id}/skills')] = {'data': raw};
      st.skills = [for (final r in raw) SkillRun.fromJson(r)];
      st.lastSkills = now;
      skillRowsForMirror = [
        for (final s in st.skills)
          s.toSupabaseRow()..['season_id'] ??= _seasonId,
      ];
    }

    var total = 0, playedTotal = 0, qualsDone = 0;
    DateTime? lastPlayedAt; // most recent result across divisions
    DateTime? nextDue; // earliest unplayed scheduled match
    final predRows = <Map<String, dynamic>>[];
    final teamRows = <Map<String, dynamic>>[];
    final mirrorMatches = <Map<String, dynamic>>[];
    final freshIds = <int, List<int>>{}; // division -> ids the API lists NOW
    final priorRows = <Map<String, dynamic>>[];

    for (final d in ev.divisions) {
      final rawM =
          await _pool.getAll('/events/${ev.id}/divisions/$d/matches');
      feed[feedKey('/events/${ev.id}/divisions/$d/matches')] = {'data': rawM};
      final matches = [for (final r in rawM) VexMatch.fromJson(r)];
      if (matches.isEmpty) continue;
      total += matches.length;
      final played = matches.where((m) => m.hasResult).length;
      playedTotal += played;
      qualsDone += matches.where((m) => m.isQualification && m.hasResult).length;
      for (final m in matches) {
        final t = (m.started ?? m.scheduled)?.toUtc();
        if (t == null) continue;
        if (m.hasResult) {
          if (lastPlayedAt == null || t.isAfter(lastPlayedAt)) lastPlayedAt = t;
        } else if (m.scheduled != null) {
          final sch = m.scheduled!.toUtc();
          // A match scheduled up to an hour ago and still unplayed is running late.
          if (sch.isAfter(now.subtract(const Duration(hours: 1))) &&
              (nextDue == null || sch.isBefore(nextDue))) {
            nextDue = sch;
          }
        }
      }
      mirrorMatches.addAll([for (final m in matches) m.toSupabaseRow()]);
      freshIds[d] = [for (final m in matches) if (m.id != 0) m.id];

      final last = st.lastRankings[d];
      final rankingsDue = played > 0 &&
          (last == null ||
              now.difference(last) >=
                  (live
                      ? (st.inSession ? _rankingsEveryLive : const Duration(minutes: 15))
                      : const Duration(minutes: 30)));
      if (rankingsDue) {
        final raw =
            await _pool.getAll('/events/${ev.id}/divisions/$d/rankings');
        feed[feedKey('/events/${ev.id}/divisions/$d/rankings')] = {'data': raw};
        st.rankings[d] = [for (final r in raw) Ranking.fromJson(r)];
        st.lastRankings[d] = now;
      }
      final rankings = st.rankings[d] ?? const <Ranking>[];

      // What the app's event page builds -- this event's data, plus each
      // team's season form from finished events (the same values the app
      // reads back from event_priors).
      final (priorR, priorN) =
          CorpusReplay.priorsFor(matches, _seasonNowR, _seasonNowN);
      priorRows.addAll([
        for (final id in priorR.keys)
          {
            'event_id': ev.id,
            'team_id': id,
            'mu': double.parse(priorR[id]!.mu.toStringAsFixed(4)),
            'sigma': double.parse(priorR[id]!.sigma.toStringAsFixed(4)),
            'played': priorN[id] ?? 0,
            'updated_at': nowIso,
          },
      ]);
      final engine = PredictionEngine.build(
        matches: matches,
        skills: st.skills,
        rankings: rankings,
        priorRatings: priorR,
        priorPlayed: priorN,
        params: EngineParams.defaults,
        net: _net,
      );
      if (!engine.hasSignal) continue; // same gate the app uses

      for (final m in matches) {
        if (!_usable(m)) continue;
        final p = engine.redWinProbability(m);
        if (p == null) continue;
        // Freeze a "pre" value only for matches still unplayed right now.
        predRows.add(_predRow(ev, d, m, p, nowIso, freezePre: !m.hasResult));
      }
      for (final s in engine.projectQualification(
          matches: matches, rankings: rankings)) {
        final r = engine.trueSkillOf(s.teamId);
        teamRows.add({
          'event_id': ev.id,
          'division_id': d,
          'team_id': s.teamId,
          'team_number': s.teamNumber,
          'current_rank': s.currentRank,
          'projected_rank': s.projectedRank,
          'rating_mu': double.parse(r.mu.toStringAsFixed(3)),
          'rating_sigma': double.parse(r.sigma.toStringAsFixed(3)),
          'updated_at': nowIso,
        });
      }
    }

    // Mirror first (cheap, and keeps the database current), then predictions.
    final errs = [
      await _feedPut(feed),
      await _upsert('event_matches', mirrorMatches, ['id']),
      await _upsert('team_skills', skillRowsForMirror, ['id']),
      await _upsert('match_predictions', predRows, ['match_id'],
          setExpr: _matchPredSet),
      await _upsert('event_predictions', teamRows,
          ['event_id', 'division_id', 'team_id']),
      await _upsert('event_priors', priorRows, ['event_id', 'team_id']),
    ].whereType<String>().toList();

    if (errs.isEmpty) {
      for (final e in freshIds.entries) {
        await _reconcile(ev, e.key, e.value);
      }
      // The board is rebuilt from the mirror, so it is behind only once the
      // mirror holds the new results (a failed write leaves the old count, and
      // the next good poll flags it).
      if (qualsDone > st.qualsPlayed) _boardDirty = true;
      st.qualsPlayed = qualsDone;
    }

    st.emptyPolls = total == 0 ? st.emptyPolls + 1 : 0;
    if (playedTotal != st.playedCount) {
      st.playedCount = playedTotal;
      st.lastChange = DateTime.now().toUtc();
    }
    st.allPlayed = total > 0 && playedTotal == total;
    // "In session" = a result in the last 25 min, or the next match due within
    // 20 min. Everything else is between rounds and can wait.
    // "Playing today" (the every-minute tier) = a result within the last 3 h
    // or a match due within the next 3 h. A league inside its months-long
    // window with nothing on today is NOT, and drops to the 5-minute rule.
    st.activeToday = (lastPlayedAt != null &&
            now.difference(lastPlayedAt) < const Duration(hours: 3)) ||
        (nextDue != null &&
            nextDue.difference(now) < const Duration(hours: 3));
    st.inSession = (lastPlayedAt != null &&
            now.difference(lastPlayedAt) < const Duration(minutes: 25)) ||
        (nextDue != null &&
            nextDue.difference(now) < const Duration(minutes: 20));
    _predictionsWritten += predRows.length;
    await _setStatus(ev, state,
        matches: total,
        played: playedTotal,
        error: errs.isEmpty ? null : errs.first);
    log('$state ${ev.id} ${_short(ev.name)}: $total matches, $playedTotal played, '
        '${predRows.length} predictions${errs.isEmpty ? '' : ' — WRITE ERROR ${errs.first}'}');

    // Met mid-event (service restart, or a schedule that was never polled
    // before play began): matches already played have no frozen pre-match
    // value. Recreate it once from the mirror we just refreshed; coalesce in
    // the upsert never overwrites a real live value.
    if (live && !st.backfilled && playedTotal >= 12 && errs.isEmpty) {
      st.backfilled = true;
      await _retro(ev, st, markDone: false);
    }
  } catch (e) {
    await _setStatus(ev, state, error: '$e'.split('\n').first);
    log('$state ${ev.id} ${_short(ev.name)}: FAILED ${'$e'.split('\n').first}');
  } finally {
    st.lastPoll = DateTime.now().toUtc();
    st.busy = false;
    _jobsRun++;
  }
}

String _short(String s) => s.length <= 48 ? s : '${s.substring(0, 47)}…';

/// Replay a finished event from the Mac's own database: price each match with
/// an engine that has only seen the matches BEFORE it, as the app's event
/// page would have at the time. No API calls.
Future<void> _retro(Ev ev, EvState st, {bool markDone = true}) async {
  st.busy = true;
  try {
    final mRows = await _query(
        'select row_to_json(t)::text from (select * from public.event_matches '
        'where event_id = ${ev.id}) t;');
    final matches = [for (final r in mRows) VexMatch.fromSupabaseRow(r)];
    if (matches.where((m) => m.hasResult).length < 12) {
      // Nothing (yet) to replay; look again in a few hours.
      st.retryRetroAfter = DateTime.now().toUtc().add(const Duration(hours: 6));
      log('past ${ev.id} ${_short(ev.name)}: only '
          '${matches.where((m) => m.hasResult).length} played matches in the '
          'database — skipping replay for now');
      return;
    }
    final sRows = await _query(
        'select row_to_json(t)::text from (select * from public.team_skills '
        'where event_id = ${ev.id}) t;');
    final skills = [
      for (final r in sRows)
        SkillRun.fromJson({
          'id': r['id'],
          'event': {'id': ev.id, 'name': ''},
          'team': {'id': r['team_id'], 'name': ''},
          'type': r['type'],
          'season': {'id': r['season_id'] ?? _seasonId, 'name': ''},
          'rank': r['rank'] ?? 0,
          'score': r['score'] ?? 0,
          'attempts': r['attempts'] ?? 0,
        }),
    ];
    final nowIso = DateTime.now().toUtc().toIso8601String();
    // Strictly pre-event season form for a past event; a live event met
    // mid-way (backfill) uses current form, which excludes its own results.
    final (preR, preN) = _exactPriors[ev.id] ??
        CorpusReplay.priorsFor(matches, _seasonNowR, _seasonNowN);
    final byDivision = <int, List<VexMatch>>{};
    for (final m in matches) {
      byDivision.putIfAbsent(m.division.id, () => []).add(m);
    }
    final rows = <Map<String, dynamic>>[];
    for (final entry in byDivision.entries) {
      final ordered = [...entry.value]..sort((a, b) {
          final at = a.started ?? a.scheduled, bt = b.started ?? b.scheduled;
          if (at != null && bt != null) {
            final c = at.compareTo(bt);
            if (c != 0) return c;
          }
          return a.id.compareTo(b.id);
        });
      final before = <VexMatch>[];
      PredictionEngine? engine;
      for (final (i, m) in ordered.indexed) {
        if (!m.hasResult) continue;
        if (engine == null || i % _retroRebuildEvery == 0) {
          engine = PredictionEngine.build(
            matches: before,
            skills: skills,
            priorRatings: preR,
            priorPlayed: preN,
            params: EngineParams.defaults,
            net: _net,
          );
        }
        if (engine.hasSignal && _usable(m)) {
          final p = engine.redWinProbability(m);
          if (p != null) {
            rows.add(_predRow(ev, entry.key, m, p, nowIso,
                freezePre: true, source: 'retro'));
          }
        }
        before.add(m);
      }
    }
    final err =
        await _upsert('match_predictions', rows, ['match_id'], setExpr: _matchPredSet);
    if (err != null) throw Exception(err);
    _predictionsWritten += rows.length;
    if (markDone) {
      await _setStatus(ev, 'past',
          matches: matches.length,
          played: matches.where((m) => m.hasResult).length,
          retro: true);
      _retroDone.add(ev.id);
    }
    log('${markDone ? 'past' : 'backfill'} ${ev.id} ${_short(ev.name)}: '
        'replayed ${rows.length} played matches from the database');
  } catch (e) {
    st.retryRetroAfter = DateTime.now().toUtc().add(const Duration(hours: 1));
    log('past ${ev.id} ${_short(ev.name)}: replay FAILED ${'$e'.split('\n').first}');
  } finally {
    st.busy = false;
    _jobsRun++;
  }
}

// ───────────────────────────── scheduler ────────────────────────────────────

/// Jobs ordered by how overdue they are (ratio of time since the last poll to
/// the target interval) — so under a tight request budget every event slows
/// down evenly rather than some starving.
List<(double, Ev, String)> _dueJobs(DateTime now) {
  final out = <(double, Ev, String)>[];
  for (final ev in _events.values) {
    final st = _state[ev.id]!;
    if (st.busy) continue;
    final since = now.difference(st.lastPoll);
    if (ev.isLive(now)) {
      // The request budget is the scarce thing, so spend it where matches are
      // being played: an event with nothing scheduled, or one whose every
      // match has a result and has been silent for 90 minutes, drops to a
      // slow check instead of a poll a minute.
      final settled = st.allPlayed &&
          now.difference(st.lastChange) > const Duration(minutes: 90);
      final every = (st.emptyPolls >= 5 || settled)
          ? _liveQuietEvery
          : st.inSession
              ? _liveEvery
              : (st.activeToday ? _liveIdleEvery : _feedRefresh);
      if (since >= every) out.add((since.inSeconds / every.inSeconds, ev, 'live'));
    } else if (ev.isUpcoming(now)) {
      final every = st.emptyPolls >= 2 ? _upcomingQuietEvery : _upcomingEvery;
      if (since >= every) {
        out.add((0.3 * since.inSeconds / every.inSeconds, ev, 'upcoming'));
      }
    }
  }
  out.sort((a, b) => b.$1.compareTo(a.$1));
  return out;
}

Ev? _nextRetro(DateTime now) {
  for (final ev in _events.values) {
    final st = _state[ev.id]!;
    if (!st.busy &&
        !_retroDone.contains(ev.id) &&
        ev.isPast(now) &&
        now.isAfter(st.retryRetroAfter)) {
      return ev;
    }
  }
  return null;
}

Future<void> _heartbeat() async {
  try {
    File('$_labDir/predictor.heartbeat')
      ..createSync(recursive: true)
      ..writeAsStringSync(DateTime.now().toUtc().toIso8601String());
  } catch (_) {}
}

Future<void> _runForever() async {
  unawaited(_demandLoop());
  var prewarmAt = DateTime.fromMillisecondsSinceEpoch(0);
  var catalogAt = DateTime.fromMillisecondsSinceEpoch(0);
  var apiSyncAt = DateTime.fromMillisecondsSinceEpoch(0);
  var seasonAt = DateTime.fromMillisecondsSinceEpoch(0);
  var summaryAt = DateTime.now();
  var inflight = 0;
  while (true) {
    final now = DateTime.now().toUtc();
    await _heartbeat();
    try {
      if (now.difference(catalogAt) >= _catalogReload) {
        await _loadCatalog();
        catalogAt = now;
        if (!_releaseLoaded) await _loadRelease();
      }
      if (now.difference(apiSyncAt) >= _catalogApiSync && inflight == 0) {
        apiSyncAt = now;
        try {
          await _syncCatalogFromApi();
          await _loadCatalog();
        } catch (e) {
          log('catalog sync FAILED ${'$e'.split('\n').first}');
        }
      }
      // The board is rebuilt (a) every _seasonRefresh when nothing is in
      // flight, and (b) _boardDebounce after new qualification results were
      // mirrored. (b) does not wait for idle: on a busy Saturday some poll is
      // always in flight, which would starve the board of every rebuild. It is
      // safe alongside polls -- the rebuild swaps in its season-form maps
      // synchronously, so a poll never sees a half-built one.
      final boardDue =
          _boardDirty && now.difference(seasonAt) >= _boardDebounce;
      // Busy days keep some poll in flight, so after twice the interval the
      // rebuild runs anyway: events that just settled must reach season form.
      final floorDue = now.difference(seasonAt) >= _seasonRefresh &&
          (inflight == 0 || now.difference(seasonAt) >= _seasonRefresh * 2);
      if (floorDue || boardDue) {
        seasonAt = now;
        _boardDirty = false;
        try {
          await _refreshSeason();
        } catch (e) {
          _boardDirty = true; // try again after the debounce
          log('season form FAILED ${'$e'.split('\n').first}');
        }
      }
      if (now.difference(prewarmAt) >= const Duration(minutes: 5) &&
          inflight == 0) {
        prewarmAt = now;
        await _prewarm(now);
      }
      final due = _dueJobs(now);
      var started = 0;
      for (final (_, ev, kind) in due) {
        if (inflight >= _maxJobs) break;
        inflight++;
        started++;
        unawaited(_poll(ev, _state[ev.id]!, kind).whenComplete(() => inflight--));
      }
      if (started == 0 && inflight < _maxJobs) {
        final r = _nextRetro(now);
        if (r != null) {
          inflight++;
          unawaited(_retro(r, _state[r.id]!).whenComplete(() => inflight--));
        }
      }
      if (DateTime.now().difference(summaryAt) >= const Duration(minutes: 10)) {
        summaryAt = DateTime.now();
        final live = _events.values.where((e) => e.isLive(now)).length;
        log('summary: $live live events, ${_events.length} in season $_seasonId, '
            '$_jobsRun jobs, $_predictionsWritten predictions written, '
            'API ${_pool.requests} reqs ${_pool.codes}, '
            'gap ${_pool.globalGap.inMilliseconds} ms, model $_modelVersion; '
            'feed $_feedFetches fetched, $_feedServed served from cache');
      }
    } catch (e) {
      log('scheduler error (continuing): ${'$e'.split('\n').first}');
      await Future.delayed(const Duration(seconds: 10));
    }
    await Future.delayed(const Duration(seconds: 2));
  }
}

/// One pass over everything (testing / manual refresh).
Future<void> _runOnce(int? onlyEvent) async {
  await _loadCatalog(); // learns the active season id first
  await _syncCatalogFromApi();
  await _loadCatalog();
  await _refreshSeason();
  final now = DateTime.now().toUtc();
  final targets = _events.values
      .where((e) => onlyEvent == null || e.id == onlyEvent)
      .toList();
  for (final ev in targets) {
    final st = _state[ev.id]!;
    if (ev.isLive(now)) {
      await _poll(ev, st, 'live');
    } else if (ev.isUpcoming(now)) {
      await _poll(ev, st, 'upcoming');
    } else if (onlyEvent != null && !ev.isPast(now)) {
      await _poll(ev, st, 'upcoming');
    }
  }
  for (final ev in targets) {
    if (ev.isPast(now) && !_retroDone.contains(ev.id)) {
      await _retro(ev, _state[ev.id]!);
    }
  }
  log('once: done — $_jobsRun jobs, $_predictionsWritten predictions, '
      'API ${_pool.requests} reqs ${_pool.codes}');
}

Future<void> main(List<String> args) async {
  final argMap = {
    for (final a in args.where((a) => a.startsWith('--') && a.contains('=')))
      a.split('=')[0]: a.split('=').sublist(1).join('='),
  };
  _local = args.contains('--local-db');
  argMap.putIfAbsent('--rps', () => '0.7');
  _pool = KeyPool.load(argMap);
  log('predictor starting — model $_modelVersion, ${_pool.size} keys, '
      '${_pool.globalGap.inMilliseconds} ms API gap, db ${_local ? 'local' : _ssh}');

  final (_, err) = await _run('select count(*) from public.match_predictions;');
  if (err != null) {
    stderr.writeln('Prediction tables unreachable/missing — apply '
        'docs/SUPABASE_PREDICTIONS.sql ($err)');
    exit(2);
  }
  try {
    ProcessSignal.sigterm.watch().listen((_) {
      log('SIGTERM — exiting');
      exit(0);
    }, onError: (_) {});
  } on SignalException {
    // Windows has no SIGTERM; only the Linux daemon needs it.
  }

  if (args.contains('--once')) {
    await _runOnce(int.tryParse(argMap['--event'] ?? ''));
    stdout.write(_pool.summary());
    exit(0);
  }
  await _runForever();
}
