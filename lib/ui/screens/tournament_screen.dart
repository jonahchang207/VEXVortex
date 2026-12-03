import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../models/event.dart';
import '../../models/live_event_data.dart';
import '../../models/match.dart';
import '../../models/skill.dart';
import '../../providers/app_providers.dart';
import '../../providers/data_providers.dart';
import '../../providers/leaderboard_providers.dart';
import '../../providers/settings_provider.dart';
import '../../providers/tournament_provider.dart';
import '../../services/prediction_service.dart';
import '../../utils/date_helpers.dart';
import '../../utils/trueskill.dart';
import '../layout/breakpoints.dart';
import '../navigation/app_nav.dart';
import '../navigation/app_routes.dart';
import '../theme/colors.dart';
import '../widgets/app_title.dart';
import '../widgets/common.dart';
import '../widgets/dot_mesh_background.dart';
import '../widgets/glass_container.dart';
import '../widgets/leaderboard_tile.dart';
import '../widgets/match_tile.dart';

/// The live tournament view: my-team status strip, refresh countdown, and
/// tabs for rankings / matches / skills / awards — all fed by the 1-minute
/// polling loop in TournamentModeService.
///
/// On a wide window it becomes the second-monitor board: a large status
/// strip (rank, rank movement, next-match countdown, auto-refresh ring) over
/// RANKS and MATCHES side by side, with SKILLS / AWARDS as tabs beside them.
class TournamentScreen extends ConsumerStatefulWidget {
  final VexEvent event;

  const TournamentScreen({super.key, required this.event});

  @override
  ConsumerState<TournamentScreen> createState() => _TournamentScreenState();
}

