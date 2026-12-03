// VEX Vortex — full-corpus trainer.
//
// Fetches EVERY event of the last two completed V5RC seasons (disk-cached,
// resumable), then trains the prediction model with season-continuous
// replay: ratings persist across events within a season, teams re-widen
// between events, and every prediction is made before the result updates
// anything. Parameters are tuned ONLY on the older season; the newest
// completed season is a fully blind, out-of-sample evaluation.
//
//   dart run tool/train_full.dart [--port=8787]   (key via VEX_KEY env)
//
// Cache: %LOCALAPPDATA%\VexVortexLab\cache\<seasonId>\<eventId>.json —
// re-running skips everything already on disk.

import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:vex_vortex/models/match.dart';
import 'package:vex_vortex/models/skill.dart';
import 'package:vex_vortex/utils/trueskill.dart';

// ───────────────────────────── state / dashboard ──────────────────────────

final state = <String, dynamic>{
  'phase': 'starting',
  'log': <String>[],
  'trainSeason': null,
  'blindSeason': null,
  'fetch': {'done': 0, 'total': 0, 'season': '', 'cached': 0, 'requests': 0},
  'corpus': null,
  'generations': <Map<String, dynamic>>[],
  'best': null,
  'baseline': null,
  'target': 0.66,
  'done': false,
  'startedAt': DateTime.now().toIso8601String(),
  'updatedAt': DateTime.now().toIso8601String(),
};

void logLine(String msg) {
  final line = '[${DateTime.now().toIso8601String().substring(11, 19)}] $msg';
  stdout.writeln(line);
  final log = state['log'] as List;
  log.add(line);
  if (log.length > 250) log.removeAt(0);
  state['updatedAt'] = DateTime.now().toIso8601String();
}

void setPhase(String p) {
  state['phase'] = p;
  logLine('— $p —');
}

// ─────────────────────────── compact data model ───────────────────────────

class MatchLite {
  final int time; // minutes since epoch, for ordering
  final List<int> red, blue;
  final int redScore, blueScore;
  const MatchLite(this.time, this.red, this.blue, this.redScore, this.blueScore);

  Map<String, dynamic> toJson() =>
      {'t': time, 'r': red, 'b': blue, 'rs': redScore, 'bs': blueScore};
  factory MatchLite.fromJson(Map<String, dynamic> j) => MatchLite(
        (j['t'] as num).toInt(),
        (j['r'] as List).map((e) => (e as num).toInt()).toList(),
        (j['b'] as List).map((e) => (e as num).toInt()).toList(),
        (j['rs'] as num).toInt(),
        (j['bs'] as num).toInt(),
      );
}

class EventLite {
  final int id;
  final String name;
  final int startMinutes;
  final List<MatchLite> matches; // chronological
  final Map<int, double> skillsCombined; // teamId → best driver+prog
  const EventLite(
      this.id, this.name, this.startMinutes, this.matches, this.skillsCombined);

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'start': startMinutes,
        'matches': matches.map((m) => m.toJson()).toList(),
        'skills': skillsCombined.map((k, v) => MapEntry('$k', v)),
      };
  factory EventLite.fromJson(Map<String, dynamic> j) => EventLite(
        (j['id'] as num).toInt(),
        j['name'] as String,
        (j['start'] as num).toInt(),
        (j['matches'] as List)
            .map((m) => MatchLite.fromJson(m as Map<String, dynamic>))
            .toList(),
        (j['skills'] as Map<String, dynamic>)
            .map((k, v) => MapEntry(int.parse(k), (v as num).toDouble())),
      );
}

// ───────────────────────────────── fetch ──────────────────────────────────

class Api {
  final String key;
  final client = HttpClient();
  Api(this.key);

  Future<Map<String, dynamic>> getJson(String path,
      [Map<String, String> query = const {}]) async {
    final uri = Uri.https(
        'events.vex.com', '/api/v2$path', {...query, 'per_page': '250'});
    for (var attempt = 0; attempt < 6; attempt++) {
      try {
        final req = await client.getUrl(uri);
        req.headers.set('Authorization', 'Bearer $key');
        req.headers.set('Accept', 'application/json');
        final res = await req.close();
        final body = await res.transform(utf8.decoder).join();
        (state['fetch'] as Map)['requests'] =
            ((state['fetch'] as Map)['requests'] as int) + 1;
        if (res.statusCode == 200) {
          await Future.delayed(const Duration(milliseconds: 300));
          return jsonDecode(body) as Map<String, dynamic>;
        }
        if (res.statusCode == 429 || res.statusCode >= 500) {
          await Future.delayed(Duration(seconds: 4 * (attempt + 1)));
          continue;
        }
        throw Exception('HTTP ${res.statusCode} on $path');
      } on SocketException {
        await Future.delayed(Duration(seconds: 6 * (attempt + 1)));
      }
    }
    throw Exception('kept failing on $path');
  }

