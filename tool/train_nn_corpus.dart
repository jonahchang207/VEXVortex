// VEX Vortex — train the match-outcome net from the resync's on-disk corpus.
//
// tool/train_nn.dart fetches a SAMPLED slice of two seasons from the API. This
// one reads the FULL corpus that tool/push_trueskill.dart already cached
// (cache/<seasonId>/ts_<eventId>.json = every match of every round,
// sk_<eventId>.json = that event's real skills runs), so it makes no API calls
// at all, uses every event, and feeds the engine real driver+programming runs.
//
//   dart run tool/train_nn_corpus.dart --train=190,197 --blind=204 [--cache=DIR]
//        [--out=weights.txt]
//
//   --max-events N        events sampled per training season (default 60)
//   --blind-max-events N  events used from the blind season (default 120)
//   --rebuild-every N     engine rebuild cadence within an event (app: 12)
//   --train   completed season ids, oldest first (each replayed on its own —
//             ratings never cross seasons)
//   --blind   the newest season (e.g. the in-progress Override): never touched
//             by training or model selection in stage A
//
// Two stages, one honest gate:
//   A  train on the --train seasons, evaluate blind on the WHOLE --blind season
//   B  train on the --train seasons + the FIRST 70% of the blind season's
//      matches (time-ordered, never random), evaluate on its LAST 30% — this
//      asks "does learning from the new game's early events help?"
//   Weights ship only if a net beats the plain analytic TrueSkill baseline out
//   of sample (lower log-loss AND no worse accuracy). B is preferred when it
//   beats both A and the baseline on the shared last-30% slice.
//
// Features come from PredictionEngine.featuresFor via CorpusReplay — the exact
// code that serves live win bars — so what is trained is what runs.

import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:vex_vortex/models/match.dart';
import 'package:vex_vortex/models/skill.dart';
import 'package:vex_vortex/services/corpus_replay.dart';
import 'package:vex_vortex/services/engine_params.dart';
import 'package:vex_vortex/utils/nn.dart';

void say(String m) => stdout.writeln(m);

String get _labBase {
  final e = Platform.environment;
  if (e['VEXLAB_DIR'] != null) return e['VEXLAB_DIR']!;
  if (e['LOCALAPPDATA'] != null) {
    return '${e['LOCALAPPDATA']!.replaceAll(r'\', '/')}/VexVortexLab';
  }
  return '${e['HOME'] ?? '.'}/vexvortex-lab';
}

class SeasonData {
  final List<VexMatch> matches;
  final Map<int, List<SkillRun>> skills;
  SeasonData(this.matches, this.skills);
}

/// Full-season exports from the MacServer (see tool/eval_priors.dart):
/// `matches_<id>.jsonl` (event_matches rows) + `skills_<id>.jsonl`.
SeasonData loadJsonl(String dir, int seasonId) {
  final matches = <VexMatch>[];
  for (final line in File('$dir/matches_$seasonId.jsonl').readAsLinesSync()) {
    if (line.trim().startsWith('{')) {
      matches.add(VexMatch.fromSupabaseRow(jsonDecode(line) as Map<String, dynamic>));
    }
  }
  final skills = <int, List<SkillRun>>{};
  final sf = File('$dir/skills_$seasonId.jsonl');
  if (sf.existsSync()) {
    for (final line in sf.readAsLinesSync()) {
      if (!line.trim().startsWith('{')) continue;
      final r = jsonDecode(line) as Map<String, dynamic>;
      final eid = (r['event_id'] as num?)?.toInt();
      if (eid == null) continue;
      skills.putIfAbsent(eid, () => []).add(SkillRun.fromJson({
        'id': r['id'],
        'event': {'id': eid, 'name': ''},
        'team': {'id': r['team_id'], 'name': ''},
        'type': r['type'],
        'season': {'id': r['season_id'], 'name': ''},
        'rank': r['rank'] ?? 0,
        'score': r['score'] ?? 0,
        'attempts': r['attempts'] ?? 0,
      }));
    }
  }
  return SeasonData(matches, skills);
}

