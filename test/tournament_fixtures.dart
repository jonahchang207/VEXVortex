// Shared fixtures for the Tournament Mode tests (not a test file itself).
import 'dart:async';
import 'dart:math';

import 'package:vex_vortex/models/app_settings.dart';
import 'package:vex_vortex/models/award.dart';
import 'package:vex_vortex/models/event.dart';
import 'package:vex_vortex/models/id_info.dart';
import 'package:vex_vortex/models/live_event_data.dart';
import 'package:vex_vortex/models/match.dart';
import 'package:vex_vortex/models/ranking.dart';
import 'package:vex_vortex/models/skill.dart';
import 'package:vex_vortex/models/team.dart';
import 'package:vex_vortex/services/api_key_rotator.dart';
import 'package:vex_vortex/services/live_activity_service.dart';
import 'package:vex_vortex/services/notification_service.dart';
import 'package:vex_vortex/services/siri_snapshot_service.dart';
import 'package:vex_vortex/services/supabase_service.dart';
import 'package:vex_vortex/services/tournament_mode_service.dart';
import 'package:vex_vortex/services/vex_api_service.dart';

/// The first match's slot. Anchored to the real clock (whole minutes) so
/// the synthetic division's Q41 is "now" for code that reads DateTime.now()
/// — the screen's providers do; the pure tests pass their own `now`.
final base = () {
  final t = DateTime.now().toUtc().subtract(const Duration(minutes: 252));
  return DateTime.utc(t.year, t.month, t.day, t.hour, t.minute);
}();

String numberOf(int id) => '${id}A';

/// A 16-team division: 40 played quals (each started 12 minutes late), then
/// the rest of the schedule. Team 1 is us: red with 2 in Q41, blue with 5
/// in Q45, and in no other unplayed match. Rankings come back shuffled, as
/// the API sends them.
({List<VexMatch> matches, List<Ranking> rankings, List<SkillRun> skills})
    syntheticDivision() {
  final rng = Random(11);
  final strength = {
    for (var t = 1; t <= 16; t++) t: 10 + rng.nextDouble() * 40,
  };
  final matches = <VexMatch>[];
  for (var n = 1; n <= 56; n++) {
    List<int> four;
    if (n == 41) {
      four = [1, 2, 3, 4];
    } else if (n == 45) {
      four = [6, 7, 1, 5];
    } else {
      four = (List.generate(16, (i) => i + 1)..shuffle(rng)).take(4).toList();
      if (n > 41) four = [for (final t in four) t == 1 ? 16 : t];
      if (four.toSet().length < 4) four = [12, 13, 14, 15];
    }
    final done = n <= 40;
    final red = strength[four[0]]! + strength[four[1]]!;
    final blue = strength[four[2]]! + strength[four[3]]!;
    matches.add(match(n,
        red: four.sublist(0, 2),
        blue: four.sublist(2),
        redScore: done ? red.round() : null,
        blueScore: done ? blue.round() : null,
        scheduled: base.add(Duration(minutes: n * 6)),
        started: done ? base.add(Duration(minutes: n * 6 + 12)) : null,
        field: 'Field ${n % 2 + 1}'));
  }
  final wp = <int, int>{for (var t = 1; t <= 16; t++) t: 0};
  for (final m in matches.where((m) => m.hasResult)) {
    final redWon = m.red!.score! > m.blue!.score!;
    for (final t in (redWon ? m.red! : m.blue!).teams) {
      wp[t.team.id] = wp[t.team.id]! + 2;
    }
  }
  final order = wp.keys.toList()..sort((a, b) => wp[b]!.compareTo(wp[a]!));
  final rankings = <Ranking>[
    for (final (i, t) in order.indexed)
      ranking(t, i + 1, wins: wp[t]! ~/ 2, wp: wp[t]!),
  ]..shuffle(rng);
  return (
    matches: matches,
    rankings: rankings,
    skills: [
      skill(3, 'driver', 120),
      skill(3, 'programming', 90),
      skill(1, 'driver', 100),
      skill(1, 'programming', 60, attempts: 2),
      skill(9, 'driver', 80),
    ],
  );
}

VexMatch match(
  int matchnum, {
  required List<int> red,
  required List<int> blue,
  int? redScore,
  int? blueScore,
  int round = 2,
  int instance = 1,
  int? id,
  DateTime? scheduled,
  DateTime? started,
  int division = 1,
  String? field,
}) {
  Alliance side(String color, List<int> teams, int? score) => Alliance(
        color: color,
        score: score,
        teams: [
          for (final t in teams)
            AllianceTeam(team: IdInfo(id: t, name: numberOf(t))),
        ],
      );
  return VexMatch(
    id: id ?? round * 1000 + matchnum * 10 + instance,
    event: const IdInfo(id: 77, name: 'Test'),
    division: IdInfo(id: division, name: 'Division $division'),
    round: round,
    instance: instance,
    matchnum: matchnum,
    scheduled: scheduled,
    started: started,
    field: field,
    scored: redScore != null,
    name: 'Qualifier #$matchnum',
    alliances: [side('red', red, redScore), side('blue', blue, blueScore)],
  );
}

