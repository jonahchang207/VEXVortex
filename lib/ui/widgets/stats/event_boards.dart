import 'package:flutter/material.dart';

import '../../../models/scout_note.dart';
import '../../../services/event_stats.dart';
import '../../theme/colors.dart';
import '../leaderboard_tile.dart';
import '../scouting.dart';
import 'stat_board.dart';

String _signed(double? v) => v == null
    ? '—'
    : '${v >= 0 ? '+' : '−'}${v.abs().toStringAsFixed(1)}';

String _fixed(double? v) => v == null ? '—' : v.toStringAsFixed(1);

String _pct(double? p) {
  if (p == null) return '—';
  if (p <= 0) return '0%';
  if (p >= 1) return '100%';
  if (p < 0.01) return '<1%';
  if (p > 0.99) return '>99%';
  return '${(p * 100).round()}%';
}

/// The event Rankings board: the official standings plus what the app
/// computes from the same division — win %, high score, total points, OPR,
/// DPR, CCWM and the model's TrueSkill — sortable by any column.
class RankingStatsBoard extends StatelessWidget {
  /// Rows in any order; the board sorts them by [sort].
  final List<RankingRow> rows;
  final RankingSort sort;
  final bool reversed;
  final ValueChanged<RankingSort> onSort;
  final Map<int, String> names;
  final int? myTeamId;
  final void Function(int teamId) onOpenTeam;
  final List<Widget> top;

  const RankingStatsBoard({
    super.key,
    required this.rows,
    required this.sort,
    required this.reversed,
    required this.onSort,
    required this.names,
    required this.onOpenTeam,
    this.myTeamId,
    this.top = const [],
  });

  /// Display order and fit priority (lower = kept longer as a board
  /// narrows): TrueSkill, OPR and CCWM first, then the record.
  static const columns = <BoardColumn<RankingSort>>[
    BoardColumn(RankingSort.record, 'W-L-T', 64, 3),
    BoardColumn(RankingSort.wp, 'WP', 44, 4),
    BoardColumn(RankingSort.ap, 'AP', 44, 10),
    BoardColumn(RankingSort.sp, 'SP', 52, 11),
    BoardColumn(RankingSort.winPct, 'WIN%', 52, 5),
    BoardColumn(RankingSort.avgPoints, 'AVG', 52, 7),
    BoardColumn(RankingSort.highScore, 'HIGH', 52, 8),
    BoardColumn(RankingSort.totalPoints, 'TOTAL', 60, 12),
    BoardColumn(RankingSort.opr, 'OPR', 56, 1),
    BoardColumn(RankingSort.dpr, 'DPR', 56, 9),
    BoardColumn(RankingSort.ccwm, 'CCWM', 60, 2),
    BoardColumn(RankingSort.trueSkill, 'TS', 52, 0),
    BoardColumn(RankingSort.projected, 'PROJ', 60, 6),
  ];

  static const phoneSorts = [
    RankingSort.rank,
    RankingSort.opr,
    RankingSort.ccwm,
    RankingSort.trueSkill,
    RankingSort.winPct,
  ];

  static String format(RankingRow r, RankingSort s) => switch (s) {
        RankingSort.rank => r.rank > 0 ? '#${r.rank}' : '—',
        RankingSort.record => r.ranking.record,
        RankingSort.wp => '${r.ranking.wp}',
        RankingSort.ap => '${r.ranking.ap}',
        RankingSort.sp => '${r.ranking.sp}',
        RankingSort.winPct =>
          r.winPct == null ? '—' : '${(r.winPct! * 100).round()}%',
        RankingSort.avgPoints => _fixed(r.averagePoints),
        RankingSort.highScore => r.ranking.highScore?.toString() ?? '—',
        RankingSort.totalPoints => r.ranking.totalPoints?.toString() ?? '—',
        RankingSort.opr => _fixed(r.opr),
        RankingSort.dpr => _fixed(r.dpr),
        RankingSort.ccwm => _signed(r.ccwm),
        RankingSort.trueSkill => _fixed(r.trueSkillScore),
        RankingSort.projected => r.projectedRank == null
            ? '—'
            : r.projectedRank! < r.rank
                ? '↑#${r.projectedRank}'
                : r.projectedRank! > r.rank
                    ? '↓#${r.projectedRank}'
                    : '#${r.projectedRank}',
      };

