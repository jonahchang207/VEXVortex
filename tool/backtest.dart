// VEX Vortex — prediction backtest lab.
//
// Pulls real Signature-event data from last season, blind-tests the
// prediction model with a chronological replay (every prediction is made
// BEFORE the match result is applied), then hill-climbs the model's
// parameters across generations — training only on the training events,
// never on the held-out blind event. Serves a live dashboard while it runs.
//
//   dart run tool/backtest.dart --key=<ROBOTEVENTS_TOKEN> [--port=8787]
//   dart run tool/backtest.dart --demo        (synthetic data, no key)
//
// The model under test is the app's own TrueSkill core (skills prior +
// two-team Bayesian updates); tuned parameters map 1:1 onto the constants
// in lib/utils/trueskill.dart + lib/services/prediction_service.dart.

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
  'season': null,
  'events': <Map<String, dynamic>>[],
  'blindEvent': null,
  'generations': <Map<String, dynamic>>[],
  'best': null,
  'target': 0.66,
  'done': false,
  'startedAt': DateTime.now().toIso8601String(),
  'updatedAt': DateTime.now().toIso8601String(),
};

void logLine(String msg) {
  final line = '[${DateTime.now().toIso8601String().substring(11, 19)}] $msg';
  stdout.writeln(line);
  (state['log'] as List).add(line);
  if ((state['log'] as List).length > 200) (state['log'] as List).removeAt(0);
  state['updatedAt'] = DateTime.now().toIso8601String();
}

void setPhase(String p) {
  state['phase'] = p;
  logLine('— $p —');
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
    for (var attempt = 0; attempt < 5; attempt++) {
      final req = await client.getUrl(uri);
      req.headers.set('Authorization', 'Bearer $key');
      req.headers.set('Accept', 'application/json');
      final res = await req.close();
      final body = await res.transform(utf8.decoder).join();
      if (res.statusCode == 200) {
        await Future.delayed(const Duration(milliseconds: 400)); // be polite
        return jsonDecode(body) as Map<String, dynamic>;
      }
      if (res.statusCode == 429) {
        logLine('429 rate-limited, backing off…');
        await Future.delayed(Duration(seconds: 5 * (attempt + 1)));
        continue;
      }
      throw Exception('HTTP ${res.statusCode} on $path: '
          '${body.length > 200 ? body.substring(0, 200) : body}');
    }
    throw Exception('rate-limited too long on $path');
  }

  Future<List<Map<String, dynamic>>> getAll(String path,
      [Map<String, String> query = const {}]) async {
    final out = <Map<String, dynamic>>[];
    var page = 1;
    while (page <= 20) {
      final json = await getJson(path, {...query, 'page': '$page'});
      out.addAll((json['data'] as List).whereType<Map<String, dynamic>>());
      final meta = json['meta'] as Map<String, dynamic>? ?? {};
      final last = (meta['last_page'] as num?)?.toInt() ?? 1;
      if (page >= last) break;
      page++;
    }
    return out;
  }
}

class EventData {
  final int id;
  final String name;
  final List<VexMatch> matches; // chronological
  final List<SkillRun> skills;
  EventData(this.id, this.name, this.matches, this.skills);
}

Future<List<EventData>> fetchSignatureEvents(Api api,
    {int maxEvents = 8}) async {
  setPhase('fetching seasons');
  final seasons = await api.getAll('/seasons', {'program[]': '1'});
  seasons.sort((a, b) =>
      ((b['years_start'] as num?) ?? 0).compareTo((a['years_start'] as num?) ?? 0));
  final now = DateTime.now();
  final past = seasons.firstWhere(
    (s) {
      final end = DateTime.tryParse(s['end'] as String? ?? '');
      return end != null && end.isBefore(now);
    },
    orElse: () => seasons[1],
  );
  state['season'] = past['name'];
  logLine('Last completed season: ${past['name']} (id ${past['id']})');

  setPhase('fetching Signature events');
  final events = await api.getAll('/events', {
    'season[]': '${past['id']}',
    'level[]': 'Signature',
  });
  logLine('${events.length} Signature events found');
  events.sort((a, b) => (a['start'] as String? ?? '')
      .compareTo(b['start'] as String? ?? ''));

  final result = <EventData>[];
  for (final e in events.take(maxEvents)) {
    final id = (e['id'] as num).toInt();
    final name = e['name'] as String? ?? 'Event $id';
    setPhase('fetching "$name"');
    final divisions = (e['divisions'] as List? ?? const [])
        .whereType<Map<String, dynamic>>()
        .toList();
    final matches = <VexMatch>[];
    for (final d in divisions) {
      final divId = (d['id'] as num?)?.toInt() ?? 1;
      final rows =
          await api.getAll('/events/$id/divisions/$divId/matches');
      matches.addAll(rows.map(VexMatch.fromJson));
    }
    final skillRows = await api.getAll('/events/$id/skills');
    final skills = skillRows.map(SkillRun.fromJson).toList();
    matches.sort((a, b) {
      final at = a.started ?? a.scheduled;
      final bt = b.started ?? b.scheduled;
      if (at != null && bt != null) return at.compareTo(bt);
      return a.id.compareTo(b.id);
    });
    final scored = matches.where((m) => m.hasResult).length;
    logLine('  $name: ${matches.length} matches ($scored scored), '
        '${skills.length} skills runs');
    if (scored >= 30) {
      result.add(EventData(id, name, matches, skills));
      (state['events'] as List).add({
        'id': id,
        'name': name,
        'matches': matches.length,
        'scored': scored,
      });
    }
  }
  return result;
}

