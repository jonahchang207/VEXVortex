import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../models/award.dart';
import '../../models/event.dart';
import '../../models/ranking.dart';
import '../../models/season.dart';
import '../../models/skill.dart';
import '../../models/team.dart';
import '../../providers/app_providers.dart';
import '../../providers/data_providers.dart';
import '../../providers/event_stats_providers.dart';
import '../../providers/favorites_provider.dart';
import '../../providers/leaderboard_providers.dart';
import '../../services/event_stats.dart';
import '../../services/team_outlook_service.dart';
import '../layout/breakpoints.dart';
import '../navigation/app_nav.dart';
import '../navigation/app_routes.dart';
import '../theme/colors.dart';
import '../widgets/app_title.dart';
import '../widgets/board_motion.dart';
import '../widgets/board_tabs.dart';
import '../widgets/common.dart';
import '../widgets/competition_card.dart';
import '../widgets/detail_band.dart';
import '../widgets/dot_mesh_background.dart';
import '../widgets/flap.dart';
import '../widgets/glass_container.dart';
import '../widgets/nested_tabs.dart';
import '../widgets/skeletons.dart';
import '../widgets/scouting.dart';
import '../widgets/team_outlook_section.dart';
import 'auth_screen.dart';

/// Detail page for any team: identity card, a season selector, and
/// everything the API has on that team for the chosen season — events (with
/// the team's rank and record at each), skills runs (and its season best),
/// awards, and the model's outlook.
///
/// Reachable from anywhere a team appears: pass a full [team] when you have
/// one (search results, event team lists), or just a [teamId] / [teamNumber]
/// (ranking rows, skills standings, the TrueSkill board — the API rows there
/// only carry a lightweight reference) and the screen hydrates itself.
class TeamDetailScreen extends ConsumerStatefulWidget {
  final Team? team;
  final int? teamId;
  final String? teamNumber;

  const TeamDetailScreen({super.key, this.team, this.teamId, this.teamNumber})
      : assert(team != null || teamId != null || teamNumber != null,
            'Provide a team, a teamId, or a teamNumber');

  @override
  ConsumerState<TeamDetailScreen> createState() => _TeamDetailScreenState();
}