  /// The board as a table, in its current order, with every column (not just
  /// the ones that fit) and the team's name and number apart.
  static (List<String>, List<List<Object?>>) csv(List<RankingRow> rows,
      RankingSort sort, bool reversed, Map<int, String> names) {
    final sorted = RankingRow.sort(rows, sort, reversed: reversed);
    return (
      [
        'Rank', 'Team number', 'Team name', 'Wins', 'Losses', 'Ties', 'WP',
        'AP', 'SP', 'Win %', 'Avg points', 'High score', 'Total points',
        'OPR', 'DPR', 'CCWM', 'TrueSkill', 'Projected rank',
      ],
      [
        for (final r in sorted)
          [
            r.rank > 0 ? r.rank : null,
            r.ranking.team.name,
            names[r.teamId],
            r.ranking.wins,
            r.ranking.losses,
            r.ranking.ties,
            r.ranking.wp,
            r.ranking.ap,
            r.ranking.sp,
            r.winPct == null ? null : r.winPct! * 100,
            r.averagePoints,
            r.ranking.highScore,
            r.ranking.totalPoints,
            r.opr,
            r.dpr,
            r.ccwm,
            r.trueSkillScore,
            r.projectedRank,
          ],
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final sorted = RankingRow.sort(rows, sort, reversed: reversed);
    return StatBoard<RankingRow, RankingSort>(
      rows: sorted,
      columns: columns,
      sort: sort,
      reversed: reversed,
      onSort: onSort,
      leadingSort: RankingSort.rank,
      phoneSorts: phoneSorts,
      phoneExtras: (active) => switch (active) {
        RankingSort.rank ||
        RankingSort.opr ||
        RankingSort.trueSkill ||
        RankingSort.record ||
        RankingSort.wp =>
          const [RankingSort.opr, RankingSort.trueSkill],
        _ => [active, RankingSort.trueSkill],
      },
      teamIdOf: (r) => r.teamId,
      leading: (r) => RankBadge(r.rank, highlighted: r.teamId == myTeamId),
      identity: (r) =>
          TeamIdentity(number: r.ranking.team.name, name: names[r.teamId]),
      phoneLine: (r) {
        final p = r.projectedRank;
        return [
          r.ranking.record,
          '${r.ranking.wp} WP',
          if (p != null && p != r.rank) 'PROJ #$p',
        ].join(' · ');
      },
      format: format,
      highlighted: (r) => r.teamId == myTeamId,
      onTap: (r) => onOpenTeam(r.teamId),
      top: top,
      bottom: [_Footnote(
        'TS is the model\'s TrueSkill (μ − 3σ): season form carried in, '
        'then this event\'s results. OPR is the points a team adds to its '
        'alliance, DPR the points its opponents score (lower is better), '
        'CCWM = OPR − DPR; all three from this division\'s qualification '
        'results. WIN% counts a tie as half a win.',
      )],
    );
  }
}

/// The PICKS board: alliance-selection scouting. Every team the forecast
/// knows, with the model's rating, OPR/CCWM, skills and its chance of
/// captaining, ordered by a blended pick value (or any column).
class PicksBoard extends StatelessWidget {
  final List<PickRow> rows;
  final PickSort sort;
  final bool reversed;
  final ValueChanged<PickSort> onSort;
  final Map<int, String> names;
  final int? myTeamId;
  final void Function(int teamId) onOpenTeam;
  final List<Widget> top;

  /// The scouts' summary of a team, for the badge beside its name.
  final ScoutSummary? Function(int teamId)? scoutOf;

  const PicksBoard({
    super.key,
    required this.rows,
    required this.sort,
    required this.reversed,
    required this.onSort,
    required this.names,
    required this.onOpenTeam,
    this.myTeamId,
    this.top = const [],
    this.scoutOf,
  });

  static const columns = <BoardColumn<PickSort>>[
    BoardColumn(PickSort.score, 'PICK', 52, 0),
    BoardColumn(PickSort.rating, 'RATING', 64, 1),
    BoardColumn(PickSort.ccwm, 'CCWM', 60, 2),
    BoardColumn(PickSort.opr, 'OPR', 56, 3),
    BoardColumn(PickSort.skills, 'SKILLS', 64, 4),
    BoardColumn(PickSort.captain, 'CAPT%', 60, 5),
    BoardColumn(PickSort.expectedWp, 'xWP', 52, 6),
  ];

  static const phoneSorts = [
    PickSort.score,
    PickSort.rating,
    PickSort.opr,
    PickSort.ccwm,
    PickSort.skills,
    PickSort.captain,
  ];

  static String format(PickRow r, PickSort s) => switch (s) {
        PickSort.score => '${r.score.round()}',
        PickSort.rating => r.rating.toStringAsFixed(1),
        PickSort.opr => _fixed(r.opr),
        PickSort.ccwm => _signed(r.ccwm),
        PickSort.skills => r.skillsCombined?.toString() ?? '—',
        PickSort.captain => _pct(r.captainOdds),
        PickSort.expectedWp => r.expectedWp.toStringAsFixed(1),
        PickSort.projected => '#${r.projectedRank}',
      };

  /// The board as a table, in its current order, with every column and the
  /// team's name and number apart.
  static (List<String>, List<List<Object?>>) csv(List<PickRow> rows,
      PickSort sort, bool reversed, Map<int, String> names) {
    final sorted = PickRow.sort(rows, sort, reversed: reversed);
    return (
      [
        'Projected rank', 'Team number', 'Team name', 'Pick score', 'Rating',
        'CCWM', 'OPR', 'Skills combined', 'Skills rank', 'Captain %',
        'Expected WP',
      ],
      [
        for (final r in sorted)
          [
            r.projectedRank,
            r.number,
            names[r.teamId],
            r.score,
            r.rating,
            r.ccwm,
            r.opr,
            r.skillsCombined,
            r.skillsRank,
            r.captainOdds == null ? null : r.captainOdds! * 100,
            r.expectedWp,
          ],
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final sorted = PickRow.sort(rows, sort, reversed: reversed);
    return StatBoard<PickRow, PickSort>(
      rows: sorted,
      columns: columns,
      sort: sort,
      reversed: reversed,
      onSort: onSort,
      leadingSort: PickSort.projected,
      phoneSorts: phoneSorts,
      phoneExtras: (active) => switch (active) {
        PickSort.score || PickSort.projected => const [
            PickSort.score,
            PickSort.rating,
          ],
        _ => [active, PickSort.score],
      },
      teamIdOf: (r) => r.teamId,
      // The projected rank: stable per team, so a re-sort never flips flaps.
      leading: (r) =>
          RankBadge(r.projectedRank, highlighted: r.teamId == myTeamId),
      // The scouts' read on each team sits beside its name: picks are where
      // notes matter most.
      identity: (r) => Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Flexible(child: TeamIdentity(number: r.number, name: names[r.teamId])),
          const SizedBox(width: 6),
          ScoutBadge(scoutOf?.call(r.teamId)),
        ],
      ),
      phoneLine: (r) => [
        if (r.skillsCombined != null)
          'SKILLS ${r.skillsCombined}'
              '${r.skillsRank != null ? ' (#${r.skillsRank})' : ''}',
        if (r.captainOdds != null) 'CAPT ${_pct(r.captainOdds)}',
        if (r.opr != null) 'OPR ${_fixed(r.opr)}',
      ].join(' · '),
      format: format,
      highlighted: (r) => r.teamId == myTeamId,
      onTap: (r) => onOpenTeam(r.teamId),
      top: top,
      bottom: [_Footnote(
        'The leading number is each team\'s projected qualification rank. '
        'PICK is the share of the field a team out-scores on a blend of the '
        'model\'s rating (40%), CCWM (25%), skills (20%) and OPR (15%); a '
        'team with no data on one sits at the field average there. CAPT% is '
        'its chance of finishing in a captain spot (likely captains are '
        'rarely available to pick). Estimates for scouting, not a pick list.',
      )],
    );
  }
}

class _Footnote extends StatelessWidget {
  final String text;
  const _Footnote(this.text);

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 16, 4, 8),
      child: Text(text,
          style: Theme.of(context)
              .textTheme
              .bodySmall
              ?.copyWith(color: GlassPalette.of(context).textSecondary)),
    );
  }
}
