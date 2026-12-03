import 'award.dart';
import 'event.dart';
import 'match.dart';
import 'ranking.dart';
import 'skill.dart';

/// One tournament-mode refresh: everything live about an event, fetched
/// together so the UI and diff engine work off a consistent snapshot.
class LiveEventData {
  final VexEvent event;
  final int divisionId;
  final List<Ranking> rankings;
  final List<VexMatch> matches;
  final List<SkillRun> skills;
  final List<Award> awards;
  final DateTime fetchedAt;
  final bool fromCache;

  const LiveEventData({
    required this.event,
    required this.divisionId,
    this.rankings = const [],
    this.matches = const [],
    this.skills = const [],
    this.awards = const [],
    required this.fetchedAt,
    this.fromCache = false,
  });

  Ranking? rankingFor(int teamId) {
    for (final r in rankings) {
      if (r.team.id == teamId) return r;
    }
    return null;
  }

  /// Upcoming (unscored) matches for a team, soonest first.
  List<VexMatch> upcomingFor(int teamId) {
    final mine = matches
        .where((m) => m.involvesTeam(teamId) && !m.hasResult)
        .toList()
      ..sort((a, b) {
        final at = a.scheduled ?? a.started;
        final bt = b.scheduled ?? b.started;
        if (at == null && bt == null) return a.matchnum.compareTo(b.matchnum);
        if (at == null) return 1;
        if (bt == null) return -1;
        return at.compareTo(bt);
      });
    return mine;
  }

  VexMatch? nextMatchFor(int teamId) {
    final up = upcomingFor(teamId);
    return up.isEmpty ? null : up.first;
  }
}
