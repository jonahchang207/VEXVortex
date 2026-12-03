import 'package:flutter/material.dart';

import '../../models/ranking.dart';
import '../../models/skill.dart';
import '../layout/breakpoints.dart';
import '../theme/colors.dart';
import 'flap.dart';
import 'glass_container.dart';

/// A rank on split flaps, two cells wide so a column of ranks lines up like
/// a board column. Your team's rank lights amber.
class RankBadge extends StatelessWidget {
  final int rank;
  final bool highlighted;

  const RankBadge(this.rank, {super.key, this.highlighted = false});

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: rank >= 100 ? 60 : 44,
      child: Align(
        alignment: Alignment.centerLeft,
        child: FlapText(
          rank > 0 ? '$rank' : '–',
          size: 20,
          minCells: 2,
          ink: highlighted ? VortexColors.live : null,
        ),
      ),
    );
  }
}

/// A team's identity on one line: real name first, number after it in the
/// secondary ink ("Ada's Automatons · 1698V"). Falls back to the number
/// alone until (or unless) the name resolves, so a row never renders empty
/// while the batch name lookup is in flight.
class TeamIdentity extends StatelessWidget {
  final String? name;
  final String number;

  const TeamIdentity({super.key, this.name, required this.number});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final glass = GlassPalette.of(context);
    final resolved = (name ?? '').trim();
    if (resolved.isEmpty || resolved.toUpperCase() == number.toUpperCase()) {
      return Text(
        number,
        style: theme.textTheme.titleMedium,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      );
    }
    return Text.rich(
      TextSpan(
        style: theme.textTheme.titleMedium,
        children: [
          TextSpan(text: resolved),
          TextSpan(
            text: '  $number',
            style: theme.textTheme.bodySmall?.copyWith(
              color: glass.textSecondary,
              fontWeight: FontWeight.w700,
            ),
          ),
        ],
      ),
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
    );
  }
}

/// One numeric column of a wide (desktop) row: the value, and — unless the
/// board above has a sticky column header saying it already — a small
/// caption beneath it.
class StatCell extends StatelessWidget {
  final String value;
  final String? caption;
  final double width;
  final bool strong;
  final Color? color;

  const StatCell(
    this.value, {
    super.key,
    this.caption,
    required this.width,
    this.strong = false,
    this.color,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final glass = GlassPalette.of(context);
    return SizedBox(
      width: width,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.end,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            value,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: (strong
                    ? theme.textTheme.headlineSmall
                        ?.copyWith(fontWeight: FontWeight.w800)
                    : theme.textTheme.titleMedium
                        ?.copyWith(fontWeight: FontWeight.w600))
                ?.copyWith(
              color: color,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
          if (caption != null)
            Text(
              caption!,
              style: theme.textTheme.bodySmall
                  ?.copyWith(color: glass.textSecondary),
            ),
        ],
      ),
    );
  }
}

/// Column widths shared by the wide skills row and the Ranks board's sticky
/// header, so the two always line up.
abstract final class SkillsColumns {
  static const rank = 48.0; // badge + gap
  static const driver = 84.0;
  static const auton = 84.0;
  static const runs = 64.0;
  static const combined = 104.0;
}

/// Same, for the TrueSkill board.
abstract final class TrueSkillColumns {
  static const rank = 48.0;
  static const mu = 76.0;
  static const sigma = 76.0;
  static const played = 84.0;
  static const score = 112.0;
}

/// Skills leaderboard row: rank, team, driver/auton split, combined score.
/// [onTap] (usually "open this team's detail page") makes the row press
/// like every other tappable stone.
///
/// Given a desktop-wide row it lays the split out in columns instead of a
/// single caption line; [captions] off drops the per-cell labels when a
/// sticky column header already names them.
class SkillsStandingTile extends StatelessWidget {
  final int rank;
  final SkillsStanding standing;
  final bool highlighted;
  final VoidCallback? onTap;

  /// The team's real name, when it has been resolved. The API identifies
  /// skills rows by number only, so this arrives separately and the row
  /// degrades to just the number without it.
  final String? teamName;

  /// Wide layout only: show a caption under each number.
  final bool captions;

