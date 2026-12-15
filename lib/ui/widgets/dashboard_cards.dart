import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../models/event.dart';
import '../../models/team.dart';
import '../../providers/desktop_providers.dart';
import '../../providers/leaderboard_providers.dart';
import '../../services/season_records.dart';
import '../../utils/date_helpers.dart';
import '../navigation/app_nav.dart';
import '../navigation/app_routes.dart';
import '../theme/colors.dart';
import 'board_motion.dart';
import 'common.dart';
import 'flap.dart';
import 'glass_container.dart';
import 'leaderboard_tile.dart';
import 'skeletons.dart';

/// Card header used by every dashboard card: title, optional count/action.
class _CardHeader extends StatelessWidget {
  final IconData icon;
  final Color color;
  final String title;
  final Widget? trailing;

  const _CardHeader({
    required this.icon,
    required this.color,
    required this.title,
    this.trailing,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Row(
      children: [
        // Panel head: a board caption. The icon keeps its hue only when it
        // is the live lamp; every other head is steel.
        Icon(icon,
            size: 16,
            color: color == VortexColors.live
                ? VortexColors.onTint(context, color)
                : GlassPalette.of(context).textSecondary),
        const SizedBox(width: 8),
        Expanded(
          child: Text(title.toUpperCase(),
              style: theme.textTheme.labelLarge?.copyWith(
                  letterSpacing: 1.8,
                  color: GlassPalette.of(context).textSecondary)),
        ),
        ?trailing,
      ],
    );
  }
}

/// Events being played right now: one line each — the name and how far
/// through its schedule it is — under a thin progress rule. Straight from
/// the server's predictor, which polls them live. Only events with matches
/// still to play count as live, the same test the rest of the app uses.
class LiveNowCard extends ConsumerWidget {
  final int max;
  const LiveNowCard({super.key, this.max = 5});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final glass = GlassPalette.of(context);
    final async = ref.watch(liveEventsProvider);
    final live = (async.valueOrNull ?? const <LiveEventSummary>[])
        .where((e) => e.event.isToday && e.matches > e.played)
        .toList();
    final more = live.length - max;
    return GlassContainer(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _CardHeader(
            icon: Icons.wifi_tethering_rounded,
            color: VortexColors.live,
            title: 'Live now',
            trailing: live.isEmpty
                ? null
                : GlassChip(
                    color: VortexColors.live,
                    child: Text('${live.length}',
                        style: theme.textTheme.labelSmall)),
          ),
          const SizedBox(height: 4),
          if (async.isLoading && async.value == null)
            const Padding(
              padding: EdgeInsets.only(top: 6),
              child: SkeletonPulse(child: SkeletonTile()),
            )
          else if (live.isEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text('No matches being played right now.',
                  style: theme.textTheme.bodySmall
                      ?.copyWith(color: glass.textSecondary)),
            )
          else ...[
            for (final e in live.take(max)) _LiveRow(e),
            if (more > 0)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text('+$more MORE LIVE',
                    style: theme.textTheme.labelSmall?.copyWith(
                        color: glass.textSecondary, letterSpacing: 1.2)),
              ),
          ],
        ],
      ),
    );
  }
}

/// One live event: lamp, name, played/total, and a thin rule of progress.
/// Press dips its opacity; nothing moves.
class _LiveRow extends StatefulWidget {
  final LiveEventSummary summary;

  const _LiveRow(this.summary);

  @override
  State<_LiveRow> createState() => _LiveRowState();
}

class _LiveRowState extends State<_LiveRow> {
  bool _pressed = false;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final glass = GlassPalette.of(context);
    final e = widget.summary;
    void press(bool down) {
      if (_pressed != down) setState(() => _pressed = down);
    }

