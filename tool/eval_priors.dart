// VEX Vortex — does carrying season form into an event make predictions better?
//
// Replays a season event by event (in start order) and prices every decisive
// qualification match two ways, from identical inputs:
//
//   event-only  what the app/server ship today: PredictionEngine built from
//               this event's earlier matches + skills only
//   priors      the same, plus every team's season TrueSkill rating and match
//               count from events that had FINISHED before this one started
//               (strictly pre-event — no information from the future)
//
// Each is scored with the shipped net and with the plain TrueSkill baseline,
// overall and by how far into the event the match is.
//
//   dart run tool/eval_priors.dart --dir=<export dir> --season=204
//   (files: events_<id>.jsonl, matches_<id>.jsonl, skills_<id>.jsonl —
//    one row_to_json object per line, exported from the MacServer)

import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:vex_vortex/models/match.dart';
import 'package:vex_vortex/models/skill.dart';
import 'package:vex_vortex/services/engine_params.dart';
import 'package:vex_vortex/services/prediction_service.dart';
import 'package:vex_vortex/utils/nn.dart';
import 'package:vex_vortex/utils/trueskill.dart';

const _rebuildEvery = 4; // same cadence the server's replay uses

class Score {
  int n = 0, correct = 0;
  double logLoss = 0, brier = 0;
  void add(double p, bool redWon) {
    final pc = p.clamp(1e-6, 1 - 1e-6);
    n++;
    if ((pc > 0.5) == redWon) correct++;
    logLoss += -(redWon ? log(pc) : log(1 - pc));
    brier += pow(pc - (redWon ? 1 : 0), 2).toDouble();
  }

  String get line => n == 0
      ? 'n=0'
      : 'acc ${(100 * correct / n).toStringAsFixed(2)}%  '
          'logloss ${(logLoss / n).toStringAsFixed(4)}  '
          'brier ${(brier / n).toStringAsFixed(4)}  (n=$n)';
}

Iterable<Map<String, dynamic>> readJsonl(String path) sync* {
  for (final line in File(path).readAsLinesSync()) {
    if (line.trim().startsWith('{')) yield jsonDecode(line) as Map<String, dynamic>;
  }
}

DateTime? when(VexMatch m) => (m.started ?? m.scheduled)?.toUtc();