// ─────────────────────── parameterized model + replay ─────────────────────

class Params {
  final double beta;
  final double tau;
  final double priorScale;
  const Params({this.beta = 25 / 6, this.tau = 25 / 300, this.priorScale = 2});

  Params mutate(Random rng, double heat) => Params(
        beta: (beta + rng.nextGaussian() * 1.2 * heat).clamp(1.5, 9.0),
        tau: (tau + rng.nextGaussian() * 0.06 * heat).clamp(0.0, 0.4),
        priorScale:
            (priorScale + rng.nextGaussian() * 1.0 * heat).clamp(0.0, 6.0),
      );

  Map<String, dynamic> toJson() => {
        'beta': double.parse(beta.toStringAsFixed(3)),
        'tau': double.parse(tau.toStringAsFixed(4)),
        'priorScale': double.parse(priorScale.toStringAsFixed(2)),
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

/// Same math as lib/utils/trueskill.dart, with instance parameters so the
/// tuner can search over beta / tau / prior weight.
class TunableRater {
  final Params p;
  final ratings = <int, TrueSkillRating>{};
  TunableRater(this.p, List<SkillRun> skills) {
    final standings = SkillsStanding.fromRuns(skills);
    if (standings.length >= 2 && p.priorScale > 0) {
      final vals = standings.map((s) => s.combined.toDouble()).toList();
      final mean = vals.reduce((a, b) => a + b) / vals.length;
      var variance = 0.0;
      for (final v in vals) {
        variance += (v - mean) * (v - mean);
      }
      final std = sqrt(variance / vals.length);
      if (std > 1e-6) {
        for (final s in standings) {
          final z = ((s.combined - mean) / std).clamp(-2.5, 2.5);
          ratings[s.team.id] =
              TrueSkillRating(mu: TrueSkill.mu0 + z * p.priorScale);
        }
      }
    }
  }

  TrueSkillRating of(int id) => ratings[id] ?? const TrueSkillRating();

  double winProb(List<int> red, List<int> blue) {
    final muR = red.map((t) => of(t).mu).reduce((a, b) => a + b);
    final muB = blue.map((t) => of(t).mu).reduce((a, b) => a + b);
    final varSum = [...red, ...blue]
        .map((t) => of(t).sigma * of(t).sigma)
        .reduce((a, b) => a + b);
    final n = red.length + blue.length;
    return TrueSkill.cdf((muR - muB) / sqrt(n * p.beta * p.beta + varSum));
  }

  void update(List<int> winners, List<int> losers, {bool draw = false}) {
    double dynVar(int id) => of(id).sigma * of(id).sigma + p.tau * p.tau;
    final n = winners.length + losers.length;
    final c2 = [...winners, ...losers].map(dynVar).reduce((a, b) => a + b) +
        n * p.beta * p.beta;
    final c = sqrt(c2);
    final muW = winners.map((t) => of(t).mu).reduce((a, b) => a + b);
    final muL = losers.map((t) => of(t).mu).reduce((a, b) => a + b);
    final eps = TrueSkill.inverseCdf((TrueSkill.drawProbability + 1) / 2) *
        sqrt(n.toDouble()) *
        p.beta;
    final t = (muW - muL) / c, e = eps / c;

    double pdf(double x) => exp(-x * x / 2) / sqrt(2 * pi);
    double v, w;
    if (draw) {
      final denom =
          max(TrueSkill.cdf(e - t) - TrueSkill.cdf(-e - t), 1e-12);
      v = (pdf(-e - t) - pdf(e - t)) / denom;
      w = v * v + ((e - t) * pdf(e - t) + (e + t) * pdf(e + t)) / denom;
    } else {
      final denom = max(TrueSkill.cdf(t - e), 1e-12);
      v = pdf(t - e) / denom;
      w = v * (v + t - e);
    }
    w = w.clamp(0.0, 0.9999);

    void apply(List<int> team, double sign) {
      for (final id in team) {
        final variance = dynVar(id);
        final mu = of(id).mu + sign * (variance / c) * v;
        final s2 = variance * (1 - (variance / c2) * w);
        ratings[id] = TrueSkillRating(mu: mu, sigma: sqrt(max(s2, 1e-6)));
      }
    }

    apply(winners, 1);
    apply(losers, -1);
  }
}

class ReplayResult {
  int predictions = 0, correct = 0;
  int settledPredictions = 0, settledCorrect = 0;
  double brierSum = 0;
  double get accuracy => predictions == 0 ? 0 : correct / predictions;
  double get settledAccuracy =>
      settledPredictions == 0 ? 0 : settledCorrect / settledPredictions;
  double get brier => predictions == 0 ? 1 : brierSum / predictions;
}

/// Chronological blind replay: predict → score → update. "Settled" counts
/// only predictions where every team already has ≥2 rated matches.
ReplayResult replay(Params p, EventData event) {
  final rater = TunableRater(p, event.skills);
  final played = <int, int>{};
  final r = ReplayResult();

  for (final m in event.matches) {
    if (!m.hasResult) continue;
    final red = m.red, blue = m.blue;
    if (red == null || blue == null) continue;
    final rs = red.score, bs = blue.score;
    if (rs == null || bs == null) continue;
    final redIds = red.teams.map((t) => t.team.id).toList();
    final blueIds = blue.teams.map((t) => t.team.id).toList();
    if (redIds.isEmpty || blueIds.isEmpty) continue;

    if (rs != bs) {
      final prob = rater.winProb(redIds, blueIds);
      final redWon = rs > bs;
      final hit = (prob > 0.5) == redWon;
      r.predictions++;
      if (hit) r.correct++;
      final outcome = redWon ? 1.0 : 0.0;
      r.brierSum += (prob - outcome) * (prob - outcome);
      final settled =
          [...redIds, ...blueIds].every((id) => (played[id] ?? 0) >= 2);
      if (settled) {
        r.settledPredictions++;
        if (hit) r.settledCorrect++;
      }
    }

    if (rs >= bs) {
      rater.update(redIds, blueIds, draw: rs == bs);
    } else {
      rater.update(blueIds, redIds);
    }
    for (final id in [...redIds, ...blueIds]) {
      played.update(id, (v) => v + 1, ifAbsent: () => 1);
    }
  }
  return r;
}

double trainScore(Params p, List<EventData> train) {
  // Mean Brier across training events (lower = better calibrated).
  var sum = 0.0;
  for (final e in train) {
    sum += replay(p, e).brier;
  }
  return sum / train.length;
}

// ─────────────────────────────── the lab ──────────────────────────────────

Future<void> runLab(List<EventData> events) async {
  // Blind event = most scored matches (best statistical power); never trains.
  events.sort((a, b) => b.matches
      .where((m) => m.hasResult)
      .length
      .compareTo(a.matches.where((m) => m.hasResult).length));
  final blind = events.first;
  final train = events.sublist(1);
  state['blindEvent'] = {'id': blind.id, 'name': blind.name};
  logLine('BLIND event (never trained on): ${blind.name}');
  logLine('Training pool: ${train.map((e) => e.name).join(' · ')}');

  final rng = Random(42);
  var best = const Params();
  var bestScore = trainScore(best, train);
  const maxGen = 40;
  const populationPerGen = 8;
  const target = 0.66; // settled blind accuracy considered "good enough"
  var sinceImprovement = 0;

  setPhase('training generations');
  for (var gen = 0; gen <= maxGen; gen++) {
    if (gen > 0) {
      final heat = 1.0 - gen / (maxGen + 4); // anneal mutations
      var improved = false;
      for (var i = 0; i < populationPerGen; i++) {
        final cand = best.mutate(rng, heat);
        final score = trainScore(cand, train);
        if (score < bestScore) {
          best = cand;
          bestScore = score;
          improved = true;
        }
      }
      sinceImprovement = improved ? 0 : sinceImprovement + 1;
    }

    final blindResult = replay(best, blind);
    final trainAccs = train.map((e) => replay(best, e).accuracy).toList();
    final gRecord = {
      'gen': gen,
      'params': best.toJson(),
      'trainBrier': double.parse(bestScore.toStringAsFixed(4)),
      'trainAcc': double.parse(
          (trainAccs.reduce((a, b) => a + b) / trainAccs.length)
              .toStringAsFixed(4)),
      'blindAcc': double.parse(blindResult.accuracy.toStringAsFixed(4)),
      'blindSettledAcc':
          double.parse(blindResult.settledAccuracy.toStringAsFixed(4)),
      'blindBrier': double.parse(blindResult.brier.toStringAsFixed(4)),
      'blindPredictions': blindResult.predictions,
    };
    (state['generations'] as List).add(gRecord);
    state['best'] = gRecord;
    logLine('gen $gen: trainBrier=${gRecord['trainBrier']} '
        'blindAcc=${(blindResult.accuracy * 100).toStringAsFixed(1)}% '
        'settled=${(blindResult.settledAccuracy * 100).toStringAsFixed(1)}% '
        '(β=${best.beta.toStringAsFixed(2)} τ=${best.tau.toStringAsFixed(3)} '
        'prior=${best.priorScale.toStringAsFixed(2)})');

    if (blindResult.settledAccuracy >= target && gen >= 5) {
      logLine('Target settled blind accuracy ≥ ${target * 100}% reached — '
          'stopping.');
      break;
    }
    if (sinceImprovement >= 8) {
      logLine('No training improvement for 8 generations — converged.');
      break;
    }
    await Future.delayed(const Duration(milliseconds: 50));
  }

  setPhase('done');
  state['done'] = true;
  final b = state['best'] as Map<String, dynamic>;
  logLine('FINAL: blind accuracy ${(b['blindAcc'] * 100).toStringAsFixed(1)}% '
      '(settled ${(b['blindSettledAcc'] * 100).toStringAsFixed(1)}%) on '
      '${state['blindEvent']?['name']} with ${b['params']}');
  logLine('To adopt: beta/tau → lib/utils/trueskill.dart, '
      'priorScale → prediction_service skills prior.');
}

// ───────────────────────────── demo data (no key) ─────────────────────────

List<EventData> demoEvents(int n) {
  final rng = Random(7);
  final out = <EventData>[];
  for (var e = 0; e < n; e++) {
    final strength = {for (var t = 1; t <= 40; t++) t: rng.nextGaussian() * 12};
    final matches = <VexMatch>[];
    for (var i = 0; i < 90; i++) {
      final ids = (List.generate(40, (i) => i + 1)..shuffle(rng)).take(4).toList();
      final red = ids.sublist(0, 2), blue = ids.sublist(2);
      final diff = strength[red[0]]! + strength[red[1]]! -
          strength[blue[0]]! - strength[blue[1]]!;
      final redScore = max(0, 50 + diff + rng.nextGaussian() * 14).round();
      final blueScore = max(0, 50 - diff + rng.nextGaussian() * 14).round();
      matches.add(VexMatch.fromJson({
        'id': e * 1000 + i,
        'round': 2,
        'instance': 1,
        'matchnum': i,
        'scored': true,
        'name': 'Q$i',
        'scheduled':
            DateTime(2025, 8, 1 + e).add(Duration(minutes: i * 7)).toIso8601String(),
        'alliances': [
          {
            'color': 'red',
            'score': redScore,
            'teams': [for (final t in red) {'team': {'id': t, 'name': 'T$t'}}],
          },
          {
            'color': 'blue',
            'score': blueScore,
            'teams': [for (final t in blue) {'team': {'id': t, 'name': 'T$t'}}],
          },
        ],
      }));
    }
    out.add(EventData(9000 + e, 'Synthetic Signature #${e + 1}', matches, []));
    (state['events'] as List).add({
      'id': 9000 + e,
      'name': 'Synthetic Signature #${e + 1}',
      'matches': 90,
      'scored': 90,
    });
  }
  state['season'] = 'Synthetic (demo mode — no API key)';
  return out;
}

// ─────────────────────────────── web server ───────────────────────────────

Future<void> serve(int port) async {
  final server = await HttpServer.bind(InternetAddress.anyIPv4, port);
  logLine('Dashboard listening on port $port');
  server.listen((req) async {
    try {
      if (req.uri.path == '/state.json') {
        req.response.headers.contentType = ContentType.json;
        req.response.headers.set('Cache-Control', 'no-store');
        req.response.write(jsonEncode(state));
      } else {
        req.response.headers.contentType = ContentType.html;
        req.response.write(_dashboardHtml);
      }
    } catch (_) {
      req.response.statusCode = 500;
    }
    await req.response.close();
  });
}

const _dashboardHtml = r'''<!doctype html><html><head>
<meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1">
<title>Vortex Backtest Lab</title>
<style>
:root{--bg0:#070B09;--bg1:#102019;--glass:rgba(33,48,40,.6);--line:rgba(255,255,255,.13);
--tx:#EFF4F1;--tx2:#A4B3AA;--em:#3ED690;--emb:#63E6AE;--sky:#5C9BD9;--amber:#D9B25C;--rose:#D97A96}
*{margin:0;padding:0;box-sizing:border-box}
body{font-family:-apple-system,BlinkMacSystemFont,"Segoe UI",system-ui,sans-serif;
background:linear-gradient(135deg,var(--bg0),#0C1210 55%,var(--bg1));color:var(--tx);
min-height:100vh;padding:28px 20px 60px}
.wrap{max-width:1080px;margin:0 auto}
h1{font-size:26px;letter-spacing:-.4px}
h1 .tick{color:var(--emb)}
.sub{color:var(--tx2);font-size:13px;margin-top:6px}
.grid{display:grid;grid-template-columns:repeat(auto-fit,minmax(150px,1fr));gap:12px;margin:22px 0}
.stat{background:var(--glass);border:1px solid var(--line);border-radius:20px;padding:14px 16px}
.stat .k{font-size:10px;letter-spacing:2px;color:var(--tx2);text-transform:uppercase}
.stat .v{font-size:26px;font-weight:800;margin-top:4px;font-variant-numeric:tabular-nums}
.stat .v.em{color:var(--emb)}
.card{background:var(--glass);border:1px solid var(--line);border-radius:24px;padding:18px;margin-top:14px}
.card h2{font-size:11px;letter-spacing:2.4px;color:var(--tx2);text-transform:uppercase;margin-bottom:12px}
canvas{width:100%;height:240px}
.log{font-family:ui-monospace,Menlo,Consolas,monospace;font-size:11px;line-height:1.7;
color:var(--tx2);max-height:260px;overflow-y:auto;white-space:pre-wrap}
.pill{display:inline-block;border-radius:999px;padding:3px 12px;font-size:10px;font-weight:600;
letter-spacing:1.4px;background:rgba(62,214,144,.14);color:var(--emb);border:1px solid rgba(62,214,144,.4)}
.pill.run{background:rgba(217,178,92,.14);color:var(--amber);border-color:rgba(217,178,92,.4)}
table{width:100%;border-collapse:collapse;font-size:12px;font-variant-numeric:tabular-nums}
td,th{padding:6px 8px;text-align:right;border-bottom:1px solid var(--line)}
td:first-child,th:first-child{text-align:left}
th{color:var(--tx2);font-weight:600;font-size:10px;letter-spacing:1.4px;text-transform:uppercase}
</style></head><body><div class="wrap">
<h1>Vortex Backtest Lab <span class="tick" id="phasePill"></span></h1>
<div class="sub" id="sub">connecting…</div>
<div class="grid">
<div class="stat"><div class="k">Generation</div><div class="v" id="gen">—</div></div>
<div class="stat"><div class="k">Blind accuracy</div><div class="v em" id="blind">—</div></div>
<div class="stat"><div class="k">Settled blind</div><div class="v em" id="settled">—</div></div>
<div class="stat"><div class="k">Train Brier ↓</div><div class="v" id="brier">—</div></div>
<div class="stat"><div class="k">Blind predictions</div><div class="v" id="npred">—</div></div>
</div>
<div class="card"><h2>Accuracy per generation — blind event (never trained on)</h2>
<canvas id="chart" width="1040" height="240"></canvas></div>
<div class="card"><h2>Best parameters</h2><div id="params" style="font-size:14px;font-variant-numeric:tabular-nums">—</div></div>
<div class="card"><h2>Data</h2><table id="events"><tr><th>Event</th><th>Matches</th><th>Scored</th></tr></table></div>
<div class="card"><h2>Live log</h2><div class="log" id="log"></div></div>
</div><script>
async function tick(){
try{
const s=await (await fetch('/state.json',{cache:'no-store'})).json();
const b=s.best;
document.getElementById('phasePill').innerHTML=s.done?'<span class="pill">DONE</span>':'<span class="pill run">'+s.phase.toUpperCase()+'</span>';
document.getElementById('sub').textContent=(s.season?('Season: '+s.season+' · '):'')+(s.blindEvent?('Blind event: '+s.blindEvent.name):'');
if(b){
document.getElementById('gen').textContent=b.gen;
document.getElementById('blind').textContent=(b.blindAcc*100).toFixed(1)+'%';
document.getElementById('settled').textContent=(b.blindSettledAcc*100).toFixed(1)+'%';
document.getElementById('brier').textContent=b.trainBrier;
document.getElementById('npred').textContent=b.blindPredictions;
document.getElementById('params').textContent='β = '+b.params.beta+'   ·   τ = '+b.params.tau+'   ·   skills prior = '+b.params.priorScale;
}
const et=document.getElementById('events');
et.innerHTML='<tr><th>Event</th><th>Matches</th><th>Scored</th></tr>'+s.events.map(e=>'<tr><td>'+e.name+(s.blindEvent&&e.id===s.blindEvent.id?'  🔒 blind':'')+'</td><td>'+e.matches+'</td><td>'+e.scored+'</td></tr>').join('');
document.getElementById('log').textContent=s.log.slice(-60).join('\n');
const lg=document.getElementById('log');lg.scrollTop=lg.scrollHeight;
drawChart(s.generations,s.target);
}catch(e){}
setTimeout(tick,2000);}
function drawChart(gens,target){
const c=document.getElementById('chart'),x=c.getContext('2d');
x.clearRect(0,0,c.width,c.height);
if(!gens||!gens.length)return;
const W=c.width,H=c.height,P=34;
const lo=.4,hi=.85;
const X=i=>P+(W-2*P)*(gens.length===1?.5:i/(gens.length-1));
const Y=v=>H-P-(H-2*P)*((v-lo)/(hi-lo));
x.strokeStyle='rgba(255,255,255,.08)';x.fillStyle='#A4B3AA';x.font='10px system-ui';
for(const g of [.5,.6,.7,.8]){x.beginPath();x.moveTo(P,Y(g));x.lineTo(W-P,Y(g));x.stroke();x.fillText((g*100)+'%',4,Y(g)+3);}
x.strokeStyle='rgba(217,178,92,.55)';x.setLineDash([5,5]);x.beginPath();x.moveTo(P,Y(target));x.lineTo(W-P,Y(target));x.stroke();x.setLineDash([]);
function line(key,color){x.strokeStyle=color;x.lineWidth=2;x.beginPath();
gens.forEach((g,i)=>{const y=Y(Math.max(lo,Math.min(hi,g[key])));i?x.lineTo(X(i),y):x.moveTo(X(i),y)});x.stroke();
const last=gens[gens.length-1];x.fillStyle=color;x.beginPath();x.arc(X(gens.length-1),Y(Math.max(lo,Math.min(hi,last[key]))),4,0,7);x.fill();}
line('trainAcc','#5C9BD9');line('blindAcc','#3ED690');line('blindSettledAcc','#63E6AE');
x.fillStyle='#A4B3AA';x.fillText('— train',W-190,14);x.fillStyle='#3ED690';x.fillText('— blind',W-140,14);x.fillStyle='#63E6AE';x.fillText('— blind (settled)',W-92,14);
}
tick();
</script></body></html>''';

// ─────────────────────────────────── main ─────────────────────────────────

Future<void> main(List<String> args) async {
  final argMap = {
    for (final a in args.where((a) => a.startsWith('--') && a.contains('=')))
      a.split('=')[0]: a.split('=').sublist(1).join('='),
  };
  final demo = args.contains('--demo');
  final port = int.tryParse(argMap['--port'] ?? '') ?? 8787;
  final key = argMap['--key'] ?? Platform.environment['VEX_KEY'] ?? '';

  await serve(port);

  try {
    List<EventData> events;
    if (demo) {
      setPhase('generating synthetic data (demo)');
      events = demoEvents(5);
    } else {
      if (key.isEmpty) {
        setPhase('error');
        logLine('No API key. Pass --key=<token> or set VEX_KEY.');
        return; // keep serving so the dashboard shows the error
      }
      events = await fetchSignatureEvents(Api(key));
      if (events.length < 3) {
        setPhase('error');
        logLine('Not enough usable events (${events.length}) to hold one '
            'out blind and still train.');
        return;
      }
    }
    await runLab(events);
  } catch (e) {
    setPhase('error');
    logLine('FAILED: $e');
  }
}