    return Listener(
      onPointerDown: (_) => press(true),
      onPointerUp: (_) => press(false),
      onPointerCancel: (_) => press(false),
      child: TapTarget(
        onTap: () => AppNav.openEvent(context, event: e.event),
        shape: VortexShapes.droplet,
        semanticLabel: '${e.event.name}, ${e.played} of ${e.matches} played',
        child: Opacity(
          opacity: _pressed ? 0.7 : 1,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 44),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    const Lamp(),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(e.event.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.titleSmall),
                    ),
                    const SizedBox(width: 12),
                    Text('${e.played}/${e.matches}',
                        style: theme.textTheme.labelLarge?.copyWith(
                            color: glass.textSecondary,
                            fontFeatures: const [
                              FontFeature.tabularFigures()
                            ])),
                  ],
                ),
                const SizedBox(height: 6),
                Padding(
                  padding: const EdgeInsets.only(left: 16),
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(3),
                    child: LinearProgressIndicator(
                      value: e.progress,
                      minHeight: 2,
                      backgroundColor: glass.border,
                      valueColor:
                          const AlwaysStoppedAnimation(VortexColors.live),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// The season's top TrueSkill teams, with names.
class SeasonLeadersCard extends ConsumerWidget {
  final int count;
  const SeasonLeadersCard({super.key, this.count = 8});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final glass = GlassPalette.of(context);
    final board = ref.watch(trueSkillLeaderboardProvider);
    final top = (board.valueOrNull?.standings ?? const <TrueSkillStanding>[])
        .take(count)
        .toList();
    final names = ref
            .watch(teamNamesProvider(teamNamesKey(top.map((s) => s.teamId))))
            .valueOrNull ??
        const <int, String>{};
    return GlassContainer(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _CardHeader(
            icon: Icons.emoji_events_rounded,
            color: VortexColors.warmOrange,
            title: 'Season leaders',
            trailing: TextButton(
              onPressed: () => GoRouter.of(context).go(
                  const ShellRouteState(AppTab.ranks, trueSkill: true)
                      .location),
              style: TextButton.styleFrom(
                  foregroundColor: glass.textPrimary),
              child: const Text('ALL'),
            ),
          ),
          const SizedBox(height: 4),
          if (board.isLoading && top.isEmpty)
            const SkeletonPulse(child: SkeletonTile())
          else if (top.isEmpty)
            Text('No ratings for this season yet.',
                style: theme.textTheme.bodySmall
                    ?.copyWith(color: glass.textSecondary))
          else
            for (final (i, s) in top.indexed)
              InkWell(
                borderRadius: VortexShapes.droplet,
                onTap: () => AppNav.openTeam(context,
                    teamId: s.teamId, teamNumber: s.teamNumber),
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 6),
                  child: Row(
                    children: [
                      SizedBox(
                        width: 26,
                        child: Text('${i + 1}',
                            style: theme.textTheme.labelLarge?.copyWith(
                                color: i < 3
                                    ? glass.textPrimary
                                    : glass.textSecondary,
                                fontWeight: FontWeight.w800)),
                      ),
                      Expanded(
                        child: TeamIdentity(
                            number: s.teamNumber, name: names[s.teamId]),
                      ),
                      const SizedBox(width: 8),
                      Text(s.rating.conservative.toStringAsFixed(1),
                          style: theme.textTheme.labelLarge
                              ?.copyWith(fontWeight: FontWeight.w800)),
                    ],
                  ),
                ),
              ),
        ],
      ),
    );
  }
}

/// How the prediction model has actually done this season.
class ScorecardCard extends ConsumerWidget {
  const ScorecardCard({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final glass = GlassPalette.of(context);
    final card = ref.watch(scorecardProvider).valueOrNull;
    if (card == null) return const SizedBox.shrink();

    Widget stat(String label, String value) => Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(value,
                  style: theme.textTheme.titleMedium
                      ?.copyWith(fontWeight: FontWeight.w800)),
              Text(label,
                  style: theme.textTheme.labelSmall?.copyWith(
                      color: glass.textSecondary, letterSpacing: 0.6)),
            ],
          ),
        );

    return GlassContainer(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const _CardHeader(
            icon: Icons.verified_rounded,
            color: VortexColors.infoBlue, // steel head: not a live lamp
            title: 'Model record',
          ),
          const SizedBox(height: 12),
          Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              BoardStat('${(card.accuracy * 100).toStringAsFixed(1)}%',
                  style: theme.textTheme.headlineMedium
                      ?.copyWith(fontWeight: FontWeight.w800)),
              const SizedBox(width: 10),
              Padding(
                padding: const EdgeInsets.only(bottom: 6),
                child: Text('winners called',
                    style: theme.textTheme.bodySmall
                        ?.copyWith(color: glass.textSecondary)),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              stat('MATCHES', '${card.matches}'),
              stat('LOG-LOSS', card.logLoss.toStringAsFixed(3)),
              stat('BRIER', card.brier.toStringAsFixed(3)),
            ],
          ),
          if (card.live case (final n, final a)) ...[
            const SizedBox(height: 12),
            Row(
              children: [
                stat('CALLED LIVE', '${(a * 100).toStringAsFixed(1)}%'),
                stat('LIVE MATCHES', '$n'),
                const Spacer(),
              ],
            ),
          ],
          const SizedBox(height: 10),
          Text(
            'This season\'s qualification matches, each scored on odds '
            'priced from only the matches before it: live, before it was '
            'played, or replayed afterwards from what was known then. Lower '
            'log-loss and Brier are better; a coin flip scores 0.693 and 0.25.',
            style:
                theme.textTheme.bodySmall?.copyWith(color: glass.textSecondary),
          ),
        ],
      ),
    );
  }
}