Ranking ranking(int teamId, int rank,
        {int wins = 0, int losses = 0, int ties = 0, int wp = 0}) =>
    Ranking(
      id: teamId * 7,
      event: const IdInfo(id: 77, name: 'Test'),
      division: const IdInfo(id: 1, name: 'Division 1'),
      rank: rank,
      team: IdInfo(id: teamId, name: numberOf(teamId)),
      wins: wins,
      losses: losses,
      ties: ties,
      wp: wp,
    );

SkillRun skill(int teamId, String type, int score, {int attempts = 1}) =>
    SkillRun(
      id: teamId * 13 + type.length,
      event: const IdInfo(id: 77, name: 'Test'),
      team: IdInfo(id: teamId, name: numberOf(teamId)),
      type: type,
      score: score,
      attempts: attempts,
    );

Award award(int id, String title, {List<int> winners = const []}) => Award(
      id: id,
      event: const IdInfo(id: 77, name: 'Test'),
      title: title,
      teamWinners: [
        for (final w in winners)
          TeamAwardWinner(team: IdInfo(id: w, name: numberOf(w))),
      ],
    );

VexEvent event({int id = 77, int divisions = 1}) => VexEvent(
      id: id,
      sku: 'RE-TEST-$id',
      name: 'Test Event $id',
      season: const IdInfo(id: 1, name: 'Season'),
      program: const IdInfo(id: 1, name: 'V5RC'),
      location: const Location(),
      divisions: [
        for (var d = 1; d <= divisions; d++)
          Division(id: d, name: 'Division $d'),
      ],
    );

const me = Team(id: 1, number: '1A');

/// Settings with no timers and no Live Activity, so a test is deterministic.
const quietSettings = AppSettings(
  teamNumber: '1A',
  tournamentAutoRefresh: false,
  liveActivityModes: {},
);

/// A scriptable API: per-division data, an optional gate every fetch waits
/// on, an optional failure, and call counters.
class FakeApi extends VexApiService {
  FakeApi() : super(ApiKeyRotator());

  final rankingsBy = <int, List<Ranking>>{};
  final matchesBy = <int, List<VexMatch>>{};
  List<SkillRun> skills = [];
  List<Award> awards = [];
  Completer<void>? gate;
  Object? failWith;
  int rankingCalls = 0;
  int matchCalls = 0;

  set rankings(List<Ranking> r) => rankingsBy[1] = r;
  set matches(List<VexMatch> m) => matchesBy[1] = m;

  Future<void> _wait() async {
    await gate?.future;
    final f = failWith;
    if (f != null) throw f;
  }

  @override
  Future<List<Ranking>> getDivisionRankings(int eventId, int divisionId) async {
    rankingCalls++;
    await _wait();
    return rankingsBy[divisionId] ?? const [];
  }

  @override
  Future<List<VexMatch>> getDivisionMatches(int eventId, int divisionId) async {
    matchCalls++;
    await _wait();
    return matchesBy[divisionId] ?? const [];
  }

  @override
  Future<List<SkillRun>> getEventSkills(int eventId) async {
    await _wait();
    return skills;
  }

  @override
  Future<List<Award>> getEventAwards(int eventId) async {
    await _wait();
    return awards;
  }
}

class FakeNotifications extends NotificationService {
  final shown = <String>[];

  @override
  Future<void> init() async {}

  @override
  Future<void> show(String title, String body, {int? id}) async =>
      shown.add('$title | $body');
}

class FakeLiveActivity extends LiveActivityService {
  int starts = 0;
  int ends = 0;
  int updates = 0;
  Set<LiveActivityMode>? modes;
  int? lastRankDelta;

  @override
  Future<void> start({
    required String eventName,
    required String teamNumber,
    required Set<LiveActivityMode> modes,
  }) async {
    starts++;
    this.modes = modes;
  }

  @override
  Future<void> update({
    String? nextMatchName,
    DateTime? nextMatchTime,
    String? nextMatchField,
    int? rank,
    int? totalTeams,
    int? rankDelta,
    String? record,
  }) async {
    updates++;
    lastRankDelta = rankDelta;
  }

  @override
  Future<void> end() async => ends++;
}

class FakeSiri extends SiriSnapshotService {
  Map<String, Object?>? last;
  Object? throwOnUpdate;

  @override
  Future<void> update({
    required String teamNumber,
    String? eventName,
    String? nextMatchName,
    DateTime? nextMatchTime,
    String? nextMatchField,
    int? rank,
    int? totalTeams,
    String? record,
    String? topTeamNumber,
    String? topTeamName,
  }) async {
    final t = throwOnUpdate;
    if (t != null) throw t;
    last = {
      'teamNumber': teamNumber,
      'nextMatchName': nextMatchName,
      'rank': rank,
      'topTeamNumber': topTeamNumber,
      'topTeamName': topTeamName,
    };
  }
}

class Rig {
  final api = FakeApi();
  final notifications = FakeNotifications();
  final live = FakeLiveActivity();
  final siri = FakeSiri();
  DateTime now = base;
  late final TournamentModeService service = TournamentModeService(
    api: api,
    supabase: SupabaseService(enabled: false),
    notifications: notifications,
    liveActivity: live,
    siri: siri,
    clock: () => now,
  );
  final snapshots = <LiveEventData>[];

  Rig() {
    service.dataStream.listen(snapshots.add);
  }
}