SeasonData loadSeason(String cacheRoot, int seasonId) {
  final dir = Directory('$cacheRoot/$seasonId');
  if (!dir.existsSync()) {
    say('No cache for season $seasonId at ${dir.path}');
    exit(2);
  }
  final matches = <VexMatch>[];
  final skills = <int, List<SkillRun>>{};
  for (final f in dir.listSync().whereType<File>()) {
    final name = f.uri.pathSegments.last;
    final m = RegExp(r'^(ts|sk)_(\d+)\.json$').firstMatch(name);
    if (m == null) continue;
    final eventId = int.parse(m.group(2)!);
    final rows = (jsonDecode(f.readAsStringSync()) as List)
        .whereType<Map<String, dynamic>>();
    if (m.group(1) == 'ts') {
      for (final r in rows) {
        matches.add(VexMatch.fromJson(r));
      }
    } else {
      skills[eventId] = [for (final r in rows) SkillRun.fromJson(r)];
    }
  }
  return SeasonData(matches, skills);
}

/// Pick up to [max] events via the shared sampler (see
/// [CorpusReplay.sampleEvents]) so the trainer and the on-device tuner learn
/// from the same kind of slice, then keep only those events' skills.
SeasonData selectEvents(SeasonData s, int max) {
  final picked = CorpusReplay.sampleEvents(s.matches, maxEvents: max);
  if (identical(picked, s.matches)) return s;
  final keep = {for (final m in picked) m.event.id};
  return SeasonData(
    picked,
    {for (final e in s.skills.entries) if (keep.contains(e.key)) e.key: e.value},
  );
}

int _rebuildEvery = CorpusReplay.rebuildEvery;
int? _earlyWeeks; // --early-weeks: train on a season's opening weeks only
final _sampleCache = <String, List<MatchSample>>{};

/// Keep only events whose first match falls within [weeks] of the season's
/// first match. A model is served at a particular STAGE of a season: early on,
/// most teams have little or no history, and a net fitted to mature seasons
/// learns to lean on history that isn't there yet (measured: worse on early
/// Override than the shipped net, log-loss +0.023).
SeasonData earlySeason(SeasonData s, int weeks) {
  DateTime? t(VexMatch m) => (m.started ?? m.scheduled)?.toUtc();
  final first = <int, DateTime>{};
  for (final m in s.matches) {
    final x = t(m);
    if (x == null) continue;
    final e = m.event.id;
    if (!first.containsKey(e) || x.isBefore(first[e]!)) first[e] = x;
  }
  if (first.isEmpty) return s;
  final start = first.values.reduce((a, b) => a.isBefore(b) ? a : b);
  final cutoff = start.add(Duration(days: 7 * weeks));
  final keep = {for (final e in first.entries) if (e.value.isBefore(cutoff)) e.key};
  return SeasonData(
    [for (final m in s.matches) if (keep.contains(m.event.id)) m],
    {for (final e in s.skills.entries) if (keep.contains(e.key)) e.key: e.value},
  );
}

List<MatchSample> samplesFor(int seasonId, SeasonData s, int maxEvents,
    {bool training = false}) {
  final weeks = training ? _earlyWeeks : null;
  final key = '$seasonId/$maxEvents/$_rebuildEvery/${weeks ?? 'all'}';
  return _sampleCache.putIfAbsent(key, () {
    final scoped = weeks == null ? s : earlySeason(s, weeks);
    final picked = selectEvents(scoped, maxEvents);
    final events = picked.matches.map((m) => m.event.id).toSet().length;
    final sw = Stopwatch()..start();
    say('  replaying season $seasonId: $events events, '
        '${picked.matches.length} matches (rebuild every $_rebuildEvery)…');
    final rows = CorpusReplay.samples(
      picked.matches,
      params: EngineParams.defaults,
      skillsByEvent: picked.skills,
      rebuildEvery: _rebuildEvery,
    );
    say('  → ${rows.length} samples in ${sw.elapsed.inSeconds}s');
    return rows;
  });
}

