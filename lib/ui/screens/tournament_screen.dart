import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../models/award.dart';
import '../../models/event.dart';
import '../../models/live_event_data.dart';
import '../../models/match.dart';
import '../../models/skill.dart';
import '../../providers/data_providers.dart';
import '../../providers/leaderboard_providers.dart';
import '../../providers/tournament_provider.dart';
import '../../providers/scouting_provider.dart';
import '../../services/prediction_service.dart';
import '../layout/breakpoints.dart';
import '../navigation/app_nav.dart';
import '../navigation/app_routes.dart';
import '../theme/colors.dart';
import '../widgets/app_title.dart';
import '../widgets/board_motion.dart';
import '../widgets/common.dart';
import '../widgets/dot_mesh_background.dart';
import '../widgets/glass_container.dart';
import '../widgets/leaderboard_tile.dart';
import '../widgets/match_tile.dart';
import '../widgets/tournament/ticking.dart';
import '../widgets/tournament/tournament_panels.dart';

/// The live tournament board — the screen a team leaves open in the pits.
///
/// Priority order, top to bottom: NEXT MATCH (code, countdown, queue, pace),
/// the brief for that match, my next matches with odds, my projected
/// finish, my skills at the event, the alliance-selection outlook; then the
/// event's Ranks / Matches / Skills / Awards boards. On a phone (and up to
/// the expanded breakpoint) it is one column with the boards' tabs pinned
/// under my panels; expanded, my panels sit left of the tabbed boards.
///
/// Nothing here runs on a clock except two tiny leaves (the countdown and
/// the "checked" line). The prediction engine, the forecast and the brief
/// are built once per distinct snapshot in tournament_provider.dart and
/// shared by every panel and tab.
class TournamentScreen extends ConsumerStatefulWidget {
  final VexEvent event;

  const TournamentScreen({super.key, required this.event});

  @override
  ConsumerState<TournamentScreen> createState() => _TournamentScreenState();
}