void main(List<String> args) {
  final arg = {
    for (final a in args.where((a) => a.contains('=')))
      a.split('=')[0]: a.split('=').sublist(1).join('='),
  };
  final dir = arg['--dir']!;
  final season = arg['--season']!;
  final params = EngineParams.defaults;

  final events = <int, (DateTime?, DateTime?)>{
    for (final r in readJsonl('$dir/events_$season.jsonl'))
      (r['id'] as num).toInt(): (
        DateTime.tryParse('${r['start']}')?.toUtc(),
        DateTime.tryParse('${r['end']}')?.toUtc(),
      ),
  };
  final byEvent = <int, List<VexMatch>>{};
  for (final r in readJsonl('$dir/matches_$season.jsonl')) {
    final m = VexMatch.fromSupabaseRow(r);
    byEvent.putIfAbsent(m.event.id, () => []).add(m);
  }
  final skillsByEvent = <int, List<SkillRun>>{};
  for (final r in readJsonl('$dir/skills_$season.jsonl')) {
    final eid = (r['event_id'] as num?)?.toInt();
    if (eid == null) continue;
    skillsByEvent.putIfAbsent(eid, () => []).add(SkillRun.fromJson({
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

  // Events with real qualification data, by start time.
  final usable = byEvent.keys
      .where((id) =>
          events[id]?.$1 != null &&
          byEvent[id]!.where((m) => m.isQualification && m.hasResult).length >= 12)
      .toList()
    ..sort((a, b) => events[a]!.$1!.compareTo(events[b]!.$1!));
  // The season state absorbs events in END order, only once they have ended
  // before the event being priced starts.
  final byEnd = [...usable]
    ..sort((a, b) => (events[a]!.$2 ?? events[a]!.$1!)
        .compareTo(events[b]!.$2 ?? events[b]!.$1!));
  var absorbed = 0;
  final seasonR = <int, TrueSkillRating>{};
  final seasonN = <int, int>{};

  void absorb(int eventId) {
    final qs = byEvent[eventId]!
        .where((m) =>
            m.isQualification &&
            m.hasResult &&
            m.red != null &&
            m.blue != null &&
            m.red!.score != null &&
            m.blue!.score != null &&
            m.red!.teams.isNotEmpty &&
            m.blue!.teams.isNotEmpty)
        .toList()
      ..sort((a, b) {
        final at = when(a), bt = when(b);
        if (at != null && bt != null) return at.compareTo(bt);
        return a.id.compareTo(b.id);
      });
    for (final m in qs) {
      final red = m.red!, blue = m.blue!;
      final rs = red.score!, bs = blue.score!;
      List<TrueSkillRating> of(List<AllianceTeam> ts) =>
          [for (final t in ts) seasonR[t.team.id] ?? const TrueSkillRating()];
      final (upA, upB) = rs >= bs
          ? TrueSkill.rateTwoTeams(of(red.teams), of(blue.teams),
              draw: rs == bs, beta: params.beta, tau: params.tau)
          : TrueSkill.rateTwoTeams(of(blue.teams), of(red.teams),
              beta: params.beta, tau: params.tau);
      final newRed = rs >= bs ? upA : upB, newBlue = rs >= bs ? upB : upA;
      for (final (i, t) in red.teams.indexed) {
        seasonR[t.team.id] = newRed[i];
        seasonN.update(t.team.id, (v) => v + 1, ifAbsent: () => 1);
      }
      for (final (i, t) in blue.teams.indexed) {
        seasonR[t.team.id] = newBlue[i];
        seasonN.update(t.team.id, (v) => v + 1, ifAbsent: () => 1);
      }
    }
  }

  final net = MatchNet.active(), base = MatchNet.baseline();
  // [variant][bucket]: variants = eventOnly/net, eventOnly/base, priors/net, priors/base
  const variants = ['event-only + net', 'event-only, TrueSkill only',
      'priors     + net', 'priors,     TrueSkill only',
      'widened    + net', 'widened,    TrueSkill only'];
  const buckets = ['all', 'matches 1-10 of event', 'matches 11-30', 'matches 31+'];
  final scores = [for (var v = 0; v < 6; v++) [for (var b = 0; b < 4; b++) Score()]];
  var withPriorCoverage = 0, teamSlots = 0;
  final sw = Stopwatch()..start();

  for (final eid in usable) {
    final start = events[eid]!.$1!;
    while (absorbed < byEnd.length &&
        (events[byEnd[absorbed]]!.$2 ?? events[byEnd[absorbed]]!.$1!)
            .isBefore(start)) {
      absorb(byEnd[absorbed]);
      absorbed++;
    }
    final skills = skillsByEvent[eid] ?? const <SkillRun>[];
    final byDiv = <int, List<VexMatch>>{};
    for (final m in byEvent[eid]!) {
      byDiv.putIfAbsent(m.division.id, () => []).add(m);
    }
    for (final div in byDiv.values) {
      final ordered = [...div]..sort((a, b) {
          final at = when(a), bt = when(b);
          if (at != null && bt != null) {
            final c = at.compareTo(bt);
            if (c != 0) return c;
          }
          return a.id.compareTo(b.id);
        });
      final teamIds = {
        for (final m in ordered)
          for (final a in m.alliances)
            for (final t in a.teams) t.team.id,
      };
      final priorR = {for (final id in teamIds) if (seasonR[id] != null) id: seasonR[id]!};
      final priorN = {for (final id in teamIds) if (seasonN[id] != null) id: seasonN[id]!};
      // Teams change between events (rebuilds, new drivers): re-widen sigma by
      // the tuned inter-event drift, as the self-tuner's replay does.
      final widened = {
        for (final e in priorR.entries)
          e.key: TrueSkillRating(
            mu: e.value.mu,
            sigma: min(TrueSkill.sigma0,
                sqrt(e.value.sigma * e.value.sigma +
                    params.interEventTau * params.interEventTau)),
          ),
      };
      withPriorCoverage += priorR.length;
      teamSlots += teamIds.length;

      final before = <VexMatch>[];
      late List<PredictionEngine> engines;
      var qualIndex = 0;
      for (final (i, m) in ordered.indexed) {
        if (i % _rebuildEvery == 0) {
          engines = [
            for (final n in [net, base])
              PredictionEngine.build(
                  matches: before, skills: skills, params: params, net: n),
            for (final n in [net, base])
              PredictionEngine.build(
                  matches: before,
                  skills: skills,
                  priorRatings: priorR,
                  priorPlayed: priorN,
                  params: params,
                  net: n),
            for (final n in [net, base])
              PredictionEngine.build(
                  matches: before,
                  skills: skills,
                  priorRatings: widened,
                  priorPlayed: priorN,
                  params: params,
                  net: n),
          ];
        }
        if (m.isQualification &&
            m.hasResult &&
            m.red?.score != null &&
            m.blue?.score != null &&
            m.red!.score != m.blue!.score) {
          qualIndex++;
          final redWon = m.red!.score! > m.blue!.score!;
          final bucket = qualIndex <= 10 ? 1 : (qualIndex <= 30 ? 2 : 3);
          final ps = [for (final e in engines) e.redWinProbability(m)];
          if (ps.every((p) => p != null)) {
            for (var v = 0; v < 6; v++) {
              scores[v][0].add(ps[v]!, redWon);
              scores[v][bucket].add(ps[v]!, redWon);
            }
          }
        }
        if (m.hasResult) before.add(m);
      }
    }
  }

  stdout.writeln('season $season: ${usable.length} events replayed in '
      '${sw.elapsed.inSeconds}s; ${(100 * withPriorCoverage / max(teamSlots, 1)).toStringAsFixed(1)}% '
      'of team-event slots had a season rating to carry in');
  for (var b = 0; b < buckets.length; b++) {
    stdout.writeln('\n— ${buckets[b]} —');
    for (var v = 0; v < 6; v++) {
      stdout.writeln('  ${variants[v].padRight(28)} ${scores[v][b].line}');
    }
  }
}