class _TournamentScreenState extends ConsumerState<TournamentScreen>
    with TickerProviderStateMixin {
  late final TabController _tabs = TabController(length: 4, vsync: this);

  /// The desktop side column's SKILLS / AWARDS tabs.
  late final TabController _sideTabs = TabController(length: 2, vsync: this);
  Timer? _ticker;

  // Rank movement between consecutive live snapshots (positive = up).
  DateTime? _seenAt;
  int? _seenRank;
  int _rankDelta = 0;

  @override
  void initState() {
    super.initState();
    // Repaint the countdown chip every second.
    _ticker = Timer.periodic(
      const Duration(seconds: 1),
      (_) => mounted ? setState(() {}) : null,
    );
  }

  @override
  void dispose() {
    _ticker?.cancel();
    _tabs.dispose();
    _sideTabs.dispose();
    super.dispose();
  }

  void _trackRank(LiveEventData data, int? teamId) {
    if (teamId == null || data.fetchedAt == _seenAt) return;
    final rank = data.rankingFor(teamId)?.rank;
    if (_seenRank != null && rank != null && rank != _seenRank) {
      _rankDelta = _seenRank! - rank;
    }
    _seenRank = rank ?? _seenRank;
    _seenAt = data.fetchedAt;
  }

  TabBar _tabBar(TabController controller, List<String> labels) {
    final theme = Theme.of(context);
    final glass = GlassPalette.of(context);
    return TabBar(
      controller: controller,
      dividerHeight: 0,
      indicator: ShapeDecoration(
        color: theme.colorScheme.primary.withValues(alpha: 0.16),
        shape: const RoundedRectangleBorder(borderRadius: VortexShapes.chip),
      ),
      indicatorSize: TabBarIndicatorSize.tab,
      labelColor: theme.colorScheme.primary,
      unselectedLabelColor: glass.textSecondary,
      labelStyle: theme.textTheme.labelLarge
                        ?.copyWith(fontWeight: FontWeight.w600),
      tabs: [for (final l in labels) Tab(text: l, height: 36)],
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final glass = GlassPalette.of(context);
    final service = ref.watch(tournamentModeServiceProvider);
    final dataAsync = ref.watch(tournamentDataProvider);
    final data = dataAsync.value ?? service.latest;
    final team = ref.watch(myTeamProvider).value?.data;
    if (data != null) _trackRank(data, team?.id);
    final wide = context.layoutSize.isExpanded;

    return AppTitle(
      title: AppPaths.titled('Live · ${widget.event.name}'),
      child: DotMeshBackground(
        child: Scaffold(
          appBar: AppBar(
            title: Text(widget.event.name,
                maxLines: 1, overflow: TextOverflow.ellipsis),
            actions: [
              IconButton(
                tooltip: 'Refresh now',
                onPressed: () =>
                    ref.read(tournamentControllerProvider).refreshNow(),
                icon: const Icon(Icons.refresh_rounded),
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
          body: SafeArea(
            bottom: false,
            child: wide
                ? _desktopBody(theme, glass, data, team?.id)
                : _phoneBody(theme, glass, data, team?.id),
          ),
        ),
      ),
    );
  }

  Widget _waiting(ThemeData theme) => Row(
        children: [
          const SizedBox(
            width: 18,
            height: 18,
            child: CircularProgressIndicator.adaptive(),
          ),
          const SizedBox(width: 12),
          Text('Fetching live data…', style: theme.textTheme.bodyMedium),
        ],
      );

  String _refreshLabel(LiveEventData? data, DateTime? nextRefreshAt) =>
      data != null
          ? 'Updated ${DateHelpers.relative(data.fetchedAt)}'
              '${nextRefreshAt != null ? ' · next ${DateHelpers.until(nextRefreshAt)}' : ''}'
          : 'Waiting for first refresh…';

  Widget _phoneBody(
    ThemeData theme,
    GlassPalette glass,
    LiveEventData? data,
    int? teamId,
  ) {
    final service = ref.read(tournamentModeServiceProvider);
    return Column(
      children: [
        // ---- My team live strip -------------------------------------
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: GlassContainer(
            emphasized: true,
            child: data == null || teamId == null
                ? _waiting(theme)
                : _teamStrip(theme, glass, data, teamId),
          ),
        ),
        if (data != null && data.fromCache)
          const Padding(
            padding: EdgeInsets.fromLTRB(16, 8, 16, 0),
            child: StaleDataBanner(),
          ),
        // ---- Refresh status ------------------------------------------
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 8, 20, 0),
          child: Row(
            children: [
              Icon(Icons.sync_rounded, size: 13, color: glass.textSecondary),
              const SizedBox(width: 6),
              Text(
                _refreshLabel(data, service.nextRefreshAt),
                style: theme.textTheme.bodySmall
                    ?.copyWith(color: glass.textSecondary),
              ),
            ],
          ),
        ),
        // ---- Tabs ------------------------------------------------------
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 10, 16, 0),
          child: GlassContainer(
            padding: const EdgeInsets.all(4),
            bevel: 12,
            child: _tabBar(_tabs, const ['Ranks', 'Matches', 'Skills', 'Awards']),
          ),
        ),
        Expanded(
          child: data == null
              ? const Center(child: CircularProgressIndicator.adaptive())
              : TabBarView(
                  controller: _tabs,
                  children: [
                    _rankingsTab(data, teamId),
                    _matchesTab(data, teamId),
                    _skillsTab(data, teamId),
                    _awardsTab(data, teamId),
                  ],
                ),
        ),
      ],
    );
  }

  /// Desktop: one glanceable board.
  Widget _desktopBody(
    ThemeData theme,
    GlassPalette glass,
    LiveEventData? data,
    int? teamId,
  ) {
    Widget column(String title, Widget child) => Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 0, 16, 0),
                child: SectionHeader(title),
              ),
              Expanded(child: child),
            ],
          ),
        );

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: GlassContainer(
            emphasized: true,
            padding: const EdgeInsets.fromLTRB(20, 18, 20, 16),
            child: data == null || teamId == null
                ? _waiting(theme)
                : _desktopStrip(theme, glass, data, teamId),
          ),
        ),
        if (data != null && data.fromCache)
          const Padding(
            padding: EdgeInsets.fromLTRB(16, 8, 16, 0),
            child: StaleDataBanner(),
          ),
        Expanded(
          child: data == null
              ? const Center(child: CircularProgressIndicator.adaptive())
              : Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    column('Ranks', _rankingsTab(data, teamId)),
                    column('Matches', _matchesTab(data, teamId)),
                    Expanded(
                      child: Column(
                        children: [
                          Padding(
                            padding: const EdgeInsets.fromLTRB(16, 22, 16, 0),
                            child: GlassContainer(
                              padding: const EdgeInsets.all(4),
                              bevel: 12,
                              child: _tabBar(
                                  _sideTabs, const ['Skills', 'Awards']),
                            ),
                          ),
                          Expanded(
                            child: TabBarView(
                              controller: _sideTabs,
                              children: [
                                _skillsTab(data, teamId),
                                _awardsTab(data, teamId),
                              ],
                            ),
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

  /// The second-monitor strip: big rank with its movement, the next match
  /// with a live countdown, and a ring counting down to the next refresh.
  Widget _desktopStrip(
    ThemeData theme,
    GlassPalette glass,
    LiveEventData data,
    int teamId,
  ) {
    final service = ref.read(tournamentModeServiceProvider);
    final settings = ref.watch(settingsProvider);
    final ranking = data.rankingFor(teamId);
    final next = data.nextMatchFor(teamId);
    final big = theme.textTheme.displaySmall?.copyWith(
      fontWeight: FontWeight.w800,
      fontFeatures: const [FontFeature.tabularFigures()],
    );
    final delta = _rankDelta;
    final deltaColor = delta > 0
        ? VortexColors.onTint(context, VortexColors.live)
        : delta < 0
            ? VortexColors.onTint(context, VortexColors.alertRed)
            : glass.textSecondary;

    // Refresh ring: how much of the interval is left.
    final interval = settings.refreshIntervalSeconds > 0
        ? settings.refreshIntervalSeconds
        : 60;
    final nextAt = service.nextRefreshAt;
    final remaining =
        nextAt?.difference(DateTime.now()).inSeconds.clamp(0, interval);

    return Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        // Rank + movement.
        Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('RANK', style: theme.textTheme.labelSmall),
            Row(
              crossAxisAlignment: CrossAxisAlignment.baseline,
              textBaseline: TextBaseline.alphabetic,
              children: [
                Text(ranking != null ? '#${ranking.rank}' : '—',
                    style: big?.copyWith(color: theme.colorScheme.primary)),
                const SizedBox(width: 14),
                Text(
                  delta > 0
                      ? '▲ $delta'
                      : delta < 0
                          ? '▼ ${-delta}'
                          : '—',
                  style: theme.textTheme.headlineMedium?.copyWith(
                    color: deltaColor,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ],
            ),
            Text(
              ranking != null
                  ? '${ranking.record} · of ${data.rankings.length}'
                  : 'Not ranked yet',
              style: theme.textTheme.bodyMedium
                  ?.copyWith(color: glass.textSecondary),
            ),
          ],
        ),
        Container(
          width: 0.5,
          height: 76,
          margin: const EdgeInsets.symmetric(horizontal: 24),
          color: glass.border,
        ),
        // Next match + countdown.
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('NEXT MATCH', style: theme.textTheme.labelSmall),
              Text(
                next?.name ?? 'No matches queued',
                style: theme.textTheme.headlineSmall
                    ?.copyWith(fontWeight: FontWeight.w700),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              Text(
                next != null
                    ? '${next.scheduled != null ? DateHelpers.until(next.scheduled) : 'time TBD'}'
                        '${next.field != null ? ' · ${next.field}' : ''}'
                    : 'Check the schedule',
                style: theme.textTheme.titleMedium?.copyWith(
                  color: next?.scheduled != null
                      ? theme.colorScheme.primary
                      : glass.textSecondary,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ],
          ),
        ),
        // Auto-refresh ring.
        Column(
          children: [
            SizedBox(
              width: 58,
              height: 58,
              child: Stack(
                alignment: Alignment.center,
                children: [
                  SizedBox.expand(
                    child: CircularProgressIndicator(
                      value: remaining == null ? 0 : remaining / interval,
                      strokeWidth: 4,
                      backgroundColor:
                          theme.colorScheme.primary.withValues(alpha: 0.14),
                    ),
                  ),
                  Text(
                    remaining == null ? '—' : '${remaining}s',
                    style: theme.textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w700,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 4),
            Text(
              remaining == null
                  ? 'Auto-refresh off'
                  : 'Updated ${DateHelpers.relative(data.fetchedAt)}',
              style: theme.textTheme.bodySmall
                  ?.copyWith(color: glass.textSecondary),
            ),
          ],
        ),
      ],
    );
  }

  Widget _teamStrip(
    ThemeData theme,
    GlassPalette glass,
    LiveEventData data,
    int teamId,
  ) {
    final ranking = data.rankingFor(teamId);
    final next = data.nextMatchFor(teamId);
    return Row(
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('RANK', style: theme.textTheme.labelSmall),
              const SizedBox(height: 4),
              Text(
                ranking != null
                    ? '#${ranking.rank}'
                    : '—',
                style: theme.textTheme.headlineMedium?.copyWith(
                  color: theme.colorScheme.primary,
                  fontWeight: FontWeight.w800,
                ),
              ),
              if (ranking != null)
                Text(
                  '${ranking.record} · of ${data.rankings.length}',
                  style: theme.textTheme.bodySmall
                      ?.copyWith(color: glass.textSecondary),
                ),
            ],
          ),
        ),
        Container(width: 0.5, height: 52, color: glass.border),
        const SizedBox(width: 14),
        Expanded(
          flex: 2,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('NEXT MATCH', style: theme.textTheme.labelSmall),
              const SizedBox(height: 4),
              Text(
                next?.name ?? 'No matches queued',
                style: theme.textTheme.titleMedium,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              Text(
                next != null
                    ? '${next.scheduled != null ? DateHelpers.until(next.scheduled) : 'time TBD'}'
                        '${next.field != null ? ' · ${next.field}' : ''}'
                    : 'Check the schedule tab',
                style: theme.textTheme.bodySmall
                    ?.copyWith(color: glass.textSecondary),
              ),
            ],
          ),
        ),
      ],
    );
  }

  /// Season form for the event's teams from the server (empty until loaded).
  (Map<int, TrueSkillRating>, Map<int, int>) get _priors =>
      ref.watch(eventPriorsProvider(widget.event.id)).value ??
      (const <int, TrueSkillRating>{}, const <int, int>{});

  Widget _rankingsTab(LiveEventData data, int? teamId) {
    if (data.rankings.isEmpty) {
      return const EmptyState(
        icon: Icons.leaderboard_rounded,
        message: 'Rankings will appear once qualification matches start.',
      );
    }
    final engine = PredictionEngine.build(
        matches: data.matches,
        skills: data.skills,
        rankings: data.rankings,
        priorRatings: _priors.$1,
        priorPlayed: _priors.$2,
        params: ref.watch(engineParamsProvider),
                  net: ref.watch(learnedNetProvider));
    final projected = engine.hasSignal
        ? engine.projectedRankByTeam(
            matches: data.matches, rankings: data.rankings)
        : const <int, int>{};
    // The API returns rankings in no guaranteed order (observed: last place
    // first); the event page sorts them, so the live board does too.
    final rankings = [...data.rankings]..sort((a, b) => a.rank.compareTo(b.rank));
    final names = ref
            .watch(teamNamesProvider(
                teamNamesKey(rankings.map((r) => r.team.id))))
            .value ??
        const <int, String>{};
    return ListView.builder(
      padding: EdgeInsets.fromLTRB(16, 12, 16, scrollEndPadding(context)),
      itemCount: rankings.length,
      itemBuilder: grouped(rankings.length, (context, i) {
        final r = rankings[i];
        return RankingTile(
          ranking: r,
          teamName: names[r.team.id],
          highlighted: teamId != null && r.team.id == teamId,
          projectedRank: projected[r.team.id],
          onTap: () => AppNav.openTeam(context, teamId: r.team.id),
        );
      }),
    );
  }

  Widget _matchesTab(LiveEventData data, int? teamId) {
    if (data.matches.isEmpty) {
      return const EmptyState(
        icon: Icons.schedule_rounded,
        message: 'The match schedule hasn\'t been posted yet.',
      );
    }
    final matches = [...data.matches]..sort(VexMatch.chronological);
    final engine = PredictionEngine.build(
        matches: data.matches,
        skills: data.skills,
        rankings: data.rankings,
        priorRatings: _priors.$1,
        priorPlayed: _priors.$2,
        params: ref.watch(engineParamsProvider),
                  net: ref.watch(learnedNetProvider));
    final predict = engine.hasSignal;
    return ListView.builder(
      padding: EdgeInsets.fromLTRB(16, 12, 16, scrollEndPadding(context)),
      itemCount: matches.length,
      itemBuilder: grouped(matches.length, (context, i) => MatchTile(
        match: matches[i],
        myTeamId: teamId,
        redWinProbability:
            predict ? engine.redWinProbability(matches[i]) : null,
      )),
    );
  }

  Widget _skillsTab(LiveEventData data, int? teamId) {
    final standings = SkillsStanding.fromRuns(data.skills);
    if (standings.isEmpty) {
      return const EmptyState(
        icon: Icons.speed_rounded,
        message: 'No skills runs at this event yet.',
      );
    }
    final names = ref
            .watch(teamNamesProvider(
                teamNamesKey(standings.map((s) => s.team.id))))
            .value ??
        const <int, String>{};
    return ListView.builder(
      padding: EdgeInsets.fromLTRB(16, 12, 16, scrollEndPadding(context)),
      itemCount: standings.length,
      itemBuilder: grouped(standings.length, (context, i) => SkillsStandingTile(
        rank: i + 1,
        standing: standings[i],
        teamName: names[standings[i].team.id],
        highlighted: teamId != null && standings[i].team.id == teamId,
        onTap: () => AppNav.openTeam(context, teamId: standings[i].team.id),
      )),
    );
  }

  Widget _awardsTab(LiveEventData data, int? teamId) {
    final theme = Theme.of(context);
    final glass = GlassPalette.of(context);
    if (data.awards.isEmpty) {
      return const EmptyState(
        icon: Icons.emoji_events_rounded,
        message: 'Awards will show up here as they\'re announced.',
      );
    }
    final awards = [...data.awards]
      ..sort((a, b) => (a.order ?? 999).compareTo(b.order ?? 999));
    return ListView.builder(
      padding: EdgeInsets.fromLTRB(16, 12, 16, scrollEndPadding(context)),
      itemCount: awards.length,
      itemBuilder: grouped(awards.length, (context, i) {
        final a = awards[i];
        final mine = teamId != null && a.wonByTeam(teamId);
        return GlassContainer(
          margin: const EdgeInsets.only(bottom: 8),
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
          bevel: 10,
          emphasized: mine,
          child: Row(
            children: [
              IconChip(
                icon: Icons.emoji_events_rounded,
                color: mine
                    ? theme.colorScheme.primary
                    : VortexColors.warmOrange,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(a.cleanTitle, style: theme.textTheme.titleSmall),
                    if (a.teamWinners.isNotEmpty)
                      Text(
                        a.teamWinners.map((w) => w.team.name).join(', '),
                        style: theme.textTheme.bodySmall
                            ?.copyWith(color: glass.textSecondary),
                      ),
                  ],
                ),
              ),
            ],
          ),
        );
      }),
    );
  }
}