void report(String label, MatchNet net, List<MatchSample> d) {
  say('  ${label.padRight(24)} '
      'acc ${(NetTrainer.accuracy(net, d) * 100).toStringAsFixed(2)}%  '
      'logloss ${NetTrainer.logLoss(net, d).toStringAsFixed(4)}  '
      'brier ${NetTrainer.brier(net, d).toStringAsFixed(4)}');
}

bool beats(MatchNet net, MatchNet ref, List<MatchSample> d) =>
    NetTrainer.logLoss(net, d) < NetTrainer.logLoss(ref, d) &&
    NetTrainer.accuracy(net, d) >= NetTrainer.accuracy(ref, d);

MatchNet fit(List<MatchSample> all, String label) {
  // Validation = the newest 15% of the TRAINING rows only.
  final cut = (all.length * 0.85).round();
  final train = all.sublist(0, cut), val = all.sublist(cut);
  say('\nTraining $label: ${train.length} train / ${val.length} validation');
  var last = -1;
  return const NetTrainer().train(
    train,
    validation: val,
    epochs: 120,
    rng: Random(20261016),
    onEpoch: (e, tl, vl) {
      if (e ~/ 20 != last) {
        last = e ~/ 20;
        say('  epoch ${e.toString().padLeft(3)}  '
            'train ${tl.toStringAsFixed(4)}  val ${vl.toStringAsFixed(4)}');
      }
    },
  );
}


/// Paired comparison of per-match log-loss: mean difference (net - reference),
/// its standard error, and the t statistic. Negative mean = the net is better.
/// A few-thousand-match slice can show a "win" that is just noise; this says
/// how many standard errors the win is worth.
void paired(String label, MatchNet net, MatchNet ref, List<MatchSample> d) {
  double ll(MatchNet n, MatchSample s) {
    final p = n.predict(s.features, s.anchorLogit).clamp(1e-9, 1 - 1e-9);
    return -(s.label * log(p) + (1 - s.label) * log(1 - p));
  }
  final diffs = [for (final s in d) ll(net, s) - ll(ref, s)];
  final n = diffs.length;
  final mean = diffs.reduce((a, b) => a + b) / n;
  var v = 0.0;
  for (final x in diffs) {
    v += (x - mean) * (x - mean);
  }
  final se = sqrt(v / (n - 1) / n);
  say('  $label: Δlogloss ${mean.toStringAsFixed(5)} ± ${se.toStringAsFixed(5)} '
      '(t = ${(mean / se).toStringAsFixed(2)}, n=$n; negative t = net better)');
}