  const SkillsStandingTile({
    super.key,
    required this.rank,
    required this.standing,
    this.highlighted = false,
    this.onTap,
    this.teamName,
    this.captions = true,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final glass = GlassPalette.of(context);
    return GlassContainer(
      onTap: onTap,
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      bevel: 10,
      tint: highlighted ? theme.colorScheme.primary : null,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final wide = constraints.maxWidth >= Breakpoints.wideRow;
          return Row(
            children: [
              RankBadge(rank, highlighted: highlighted),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    TeamIdentity(
                      name: teamName,
                      number: standing.team.name,
                    ),
                    if (!wide) ...[
                      const SizedBox(height: 2),
                      Text(
                        'D ${standing.driverBest} · A ${standing.programmingBest}'
                        ' · ${standing.driverAttempts + standing.programmingAttempts} runs',
                        style: theme.textTheme.bodySmall
                            ?.copyWith(color: glass.textSecondary),
                      ),
                    ],
                  ],
                ),
              ),
              if (wide) ...[
                StatCell('${standing.driverBest}',
                    caption: captions ? 'driver' : null,
                    width: SkillsColumns.driver),
                StatCell('${standing.programmingBest}',
                    caption: captions ? 'auton' : null,
                    width: SkillsColumns.auton),
                StatCell(
                    '${standing.driverAttempts + standing.programmingAttempts}',
                    caption: captions ? 'runs' : null,
                    width: SkillsColumns.runs),
              ],
              SizedBox(
                width: wide ? SkillsColumns.combined : null,
                child: Text(
                  '${standing.combined}',
                  textAlign: TextAlign.end,
                  // Bold weight (not colour) carries the highlight:
                  // brand-primary text over the row's own brand-primary
                  // tint reads well under 4.5:1 — the tinted card is
                  // emphasis enough.
                  style: theme.textTheme.headlineSmall?.copyWith(
                    fontWeight: FontWeight.w800,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}

/// Qualification ranking row for tournament mode.
/// Pass [projectedRank] (from the prediction engine) to show where the
/// schedule says this team will finish.
///
/// Given a desktop-wide row the secondary stats (record, WP/AP/SP, average
/// points, projection) move inline as labelled columns.
class RankingTile extends StatelessWidget {
  final Ranking ranking;
  final bool highlighted;
  final int? projectedRank;
  final VoidCallback? onTap;

  /// The team's name, when known; the row then reads "Name  1698Z" like the
  /// leaderboards instead of the bare number.
  final String? teamName;

  const RankingTile({
    super.key,
    required this.ranking,
    this.highlighted = false,
    this.projectedRank,
    this.onTap,
    this.teamName,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final glass = GlassPalette.of(context);
    final projection = projectedRank != null && projectedRank != ranking.rank
        ? (
            projectedRank! < ranking.rank
                ? '↑ proj #$projectedRank'
                : '↓ proj #$projectedRank',
            projectedRank! < ranking.rank
                ? VortexColors.onTint(context, VortexColors.live)
                : VortexColors.onTint(context, VortexColors.alertRed),
          )
        : null;
    return GlassContainer(
      onTap: onTap,
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      bevel: 10,
      tint: highlighted ? theme.colorScheme.primary : null,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final wide = constraints.maxWidth >= Breakpoints.wideRow;
          final name = TeamIdentity(number: ranking.team.name, name: teamName);
          if (wide) {
            return Row(
              children: [
                RankBadge(ranking.rank, highlighted: highlighted),
                const SizedBox(width: 12),
                Expanded(child: name),
                StatCell(ranking.record, caption: 'W-L-T', width: 84),
                StatCell('${ranking.wp}', caption: 'WP', width: 56),
                StatCell('${ranking.ap}', caption: 'AP', width: 56),
                StatCell('${ranking.sp}', caption: 'SP', width: 64),
                StatCell(
                  ranking.averagePoints?.toStringAsFixed(1) ?? '—',
                  caption: 'avg pts',
                  width: 80,
                ),
                SizedBox(
                  width: 104,
                  child: projection == null
                      ? const SizedBox.shrink()
                      : Text(
                          projection.$1,
                          textAlign: TextAlign.end,
                          style: theme.textTheme.bodySmall?.copyWith(
                            fontWeight: FontWeight.w700,
                            color: projection.$2,
                          ),
                        ),
                ),
              ],
            );
          }
          return Row(
            children: [
              RankBadge(ranking.rank, highlighted: highlighted),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    name,
                    const SizedBox(height: 2),
                    Text(
                      '${ranking.record} · WP ${ranking.wp} · AP ${ranking.ap} · SP ${ranking.sp}',
                      style: theme.textTheme.bodySmall
                          ?.copyWith(color: glass.textSecondary),
                    ),
                  ],
                ),
              ),
              Column(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Text(
                    ranking.averagePoints?.toStringAsFixed(1) ?? '—',
                    style: theme.textTheme.titleMedium
                        ?.copyWith(fontWeight: FontWeight.w700),
                  ),
                  Text(
                    'avg pts',
                    style: theme.textTheme.bodySmall
                        ?.copyWith(color: glass.textSecondary),
                  ),
                  if (projection != null)
                    Text(
                      projection.$1,
                      style: theme.textTheme.bodySmall?.copyWith(
                        fontSize: 10,
                        fontWeight: FontWeight.w600,
                        color: projection.$2,
                      ),
                    ),
                ],
              ),
            ],
          );
        },
      ),
    );
  }
}
