import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../providers/desktop_providers.dart';
import '../../providers/leaderboard_providers.dart';
import '../navigation/app_nav.dart';
import '../navigation/app_routes.dart';
import '../theme/colors.dart';
import 'board_motion.dart';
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

/// Events being played right now, with each one's progress through its
/// schedule. Straight from the server's predictor, which polls them live.
class LiveNowCard extends ConsumerWidget {
  final int max;
  const LiveNowCard({super.key, this.max = 6});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final glass = GlassPalette.of(context);
    final async = ref.watch(liveEventsProvider);
    final today = (async.valueOrNull ?? const <LiveEventSummary>[])
        .where((e) => e.event.isToday)
        .toList();
    // "Live" means matches still to play — the same test the island uses,
    // so the two never disagree. Events whose schedule is done (or not yet
    // posted) follow, muted, without a live dot.
    final live = today.where((e) => e.matches > e.played).toList();
    final quiet = today.where((e) => e.matches <= e.played).toList();
    final shownQuiet = quiet.take((max - live.length).clamp(0, 3)).toList();
    Widget row(LiveEventSummary e, {required bool isLive}) => InkWell(
          borderRadius: VortexShapes.droplet,
          onTap: () => AppNav.openEvent(context, event: e.event),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 4),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    if (isLive)
                      const _LiveDot()
                    else
                      Icon(
                          e.matches == 0
                              ? Icons.schedule_rounded
                              : Icons.check_circle_outline_rounded,
                          size: 12,
                          color: glass.textSecondary),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(e.event.name,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.bodyMedium?.copyWith(
                              fontWeight: FontWeight.w600,
                              color: isLive ? null : glass.textSecondary)),
                    ),
                  ],
                ),
                if (!isLive)
                  Padding(
                    // Under the name, aligned with it past the icon.
                    padding: const EdgeInsets.only(left: 20, top: 2),
                    child: Text(
                      e.matches == 0
                          ? 'No schedule yet'
                          : 'All ${e.matches} matches played',
                      style: theme.textTheme.labelSmall
                          ?.copyWith(color: glass.textSecondary),
                    ),
                  ),
                if (isLive) ...[
                  const SizedBox(height: 6),
                  Row(
                    children: [
                      Expanded(
                        child: ClipRRect(
                          borderRadius: BorderRadius.circular(3),
                          child: LinearProgressIndicator(
                            value: e.progress,
                            minHeight: 4,
                            backgroundColor: glass.border,
                            valueColor: const AlwaysStoppedAnimation(
                                VortexColors.live),
                          ),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Text(
                        '${e.played}/${e.matches} played',
                        style: theme.textTheme.labelSmall
                            ?.copyWith(color: glass.textSecondary),
                      ),
                    ],
                  ),
                ],
              ],
            ),
          ),
        );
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
          const SizedBox(height: 10),
          if (async.isLoading && async.value == null)
            const SkeletonPulse(child: SkeletonTile())
          else ...[
            if (live.isEmpty)
              Text('No matches being played right now.',
                  style: theme.textTheme.bodySmall
                      ?.copyWith(color: glass.textSecondary)),
            for (final (i, e) in live.take(max).indexed) ...[
              if (i > 0) Divider(height: 14, color: glass.border),
              row(e, isLive: true),
            ],
            if (shownQuiet.isNotEmpty) ...[
              const SizedBox(height: 12),
              Text('ALSO ON TODAY',
                  style: theme.textTheme.labelSmall?.copyWith(
                      color: glass.textSecondary, letterSpacing: 1.2)),
              const SizedBox(height: 4),
              for (final e in shownQuiet) row(e, isLive: false),
            ],
          ],
        ],
      ),
    );
  }
}

class _LiveDot extends StatelessWidget {
  const _LiveDot();

  @override
  Widget build(BuildContext context) => const Lamp();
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
          const SizedBox(height: 10),
          Text(
            'This season\'s qualification matches, each scored on the odds '
            'the model gave BEFORE it was played. Lower log-loss and Brier '
            'are better; a coin flip scores 0.693 and 0.25.',
            style:
                theme.textTheme.bodySmall?.copyWith(color: glass.textSecondary),
          ),
        ],
      ),
    );
  }
}