Future<void> main(List<String> args) async {
  final argMap = {
    for (final a in args.where((a) => a.startsWith('--') && a.contains('=')))
      a.split('=')[0]: a.split('=').sublist(1).join('='),
  };
  final cache = argMap['--cache'] ?? '$_labBase/cache';
  final jsonl = argMap['--jsonl'];
  final trainIds = (argMap['--train'] ?? '')
      .split(',')
      .where((s) => s.isNotEmpty)
      .map(int.parse)
      .toList();
  final blindId = int.tryParse(argMap['--blind'] ?? '');
  if (trainIds.isEmpty || blindId == null) {
    say('usage: dart run tool/train_nn_corpus.dart --train=190,197 --blind=204');
    exit(2);
  }

  final maxEvents = int.tryParse(argMap['--max-events'] ?? '') ?? 60;
  final blindMaxEvents = int.tryParse(argMap['--blind-max-events'] ?? '') ?? 120;
  _earlyWeeks = int.tryParse(argMap['--early-weeks'] ?? '');
  _rebuildEvery = int.tryParse(argMap['--rebuild-every'] ?? '') ??
      CorpusReplay.rebuildEvery;

  // Re-evaluate previously saved weights on the blind season (no training).
  final evalFile = argMap['--eval-weights'];
  if (evalFile != null) {
    final net = MatchNet.deserialize(File(evalFile).readAsStringSync().trim());
    if (net == null) {
      say('Could not parse weights in $evalFile');
      exit(2);
    }
    final bs = loadSeason(cache, blindId);
    final rows = samplesFor(blindId, bs, blindMaxEvents);
    final base = MatchNet.baseline();
    final tail = rows.sublist((rows.length * 0.7).round());
    say('\n=== weights from $evalFile on season $blindId ===');
    say('-- full season (${rows.length}); includes the part B trained on --');
    report('analytic baseline', base, rows);
    report('neural net', net, rows);
    say('-- last 30% (${tail.length}); never trained on --');
    report('analytic baseline', base, tail);
    report('neural net', net, tail);
    paired('tail', net, base, tail);
    return;
  }

  final trainRows = <MatchSample>[];
  for (final id in trainIds) {
    final s = jsonl != null ? loadJsonl(jsonl, id) : loadSeason(cache, id);
    say('season $id: ${s.matches.length} matches loaded, '
        '${s.skills.length} events with skills');
    trainRows.addAll(samplesFor(id, s, id == blindId ? blindMaxEvents : maxEvents,
        training: true));
  }
  final blindSeason =
      jsonl != null ? loadJsonl(jsonl, blindId) : loadSeason(cache, blindId);
  say('blind season $blindId: ${blindSeason.matches.length} matches loaded');
  final blind = samplesFor(blindId, blindSeason, blindMaxEvents);
  say('  ${blind.length} decisive qualification samples');
  if (trainRows.length < 2000 || blind.length < 300) {
    say('Corpus too small to train honestly — is the resync finished for '
        'these seasons? Aborting.');
    exit(1);
  }

  final baseline = MatchNet.baseline();

  // ── Stage A: train on completed seasons, blind on the whole new season ──
  final netA = fit(trainRows, 'A (completed seasons only)');
  say('\n=== STAGE A — blind season $blindId, all ${blind.length} samples ===');
  final shipped = MatchNet.active(); // the weights live in the app today
  report('analytic baseline', baseline, blind);
  report('shipped net', shipped, blind);
  report('neural net A', netA, blind);

  // ── Stage B: also learn from the first 70% of the new season ──
  final cut70 = (blind.length * 0.7).round();
  final blindEarly = blind.sublist(0, cut70);
  final blindTail = blind.sublist(cut70);
  final netB = fit([...trainRows, ...blindEarly], 'B (+ early new-season matches)');
  say('\n=== STAGE B — last 30% of season $blindId (${blindTail.length} samples; '
      'never trained on by either net) ===');
  report('analytic baseline', baseline, blindTail);
  report('neural net A', netA, blindTail);
  report('neural net B', netB, blindTail);
  report('shipped net', shipped, blindTail);
  paired('B vs baseline', netB, baseline, blindTail);
  paired('B vs A       ', netB, netA, blindTail);
  paired('B vs shipped', netB, shipped, blindTail);
  paired('A vs shipped (full blind)', netA, shipped, blind);

  // ── Gate and pick ──
  final aOk = beats(netA, baseline, blind) && beats(netA, shipped, blind);
  final bOk = beats(netB, baseline, blindTail) &&
      beats(netB, netA, blindTail) &&
      beats(netB, shipped, blindTail);
  MatchNet? chosen;
  String why;
  if (bOk) {
    chosen = netB;
    why = 'B beats both the baseline and A on the held-out tail';
  } else if (aOk) {
    chosen = netA;
    why = 'A beats the baseline on the full blind season '
        '(B did not improve on it)';
  } else {
    why = 'neither net beats both the analytic baseline and the net that is '
        'shipped today, out of sample';
  }
  say('\nDECISION: $why');
  if (chosen == null) {
    say('Do NOT ship weights; MatchNet.baseline() remains the honest choice.');
    exit(3);
  }
  final out = argMap['--out'];
  final line = 'WEIGHTS=${chosen.serialize()}';
  if (out != null) File(out).writeAsStringSync('${chosen.serialize()}\n');
  say(line);
}
