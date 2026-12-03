import '../models/event.dart';
import '../models/match.dart';
import '../utils/trueskill.dart';
import 'corpus_replay.dart';
import 'engine_params.dart';
import 'supabase_service.dart';
import 'vex_api_service.dart';

/// One point on a team's season form line: the TrueSkill rating the
/// prediction model carried INTO an event (strictly pre-event, written by the
/// server's predictor to `event_priors`).
class FormPoint {
  final VexEvent event;
  final TrueSkillRating rating;
  final int played;

  const FormPoint(this.event, this.rating, this.played);

  double get conservative => rating.conservative;
}

/// What the model expects at the team's next (or current) event.
class NextEventOutlook {
  final VexEvent event;

  /// Field size the rank below is out of.
  final int fieldSize;

  /// Projected final qualification rank from the server's event forecast
  /// (needs a published schedule); null before one exists.
  final int? projectedRank;
  final int? currentRank;

  /// Where the team's season rating sits among the rated teams registered for
  /// the event — available as soon as the team list is, schedule or not.
  final int? fieldRatingRank;
  final int ratedInField;

  const NextEventOutlook({
    required this.event,
    required this.fieldSize,
    this.projectedRank,
    this.currentRank,
    this.fieldRatingRank,
    this.ratedInField = 0,
  });

  bool get live => event.isToday;
}

/// The model's whole-season view of one team.
class TeamOutlook {
  /// Season TrueSkill from the leaderboard (`trueskill_ratings`).
  final TrueSkillRating? rating;
  final int played;

  /// 1-based board rank by conservative score, and how many teams are rated.
  final int? rank;
  final int ratedTeams;

  final List<FormPoint> form;

  /// The model's rating for the team after its latest finished event — the
  /// end of the form line, on the same scale as [form].
  final TrueSkillRating? formNow;
  final NextEventOutlook? next;

  const TeamOutlook({
    this.rating,
    this.played = 0,
    this.rank,
    this.ratedTeams = 0,
    this.form = const [],
    this.formNow,
    this.next,
  });

  bool get isEmpty => rating == null && formValues.length < 2 && next == null;

  /// Fraction of rated teams this team is ahead of: 0.97 = top 3%.
  double? get percentile => rank == null || ratedTeams <= 1
      ? null
      : 1 - (rank! - 1) / (ratedTeams - 1);

  /// The form line's values: each event's entering rating, then now.
  List<double> get formValues => [
        for (final p in form) p.conservative,
        if (formNow != null) formNow!.conservative,
      ];

  /// Change in conservative rating from the first form point to now.
  double? get formDelta {
    final v = formValues;
    return v.length < 2 ? null : v.last - v.first;
  }

  /// Replays one finished event's qualification matches from every team's
  /// entering rating (the server's `event_priors`) — exactly the step the
  /// server's season form takes — and returns where [teamId] came out.
  static TrueSkillRating? ratingAfter(
    int teamId,
    Iterable<VexMatch> matches,
    Map<int, TrueSkillRating> entering,
    Map<int, int> enteringPlayed,
  ) {
    final ratings = Map<int, TrueSkillRating>.of(entering);
    final played = Map<int, int>.of(enteringPlayed);
    CorpusReplay.absorbSeason(matches, ratings, played, EngineParams.defaults);
    return played[teamId] == enteringPlayed[teamId] ? null : ratings[teamId];
  }

  /// The form line: every event the team has started this season, in order,
  /// at the rating it carried in. A team with no prior row at an event was
  /// unrated going in — only possible before its first rated event — and
  /// enters at the default rating (conservative 0), so the line starts at the
  /// origin the way TrueSkill does.
  static List<FormPoint> buildForm(
    Iterable<VexEvent> events,
    Map<int, (TrueSkillRating, int)> priors,
  ) {
    final started = events
        .where((e) => e.start != null && (e.isPast || e.isToday))
        .toList()
      ..sort((a, b) => a.start!.compareTo(b.start!));
    final out = <FormPoint>[];
    var seenRated = false;
    for (final e in started) {
      final p = priors[e.id];
      if (p != null) {
        seenRated = true;
        out.add(FormPoint(e, p.$1, p.$2));
      } else if (!seenRated) {
        out.add(FormPoint(e, const TrueSkillRating(), 0));
      }
      // A missing row AFTER a rated event means the predictor never covered
      // that event (e.g. no results); skip it rather than plot a fake reset.
    }
    // Several leading unrated events would all sit at 0; keep only the last.
    while (out.length > 1 && out[0].played == 0 && out[1].played == 0) {
      out.removeAt(0);
    }
    return out;
  }

  /// The team's next event: the one running today, else the soonest upcoming.
  static VexEvent? nextEvent(Iterable<VexEvent> events) {
    VexEvent? best;
    for (final e in events) {
      if (e.start == null) continue;
      if (e.isToday) return e;
      if (e.isUpcoming && (best == null || e.start!.isBefore(best.start!))) {
        best = e;
      }
    }
    return best;
  }

  /// 1-based rank of [teamId] by conservative rating among [field]; null when
  /// the team itself is unrated.
  static int? rankInField(int teamId, Map<int, TrueSkillRating> field) {
    final mine = field[teamId];
    if (mine == null) return null;
    return 1 +
        field.entries
            .where((e) => e.key != teamId &&
                e.value.conservative > mine.conservative)
            .length;
  }
}

/// Assembles a [TeamOutlook] for one season from the season's events (already
/// loaded by the team page). Every piece is best-effort and independent: a
/// failure leaves that part empty rather than failing the whole card.
Future<TeamOutlook> loadTeamOutlook({
  required SupabaseService db,
  required VexApiService api,
  required int teamId,
  required int seasonId,
  required List<VexEvent> events,
}) async {
  final ratingF = db.getTeamSeasonRating(seasonId, teamId);
  final priorsF = db.getTeamPriors(teamId, events.map((e) => e.id));
  final upcoming = TeamOutlook.nextEvent(events);

  NextEventOutlook? next;
  if (upcoming != null) {
    final projection = await db.getTeamEventProjection(teamId, upcoming.id);
    var fieldIds = const <int>[];
    try {
      fieldIds = [for (final t in await api.getEventTeams(upcoming.id)) t.id];
    } catch (_) {}
    final field = await db.getSeasonRatingsFor(seasonId, fieldIds);
    final fieldRank = TeamOutlook.rankInField(teamId, field);
    if (projection != null || fieldRank != null) {
      next = NextEventOutlook(
        event: upcoming,
        fieldSize: projection?.$3 ?? fieldIds.length,
        currentRank: projection?.$1,
        projectedRank: projection?.$2,
        fieldRatingRank: fieldRank,
        ratedInField: field.length,
      );
    }
  }

  final form = TeamOutlook.buildForm(events, await priorsF);
  TrueSkillRating? now;
  if (form.isNotEmpty && form.last.event.isPast) {
    final last = form.last.event.id;
    final (entering, enteringPlayed) = await db.getEventPriors(last);
    final matches = await db.getEventMatchesTyped(last);
    if (entering.isNotEmpty || matches.isNotEmpty) {
      // A team unrated going in starts from the default, as on the server.
      now = TeamOutlook.ratingAfter(teamId, matches, entering, enteringPlayed);
    }
  }

  final (rating, played, rank, total) = await ratingF;
  return TeamOutlook(
    rating: rating,
    played: played,
    rank: rank,
    ratedTeams: total,
    form: form,
    formNow: now,
    next: next,
  );
}