/// The season's standout matches and its top skills score: highest
/// qualification and elimination alliance scores, the biggest upset by the
/// model's frozen pre-match odds, and the #1 Robot Skills run. Each row fills
/// only when its data does; the card hides when none do.
class SeasonRecordsCard extends ConsumerWidget {
  const SeasonRecordsCard({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final glass = GlassPalette.of(context);
    final records = ref.watch(seasonRecordsProvider).valueOrNull;
    // The skills board is season-wide only while no event scope is picked.
    final scoped = ref.watch(leaderboardEventProvider) != null;
    final skills = scoped
        ? null
        : ref.watch(skillsLeaderboardProvider).valueOrNull?.data.firstOrNull;
    if ((records == null || records.isEmpty) && skills == null) {
      return const SizedBox.shrink();
    }
    final teams = ref
            .watch(teamRecordsProvider(teamNamesKey(records?.teamIds ?? [])))
            .valueOrNull ??
        const <int, Team>{};
    String numbers(List<int> ids) =>
        ids.map((id) => teams[id]?.number ?? '#$id').join(' · ');

    Widget row({
      required String label,
      required String value,
      required String? versus,
      required String teamsLine,
      Color? rule,
      VexEvent? event,
      VoidCallback? onTap,
    }) {
      final when = event?.start;
      final where = event == null
          ? null
          : when == null
              ? event.name
              : '${event.name} · ${DateHelpers.monthDay(when)}';
      return InkWell(
        borderRadius: VortexShapes.droplet,
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 8),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(label,
                  style: theme.textTheme.labelSmall?.copyWith(
                      color: glass.textSecondary, letterSpacing: 0.6)),
              const SizedBox(height: 2),
              Row(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  if (rule != null)
                    Container(
                        width: 3,
                        height: 18,
                        margin: const EdgeInsets.only(right: 8, bottom: 4),
                        color: rule),
                  BoardStat(value,
                      style: theme.textTheme.headlineSmall
                          ?.copyWith(fontWeight: FontWeight.w800)),
                  if (versus != null) ...[
                    const SizedBox(width: 8),
                    Padding(
                      padding: const EdgeInsets.only(bottom: 3),
                      child: Text(versus,
                          style: theme.textTheme.titleMedium?.copyWith(
                              color: glass.textSecondary,
                              fontWeight: FontWeight.w700)),
                    ),
                  ],
                ],
              ),
              Text(teamsLine,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.titleSmall),
              if (where != null)
                Text(where,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodySmall
                        ?.copyWith(color: glass.textSecondary)),
            ],
          ),
        ),
      );
    }

    Color side(bool red) =>
        red ? VortexColors.allianceRed : VortexColors.allianceBlue;
    Widget score(String label, ScoreRecord r) => row(
          label: label,
          value: '${r.score}',
          versus: 'vs ${r.opposingScore}',
          teamsLine: numbers(r.teams),
          rule: side(r.onRed),
          event: records?.events[r.eventId],
          onTap: () => AppNav.openEvent(context,
              event: records?.events[r.eventId], eventId: r.eventId),
        );

    final rows = <Widget>[
      if (records?.qualScore case final r?)
        score('HIGHEST QUALIFICATION SCORE', r),
      if (records?.elimScore case final r?)
        score('HIGHEST ELIMINATION SCORE', r),
      if (records?.upset case final u?)
        row(
          label:
              'BIGGEST UPSET · WON AT ${SeasonRecordPicks.percent(u.winProb)}',
          value: '${u.winnerScore}',
          versus: 'vs ${u.loserScore}',
          teamsLine: numbers(u.winners),
          rule: side(u.winnerIsRed),
          event: records?.events[u.eventId],
          onTap: () => AppNav.openEvent(context,
              event: records?.events[u.eventId], eventId: u.eventId),
        ),
      if (skills != null && skills.combined > 0)
        row(
          label: 'TOP SKILLS SCORE',
          value: '${skills.combined}',
          versus: '${skills.driverBest} + ${skills.programmingBest}',
          teamsLine: skills.team.name,
          onTap: () => AppNav.openTeam(context,
              teamId: skills.team.id, teamNumber: skills.team.name),
        ),
    ];
    if (rows.isEmpty) return const SizedBox.shrink();

    return GlassContainer(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const _CardHeader(
            icon: Icons.military_tech_rounded,
            color: VortexColors.infoBlue, // steel head: not a live lamp
            title: 'Season records',
          ),
          const SizedBox(height: 4),
          for (final (i, r) in rows.indexed) ...[
            if (i > 0) Divider(height: 1, thickness: 0.5, color: glass.border),
            r,
          ],
        ],
      ),
    );
  }
}