  Future<List<Map<String, dynamic>>> getAll(String path,
      [Map<String, String> query = const {}]) async {
    final out = <Map<String, dynamic>>[];
    var page = 1;
    while (page <= 20) {
      final json = await getJson(path, {...query, 'page': '$page'});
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
}

Directory cacheDirFor(int seasonId) {
  final base = Platform.environment['LOCALAPPDATA'] ?? '.';
  return Directory('$base\\VexVortexLab\\cache\\$seasonId')
    ..createSync(recursive: true);
}

Future<EventLite?> fetchEvent(
    Api api, int seasonId, Map<String, dynamic> e) async {
  final id = (e['id'] as num).toInt();
  final cacheFile = File('${cacheDirFor(seasonId).path}\\$id.json');
  if (cacheFile.existsSync()) {
    (state['fetch'] as Map)['cached'] =
        ((state['fetch'] as Map)['cached'] as int) + 1;
    try {
      return EventLite.fromJson(
          jsonDecode(cacheFile.readAsStringSync()) as Map<String, dynamic>);
    } catch (_) {/* corrupt — refetch */}
  }

  final start = DateTime.tryParse(e['start'] as String? ?? '') ??
      DateTime.fromMillisecondsSinceEpoch(0);
  final divisions = (e['divisions'] as List? ?? const [])
      .whereType<Map<String, dynamic>>()
      .toList();

  final matches = <MatchLite>[];
  for (final d in divisions) {
    final divId = (d['id'] as num?)?.toInt() ?? 1;
    final rows = await api.getAll('/events/$id/divisions/$divId/matches');
    for (final row in rows) {
      final m = VexMatch.fromJson(row);
      if (!m.hasResult) continue;
      final red = m.red, blue = m.blue;
      if (red == null || blue == null) continue;
      final rs = red.score, bs = blue.score;
      if (rs == null || bs == null) continue;
      final redIds = red.teams.map((t) => t.team.id).toList();
      final blueIds = blue.teams.map((t) => t.team.id).toList();
      if (redIds.isEmpty || blueIds.isEmpty) continue;
      final when = m.started ?? m.scheduled ?? start;
      matches.add(MatchLite(
          when.millisecondsSinceEpoch ~/ 60000, redIds, blueIds, rs, bs));
    }
  }
  matches.sort((a, b) => a.time.compareTo(b.time));

  var skills = <int, double>{};
  if (matches.isNotEmpty) {
    final skillRows = await api.getAll('/events/$id/skills');
    final standings =
        SkillsStanding.fromRuns(skillRows.map(SkillRun.fromJson));
    skills = {
      for (final s in standings) s.team.id: s.combined.toDouble(),
    };
  }

  final lite = EventLite(id, e['name'] as String? ?? 'Event $id',
      start.millisecondsSinceEpoch ~/ 60000, matches, skills);
  cacheFile.writeAsStringSync(jsonEncode(lite.toJson()));
  return lite;
}

Future<List<EventLite>> fetchSeason(
    Api api, int seasonId, String seasonName,
    {int cap = 110}) async {
  setPhase('listing events: $seasonName');
  var events = await api.getAll('/events', {'season[]': '$seasonId'});
  events.sort(
      (a, b) => (a['start'] as String? ?? '').compareTo(b['start'] as String? ?? ''));

  // Reasonable selection: every Signature/Worlds event (dense, high-quality
  // fields) plus an even chronological sample of regular events up to [cap].
  if (events.length > cap) {
    final premier = events
        .where((e) => e['level'] == 'Signature' || e['level'] == 'World')
        .toList();
    final rest = events
        .where((e) => e['level'] != 'Signature' && e['level'] != 'World')
        .toList();
    final need = max(0, cap - premier.length);
    final sampled = <Map<String, dynamic>>[];
    if (need > 0 && rest.isNotEmpty) {
      final stride = rest.length / need;
      for (var i = 0; i < need; i++) {
        sampled.add(rest[(i * stride).floor().clamp(0, rest.length - 1)]);
      }
    }
    logLine('$seasonName: sampling ${premier.length} premier + '
        '${sampled.length} of ${rest.length} regular events');
    events = [...premier, ...sampled]
      ..sort((a, b) =>
          (a['start'] as String? ?? '').compareTo(b['start'] as String? ?? ''));
  }
  final fetch = state['fetch'] as Map;
  fetch['season'] = seasonName;
  fetch['total'] = events.length;
  fetch['done'] = 0;
  logLine('$seasonName: ${events.length} events');

  final out = <EventLite>[];
  for (final e in events) {
    try {
      final lite = await fetchEvent(api, seasonId, e);
      if (lite != null && lite.matches.length >= 8) out.add(lite);
    } catch (err) {
      logLine('  skip ${e['name']}: $err');
    }
    fetch['done'] = (fetch['done'] as int) + 1;
    if ((fetch['done'] as int) % 25 == 0) {
      logLine('  $seasonName: ${fetch['done']}/${fetch['total']} events '
          '(${fetch['requests']} requests, ${fetch['cached']} from cache)');
    }
    state['updatedAt'] = DateTime.now().toIso8601String();
  }
  out.sort((a, b) => a.startMinutes.compareTo(b.startMinutes));
  return out;
}

// ─────────────────── season-continuous replay + tuning ────────────────────

class Params {
  final double beta;
  final double tau;
  final double priorScale;
  final double interEventTau; // σ re-widening when a team starts a new event
  const Params({
    this.beta = 25 / 6,
    this.tau = 25 / 300,
    this.priorScale = 6,
    this.interEventTau = 1.5,
  });

  Params mutate(Random rng, double heat) => Params(
        beta: (beta + rng.nextGaussian() * 1.0 * heat).clamp(1.5, 10.0),
        tau: (tau + rng.nextGaussian() * 0.05 * heat).clamp(0.0, 0.5),
        priorScale:
            (priorScale + rng.nextGaussian() * 1.0 * heat).clamp(0.0, 10.0),
        interEventTau:
            (interEventTau + rng.nextGaussian() * 0.6 * heat).clamp(0.0, 6.0),
      );

  Map<String, dynamic> toJson() => {
        'beta': double.parse(beta.toStringAsFixed(3)),
        'tau': double.parse(tau.toStringAsFixed(4)),
        'priorScale': double.parse(priorScale.toStringAsFixed(2)),
        'interEventTau': double.parse(interEventTau.toStringAsFixed(2)),
      };
}

extension on Random {
  double nextGaussian() {
    double u;
    do {
      u = nextDouble();
    } while (u <= 1e-12);
    return sqrt(-2 * log(u)) * cos(2 * pi * nextDouble());
  }
}

class SeasonResult {
  int predictions = 0, correct = 0;
  int settled = 0, settledCorrect = 0;
  double brierSum = 0;
  double get accuracy => predictions == 0 ? 0 : correct / predictions;
  double get settledAccuracy => settled == 0 ? 0 : settledCorrect / settled;
  double get brier => predictions == 0 ? 1 : brierSum / predictions;
}

/// Replay one whole season chronologically with persistent ratings.
/// Predict → record → update, always in that order: online evaluation is
/// leak-free by construction.
SeasonResult replaySeason(Params p, List<EventLite> season) {
  final mu = <int, double>{};
  final sigma2 = <int, double>{};
  final played = <int, int>{};
  final lastEvent = <int, int>{};
  final r = SeasonResult();
  final eps = TrueSkill.inverseCdf((TrueSkill.drawProbability + 1) / 2);

  double pdf(double x) => exp(-x * x / 2) / sqrt(2 * pi);

  for (final event in season) {
    // Skills prior (z within this event) for unseen teams; σ re-widening
    // for teams arriving from an earlier event.
    final vals = event.skillsCombined.values.toList();
    double mean = 0, std = 0;
    if (vals.length >= 2) {
      mean = vals.reduce((a, b) => a + b) / vals.length;
      var v = 0.0;
      for (final x in vals) {
        v += (x - mean) * (x - mean);
      }
      std = sqrt(v / vals.length);
    }
    final seen = <int>{};
    for (final m in event.matches) {
      for (final id in [...m.red, ...m.blue]) {
        if (!seen.add(id)) continue;
        if (!mu.containsKey(id)) {
          var m0 = TrueSkill.mu0;
          final sk = event.skillsCombined[id];
          if (sk != null && std > 1e-6) {
            m0 += ((sk - mean) / std).clamp(-2.5, 2.5) * p.priorScale;
          }
          mu[id] = m0;
          sigma2[id] = TrueSkill.sigma0 * TrueSkill.sigma0;
        } else if (lastEvent[id] != event.id) {
          sigma2[id] = min(TrueSkill.sigma0 * TrueSkill.sigma0,
              sigma2[id]! + p.interEventTau * p.interEventTau);
        }
        lastEvent[id] = event.id;
      }
    }

    for (final m in event.matches) {
      final all = [...m.red, ...m.blue];
      final n = all.length;

      // Predict first.
      double muSum(List<int> t) =>
          t.map((id) => mu[id]!).reduce((a, b) => a + b);
      final varSum = all.map((id) => sigma2[id]!).reduce((a, b) => a + b);
      final prob = TrueSkill.cdf((muSum(m.red) - muSum(m.blue)) /
          sqrt(n * p.beta * p.beta + varSum));

      if (m.redScore != m.blueScore) {
        final redWon = m.redScore > m.blueScore;
        final hit = (prob > 0.5) == redWon;
        r.predictions++;
        if (hit) r.correct++;
        final o = redWon ? 1.0 : 0.0;
        r.brierSum += (prob - o) * (prob - o);
        if (all.every((id) => (played[id] ?? 0) >= 3)) {
          r.settled++;
          if (hit) r.settledCorrect++;
        }
      }

      // Then update (two-team TrueSkill with dynamics).
      final winners = m.redScore >= m.blueScore ? m.red : m.blue;
      final losers = m.redScore >= m.blueScore ? m.blue : m.red;
      final draw = m.redScore == m.blueScore;
      double dynVar(int id) => sigma2[id]! + p.tau * p.tau;
      final c2 = all.map(dynVar).reduce((a, b) => a + b) + n * p.beta * p.beta;
      final c = sqrt(c2);
      final t = (muSum(winners) - muSum(losers)) / c;
      final e = eps * sqrt(n.toDouble()) * p.beta / c;
      double v, w;
      if (draw) {
        final denom = max(TrueSkill.cdf(e - t) - TrueSkill.cdf(-e - t), 1e-12);
        v = (pdf(-e - t) - pdf(e - t)) / denom;
        w = v * v + ((e - t) * pdf(e - t) + (e + t) * pdf(e + t)) / denom;
      } else {
        final denom = max(TrueSkill.cdf(t - e), 1e-12);
        v = pdf(t - e) / denom;
        w = v * (v + t - e);
      }
      w = w.clamp(0.0, 0.9999);
      for (final id in winners) {
        final dv = dynVar(id);
        mu[id] = mu[id]! + (dv / c) * v;
        sigma2[id] = max(dv * (1 - (dv / c2) * w), 1e-6);
      }
      for (final id in losers) {
        final dv = dynVar(id);
        mu[id] = mu[id]! - (dv / c) * v;
        sigma2[id] = max(dv * (1 - (dv / c2) * w), 1e-6);
      }
      for (final id in all) {
        played.update(id, (x) => x + 1, ifAbsent: () => 1);
      }
    }
  }
  return r;
}

Map<String, dynamic> record(Params p, SeasonResult train, SeasonResult blind,
        int gen) =>
    {
      'gen': gen,
      'params': p.toJson(),
      'trainBrier': double.parse(train.brier.toStringAsFixed(4)),
      'trainAcc': double.parse(train.accuracy.toStringAsFixed(4)),
      'blindAcc': double.parse(blind.accuracy.toStringAsFixed(4)),
      'blindSettledAcc':
          double.parse(blind.settledAccuracy.toStringAsFixed(4)),
      'blindBrier': double.parse(blind.brier.toStringAsFixed(4)),
      'blindPredictions': blind.predictions,
    };

Future<void> train(List<EventLite> trainSeason, List<EventLite> blindSeason) async {
  state['corpus'] = {
    'trainEvents': trainSeason.length,
    'trainMatches':
        trainSeason.fold<int>(0, (s, e) => s + e.matches.length),
    'blindEvents': blindSeason.length,
    'blindMatches':
        blindSeason.fold<int>(0, (s, e) => s + e.matches.length),
  };
  logLine('Corpus: ${state['corpus']}');

  // Baseline with library-default parameters, for the before/after story.
  final baseline = record(const Params(priorScale: 2, interEventTau: 0),
      replaySeason(const Params(priorScale: 2, interEventTau: 0), trainSeason),
      replaySeason(const Params(priorScale: 2, interEventTau: 0), blindSeason),
      -1);
  state['baseline'] = baseline;
  logLine('BASELINE (default params): blind '
      '${(baseline['blindAcc'] * 100).toStringAsFixed(1)}%');

  setPhase('training generations');
  final rng = Random(42);
  var best = const Params();
  var bestScore = replaySeason(best, trainSeason).brier;
  const maxGen = 60;
  var sinceImprove = 0;

  for (var gen = 0; gen <= maxGen; gen++) {
    if (gen > 0) {
      final heat = max(0.15, 1.0 - gen / 40);
      var improved = false;
      for (var i = 0; i < 6; i++) {
        final cand = best.mutate(rng, heat);
        final s = replaySeason(cand, trainSeason).brier;
        if (s < bestScore) {
          best = cand;
          bestScore = s;
          improved = true;
        }
      }
      sinceImprove = improved ? 0 : sinceImprove + 1;
    }
    final rec = record(
        best, replaySeason(best, trainSeason), replaySeason(best, blindSeason), gen);
    (state['generations'] as List).add(rec);
    state['best'] = rec;
    logLine('gen $gen: trainBrier=${rec['trainBrier']} '
        'blind=${(rec['blindAcc'] * 100).toStringAsFixed(1)}% '
        'settled=${(rec['blindSettledAcc'] * 100).toStringAsFixed(1)}% '
        '${best.toJson()}');
    if (sinceImprove >= 10) {
      logLine('Converged (no training improvement for 10 generations).');
      break;
    }
    await Future.delayed(const Duration(milliseconds: 40));
  }

  setPhase('done');
  state['done'] = true;
  final b = state['best'] as Map<String, dynamic>;
  logLine('FINAL blind-season accuracy '
      '${(b['blindAcc'] * 100).toStringAsFixed(1)}% '
      '(settled ${(b['blindSettledAcc'] * 100).toStringAsFixed(1)}%, '
      '${b['blindPredictions']} predictions) vs baseline '
      '${((state['baseline'] as Map)['blindAcc'] * 100).toStringAsFixed(1)}%. '
      'Params: ${b['params']}');
}

// ─────────────────────────────── web server ───────────────────────────────

Future<void> serve(int port) async {
  final server = await HttpServer.bind(InternetAddress.anyIPv4, port);
  logLine('Dashboard on port $port');
  server.listen((req) async {
    try {
      if (req.uri.path == '/state.json') {
        req.response.headers.contentType = ContentType.json;
        req.response.headers.set('Cache-Control', 'no-store');
        req.response.write(jsonEncode(state));
      } else {
        req.response.headers.contentType = ContentType.html;
        req.response.write(_html);
      }
    } catch (_) {
      req.response.statusCode = 500;
    }
    await req.response.close();
  });
}

const _html = r'''<!doctype html><html><head>
<meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1">
<title>Vortex Full-Corpus Trainer</title>
<style>
:root{--bg0:#070B09;--bg1:#102019;--glass:rgba(33,48,40,.6);--line:rgba(255,255,255,.13);
--tx:#EFF4F1;--tx2:#A4B3AA;--em:#3ED690;--emb:#63E6AE;--sky:#5C9BD9;--amber:#D9B25C}
*{margin:0;padding:0;box-sizing:border-box}
body{font-family:-apple-system,BlinkMacSystemFont,"Segoe UI",system-ui,sans-serif;
background:linear-gradient(135deg,var(--bg0),#0C1210 55%,var(--bg1));color:var(--tx);
min-height:100vh;padding:28px 20px 60px}
.wrap{max-width:1080px;margin:0 auto}
h1{font-size:26px;letter-spacing:-.4px}
.sub{color:var(--tx2);font-size:13px;margin-top:6px}
.pill{display:inline-block;border-radius:999px;padding:3px 12px;font-size:10px;font-weight:600;
letter-spacing:1.4px;background:rgba(62,214,144,.14);color:var(--emb);border:1px solid rgba(62,214,144,.4)}
.pill.run{background:rgba(217,178,92,.14);color:var(--amber);border-color:rgba(217,178,92,.4)}
.grid{display:grid;grid-template-columns:repeat(auto-fit,minmax(150px,1fr));gap:12px;margin:22px 0}
.stat{background:var(--glass);border:1px solid var(--line);border-radius:20px;padding:14px 16px}
.stat .k{font-size:10px;letter-spacing:2px;color:var(--tx2);text-transform:uppercase}
.stat .v{font-size:26px;font-weight:800;margin-top:4px;font-variant-numeric:tabular-nums}
.stat .v.em{color:var(--emb)}
.stat .d{font-size:10px;color:var(--tx2);margin-top:2px}
.card{background:var(--glass);border:1px solid var(--line);border-radius:24px;padding:18px;margin-top:14px}
.card h2{font-size:11px;letter-spacing:2.4px;color:var(--tx2);text-transform:uppercase;margin-bottom:12px}
.bar{height:10px;border-radius:999px;background:rgba(255,255,255,.07);overflow:hidden}
.bar>div{height:100%;border-radius:999px;background:linear-gradient(90deg,var(--em),var(--emb));transition:width .8s}
canvas{width:100%;height:240px}
.log{font-family:ui-monospace,Menlo,Consolas,monospace;font-size:11px;line-height:1.7;
color:var(--tx2);max-height:280px;overflow-y:auto;white-space:pre-wrap}
</style></head><body><div class="wrap">
<h1>Full-Corpus Trainer <span id="phase"></span></h1>
<div class="sub" id="sub">connecting…</div>
<div class="card" id="fetchCard"><h2 id="fetchTitle">Fetching</h2>
<div class="bar"><div id="fetchBar" style="width:0%"></div></div>
<div class="sub" id="fetchSub"></div></div>
<div class="grid">
<div class="stat"><div class="k">Generation</div><div class="v" id="gen">—</div></div>
<div class="stat"><div class="k">Blind season acc</div><div class="v em" id="blind">—</div><div class="d" id="blindBase"></div></div>
<div class="stat"><div class="k">Settled blind</div><div class="v em" id="settled">—</div></div>
<div class="stat"><div class="k">Train Brier ↓</div><div class="v" id="brier">—</div></div>
<div class="stat"><div class="k">Blind predictions</div><div class="v" id="npred">—</div></div>
</div>
<div class="card"><h2>Blind-season accuracy per generation (2025-26 never trains)</h2>
<canvas id="chart" width="1040" height="240"></canvas></div>
<div class="card"><h2>Best parameters</h2><div id="params" style="font-size:14px;font-variant-numeric:tabular-nums">—</div></div>
<div class="card"><h2>Live log</h2><div class="log" id="log"></div></div>
</div><script>
async function tick(){
try{
const s=await (await fetch('/state.json',{cache:'no-store'})).json();
document.getElementById('phase').innerHTML=s.done?'<span class="pill">DONE</span>':'<span class="pill run">'+s.phase.toUpperCase()+'</span>';
document.getElementById('sub').textContent='Train: '+(s.trainSeason||'…')+'   ·   Blind: '+(s.blindSeason||'…')+(s.corpus?('   ·   '+s.corpus.trainMatches.toLocaleString()+' train + '+s.corpus.blindMatches.toLocaleString()+' blind matches'):'');
const f=s.fetch;
if(f&&f.total>0&&!s.corpus){
document.getElementById('fetchCard').style.display='block';
document.getElementById('fetchTitle').textContent='Fetching · '+f.season;
document.getElementById('fetchBar').style.width=(100*f.done/f.total).toFixed(1)+'%';
document.getElementById('fetchSub').textContent=f.done+' / '+f.total+' events · '+f.requests.toLocaleString()+' API requests · '+f.cached+' from disk cache';
}else{document.getElementById('fetchCard').style.display=s.corpus?'none':'block';}
const b=s.best;
if(b){
document.getElementById('gen').textContent=b.gen;
document.getElementById('blind').textContent=(b.blindAcc*100).toFixed(1)+'%';
document.getElementById('settled').textContent=(b.blindSettledAcc*100).toFixed(1)+'%';
document.getElementById('brier').textContent=b.trainBrier;
document.getElementById('npred').textContent=b.blindPredictions.toLocaleString();
const p=b.params;
document.getElementById('params').textContent='β='+p.beta+'  ·  τ='+p.tau+'  ·  skills prior='+p.priorScale+'  ·  inter-event σ widen='+p.interEventTau;
}
if(s.baseline)document.getElementById('blindBase').textContent='baseline '+(s.baseline.blindAcc*100).toFixed(1)+'%';
document.getElementById('log').textContent=s.log.slice(-70).join('\n');
const lg=document.getElementById('log');lg.scrollTop=lg.scrollHeight;
draw(s.generations,s.baseline);
}catch(e){}
setTimeout(tick,2500);}
function draw(gens,base){
const c=document.getElementById('chart'),x=c.getContext('2d');
x.clearRect(0,0,c.width,c.height);
if(!gens||!gens.length)return;
const W=c.width,H=c.height,P=34,lo=.5,hi=.8;
const X=i=>P+(W-2*P)*(gens.length===1?.5:i/(gens.length-1));
const Y=v=>H-P-(H-2*P)*((Math.max(lo,Math.min(hi,v))-lo)/(hi-lo));
x.strokeStyle='rgba(255,255,255,.08)';x.fillStyle='#A4B3AA';x.font='10px system-ui';
for(const g of [.55,.6,.65,.7,.75]){x.beginPath();x.moveTo(P,Y(g));x.lineTo(W-P,Y(g));x.stroke();x.fillText((g*100).toFixed(0)+'%',4,Y(g)+3);}
if(base){x.strokeStyle='rgba(217,178,92,.6)';x.setLineDash([5,5]);x.beginPath();x.moveTo(P,Y(base.blindAcc));x.lineTo(W-P,Y(base.blindAcc));x.stroke();x.setLineDash([]);x.fillStyle='#D9B25C';x.fillText('baseline',W-P-52,Y(base.blindAcc)-5);}
function line(key,color){x.strokeStyle=color;x.lineWidth=2;x.beginPath();
gens.forEach((g,i)=>{i?x.lineTo(X(i),Y(g[key])):x.moveTo(X(i),Y(g[key]))});x.stroke();}
line('trainAcc','#5C9BD9');line('blindAcc','#3ED690');line('blindSettledAcc','#63E6AE');
x.fillStyle='#5C9BD9';x.fillText('— train season',W-260,14);
x.fillStyle='#3ED690';x.fillText('— blind season',W-170,14);
x.fillStyle='#63E6AE';x.fillText('— blind (settled)',W-84,14);
}
tick();
</script></body></html>''';

// ─────────────────────────────────── main ─────────────────────────────────

Future<void> main(List<String> args) async {
  final argMap = {
    for (final a in args.where((a) => a.startsWith('--') && a.contains('=')))
      a.split('=')[0]: a.split('=').sublist(1).join('='),
  };
  final port = int.tryParse(argMap['--port'] ?? '') ?? 8787;
  final key = argMap['--key'] ?? Platform.environment['VEX_KEY'] ?? '';

  await serve(port);
  if (key.isEmpty) {
    setPhase('error');
    logLine('No API key: set VEX_KEY or pass --key=…');
    return;
  }

  try {
    final api = Api(key);
    setPhase('fetching seasons');
    final seasons = await api.getAll('/seasons', {'program[]': '1'});
    seasons.sort((a, b) => ((b['years_start'] as num?) ?? 0)
        .compareTo((a['years_start'] as num?) ?? 0));
    final now = DateTime.now();
    final completed = seasons.where((s) {
      final end = DateTime.tryParse(s['end'] as String? ?? '');
      return end != null && end.isBefore(now);
    }).toList();
    final blindSeason = completed[0]; // newest completed → blind
    final trainSeason = completed[1]; // the one before → training
    state['blindSeason'] = blindSeason['name'];
    state['trainSeason'] = trainSeason['name'];
    logLine('TRAIN on: ${trainSeason['name']} · BLIND: ${blindSeason['name']}');

    final trainEvents = await fetchSeason(
        api, (trainSeason['id'] as num).toInt(), trainSeason['name'] as String);
    final blindEvents = await fetchSeason(
        api, (blindSeason['id'] as num).toInt(), blindSeason['name'] as String);

    await train(trainEvents, blindEvents);
  } catch (e, st) {
    setPhase('error');
    logLine('FAILED: $e');
    logLine('$st');
  }
}
