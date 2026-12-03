import 'package:flutter/material.dart';
import 'package:flutter_animate/flutter_animate.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../models/award.dart';
import '../../models/event.dart';
import '../../models/season.dart';
import '../../models/skill.dart';
import '../../models/team.dart';
import '../../providers/app_providers.dart';
import '../../providers/data_providers.dart';
import '../../providers/favorites_provider.dart';
import '../../services/team_outlook_service.dart';
import '../layout/breakpoints.dart';
import '../navigation/app_nav.dart';
import '../navigation/app_routes.dart';
import '../theme/colors.dart';
import '../widgets/app_title.dart';
import '../widgets/common.dart';
import '../widgets/competition_card.dart';
import '../widgets/dot_mesh_background.dart';
import '../widgets/glass_container.dart';
import '../widgets/skeletons.dart';
import '../widgets/team_outlook_section.dart';
import 'auth_screen.dart';

/// Detail page for any team: identity card, a season selector, and
/// everything the API has on that team for the chosen season — events,
/// skills runs, and awards.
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
  late final TabController _tabs = TabController(length: 4, vsync: this);

  Team? _team;
  String? _loadError;
  Season? _selected;
  int? _loadedSeasonId;
  Future<List<VexEvent>>? _eventsFuture;
  Future<List<SkillRun>>? _skillsFuture;
  Future<List<Award>>? _awardsFuture;
  Future<TeamOutlook>? _outlookFuture;

  @override
  void initState() {
    super.initState();
    _team = widget.team;
    if (_team == null) _hydrate();
  }

  Future<void> _hydrate() async {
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
      if (mounted) setState(() => _loadError = '$e');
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
    final theme = Theme.of(context);
    final glass = GlassPalette.of(context);
    final team = _team;
    if (team == null) {
      // Hydrating from an id/number: keep the page furniture up while the
      // one team fetch lands (or fails).
      return DotMeshBackground(
        child: Scaffold(
          appBar: AppBar(
            leading: DetailPaneScope.closeButton(context),
            title: Text(widget.teamNumber ?? 'Team'),
          ),
          body: _loadError != null
              ? EmptyState(
                  icon: Icons.wifi_off_rounded,
                  message: 'Couldn\'t load this team.\n$_loadError',
                )
              : const SkeletonList(count: 4, cards: true),
        ),
      );
    }
    final seasonsAsync = ref.watch(teamSeasonsProvider(team.id));
    final seasons = seasonsAsync.value ?? const <Season>[];

    final selected =
        _selected ?? (seasons.isEmpty ? null : _defaultSeason(seasons));
    if (selected != null) _loadSeason(selected);

    return AppTitle(
      title: AppPaths.titled(team.teamName == null || team.teamName!.isEmpty
          ? team.number
          : '${team.number} ${team.teamName}'),
      child: DotMeshBackground(
      child: Scaffold(
        appBar: AppBar(
          leading: DetailPaneScope.closeButton(context),
          title: Text(team.number, maxLines: 1, overflow: TextOverflow.ellipsis),
          actions: [
            Builder(builder: (context) {
              final saved = ref
                  .watch(favoritesProvider.select(
                      (s) => s.contains('team', team.id)));
              return IconButton(
                icon: Icon(saved
                    ? Icons.bookmark_rounded
                    : Icons.bookmark_outline_rounded),
                tooltip: saved ? 'Remove from saved' : 'Save team',
                onPressed: () async {
                  final ok = await ref
                      .read(favoritesProvider.notifier)
                      .toggleTeam(team);
                  if (!ok && context.mounted) {
                    promptSignIn(context, 'saving');
                  }
                },
              );
            }),
          ],
        ),
        body: SafeArea(
          bottom: false,
          child: webSelectable(LayoutBuilder(builder: (context, box) {
            final header = Hero(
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
                          IconChip(
                            icon: Icons.precision_manufacturing_rounded,
                            color: theme.colorScheme.primary,
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Text(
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
                              child: Text(team.grade!,
                                  style: theme.textTheme.labelSmall),
                            ),
                          if (team.robotName != null &&
                              team.robotName!.isNotEmpty)
                            GlassChip(
                              child: ConstrainedBox(
                                constraints:
                                    const BoxConstraints(maxWidth: 240),
                                child: Text(
                                  'Robot: ${team.robotName!}',
                                  style: theme.textTheme.labelSmall,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                            ),
                        ],
                      ),
                    ],
                  ),
                    ),
                  ),
                );
            final view = selected == null
                    ? (seasonsAsync.isLoading
                        ? const SkeletonList(count: 5, cards: true)
                        : const EmptyState(
                            icon: Icons.wifi_off_rounded,
                            message:
                                'Couldn\'t load the season list. Check your '
                                'connection and try again.',
                          ))
                    : TabBarView(
                        controller: _tabs,
                        children: [
                          _eventsTab(),
                          _skillsTab(),
                          _awardsTab(),
                          _outlookTab(),
                        ],
                      );
            // Desktop (a wide page or pane): identity, seasons and sections
            // in a sidebar, the section itself beside it.
            if (box.maxWidth >= 980) {
              return Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SizedBox(
                    width: 340,
                    child: ListView(
                      padding: EdgeInsets.fromLTRB(16, 4, 0, scrollEndPadding(context)),
                      children: [
                        header,
                        const SizedBox(height: 12),
                        _seasonGlance(),
                        const SizedBox(height: 12),
                        _seasonList(seasons, selected),
                        const SizedBox(height: 12),
                        _sideTabs(),
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(child: view),
                ],
              );
            }
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  child: header,
                ),
                _seasonPicker(seasonsAsync, seasons, selected),
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
                  child: GlassContainer(
                  padding: const EdgeInsets.all(4),
                  bevel: 12,
                  child: TabBar(
                    controller: _tabs,
                    dividerHeight: 0,
                    // Same as the event page: labels keep their full width
                    // and scroll on a phone instead of clipping ("AWARD").
                    isScrollable: true,
                    tabAlignment: TabAlignment.start,
                    indicator: ShapeDecoration(
                      color:
                          theme.colorScheme.primary.withValues(alpha: 0.16),
                      shape: const RoundedRectangleBorder(
                          borderRadius: VortexShapes.chip),
                    ),
                    indicatorSize: TabBarIndicatorSize.tab,
                    labelColor: theme.colorScheme.primary,
                    unselectedLabelColor: glass.textSecondary,
                    labelStyle: theme.textTheme.labelLarge
                        ?.copyWith(fontWeight: FontWeight.w600),
                    tabs: const [
                      Tab(text: 'Events', height: 38),
                      Tab(text: 'Skills', height: 38),
                      Tab(text: 'Awards', height: 38),
                      Tab(text: 'Outlook', height: 38),
                    ],
                  ),
                ),
                ),
                Expanded(child: view),
              ],
            );
          })),
        ),
      ),
      ),
    );
  }

  static const _tabMeta = [
    ('Events', Icons.event_rounded),
    ('Skills', Icons.speed_rounded),
    ('Awards', Icons.military_tech_rounded),
    ('Outlook', Icons.insights_rounded),
  ];

  /// The section list as a vertical sidebar menu (desktop).
  Widget _sideTabs() {
    final theme = Theme.of(context);
    final glass = GlassPalette.of(context);
    return GlassContainer(
      padding: const EdgeInsets.all(6),
      child: AnimatedBuilder(
        animation: _tabs,
        builder: (context, _) => Column(
          children: [
            for (final (i, (label, icon)) in _tabMeta.indexed)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 1),
                child: Material(
                  color: _tabs.index == i
                      ? theme.colorScheme.primary.withValues(alpha: 0.16)
                      : Colors.transparent,
                  shape: const RoundedRectangleBorder(
                      borderRadius: VortexShapes.chip),
                  child: InkWell(
                    customBorder: const RoundedRectangleBorder(
                        borderRadius: VortexShapes.chip),
                    onTap: () => _tabs.animateTo(i),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 12, vertical: 11),
                      child: Row(
                        children: [
                          Icon(icon,
                              size: 19,
                              color: _tabs.index == i
                                  ? theme.colorScheme.primary
                                  : glass.textSecondary),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Text(label,
                                style: theme.textTheme.bodyMedium?.copyWith(
                                  fontWeight: _tabs.index == i
                                      ? FontWeight.w700
                                      : FontWeight.w500,
                                  color: _tabs.index == i
                                      ? VortexColors.onTint(
                                          context, theme.colorScheme.primary)
                                      : null,
                                )),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  /// The selected season in numbers (desktop sidebar): rating, board rank,
  /// percentile, form trend and what is next — the Outlook tab's headline.
  Widget _seasonGlance() {
    final theme = Theme.of(context);
    final glass = GlassPalette.of(context);
    return FutureBuilder<TeamOutlook>(
      future: _outlookFuture,
      builder: (context, snap) {
        final o = snap.data;
        if (o == null || o.rating == null) return const SizedBox.shrink();
        Widget row(IconData icon, String label, String value) => Padding(
              padding: const EdgeInsets.symmetric(vertical: 5),
              child: Row(
                children: [
                  Icon(icon, size: 17, color: glass.textSecondary),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(label,
                        style: theme.textTheme.bodySmall
                            ?.copyWith(color: glass.textSecondary)),
                  ),
                  Text(value,
                      style: theme.textTheme.bodyMedium
                          ?.copyWith(fontWeight: FontWeight.w700)),
                ],
              ),
            );
        final pct = o.percentile;
        final delta = o.formDelta;
        return GlassContainer(
          onTap: () => _tabs.animateTo(3),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('${_loadedSeason?.shortName ?? 'Season'} at a glance',
                  style: theme.textTheme.titleSmall
                      ?.copyWith(fontWeight: FontWeight.w800)),
              const SizedBox(height: 6),
              row(Icons.insights_rounded, 'TrueSkill',
                  o.rating!.conservative.toStringAsFixed(1)),
              if (o.rank != null)
                row(Icons.leaderboard_rounded, 'Rank',
                    '#${o.rank} of ${o.ratedTeams}'),
              if (pct != null)
                row(Icons.percent_rounded, 'Percentile',
                    'top ${((1 - pct) * 100).ceil().clamp(1, 100)}%'),
              row(Icons.sports_esports_rounded, 'Qual matches', '${o.played}'),
              if (delta != null)
                row(
                    delta >= 0
                        ? Icons.trending_up_rounded
                        : Icons.trending_down_rounded,
                    'Form this season',
                    '${delta >= 0 ? '+' : '−'}${delta.abs().toStringAsFixed(1)}'),
              if (o.next?.projectedRank != null)
                row(Icons.flag_rounded, 'Projected next',
                    '#${o.next!.projectedRank} of ${o.next!.fieldSize}'),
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
          Text('Seasons',
              style: theme.textTheme.titleSmall
                  ?.copyWith(fontWeight: FontWeight.w800)),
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
                  child: GlassChip(
                    color: season.id == selected?.id
                        ? theme.colorScheme.primary
                        : null,
                    padding: const EdgeInsets.symmetric(
                        horizontal: 10, vertical: 6),
                    child: Text(
                      season.shortName,
                      style: theme.textTheme.labelSmall?.copyWith(
                        fontWeight: season.id == selected?.id
                            ? FontWeight.w800
                            : FontWeight.w500,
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
      height: 52,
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
                    const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      season.shortName,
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
                        style: theme.textTheme.bodySmall?.copyWith(
                          fontSize: 10,
                          color: glass.textSecondary,
                        ),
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
        return TeamOutlookSection(
          outlook: outlook,
          seasonName: _loadedSeason?.shortName ?? 'Season',
          onOpenEvent: (e) => AppNav.openEvent(context, event: e),
        );
      },
    );
  }

  Widget _eventsTab() {
    return FutureBuilder<List<VexEvent>>(
      future: _eventsFuture,
      builder: (context, snap) {
        if (snap.connectionState != ConnectionState.done) {
          return const SkeletonList(count: 4, cards: true);
        }
        if (snap.hasError) {
          return ErrorState(error: snap.error, onRetry: _retry);
        }
        // Time order, split where it matters: what's still ahead (soonest
        // first), then results (most recent first).
        final events = (snap.data ?? const <VexEvent>[]).toList()
          ..sort(VexEvent.byTime);
        if (events.isEmpty) {
          return const EmptyState(
            icon: Icons.event_busy_rounded,
            message: 'No events for this team in the selected season.',
          );
        }
        final ahead = events.where((e) => e.timePhase != 2).toList();
        final played = events.where((e) => e.timePhase == 2).toList();
        Widget card(VexEvent e) => CompetitionCard(
              event: e,
              heroTag: 'event-${e.id}',
              onTap: () => AppNav.openEvent(context, event: e),
            );
        // Each group is one board of rows, in time order.
        return LayoutBuilder(builder: (context, constraints) {
          List<Widget> group(String title, List<VexEvent> list) => [
                // Headers only when there are two groups to tell apart.
                if (ahead.isNotEmpty && played.isNotEmpty) SectionHeader(title),
                GroupedColumn(children: [for (final e in list) card(e)]),
              ];
          return ListView(
            padding: EdgeInsets.fromLTRB(16, 12, 16, scrollEndPadding(context)),
            children: [
              if (ahead.isNotEmpty) ...group('Upcoming', ahead),
              if (played.isNotEmpty) ...group('Completed', played),
            ],
          );
        }).animate().fadeIn(duration: 200.ms);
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
          return const SkeletonList(count: 7);
        }
        if (snap.hasError) {
          return ErrorState(error: snap.error, onRetry: _retry);
        }
        final runs = (snap.data ?? const <SkillRun>[]).toList()
          ..sort((a, b) => b.score.compareTo(a.score));
        if (runs.isEmpty) {
          return const EmptyState(
            icon: Icons.leaderboard_rounded,
            message: 'No skills runs for this team in the selected season.',
          );
        }
        final list = ListView.builder(
          padding: EdgeInsets.fromLTRB(16, 12, 16, scrollEndPadding(context)),
          itemCount: runs.length,
          itemBuilder: grouped(runs.length, (context, i) {
            final run = runs[i];
            return GlassContainer(
              onTap: run.event.id != 0
                  ? () => _openEvent(run.event.id)
                  : null,
              margin: const EdgeInsets.only(bottom: 8),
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
                          '${run.typeLabel} · rank ${run.rank} · '
                          '${run.attempts} attempt${run.attempts == 1 ? '' : 's'}',
                          style: theme.textTheme.bodySmall
                              ?.copyWith(color: glass.textSecondary),
                        ),
                      ],
                    ),
                  ),
                  GlassChip(
                    child: Text(
                      run.typeLabel.toUpperCase(),
                      style: theme.textTheme.labelSmall
                          ?.copyWith(fontSize: 9, letterSpacing: 1),
                    ),
                  ),
                ],
              ),
            );
          }),
        );
        return list.animate().fadeIn(duration: 200.ms);
      },
    );
  }

  Widget _awardsTab() {
    final theme = Theme.of(context);
    final glass = GlassPalette.of(context);
    return FutureBuilder<List<Award>>(
      future: _awardsFuture,
      builder: (context, snap) {
        if (snap.connectionState != ConnectionState.done) {
          return const SkeletonList(count: 5);
        }
        if (snap.hasError) {
          return ErrorState(error: snap.error, onRetry: _retry);
        }
        final awards = snap.data ?? const <Award>[];
        if (awards.isEmpty) {
          return const EmptyState(
            icon: Icons.emoji_events_rounded,
            message: 'No awards for this team in the selected season.',
          );
        }
        return ListView.builder(
          padding: EdgeInsets.fromLTRB(16, 12, 16, scrollEndPadding(context)),
          itemCount: awards.length,
          itemBuilder: grouped(awards.length, (context, i) {
            final a = awards[i];
            return GlassContainer(
              onTap:
                  a.event.id != 0 ? () => _openEvent(a.event.id) : null,
              margin: const EdgeInsets.only(bottom: 8),
              padding:
                  const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
              bevel: 10,
              child: Row(
                children: [
                  IconChip(
                    icon: Icons.emoji_events_rounded,
                    color: VortexColors.warmOrange,
                  ),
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
                                    'Qualifies: $q',
                                    style: theme.textTheme.labelSmall
                                        ?.copyWith(
                                      fontSize: 9,
                                      letterSpacing: 0.6,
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
          }),
        );
      },
    );
  }
}