class _TeamDetailScreenState extends ConsumerState<TeamDetailScreen>
    with SingleTickerProviderStateMixin {
  late final TabController _tabs = TabController(length: 5, vsync: this);

  Team? _team;
  Object? _loadError;
  Season? _selected;
  int? _loadedSeasonId;
  Future<List<VexEvent>>? _eventsFuture;
  Future<List<SkillRun>>? _skillsFuture;
  Future<List<Award>>? _awardsFuture;
  Future<TeamOutlook>? _outlookFuture;

  /// The next event's forecast for this team and its latest event's
  /// OPR/CCWM — built when the Outlook tab first needs them.
  Future<TeamForecastView?>? _nextForecastFuture;
  Future<TeamEventAdvanced?>? _lastEventFuture;

  @override
  void initState() {
    super.initState();
    _team = widget.team;
    if (_team == null) _hydrate();
  }

  Future<void> _hydrate() async {
    if (_loadError != null) setState(() => _loadError = null);
    final api = ref.read(vexApiProvider);
    try {
      final team = widget.teamId != null
          ? await api.getTeam(widget.teamId!)
          : await api.getTeamByNumber(widget.teamNumber!);
      if (!mounted) return;
      if (team == null) {
        setState(() => _loadError = 'Team not found.');
      } else {
        setState(() => _team = team);
      }
    } catch (e) {
      if (mounted) setState(() => _loadError = e);
    }
  }

  @override
  void dispose() {
    _tabs.dispose();
    super.dispose();
  }

  /// Re-run the season's loads after a failure.
  void _retry() {
    final season = _loadedSeason;
    if (season == null) return;
    setState(() {
      _loadedSeasonId = null; // defeat the "already loaded" guard
      _loadSeason(season);
    });
  }

  Season? _loadedSeason;

  void _loadSeason(Season season) {
    if (_loadedSeasonId == season.id) return;
    _loadedSeasonId = season.id;
    _loadedSeason = season;
    final api = ref.read(vexApiProvider);
    final id = _team!.id;
    _eventsFuture = api.getTeamEvents(id, seasonId: season.id);
    _skillsFuture = api.getTeamSkills(id, seasonId: season.id);
    _awardsFuture = api.getTeamAwards(id, seasonId: season.id);
    _nextForecastFuture = null;
    _lastEventFuture = null;
    final db = ref.read(supabaseServiceProvider);
    _outlookFuture = _eventsFuture!.then((events) => loadTeamOutlook(
          db: db,
          api: api,
          teamId: id,
          seasonId: season.id,
          events: events,
        ));
  }

  Season _defaultSeason(List<Season> seasons) =>
      seasons.firstWhere((s) => s.isActive, orElse: () => seasons.first);

  @override
  Widget build(BuildContext context) {
    final team = _team;
    if (team == null) {
      // Hydrating from an id/number: keep the page furniture up while the
      // one team fetch lands (or fails, with a retry).
      return DotMeshBackground(
        child: Scaffold(
          appBar: AppBar(
            leading: DetailPaneScope.closeButton(context),
            title: Text(widget.teamNumber ?? 'Team'),
          ),
          body: _loadError != null
              ? ErrorState(
                  error: _loadError,
                  message: _loadError == 'Team not found.'
                      ? "This team wasn't found."
                      : "Couldn't load this team.",
                  onRetry: _hydrate,
                )
              : const SkeletonList(count: 4, cards: true),
        ),
      );
    }
    final seasonsAsync = ref.watch(teamSeasonsProvider(team.id));
    final seasons = seasonsAsync.valueOrNull ?? const <Season>[];

    final selected =
        _selected ?? (seasons.isEmpty ? null : _defaultSeason(seasons));
    if (selected != null) _loadSeason(selected);

    return AppTitle(
      title: AppPaths.titled(team.teamName == null || team.teamName!.isEmpty
          ? team.number
          : '${team.number} ${team.teamName}'),
      child: DotMeshBackground(
        // Wide (a wide page or pane) is decided here, once: it picks both the
        // chrome (no app bar) and the layout.
        child: LayoutBuilder(builder: (context, box) {
          final desktop = box.maxWidth >= 980;
          return Scaffold(
            appBar: desktop
                ? null
                : AppBar(
                    leading: DetailPaneScope.closeButton(context),
                    title: Text(team.number,
                        maxLines: 1, overflow: TextOverflow.ellipsis),
                    actions: _actions(team),
                  ),
            body: SafeArea(
              bottom: false,
              child: webSelectable(desktop
                  ? _desktopBody(team, seasons, seasonsAsync, selected)
                  : _phoneBody(team, seasons, seasonsAsync, selected)),
            ),
          );
        }),
      ),
    );
  }

  List<Widget> _actions(Team team) => [
        IconButton(
          icon: const Icon(Icons.compare_arrows_rounded),
          tooltip: 'Matchup',
          onPressed: () => AppNav.openMatchup(context, red: [team.number]),
        ),
        Builder(builder: (context) {
          final saved = ref.watch(
              favoritesProvider.select((s) => s.contains('team', team.id)));
          return IconButton(
            icon: Icon(
                saved ? Icons.bookmark_rounded : Icons.bookmark_outline_rounded),
            tooltip: saved ? 'Remove from saved' : 'Save team',
            onPressed: () async {
              final ok =
                  await ref.read(favoritesProvider.notifier).toggleTeam(team);
              if (!ok && context.mounted) {
                promptSignIn(context, 'saving');
              }
            },
          );
        }),
      ];

  /// The sections, or what stands in for them while the season list loads.
  Widget _view(Team team, AsyncValue<List<Season>> seasonsAsync,
      Season? selected) {
    if (selected == null) {
      return TabPad(
        child: seasonsAsync.isLoading
            ? const SkeletonList(count: 5, cards: true)
            : ErrorState(
                error: seasonsAsync.error,
                message: "Couldn't load the season list.",
                onRetry: () => ref.invalidate(teamSeasonsProvider(team.id)),
              ),
      );
    }
    return TabBarView(
      controller: _tabs,
      children: [
        _eventsTab(),
        _skillsTab(),
        _awardsTab(),
        // The outlook is a scroll view of its own (not ours to change).
        TabPad(child: _outlookTab()),
        _notesTab(),
      ],
    );
  }

  /// Desktop: identity, glance and seasons in a sidebar under one 46 px band
  /// (back, actions); the section tabs pinned on top of the section.
  Widget _desktopBody(Team team, List<Season> seasons,
      AsyncValue<List<Season>> seasonsAsync, Season? selected) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(
          width: 320,
          child: Column(
            children: [
              DetailBand(actions: _actions(team)),
              Expanded(
                child: ListView(
                  padding:
                      EdgeInsets.fromLTRB(16, 12, 0, scrollEndPadding(context)),
                  children: [
                    _header(team, strip: false, number: true),
                    const SizedBox(height: 12),
                    _seasonGlance(),
                    const SizedBox(height: 12),
                    _seasonList(seasons, selected),
                  ],
                ),
              ),
            ],
          ),
        ),
        const SizedBox(width: 16),
        // The sections bring their own 16 px side padding, so the
        // tab bar only keeps the window's right margin.
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.only(right: 16),
                child: _tabBar(),
              ),
              Expanded(child: _view(team, seasonsAsync, selected)),
            ],
          ),
        ),
      ],
    );
  }

  /// Phone: identity and the season picker scroll away with the page; the
  /// tabs pin under the app bar and each tab's list takes the rest.
  Widget _phoneBody(Team team, List<Season> seasons,
      AsyncValue<List<Season>> seasonsAsync, Season? selected) {
    return NestedScrollView(
      headerSliverBuilder: (context, _) => [
        SliverPadding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          sliver: SliverToBoxAdapter(child: _header(team, strip: true)),
        ),
        SliverToBoxAdapter(
            child: _seasonPicker(seasonsAsync, seasons, selected)),
        SliverOverlapAbsorber(
          handle: NestedScrollView.sliverOverlapAbsorberHandleFor(context),
          sliver: SliverPersistentHeader(
            pinned: true,
            delegate: PinnedTabsDelegate(
              background: Theme.of(context).colorScheme.surface,
              child: _tabBar(),
            ),
          ),
        ),
      ],
      body: NestedTabsScope(
        overlap: PinnedTabsDelegate.height,
        child: _view(team, seasonsAsync, selected),
      ),
    );
  }

  // Hero pair with the search card; no flight under Reduce Motion.
  Widget _header(Team team, {required bool strip, bool number = false}) {
    final theme = Theme.of(context);
    final glass = GlassPalette.of(context);
    return HeroMode(
      enabled: !MediaQuery.of(context).disableAnimations,
      child: Hero(
        tag: 'team-${team.id}',
        child: Material(
          type: MaterialType.transparency,
          child: GlassContainer(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const IconChip(icon: Icons.precision_manufacturing_rounded),
                    const SizedBox(width: 10),
                    Expanded(
                      child: number
                          // Wide pages have no title bar: the number leads the
                          // card, on flaps, over the name.
                          ? Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Semantics(
                                  header: true,
                                  child: FlapText(team.number,
                                      size: 18, introOnce: true),
                                ),
                                if (team.teamName != null) ...[
                                  const SizedBox(height: 4),
                                  Text(
                                    team.teamName!,
                                    style: theme.textTheme.titleMedium,
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ],
                              ],
                            )
                          : Text(
                              team.teamName ?? team.number,
                              style: theme.textTheme.titleMedium,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                            ),
                    ),
                  ],
                ),
                if (team.organization != null &&
                    team.organization!.isNotEmpty) ...[
                  const SizedBox(height: 4),
                  Text(
                    team.organization!,
                    style: theme.textTheme.bodyMedium
                        ?.copyWith(color: glass.textSecondary),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                ],
                if (team.location.display.isNotEmpty) ...[
                  const SizedBox(height: 4),
                  Text(
                    team.location.display,
                    style: theme.textTheme.bodySmall
                        ?.copyWith(color: glass.textSecondary),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                ],
                const SizedBox(height: 10),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    if (team.grade != null)
                      GlassChip(
                        child: Text(team.grade!.toUpperCase(),
                            style: theme.textTheme.labelSmall),
                      ),
                    if (team.robotName != null && team.robotName!.isNotEmpty)
                      GlassChip(
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 240),
                          child: Text(
                            'ROBOT: ${team.robotName!.toUpperCase()}',
                            style: theme.textTheme.labelSmall,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      ),
                  ],
                ),
                // Phone: the season in four numbers (the desktop sidebar
                // has its own glance panel).
                if (strip) _statStrip(),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// TrueSkill · rank of N · percentile · form, from the Outlook loader.
  Widget _statStrip() {
    final theme = Theme.of(context);
    final glass = GlassPalette.of(context);
    return FutureBuilder<TeamOutlook>(
      future: _outlookFuture,
      builder: (context, snap) {
        final o = snap.data;
        if (o == null || o.rating == null) return const SizedBox.shrink();
        final pct = o.percentile;
        final delta = o.formDelta;
        Widget cell(String value, String label) => Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  FittedBox(
                    fit: BoxFit.scaleDown,
                    alignment: Alignment.centerLeft,
                    child: BoardStat(value,
                        style: theme.textTheme.titleLarge
                            ?.copyWith(fontWeight: FontWeight.w700)),
                  ),
                  FittedBox(
                    fit: BoxFit.scaleDown,
                    alignment: Alignment.centerLeft,
                    child: Text(label,
                        style: theme.textTheme.labelSmall
                            ?.copyWith(color: glass.textSecondary)),
                  ),
                ],
              ),
            );
        return Padding(
          padding: const EdgeInsets.only(top: 14),
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () => _tabs.animateTo(3),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                cell(o.rating!.conservative.toStringAsFixed(1), 'TRUESKILL'),
                if (o.rank != null)
                  cell('#${o.rank}', 'OF ${o.ratedTeams}'),
                if (pct != null)
                  cell('${((1 - pct) * 100).ceil().clamp(1, 100)}%', 'TOP'),
                if (delta != null)
                  cell(
                      '${delta >= 0 ? '+' : '−'}${delta.abs().toStringAsFixed(1)}',
                      'FORM'),
              ],
            ),
          ),
        );
      },
    );
  }

  /// The section tabs: the board's shared underline bar, pinned above the
  /// section on desktop and under the season picker on a phone.
  Widget _tabBar() => BoardTabBar(
        controller: _tabs,
        labels: [for (final (label, _) in _tabMeta) label],
      );

  static const _tabMeta = [
    ('Events', Icons.event_rounded),
    ('Skills', Icons.speed_rounded),
    ('Awards', Icons.military_tech_rounded),
    ('Outlook', Icons.insights_rounded),
    ('Notes', Icons.edit_note_rounded),
  ];

  /// The selected season in numbers (desktop sidebar): rating, board rank,
  /// percentile, form trend and what is next — the Outlook tab's headline.
  /// Two facts per line (a small caps label over its value) so the sidebar
  /// stays short enough that identity, glance and seasons share one screen.
  Widget _seasonGlance() {
    final theme = Theme.of(context);
    final glass = GlassPalette.of(context);
    return FutureBuilder<TeamOutlook>(
      future: _outlookFuture,
      builder: (context, snap) {
        final o = snap.data;
        if (o == null || o.rating == null) return const SizedBox.shrink();
        final pct = o.percentile;
        final delta = o.formDelta;
        final facts = <(String, String)>[
          ('TRUESKILL', o.rating!.conservative.toStringAsFixed(1)),
          if (o.rank != null) ('RANK', '#${o.rank} OF ${o.ratedTeams}'),
          if (pct != null)
            ('PERCENTILE', 'TOP ${((1 - pct) * 100).ceil().clamp(1, 100)}%'),
          ('QUAL MATCHES', '${o.played}'),
          if (delta != null)
            ('FORM',
                '${delta >= 0 ? '+' : '−'}${delta.abs().toStringAsFixed(1)}'),
          if (o.next?.projectedRank != null)
            ('PROJECTED NEXT',
                '#${o.next!.projectedRank} OF ${o.next!.fieldSize}'),
        ];
        return GlassContainer(
          onTap: () => _tabs.animateTo(3),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                  '${(_loadedSeason?.shortName ?? 'Season').toUpperCase()} '
                  'AT A GLANCE',
                  style: theme.textTheme.labelLarge?.copyWith(
                      letterSpacing: 1.8, color: glass.textSecondary)),
              const SizedBox(height: 12),
              LayoutBuilder(builder: (context, box) {
                final cell = (box.maxWidth - 12) / 2;
                return Wrap(
                  spacing: 12,
                  runSpacing: 12,
                  children: [
                    for (final (label, value) in facts)
                      SizedBox(
                        width: cell,
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(label,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: theme.textTheme.labelSmall?.copyWith(
                                    color: glass.textSecondary,
                                    letterSpacing: 1.2)),
                            const SizedBox(height: 2),
                            BoardStat(value,
                                style: theme.textTheme.titleSmall
                                    ?.copyWith(fontWeight: FontWeight.w700)),
                          ],
                        ),
                      ),
                  ],
                );
              }),
            ],
          ),
        );
      },
    );
  }

  /// Seasons as a wrapping grid of chips (desktop sidebar).
  Widget _seasonList(List<Season> seasons, Season? selected) {
    final theme = Theme.of(context);
    final glass = GlassPalette.of(context);
    if (seasons.isEmpty) return const SizedBox.shrink();
    return GlassContainer(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('SEASONS',
              style: theme.textTheme.labelLarge
                  ?.copyWith(letterSpacing: 1.8, color: glass.textSecondary)),
          const SizedBox(height: 10),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              for (final season in seasons)
                TapTarget(
                  onTap: () => setState(() {
                    _selected = season;
                    _loadSeason(season);
                  }),
                  semanticLabel: '${season.shortName} season',
                  selected: season.id == selected?.id,
                  child: GlassChip(
                    color: season.id == selected?.id
                        ? theme.colorScheme.primary
                        : null,
                    padding: const EdgeInsets.symmetric(
                        horizontal: 10, vertical: 6),
                    child: Text(
                      season.shortName.toUpperCase(),
                      style: theme.textTheme.labelSmall?.copyWith(
                        fontWeight: season.id == selected?.id
                            ? FontWeight.w800
                            : FontWeight.w600,
                        color: season.id == selected?.id
                            ? null
                            : glass.textSecondary,
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _seasonPicker(
    AsyncValue<List<Season>> seasonsAsync,
    List<Season> seasons,
    Season? selected,
  ) {
    final theme = Theme.of(context);
    final glass = GlassPalette.of(context);
    if (seasons.isEmpty) return const SizedBox(height: 8);

    return SizedBox(
      height: 60,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
        itemCount: seasons.length,
        separatorBuilder: (_, _) => const SizedBox(width: 8),
        itemBuilder: (context, i) {
          final season = seasons[i];
          final isSelected = season.id == selected?.id;
          return TapTarget(
            onTap: () => setState(() {
              _selected = season;
              _loadSeason(season);
            }),
            semanticLabel: '${season.shortName} season',
            selected: isSelected,
            child: DecoratedBox(
              decoration: ShapeDecoration(
                color: isSelected ? glass.fillStrong : glass.fill,
                shape: RoundedRectangleBorder(
                  borderRadius: VortexShapes.chip,
                  side: BorderSide(
                    color: isSelected
                        ? theme.colorScheme.primary.withValues(alpha: 0.7)
                        : glass.border,
                    width: isSelected ? 1 : 0.5,
                  ),
                ),
              ),
              child: Padding(
                padding:
                    const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      season.shortName.toUpperCase(),
                      style: theme.textTheme.labelSmall?.copyWith(
                        letterSpacing: 1.2,
                        color: isSelected
                            ? glass.textPrimary
                            : glass.textSecondary,
                      ),
                    ),
                    if (season.yearsLabel != null)
                      Text(
                        season.yearsLabel!,
                        style: theme.textTheme.labelSmall
                            ?.copyWith(color: glass.textSecondary),
                      ),
                  ],
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  /// Your scouts' notes on this team (your group's, or this device's).
  Widget _notesTab() {
    final team = _team!;
    return TabScroll(
      storageKey: 'team-notes',
      slivers: [
        SliverPadding(
          padding: EdgeInsets.fromLTRB(16, 12, 16, scrollEndPadding(context)),
          // A comfortable reading width on a wide window, left-aligned with
          // the tabs.
          sliver: SliverToBoxAdapter(
            child: Align(
              alignment: Alignment.topLeft,
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 820),
                child:
                    ScoutNotesPanel(teamId: team.id, teamNumber: team.number),
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _outlookTab() {
    return FutureBuilder<TeamOutlook>(
      future: _outlookFuture,
      builder: (context, snap) {
        if (snap.connectionState != ConnectionState.done) {
          return const SkeletonList(count: 3, cards: true);
        }
        if (snap.hasError) {
          return ErrorState(error: snap.error, onRetry: _retry);
        }
        final outlook = snap.data ?? const TeamOutlook();
        if (outlook.isEmpty) {
          return const EmptyState(
            icon: Icons.insights_rounded,
            message: 'No rating for this team in the selected season yet. '
                'The outlook fills in once it has played qualification '
                'matches.',
          );
        }
        final team = _team!;
        // The next event's forecast, as the event page would compute it.
        final next = outlook.next?.event;
        if (next != null) {
          _nextForecastFuture ??= loadTeamEventForecast(
            api: next.isToday
                ? ref.read(liveVexApiProvider)
                : ref.read(vexApiProvider),
            db: ref.read(supabaseServiceProvider),
            params: ref.read(engineParamsProvider),
            net: ref.read(learnedNetProvider),
            event: next,
            teamId: team.id,
          );
        }
        // The latest finished event on the form line: its OPR/DPR/CCWM.
        final last = outlook.form.reversed
            .map((p) => p.event)
            .where((e) => e.isPast)
            .firstOrNull;
        if (last != null) {
          _lastEventFuture ??=
              ref.read(teamEventAdvancedProvider((team.id, last.id)).future);
        }
        return TeamOutlookSection(
          outlook: outlook,
          seasonName: _loadedSeason?.shortName ?? 'Season',
          onOpenEvent: (e) => AppNav.openEvent(context, event: e),
          nextForecast: next == null ? null : _nextForecastFuture,
          lastEventStats: last == null ? null : _lastEventFuture,
          lastEvent: last,
        );
      },
    );
  }

  Widget _eventsTab() {
    final team = _team!;
    final byEvent = rankingsByEvent(
        ref.watch(teamRankingsProvider(team.id)).valueOrNull ??
            const <Ranking>[]);
    return FutureBuilder<List<VexEvent>>(
      future: _eventsFuture,
      builder: (context, snap) {
        if (snap.connectionState != ConnectionState.done) {
          return const TabState(
              fill: false, child: SkeletonList(count: 4, cards: true));
        }
        if (snap.hasError) {
          return TabState(
              child: ErrorState(error: snap.error, onRetry: _retry));
        }
        // Time order, split where it matters: what's still ahead (soonest
        // first), then results (most recent first).
        final events = (snap.data ?? const <VexEvent>[]).toList()
          ..sort(VexEvent.byTime);
        if (events.isEmpty) {
          return const TabState(
            child: EmptyState(
              icon: Icons.event_busy_rounded,
              message: 'No events for this team in the selected season.',
            ),
          );
        }
        final ahead = events.where((e) => e.timePhase != 2).toList();
        final played = events.where((e) => e.timePhase == 2).toList();
        Widget row(VexEvent e) {
          void open() => AppNav.openEvent(context, event: e);
          final r = byEvent[e.id];
          final card = CompetitionCard(
            event: e,
            heroTag: 'event-${e.id}',
            onTap: open,
          );
          if (r == null) return card;
          // The team's line at that event, under the event's own row.
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              card,
              GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: open,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(76, 0, 16, 10),
                  child: _EventResultLine(r),
                ),
              ),
            ],
          );
        }

        // Each group is one board of rows, in time order.
        // Headers only when there are two groups to tell apart; the one at
        // the top of the tab sits 16 px under the tabs, like the other tabs'
        // first board.
        final headed = ahead.isNotEmpty && played.isNotEmpty;
        List<Widget> group(String title, List<VexEvent> list,
                {bool first = false}) =>
            [
              if (headed)
                first ? _FirstHeader(title) : SectionHeader(title),
              GroupedColumn(children: [for (final e in list) row(e)]),
            ];
        final ranked = played.where((e) => byEvent[e.id] != null).length;
        final note = ranked > 0
            ? const _Note('Rank and record are the team\'s qualification '
                'standing at each event.')
            : null;
        return LayoutBuilder(builder: (context, box) {
          // Wide and both groups present: upcoming and completed sit side
          // by side instead of one long column with empty row middles.
          final twoUp =
              box.maxWidth >= 820 && ahead.isNotEmpty && played.isNotEmpty;
          return TabScroll(
            storageKey: 'team-events',
            slivers: [
              SliverPadding(
                padding: EdgeInsets.fromLTRB(
                    16, headed ? 0 : 12, 16, scrollEndPadding(context)),
                sliver: SliverList.list(
                  children: [
                    if (twoUp)
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Expanded(
                              child: Column(
                                  crossAxisAlignment:
                                      CrossAxisAlignment.stretch,
                                  children:
                                      group('Upcoming', ahead, first: true))),
                          const SizedBox(width: 16),
                          Expanded(
                              child: Column(
                                  crossAxisAlignment:
                                      CrossAxisAlignment.stretch,
                                  children:
                                      group('Completed', played, first: true))),
                        ],
                      )
                    else ...[
                      if (ahead.isNotEmpty)
                        ...group('Upcoming', ahead, first: true),
                      if (played.isNotEmpty) ...group('Completed', played),
                    ],
                    ?note,
                  ],
                ),
              ),
            ],
          );
        });
      },
    );
  }

  /// Skills-run and award rows only carry a lightweight event ref — the
  /// event screen hydrates itself from the id.
  void _openEvent(int eventId) {
    AppNav.openEvent(context, eventId: eventId);
  }

  Widget _skillsTab() {
    final theme = Theme.of(context);
    final glass = GlassPalette.of(context);
    return FutureBuilder<List<SkillRun>>(
      future: _skillsFuture,
      builder: (context, snap) {
        if (snap.connectionState != ConnectionState.done) {
          return const TabState(fill: false, child: SkeletonList(count: 7));
        }
        if (snap.hasError) {
          return TabState(
              child: ErrorState(error: snap.error, onRetry: _retry));
        }
        final runs = (snap.data ?? const <SkillRun>[]).toList()
          ..sort((a, b) => b.score.compareTo(a.score));
        if (runs.isEmpty) {
          return const TabState(
            child: EmptyState(
              icon: Icons.leaderboard_rounded,
              message: 'No skills runs for this team in the selected season.',
            ),
          );
        }
        final best = SeasonBestSkills.of(runs);
        Widget runCard(SkillRun run) =>
            GlassContainer(
              onTap: run.event.id != 0
                  ? () => _openEvent(run.event.id)
                  : null,
              padding:
                  const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
              bevel: 10,
              child: Row(
                children: [
                  SizedBox(
                    width: 52,
                    child: Text(
                      '${run.score}',
                      style: theme.textTheme.titleMedium
                          ?.copyWith(fontWeight: FontWeight.w700),
                    ),
                  ),
                  const SizedBox(width: 4),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          run.event.name.isEmpty ? '—' : run.event.name,
                          style: theme.textTheme.bodyMedium,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        Text(
                          'RANK #${run.rank} · ${run.attempts} '
                          'ATTEMPT${run.attempts == 1 ? '' : 'S'}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.labelMedium
                              ?.copyWith(color: glass.textSecondary),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  GlassChip(
                    child: Text(
                      run.typeLabel.toUpperCase(),
                      style: theme.textTheme.labelSmall,
                    ),
                  ),
                ],
              ),
            );
        return LayoutBuilder(builder: (context, box) {
          final pad =
              EdgeInsets.fromLTRB(16, 12, 16, scrollEndPadding(context));
          // Wide: two boards side by side, the best runs down the left.
          if (box.maxWidth >= 760 && runs.length > 1) {
            final half = (runs.length + 1) ~/ 2;
            return TabScroll(
              storageKey: 'team-skills',
              slivers: [
                SliverPadding(
                  padding: pad,
                  sliver: SliverList.list(
                    children: [
                      if (best != null) _seasonBest(best),
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Expanded(
                              child: GroupedColumn(children: [
                            for (final r in runs.sublist(0, half)) runCard(r),
                          ])),
                          const SizedBox(width: 16),
                          Expanded(
                              child: GroupedColumn(children: [
                            for (final r in runs.sublist(half)) runCard(r),
                          ])),
                        ],
                      ),
                    ],
                  ),
                ),
              ],
            );
          }
          return TabScroll(
            storageKey: 'team-skills',
            slivers: [
              SliverPadding(
                padding: pad,
                sliver: SliverList.builder(
                  itemCount: runs.length + 1,
                  itemBuilder: (context, i) {
                    if (i == 0) {
                      return best == null
                          ? const SizedBox.shrink()
                          : _seasonBest(best);
                    }
                    final j = i - 1;
                    return GroupedRow(
                      index: j,
                      count: runs.length,
                      child: runCard(runs[j]),
                    );
                  },
                ),
              ),
            ],
          );
        });
      },
    );
  }

  /// The season's best combined score: best driver + best programming at
  /// one event, and that event.
  Widget _seasonBest(SeasonBestSkills best) {
    final theme = Theme.of(context);
    final glass = GlassPalette.of(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: GlassContainer(
        emphasized: true,
        onTap: best.event.id != 0 ? () => _openEvent(best.event.id) : null,
        child: Row(
          children: [
            BoardStat('${best.combined}',
                style: theme.textTheme.headlineMedium
                    ?.copyWith(fontWeight: FontWeight.w800)),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('SEASON BEST COMBINED',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.labelSmall
                          ?.copyWith(color: glass.textSecondary)),
                  Text('DRIVER ${best.driver} + AUTON ${best.programming}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.labelLarge
                          ?.copyWith(color: glass.textPrimary)),
                  const SizedBox(height: 2),
                  Text(
                    best.event.name.isEmpty
                        ? 'at one event'
                        : 'at ${best.event.name}',
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodySmall
                        ?.copyWith(color: glass.textSecondary),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _awardsTab() {
    final theme = Theme.of(context);
    final glass = GlassPalette.of(context);
    return FutureBuilder<List<Award>>(
      future: _awardsFuture,
      builder: (context, snap) {
        if (snap.connectionState != ConnectionState.done) {
          return const TabState(fill: false, child: SkeletonList(count: 5));
        }
        if (snap.hasError) {
          return TabState(
              child: ErrorState(error: snap.error, onRetry: _retry));
        }
        final awards = snap.data ?? const <Award>[];
        if (awards.isEmpty) {
          return const TabState(
            child: EmptyState(
              icon: Icons.emoji_events_rounded,
              message: 'No awards for this team in the selected season.',
            ),
          );
        }
        Widget awardCard(Award a) {
          return GlassContainer(
            onTap:
                a.event.id != 0 ? () => _openEvent(a.event.id) : null,
            margin: const EdgeInsets.only(bottom: 8),
            padding:
                const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
            bevel: 10,
            child: Row(
              children: [
                const IconChip(icon: Icons.emoji_events_rounded),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(a.cleanTitle, style: theme.textTheme.titleSmall),
                      if (a.event.name.isNotEmpty)
                        Text(
                          a.event.name,
                          style: theme.textTheme.bodySmall
                              ?.copyWith(color: glass.textSecondary),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      if (a.qualifications.isNotEmpty) ...[
                        const SizedBox(height: 6),
                        Wrap(
                          spacing: 6,
                          runSpacing: 6,
                          children: [
                            for (final q in a.qualifications)
                              GlassChip(
                                padding: const EdgeInsets.symmetric(
                                    horizontal: 8, vertical: 3),
                                child: Text(
                                  'QUALIFIES: ${q.toUpperCase()}',
                                  style: theme.textTheme.labelSmall
                                      ?.copyWith(
                                    color: glass.textSecondary,
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ],
                    ],
                  ),
                ),
              ],
            ),
          );
        }
        return LayoutBuilder(builder: (context, box) {
          final pad =
              EdgeInsets.fromLTRB(16, 12, 16, scrollEndPadding(context));
          // Wide: two boards side by side, split down the middle.
          if (box.maxWidth >= 760 && awards.length > 1) {
            final half = (awards.length + 1) ~/ 2;
            return TabScroll(
              storageKey: 'team-awards',
              slivers: [
                SliverPadding(
                  padding: pad,
                  sliver: SliverToBoxAdapter(
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Expanded(
                            child: GroupedColumn(children: [
                          for (final a in awards.sublist(0, half)) awardCard(a),
                        ])),
                        const SizedBox(width: 16),
                        Expanded(
                            child: GroupedColumn(children: [
                          for (final a in awards.sublist(half)) awardCard(a),
                        ])),
                      ],
                    ),
                  ),
                ),
              ],
            );
          }
          return TabScroll(
            storageKey: 'team-awards',
            slivers: [
              SliverPadding(
                padding: pad,
                sliver: SliverList.builder(
                  itemCount: awards.length,
                  itemBuilder: grouped(
                      awards.length, (context, i) => awardCard(awards[i])),
                ),
              ),
            ],
          );
        });
      },
    );
  }
}

/// A tab's first heading: [SectionHeader]'s type, with the 16 px the other
/// tabs leave under the bar (SectionHeader's 28 closes a group before it).
class _FirstHeader extends StatelessWidget {
  final String title;
  const _FirstHeader(this.title);

  @override
  Widget build(BuildContext context) {
    final style = Theme.of(context).textTheme.labelLarge?.copyWith(
          letterSpacing: 1.8,
          color: GlassPalette.of(context).textSecondary,
        );
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 16, 4, 10),
      child: Text(title.toUpperCase(), style: style),
    );
  }
}

/// "RANKED #4 · 8-2-0 · 16 WP · HIGH 112" — the team's qualification line at
/// one event, in the board's condensed voice.
class _EventResultLine extends StatelessWidget {
  final Ranking ranking;
  const _EventResultLine(this.ranking);

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final glass = GlassPalette.of(context);
    final style =
        theme.textTheme.labelMedium?.copyWith(color: glass.textSecondary);
    final r = ranking;
    final rest = [
      r.record,
      '${r.wp} WP',
      if (r.highScore != null) 'HIGH ${r.highScore}',
      if (r.averagePoints != null) 'AVG ${r.averagePoints!.toStringAsFixed(1)}',
    ].join(' · ');
    return Text.rich(
      TextSpan(children: [
        const TextSpan(text: 'RANKED '),
        TextSpan(
            text: r.rank > 0 ? '#${r.rank}' : '—',
            style: TextStyle(
                color: glass.textPrimary, fontWeight: FontWeight.w800)),
        TextSpan(text: ' · $rest'),
      ]),
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: style,
    );
  }
}

class _Note extends StatelessWidget {
  final String text;
  const _Note(this.text);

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