class _TournamentScreenState extends ConsumerState<TournamentScreen>
    with TickerProviderStateMixin {
  static const _tabLabels = ['Ranks', 'Matches', 'Skills', 'Awards'];
  TabController? _tabs;
  bool _manualRefresh = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // Reduce Motion: tab switches swap instantly.
    _tabs ??= TabController(
      length: _tabLabels.length,
      vsync: this,
      animationDuration: MediaQuery.of(context).disableAnimations
          ? Duration.zero
          : null,
    );
  }

  @override
  void dispose() {
    _tabs?.dispose();
    super.dispose();
  }

  /// A refresh the user asked for: the button shows its spinner only for
  /// these, never for the automatic ones (nothing moves on a routine
  /// refresh except values that changed).
  Future<void> _refresh() async {
    if (_manualRefresh) return;
    setState(() => _manualRefresh = true);
    try {
      await ref.read(tournamentControllerProvider).refreshNow();
    } finally {
      if (mounted) setState(() => _manualRefresh = false);
    }
  }

  void _openTeam(int teamId) => AppNav.openTeam(context, teamId: teamId);

  @override
  Widget build(BuildContext context) {
    final eventId = widget.event.id;
    // Keyed by event: another event's last snapshot never shows here.
    final data = ref.watch(tournamentDataProvider(eventId)).valueOrNull;
    final error = ref.watch(tournamentStatusProvider.select((s) {
      final status = s.valueOrNull;
      return status?.eventId == eventId ? status?.error : null;
    }));
    final reduceMotion = MediaQuery.of(context).disableAnimations;

    final Widget body;
    if (data == null) {
      body = error != null
          ? ErrorState(
              onRetry: _refresh,
              error: error,
              message: 'Couldn\'t load live data for this event.',
            )
          : _loading(reduceMotion);
    } else {
      body = context.layoutSize.isExpanded
          ? _desktopBody(data, error)
          : _phoneBody(data, error);
    }

    return AppTitle(
      title: AppPaths.titled('Live · ${widget.event.name}'),
      child: DotMeshBackground(
        child: Scaffold(
          appBar: AppBar(
            title: Text(widget.event.name,
                maxLines: 1, overflow: TextOverflow.ellipsis),
            actions: [
              IconButton(
                tooltip: _manualRefresh ? 'Refreshing…' : 'Refresh now',
                onPressed: _manualRefresh ? null : _refresh,
                icon: _manualRefresh && !reduceMotion
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.refresh_rounded),
              ),
              IconButton(
                tooltip: 'Exit tournament mode',
                onPressed: () async {
                  await ref.read(tournamentControllerProvider).stop();
                  if (context.mounted) AppNav.back(context);
                },
                icon: const Icon(Icons.stop_circle_outlined),
              ),
            ],
          ),
          body: SafeArea(bottom: false, child: body),
        ),
      ),
    );
  }

  Widget _loading(bool reduceMotion) {
    final theme = Theme.of(context);
    final glass = GlassPalette.of(context);
    return ListView(
      padding: EdgeInsets.fromLTRB(16, 12, 16, scrollEndPadding(context)),
      children: [
        GlassContainer(
          emphasized: true,
          padding: const EdgeInsets.fromLTRB(18, 16, 18, 18),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('NEXT MATCH',
                  style: theme.textTheme.labelMedium?.copyWith(
                      letterSpacing: 1.6, color: glass.textSecondary)),
              const SizedBox(height: 14),
              Row(
                children: [
                  if (!reduceMotion) ...[
                    const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    ),
                    const SizedBox(width: 12),
                  ],
                  Text('Fetching live data…',
                      style: theme.textTheme.bodyMedium
                          ?.copyWith(color: glass.textSecondary)),
                ],
              ),
            ],
          ),
        ),
      ],
    );
  }

  // ───────────────────────────── layouts ─────────────────────────────

  /// Phone and medium: my panels, then the boards' tabs pinned on top of
  /// the board lists, all in one scroll.
  Widget _phoneBody(LiveEventData data, Object? error) {
    final tabs = _tabs!;
    return NestedScrollView(
      headerSliverBuilder: (context, _) => [
        SliverPadding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
          sliver: SliverToBoxAdapter(child: _board(data, error)),
        ),
        SliverOverlapAbsorber(
          handle: NestedScrollView.sliverOverlapAbsorberHandleFor(context),
          sliver: SliverPersistentHeader(
            pinned: true,
            delegate: _PinnedTabs(
              background: Theme.of(context).colorScheme.surface,
              child: _tabBar(tabs),
            ),
          ),
        ),
      ],
      body: TabBarView(
        controller: tabs,
        children: [
          for (final (i, label) in _tabLabels.indexed)
            Builder(
              builder: (context) => CustomScrollView(
                key: PageStorageKey('live-$label'),
                slivers: [
                  SliverOverlapInjector(
                    handle:
                        NestedScrollView.sliverOverlapAbsorberHandleFor(context),
                  ),
                  ..._tabSlivers(i, data),
                ],
              ),
            ),
        ],
      ),
    );
  }

  /// Expanded: the second-monitor board — my panels on the left, the
  /// event's boards tabbed on the right, each column scrolling on its own.
  Widget _desktopBody(LiveEventData data, Object? error) {
    final tabs = _tabs!;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(
          flex: 5,
          child: SingleChildScrollView(
            padding:
                EdgeInsets.fromLTRB(16, 4, 8, scrollEndPadding(context)),
            child: _board(data, error),
          ),
        ),
        Expanded(
          flex: 6,
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(8, 10, 16, 0),
                child: _tabBar(tabs),
              ),
              Expanded(
                child: TabBarView(
                  controller: tabs,
                  children: [
                    for (final (i, label) in _tabLabels.indexed)
                      CustomScrollView(
                        key: PageStorageKey('live-wide-$label'),
                        slivers: _tabSlivers(i, data, left: 8),
                      ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _tabBar(TabController controller) {
    final theme = Theme.of(context);
    final glass = GlassPalette.of(context);
    return GlassContainer(
      padding: const EdgeInsets.all(4),
      bevel: 12,
      child: TabBar(
        controller: controller,
        dividerHeight: 0,
        indicator: ShapeDecoration(
          color: theme.colorScheme.primary.withValues(alpha: 0.16),
          shape: const RoundedRectangleBorder(borderRadius: VortexShapes.chip),
        ),
        indicatorSize: TabBarIndicatorSize.tab,
        labelColor: theme.colorScheme.primary,
        unselectedLabelColor: glass.textSecondary,
        labelStyle:
            theme.textTheme.labelLarge?.copyWith(fontWeight: FontWeight.w600),
        tabs: [for (final l in _tabLabels) Tab(text: l, height: 36)],
      ),
    );
  }

  // ───────────────────────────── my board ─────────────────────────────

  /// The tracked team's panels in priority order. Every child is keyed, so
  /// a section appearing (a banner, the alliance outlook) never remounts
  /// its neighbours and replays their entrances; entrances themselves
  /// ([FlapDrop]) play once, when the page opens.
  Widget _board(LiveEventData data, Object? error) {
    final brief = ref.watch(tournamentBriefProvider(widget.event.id));
    final teamNumber = ref.watch(myTeamProvider).valueOrNull?.data.number;
    final names = _names(data);
    final glass = GlassPalette.of(context);
    final theme = Theme.of(context);
    final b = brief;
    final matchBrief = b?.brief;
    final alliance = b?.alliance;

    Widget header(String key, String title) =>
        SectionHeader(title, key: ValueKey('h-$key'));

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _RefreshLine(key: const ValueKey('refresh'), data: data),
        if (error != null)
          StaleDataBanner(
              key: const ValueKey('stale'), lastUpdated: data.fetchedAt),
        FlapDrop(
          key: const ValueKey('next'),
          index: 0,
          child: NextMatchPanel(data: data, brief: b, teamNumber: teamNumber),
        ),
        if (matchBrief != null) ...[
          header('brief', 'Match brief · ${matchBrief.match.shortCode}'),
          FlapDrop(
            key: const ValueKey('brief'),
            index: 1,
            child: MatchBriefBoard(
                brief: matchBrief,
                names: names,
                onOpenTeam: _openTeam,
                scoutOf: ref.watch(scoutingProvider).summaryFor),
          ),
        ],
        if (b != null) ...[
          header('mine', 'My matches'),
          FlapDrop(
            key: const ValueKey('mine'),
            index: 2,
            child: b.upcoming.isEmpty
                ? GlassContainer(
                    child: Text(
                      b.qualsComplete
                          ? 'All your qualification matches are played.'
                          : 'No upcoming matches for you on the schedule.',
                      style: theme.textTheme.bodyMedium
                          ?.copyWith(color: glass.textSecondary),
                    ),
                  )
                : MyMatchesBoard(
                    matches: b.upcoming,
                    summary: b.remainingQuals == 0
                        ? null
                        : [
                            '${b.remainingQuals} '
                                '${b.remainingQuals == 1 ? 'QUAL' : 'QUALS'} LEFT',
                            if (b.predictive)
                              'EXPECTED +${b.remainingExpectedWp.toStringAsFixed(1)} WP',
                          ].join(' · '),
                  ),
          ),
          header('proj', 'Projected finish'),
          FlapDrop(
            key: const ValueKey('proj'),
            index: 3,
            child: ProjectionPanel(
                projection: b.projection, predictive: b.predictive),
          ),
          header('skills', 'Skills at this event'),
          FlapDrop(
            key: const ValueKey('skills'),
            index: 4,
            child: SkillsPanel(skills: b.skills, teamNumber: teamNumber),
          ),
          if (alliance != null) ...[
            header('alliances', 'Alliance selection outlook'),
            FlapDrop(
              key: const ValueKey('alliances'),
              index: 5,
              child: AllianceOutlookBoards(
                outlook: alliance,
                names: names,
                teamNumber: teamNumber,
                onOpenTeam: _openTeam,
              ),
            ),
          ],
        ],
      ],
    );
  }

  /// Team names for every team in the division, in one batched lookup.
  Map<int, String> _names(LiveEventData data) {
    final ids = <int>{
      for (final r in data.rankings) r.team.id,
      for (final m in data.matches)
        for (final a in m.alliances)
          for (final t in a.teams) t.team.id,
    };
    return ref.watch(teamNamesProvider(teamNamesKey(ids))).valueOrNull ??
        const <int, String>{};
  }

  // ───────────────────────────── the boards ─────────────────────────────

  List<Widget> _tabSlivers(int tab, LiveEventData data, {double left = 16}) {
    final padding =
        EdgeInsets.fromLTRB(left, 12, 16, scrollEndPadding(context));
    Widget empty(IconData icon, String message) => SliverFillRemaining(
          hasScrollBody: false,
          child: EmptyState(icon: icon, message: message),
        );
    Widget list(int count, IndexedWidgetBuilder builder) => SliverPadding(
          padding: padding,
          sliver: SliverList.builder(
            itemCount: count,
            itemBuilder: grouped(count, builder),
          ),
        );
    final teamId = data.teamId;
    switch (tab) {
      case 0:
        if (data.rankings.isEmpty) {
          return [
            empty(Icons.leaderboard_rounded,
                'Rankings will appear once qualification matches start.'),
          ];
        }
        // The API returns rankings in no guaranteed order.
        final rankings = [...data.rankings]
          ..sort((a, b) => a.rank.compareTo(b.rank));
        final names = _names(data);
        return [
          list(
            rankings.length,
            (context, i) => RankingTile(
              ranking: rankings[i],
              teamName: names[rankings[i].team.id],
              highlighted: rankings[i].team.id == teamId,
              onTap: () => _openTeam(rankings[i].team.id),
            ),
          ),
        ];
      case 1:
        if (data.matches.isEmpty) {
          return [
            empty(Icons.schedule_rounded,
                'The match schedule hasn\'t been posted yet.'),
          ];
        }
        final matches = [...data.matches]..sort(VexMatch.chronological);
        final PredictionEngine? engine =
            ref.watch(tournamentEngineProvider(widget.event.id));
        final predict = engine != null && engine.hasSignal;
        return [
          list(
            matches.length,
            (context, i) => MatchTile(
              match: matches[i],
              myTeamId: teamId,
              redWinProbability:
                  predict ? engine.redWinProbability(matches[i]) : null,
            ),
          ),
        ];
      case 2:
        final standings = SkillsStanding.fromRuns(data.skills);
        if (standings.isEmpty) {
          return [
            empty(Icons.speed_rounded, 'No skills runs at this event yet.'),
          ];
        }
        final names = ref
                .watch(teamNamesProvider(
                    teamNamesKey(standings.map((s) => s.team.id))))
                .valueOrNull ??
            const <int, String>{};
        return [
          list(
            standings.length,
            (context, i) => SkillsStandingTile(
              rank: i + 1,
              standing: standings[i],
              teamName: names[standings[i].team.id],
              highlighted: standings[i].team.id == teamId,
              onTap: () => _openTeam(standings[i].team.id),
            ),
          ),
        ];
      default:
        if (data.awards.isEmpty) {
          return [
            empty(Icons.emoji_events_rounded,
                'Awards will show up here as they\'re announced.'),
          ];
        }
        final awards = [...data.awards]
          ..sort((a, b) => (a.order ?? 999).compareTo(b.order ?? 999));
        return [
          list(awards.length, (context, i) => _AwardRow(awards[i], teamId)),
        ];
    }
  }
}

class _AwardRow extends StatelessWidget {
  final Award award;
  final int teamId;

  const _AwardRow(this.award, this.teamId);

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final glass = GlassPalette.of(context);
    final mine = award.wonByTeam(teamId);
    final winners = award.teamWinners.map((w) => w.team.name).join(', ');
    return GlassContainer(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      bevel: 10,
      // Your award: the row's own-team wash. The icon plate stays steel —
      // awards are not live, and green is the lamp.
      emphasized: mine,
      child: Row(
        children: [
          IconChip(icon: Icons.emoji_events_rounded, color: glass.textSecondary),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(award.cleanTitle, style: theme.textTheme.titleSmall),
                if (winners.isNotEmpty)
                  Text(winners,
                      style: theme.textTheme.bodySmall
                          ?.copyWith(color: glass.textSecondary)),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// "CHECKED 20S AGO · LAST CHANGE 4M AGO · NEXT CHECK IN 40S" — honest about
/// what the app knows: when it last asked the server, and when it last saw
/// the data change (the server's own cache age isn't exposed to the app).
class _RefreshLine extends ConsumerWidget {
  final LiveEventData data;

  const _RefreshLine({super.key, required this.data});

  static String _until(DateTime next, DateTime now) {
    final s = next.difference(now).inSeconds;
    if (s <= 5) return 'NOW';
    if (s < 60) return 'IN ${((s + 9) ~/ 10) * 10}S';
    return 'IN ${(s / 60).ceil()}M';
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final next = ref.watch(
        tournamentStatusProvider.select((s) => s.valueOrNull?.nextRefreshAt));
    final theme = Theme.of(context);
    final glass = GlassPalette.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 6, 4, 12),
      child: Ticking(
        builder: (context, now) => Text(
          [
            'CHECKED ${agoLabel(data.fetchedAt, now).toUpperCase()}',
            if (data.changedAt != null)
              'LAST CHANGE ${agoLabel(data.changedAt, now).toUpperCase()}',
            next == null ? 'AUTO-REFRESH OFF' : 'NEXT CHECK ${_until(next, now)}',
          ].join(' · '),
          style: theme.textTheme.labelSmall
              ?.copyWith(color: glass.textSecondary, letterSpacing: 1.2),
        ),
      ),
    );
  }
}

/// The boards' tab bar, pinned on a flap-black strip so lists scroll under
/// it rather than through it.
class _PinnedTabs extends SliverPersistentHeaderDelegate {
  final Widget child;
  final Color background;

  const _PinnedTabs({required this.child, required this.background});

  static const _height = 60.0;

  @override
  double get minExtent => _height;

  @override
  double get maxExtent => _height;

  @override
  Widget build(BuildContext context, double shrinkOffset, bool overlaps) =>
      ColoredBox(
        color: background,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
          child: child,
        ),
      );

  @override
  bool shouldRebuild(_PinnedTabs old) =>
      old.child != child || old.background != background;
}
