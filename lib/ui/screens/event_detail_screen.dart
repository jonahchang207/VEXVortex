import 'dart:async';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter_animate/flutter_animate.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../models/award.dart';
import '../../models/event.dart';
import '../../models/id_info.dart';
import '../../models/match.dart';
import '../../models/ranking.dart';
import '../../models/skill.dart';
import '../../models/team.dart';
import '../../providers/app_providers.dart';
import '../../providers/data_providers.dart';
import '../../providers/auth_provider.dart';
import '../../providers/favorites_provider.dart';
import '../../providers/leaderboard_providers.dart';
import '../../providers/tournament_provider.dart';
import '../../services/forecast_service.dart';
import '../../services/prediction_service.dart';
import '../../utils/trueskill.dart';
import '../../services/supabase_service.dart';
import '../../services/vex_api_service.dart';
import '../layout/breakpoints.dart';
import '../navigation/app_nav.dart';
import '../navigation/app_routes.dart';
import '../theme/colors.dart';
import '../widgets/app_title.dart';
import '../widgets/board_motion.dart';
import '../widgets/common.dart';
import '../widgets/dot_mesh_background.dart';
import '../widgets/forecast_section.dart';
import '../widgets/glass_container.dart';
import '../widgets/leaderboard_tile.dart';
import '../widgets/match_tile.dart';
import '../widgets/skeletons.dart';
import 'auth_screen.dart';

/// Detail page for any event: info, teams, skills, awards — plus the
/// tournament-mode entry point when the event is live today.
///
/// Pass a full [event] when you have one (home, search, team events tab), or
/// just an [eventId] (skills-run rows, award rows — the API only puts a
/// lightweight reference there) and the screen hydrates itself.
class EventDetailScreen extends ConsumerStatefulWidget {
  final VexEvent? event;
  final int? eventId;

  /// Which tab opens first: `matches`, `rankings`, `teams`, `skills`,
  /// `awards` or `forecast` (the router passes `?tab=` through, so a link can
  /// land straight on the forecast).
  final String? initialTab;

  const EventDetailScreen(
      {super.key, this.event, this.eventId, this.initialTab})
      : assert(event != null || eventId != null,
            'Provide an event or an eventId');

  @override
  ConsumerState<EventDetailScreen> createState() => _EventDetailScreenState();
}

class _EventDetailScreenState extends ConsumerState<EventDetailScreen>
    with SingleTickerProviderStateMixin {
  static const _tabKeys = [
    'matches',
    'rankings',
    'teams',
    'skills',
    'awards',
    'forecast',
  ];
  late final TabController _tabs = TabController(
    length: 6,
    vsync: this,
    initialIndex: _openingTab(widget.event),
  );

  /// The tab a visit lands on: the link's `?tab=` when it names one, else
  /// Forecast for an event that hasn't finished (upcoming or live — what will
  /// happen is the question), else Matches (results are the question).
  int _openingTab(VexEvent? event) {
    final asked = _tabKeys.indexOf((widget.initialTab ?? '').toLowerCase());
    if (asked >= 0) return asked;
    if (event != null && !event.isPast) return _tabKeys.indexOf('forecast');
    return 0;
  }

  VexEvent? _event;
  String? _loadError;
  late Future<List<Team>> _teamsFuture;
  late Future<List<SkillRun>> _skillsFuture;
  late Future<List<Award>> _awardsFuture;

  /// Selected division for the Matches/Rankings tabs (Worlds has many).
  Division? _division;
  final _matchesByDivision = <int, Future<List<VexMatch>>>{};
  final _rankingsByDivision = <int, Future<List<Ranking>>>{};

  List<Division> get _divisions {
    final list = [..._event!.divisions]
      ..sort((a, b) => (a.order ?? 99).compareTo(b.order ?? 99));
    return list;
  }

  /// Feeds everything this screen fetches into the shared Supabase corpus.
  ///
  /// Until this existed, `event_matches` was only ever written by live
  /// Tournament Mode — so the table sat empty, and with it the on-device
  /// TrueSkill board, the self-tuner and the net all had nothing to learn
  /// from. Browsing an event is by far the commonest way the team touches
  /// match data; it should count. Fire-and-forget: a cache write must never
  /// delay or fail the screen.
  Future<T> _feedCorpus<T>(Future<T> fetch, Future<void> Function(T) write) {
    fetch.then(write).ignore();
    return fetch;
  }

  @override
  void initState() {
    super.initState();
    _event = widget.event;
    if (_event != null) {
      _initFutures();
    } else {
      _hydrate();
    }
  }

  /// Where this page reads from. An event running today is live data and
  /// must come straight from the VEX API; anything else may come from the
  /// web build's mirror-first source (identical providers on mobile).
  VexApiService get _api {
    final e = _event;
    final live = e != null && (e.isToday || e.ongoing == true);
    return live ? ref.read(liveVexApiProvider) : ref.read(vexApiProvider);
  }

  Future<void> _hydrate() async {
    try {
      final event = await ref.read(vexApiProvider).getEvent(widget.eventId!);
      if (!mounted) return;
      setState(() {
        _event = event;
        _initFutures();
        // Hydrated from an id: pick the opening tab now that the dates are
        // known, unless the visitor already chose one while it loaded.
        if (_tabs.index == 0) _tabs.index = _openingTab(event);
      });
    } catch (e) {
      if (mounted) setState(() => _loadError = '$e');
    }
  }

  void _initFutures() {
    final api = _api;
    final supabase = ref.read(supabaseServiceProvider);
    final id = _event!.id;
    _teamsFuture = api.getEventTeams(id);
    _skillsFuture = api.getEventSkills(id);
    _awardsFuture = api.getEventAwards(id);
    _feedTeamsThenSkills(supabase).ignore();
    _division = _divisions.isNotEmpty ? _divisions.first : null;
  }

  /// Teams into the cache first, then skills — never concurrently.
  ///
  /// `team_skills.team_id` references `teams(id)`, and PostgREST sends an
  /// upsert as a single statement, so one skills row naming a team this
  /// database hasn't seen rejects every row in the batch. Firing both writes
  /// at once therefore lost the skills half almost every time.
  /// `docs/SUPABASE_FIX_CACHE_FKS.sql` removes the constraint outright;
  /// ordering the writes is what makes this work in the meantime.
  Future<void> _feedTeamsThenSkills(SupabaseService supabase) async {
    try {
      await supabase.upsertTeams(await _teamsFuture);
      await supabase.upsertSkills(await _skillsFuture);
    } catch (_) {
      // A cache write must never surface on the screen; upsert* already logs.
    }
  }

  /// Re-run every load after a failure, keeping the selected division.
  void _retry() {
    final keep = _division;
    setState(() {
      _matchesByDivision.clear();
      _rankingsByDivision.clear();
      _rankBundles.clear();
      _initFutures();
      if (keep != null && _divisions.any((d) => d.id == keep.id)) {
        _division = keep;
      }
    });
  }

  Future<List<VexMatch>> _matchesFor(int divisionId) =>
      _matchesByDivision.putIfAbsent(
        divisionId,
        () => _feedCorpus(
          _api.getDivisionMatches(_event!.id, divisionId),
          ref.read(supabaseServiceProvider).upsertMatches,
        ).then((m) => [...m]..sort(VexMatch.chronological)),
      );

  Future<List<Ranking>> _rankingsFor(int divisionId) =>
      _rankingsByDivision.putIfAbsent(
        divisionId,
        () => _api.getDivisionRankings(_event!.id, divisionId),
      );

  // Prediction bundle: rankings + matches + skills fetched together so the
  // on-device engine can use every stat (TrueSkill, avg points, AP, SP,
  // strength of schedule). Memoized per division — tab switches never
  // refetch.
  final _rankBundles =
      <int, Future<(List<Ranking>, List<VexMatch>, List<SkillRun>)>>{};

  Future<(List<Ranking>, List<VexMatch>, List<SkillRun>)> _rankBundleFor(
          int d) =>
      _rankBundles.putIfAbsent(
        d,
        () async =>
            (await _rankingsFor(d), await _matchesFor(d), await _skillsFuture),
      );

  /// Season form for this event's teams from the server; empty until it
  /// arrives (predictions are event-only meanwhile, then sharpen).
  (Map<int, TrueSkillRating>, Map<int, int>) get _priors {
    final id = _event?.id;
    if (id == null) return (const <int, TrueSkillRating>{}, const <int, int>{});
    return ref.watch(eventPriorsProvider(id)).value ??
        (const <int, TrueSkillRating>{}, const <int, int>{});
  }

  Timer? _forecastTimer;

  /// Forecast before any schedule exists: the registered field ranked by
  /// season form (server `season_form`), computed once per page visit.
  Future<(EventForecast, Map<int, String>)>? _preScheduleFuture;

  Future<(EventForecast, Map<int, String>)> _preScheduleForecast() =>
      _preScheduleFuture ??= () async {
        final event = _event!;
        final teams = (await _teamsFuture)
            .where((t) => t.registered != false && t.id > 0)
            .toList();
        final (form, played) = await ref
            .read(supabaseServiceProvider)
            .getSeasonForm(event.season.id, teams.map((t) => t.id));
        final params = ref.read(engineParamsProvider);
        final engine = PredictionEngine.build(
            matches: const [],
            skills: const [],
            rankings: const [],
            priorRatings: form,
            priorPlayed: played,
            params: params,
            net: ref.read(learnedNetProvider));
        final forecast = EventForecast.buildPreSchedule(
          engine: engine,
          teams: [for (final t in teams) (t.id, t.number)],
          eventId: event.id,
          beta: params.beta,
        );
        return (
          forecast,
          {
            for (final t in teams)
              if (t.teamName != null && t.teamName!.isNotEmpty)
                t.id: t.teamName!,
          },
        );
      }();

  Widget _preScheduleTab({required bool multiDivision}) {
    return FutureBuilder<(EventForecast, Map<int, String>)>(
      future: _preScheduleForecast(),
      builder: (context, snap) {
        if (snap.connectionState != ConnectionState.done) {
          return const SkeletonList(count: 6);
        }
        if (snap.hasError) {
          return ErrorState(
              error: snap.error,
              onRetry: () => setState(() => _preScheduleFuture = null));
        }
        final (forecast, names) = snap.data!;
        if (forecast.standings.isEmpty) {
          return const EmptyState(
            icon: Icons.auto_graph_rounded,
            message: 'No schedule yet, and too few registered teams to '
                'forecast. Check back once teams register.',
          );
        }
        if (!forecast.informative) {
          return EmptyState(
            icon: Icons.auto_graph_rounded,
            message: 'No schedule yet, and only ${forecast.ratedTeams} of '
                '${forecast.standings.length} registered teams have played '
                'this season — too few to rank the field. The forecast '
                'appears once more of them have results, or when the '
                'schedule is published.',
          );
        }
        return ForecastSection(
          forecast: forecast,
          names: names,
          multiDivisionField: multiDivision,
          onRefresh: () => setState(() => _preScheduleFuture = null),
          onOpenTeam: (id) => _openTeam(teamId: id),
        );
      },
    );
  }

  /// Drop the memoised loads for one division so the next build refetches
  /// matches + rankings. Skills are event-wide and change slowly; they stay.
  void _refreshDivision(int divisionId) {
    setState(() {
      _matchesByDivision.remove(divisionId);
      _rankingsByDivision.remove(divisionId);
      _rankBundles.remove(divisionId);
    });
  }

  /// A live event's Forecast refreshes itself once a minute while it is on
  /// screen (the server does the same, so numbers agree across devices).
  void _armForecastTimer() {
    _forecastTimer ??= Timer.periodic(const Duration(seconds: 60), (_) {
      final e = _event, d = _division;
      if (!mounted || e == null || d == null) return;
      final live = e.isToday || e.ongoing == true;
      if (live && _tabs.index == 5) _refreshDivision(d.id);
    });
  }

  @override
  void dispose() {
    _forecastTimer?.cancel();
    _tabs.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final event = _event;
    if (event == null) {
      // Hydrating from a bare id: keep the page furniture up while the one
      // event fetch lands (or fails).
      return DotMeshBackground(
        child: Scaffold(
          appBar: AppBar(
            leading: DetailPaneScope.closeButton(context),
            title: const Text('Event'),
          ),
          body: _loadError != null
              ? EmptyState(
                  icon: Icons.wifi_off_rounded,
                  message: 'Couldn\'t load this event.\n$_loadError',
                )
              : const SkeletonList(count: 4, cards: true),
        ),
      );
    }

    return AppTitle(
      title: AppPaths.titled(event.name),
      child: DotMeshBackground(
      child: Scaffold(
        appBar: AppBar(
          leading: DetailPaneScope.closeButton(context),
          title: Text(event.name, maxLines: 1, overflow: TextOverflow.ellipsis),
          actions: [
            Builder(builder: (context) {
              final saved = ref.watch(favoritesProvider
                  .select((s) => s.contains('event', event.id)));
              return IconButton(
                icon: Icon(saved
                    ? Icons.bookmark_rounded
                    : Icons.bookmark_outline_rounded),
                tooltip: saved ? 'Remove from saved' : 'Save event',
                onPressed: () async {
                  final ok = await ref
                      .read(favoritesProvider.notifier)
                      .toggleEvent(event);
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
            // Desktop (a wide page or pane): info, at-a-glance stats and the
            // section list in a sidebar, the section itself beside it.
            if (box.maxWidth >= 980) {
              return Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SizedBox(
                    width: 340,
                    child: ListView(
                      padding: EdgeInsets.fromLTRB(16, 4, 0, scrollEndPadding(context)),
                      children: [
                        _header(event),
                        const SizedBox(height: 12),
                        _glance(event),
                        const SizedBox(height: 12),
                        _sideTabs(),
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(child: _tabView()),
                ],
              );
            }
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  child: _header(event),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
                  child: _tabBar(),
                ),
                Expanded(child: _tabView()),
              ],
            );
          })),
        ),
      ),
      ),
    );
  }

  // Hero pair: search/home cards morph into this header.
  Widget _header(VexEvent event) {
    final theme = Theme.of(context);
    final glass = GlassPalette.of(context);
    return Hero(
                  tag: 'event-${event.id}',
                  child: Material(
                    type: MaterialType.transparency,
                    child: GlassContainer(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          IconChip(
                            icon: Icons.event_rounded,
                            color: theme.colorScheme.primary,
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Text(event.dateLabel,
                                style: theme.textTheme.titleMedium),
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      Row(
                        children: [
                          IconChip(
                            icon: Icons.location_on_rounded,
                            color: VortexColors.brandSecondary,
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Text(
                              event.location.display,
                              style: theme.textTheme.bodyMedium
                                  ?.copyWith(color: glass.textSecondary),
                            ),
                          ),
                        ],
                      ),
                      if (event.sku.isNotEmpty) ...[
                        const SizedBox(height: 4),
                        Text(
                          event.sku,
                          style: theme.textTheme.bodySmall
                              ?.copyWith(color: glass.textSecondary),
                        ),
                      ],
                      if (event.isToday) ...[
                        const SizedBox(height: 12),
                        SizedBox(
                          width: double.infinity,
                          child: OutlinedButton.icon(
                            onPressed: () async {
                              // The web watches live without an account
                              // (see TournamentGate).
                              if (!kIsWeb && !ref.read(signedInProvider)) {
                                promptSignIn(context, 'Tournament Mode');
                                return;
                              }
                              final ok = await ref
                                  .read(tournamentControllerProvider)
                                  .start(event);
                              if (!mounted) return;
                              if (!ok) {
                                ScaffoldMessenger.of(context).showSnackBar(
                                  const SnackBar(
                                    content: Text(
                                        'Set your team number in Settings first.'),
                                  ),
                                );
                                return;
                              }
                              AppNav.openTournament(context, event,
                                  replace: true);
                            },
                            style: OutlinedButton.styleFrom(
                              padding:
                                  const EdgeInsets.symmetric(vertical: 14),
                            ),
                            icon: const Icon(Icons.bolt_rounded),
                            label: const Text('ENTER TOURNAMENT MODE'),
                          ),
                        ),
                      ],
                    ],
                  ),
                    ),
                  ),
                );
  }

  Widget _tabBar() {
    final theme = Theme.of(context);
    final glass = GlassPalette.of(context);
    return GlassContainer(
                  padding: const EdgeInsets.all(4),
                  bevel: 12,
                  child: TabBar(
                    controller: _tabs,
                    dividerHeight: 0,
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
                      Tab(text: 'Matches', height: 38),
                      Tab(text: 'Rankings', height: 38),
                      Tab(text: 'Teams', height: 38),
                      Tab(text: 'Skills', height: 38),
                      Tab(text: 'Awards', height: 38),
                      Tab(text: 'Forecast', height: 38),
                    ],
                  ),
                );
  }

  Widget _tabView() => TabBarView(
                  controller: _tabs,
                  children: [
                    _matchesTab(),
                    _rankingsTab(),
                    _teamsTab(),
                    _skillsTab(),
                    _awardsTab(),
                    _forecastTab(),
                  ],
                );

  static const _tabMeta = [
    ('Matches', Icons.sports_esports_rounded),
    ('Rankings', Icons.format_list_numbered_rounded),
    ('Teams', Icons.groups_rounded),
    ('Skills', Icons.speed_rounded),
    ('Awards', Icons.military_tech_rounded),
    ('Forecast', Icons.auto_graph_rounded),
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

  /// At a glance: status, field size, schedule progress, top seed, and how
  /// the model has done here: the numbers you would otherwise open four
  /// tabs for.
  Widget _glance(VexEvent event) {
    final theme = Theme.of(context);
    final glass = GlassPalette.of(context);
    final division = _division;
    final record = ref.watch(eventModelRecordProvider(event.id)).value;

    Widget row(IconData icon, String label, Widget value) => Padding(
          padding: const EdgeInsets.symmetric(vertical: 6),
          child: Row(
            children: [
              Icon(icon, size: 17, color: glass.textSecondary),
              const SizedBox(width: 10),
              Expanded(
                child: Text(label,
                    style: theme.textTheme.bodySmall
                        ?.copyWith(color: glass.textSecondary)),
              ),
              DefaultTextStyle.merge(
                style: theme.textTheme.bodyMedium
                    ?.copyWith(fontWeight: FontWeight.w700),
                child: value,
              ),
            ],
          ),
        );

    final now = DateTime.now();
    final String status;
    if (event.isToday || event.ongoing == true) {
      status = 'Live now';
    } else if (event.start != null && event.start!.isAfter(now)) {
      final days = event.start!.difference(now).inHours / 24;
      status = days < 1 ? 'Starts tomorrow' : 'In ${days.ceil()} days';
    } else {
      status = 'Finished';
    }

    return GlassContainer(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('At a glance',
              style: theme.textTheme.titleSmall
                  ?.copyWith(fontWeight: FontWeight.w800)),
          const SizedBox(height: 6),
          row(Icons.schedule_rounded, 'Status', BoardStat(status)),
          if ((event.level ?? '').isNotEmpty)
            row(Icons.workspace_premium_rounded, 'Level', BoardStat(event.level!)),
          row(
            Icons.groups_rounded,
            'Teams',
            FutureBuilder<List<Team>>(
              future: _teamsFuture,
              builder: (_, snap) => BoardStat(snap.hasData
                  ? '${snap.data!.where((t) => t.registered != false).length}'
                  : '…'),
            ),
          ),
          if (_divisions.length > 1)
            row(Icons.account_tree_rounded, 'Divisions',
                BoardStat('${_divisions.length}')),
          if (division != null)
            FutureBuilder<(List<Ranking>, List<VexMatch>, List<SkillRun>)>(
              future: _rankBundleFor(division.id),
              builder: (_, snap) {
                final (rankings, matches, _) = snap.data ??
                    (const <Ranking>[], const <VexMatch>[], const <SkillRun>[]);
                final quals = matches.where((m) => m.round == 2).toList();
                final played = quals.where((m) => m.hasResult).length;
                final top = rankings.isEmpty
                    ? null
                    : rankings.reduce((a, b) => a.rank <= b.rank ? a : b);
                return Column(
                  children: [
                    row(
                      Icons.sports_esports_rounded,
                      'Qualifications',
                      Text(!snap.hasData
                          ? '…'
                          : quals.isEmpty
                              ? 'not scheduled'
                              : '$played / ${quals.length}'),
                    ),
                    if (top != null && played > 0)
                      row(Icons.star_rounded, 'Top seed',
                          Text(top.team.name)),
                  ],
                );
              },
            ),
          if (record != null && record.total > 0)
            row(
              Icons.verified_rounded,
              'Model called',
              Text('${record.correct}/${record.total} '
                  '(${(record.accuracy * 100).round()}%)'),
            ),
        ],
      ),
    );
  }

  Widget _forecastTab() {
    final division = _division;
    final event = _event;
    if (event == null) {
      return const EmptyState(
        icon: Icons.auto_graph_rounded,
        message: 'No schedule published for this event yet — the forecast '
            'appears once there is one.',
      );
    }
    if (division == null) {
      return event.isPast
          ? const EmptyState(
              icon: Icons.auto_graph_rounded,
              message: 'This event has no match data to forecast from.',
            )
          : _preScheduleTab(multiDivision: false);
    }
    _armForecastTimer();
    return Column(
      children: [
        _divisionPicker(),
        Expanded(
          child: FutureBuilder<(List<Ranking>, List<VexMatch>, List<SkillRun>)>(
            future: _rankBundleFor(division.id),
            builder: (context, snap) {
              if (snap.connectionState != ConnectionState.done) {
                return const SkeletonList(count: 6);
              }
              if (snap.hasError) {
                return ErrorState(error: snap.error, onRetry: _retry);
              }
              final (rankings, matches, skills) = snap.data ??
                  (const <Ranking>[], const <VexMatch>[], const <SkillRun>[]);
              if (matches.isEmpty) {
                // No schedule yet: rank the registered field by season form
                // until the real schedule (and then results) take over.
                if (!event.isPast) {
                  return _preScheduleTab(
                      multiDivision: _divisions.length > 1);
                }
                return const EmptyState(
                  icon: Icons.auto_graph_rounded,
                  message: 'This division has no match data to forecast from.',
                );
              }
              final engine = PredictionEngine.build(
                  matches: matches,
                  skills: skills,
                  rankings: rankings,
                  priorRatings: _priors.$1,
                  priorPlayed: _priors.$2,
                  params: ref.watch(engineParamsProvider),
                  net: ref.watch(learnedNetProvider));
              if (!engine.hasSignal) {
                return const EmptyState(
                  icon: Icons.auto_graph_rounded,
                  message: 'Not enough data to forecast yet — it needs skills '
                      'scores or a few match results.',
                );
              }
              final forecast = EventForecast.build(
                  engine: engine,
                  matches: matches,
                  rankings: rankings,
                  eventId: event.id);
              if (!forecast.informative) {
                return const EmptyState(
                  icon: Icons.auto_graph_rounded,
                  message: 'Too early to forecast. The schedule alone says '
                      'nothing about who is strong — predictions begin once '
                      'there are skills scores or about ten match results.',
                );
              }
              final names = ref
                      .watch(teamNamesProvider(teamNamesKey(
                          forecast.standings.map((t) => t.teamId))))
                      .value ??
                  const <int, String>{};
              final record = ref.watch(eventModelRecordProvider(event.id)).value;
              return ForecastSection(
                forecast: forecast,
                names: names,
                record: record,
                live: event.isToday || event.ongoing == true,
                onRefresh: () => _refreshDivision(division.id),
                onOpenTeam: (id) => _openTeam(teamId: id),
              );
            },
          ),
        ),
      ],
    );
  }

  /// Horizontal division chips, shown only for multi-division events
  /// (Worlds, large Signature events).
  Widget _divisionPicker() {
    final theme = Theme.of(context);
    final glass = GlassPalette.of(context);
    final divisions = _divisions;
    if (divisions.length <= 1) return const SizedBox.shrink();

    return SizedBox(
      height: 40,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.fromLTRB(16, 6, 16, 2),
        itemCount: divisions.length,
        separatorBuilder: (_, _) => const SizedBox(width: 8),
        itemBuilder: (context, i) {
          final d = divisions[i];
          final isSelected = d.id == _division?.id;
          return TapTarget(
            onTap: () => setState(() => _division = d),
            child: GlassChip(
              // Plain colour — GlassChip applies its own 15% tint.
              color: isSelected ? theme.colorScheme.primary : null,
              padding:
                  const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
              child: Text(
                d.name.toUpperCase(),
                style: theme.textTheme.labelSmall?.copyWith(
                  letterSpacing: 1.1,
                  color: isSelected ? null : glass.textSecondary,
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _matchesTab() {
    final division = _division;
    if (division == null) {
      return const EmptyState(
        icon: Icons.sports_esports_rounded,
        message: 'No match schedule published for this event yet.',
      );
    }
    final myTeamId = ref.watch(myTeamProvider).value?.data.id;
    return Column(
      children: [
        _divisionPicker(),
        Expanded(
          child: FutureBuilder<(List<Ranking>, List<VexMatch>, List<SkillRun>)>(
            future: _rankBundleFor(division.id),
            builder: (context, snap) {
              if (snap.connectionState != ConnectionState.done) {
                return const SkeletonList(count: 6);
              }
              if (snap.hasError) {
                return ErrorState(error: snap.error, onRetry: _retry);
              }
              final (rankings, matches, skills) = snap.data ??
                  (const <Ranking>[], const <VexMatch>[], const <SkillRun>[]);
              if (matches.isEmpty) {
                return const EmptyState(
                  icon: Icons.sports_esports_rounded,
                  message: 'No matches in this division yet.',
                );
              }
              final engine = PredictionEngine.build(
                  matches: matches,
                  skills: skills,
                  rankings: rankings,
                  priorRatings: _priors.$1,
                  priorPlayed: _priors.$2,
                  params: ref.watch(engineParamsProvider),
                  net: ref.watch(learnedNetProvider));
              final predict = engine.hasSignal;
              Widget tile(VexMatch m) => MatchTile(
                    match: m,
                    myTeamId: myTeamId,
                    redWinProbability:
                        predict ? engine.redWinProbability(m) : null,
                  );
              // The board leads with what is on the field and what is next
              // (play order); results follow, newest first. A finished
              // event is all results, in play order; an unplayed one is
              // all schedule.
              final next = [for (final m in matches) if (!m.hasResult) m];
              final done = [for (final m in matches) if (m.hasResult) m];
              final live = next.isNotEmpty && done.isNotEmpty;
              final results = live ? done.reversed.toList() : done;
              final quals = [for (final m in matches) if (m.round == 2) m];
              final qualsPlayed = quals.where((m) => m.hasResult).length;
              final theme = Theme.of(context);
              final glass = GlassPalette.of(context);
              return LayoutBuilder(builder: (context, constraints) {
                final wide = constraints.maxWidth >= 600;
                Widget caption(String text, [String? trailing]) {
                  final title = Text(text,
                      style: theme.textTheme.labelLarge?.copyWith(
                          letterSpacing: 1.8, color: glass.textSecondary));
                  final count = trailing == null
                      ? null
                      : Text(trailing,
                          style: theme.textTheme.labelLarge?.copyWith(
                              letterSpacing: 1.4, color: glass.textPrimary));
                  return Padding(
                    padding: const EdgeInsets.fromLTRB(4, 20, 4, 10),
                    // Phone: the count goes under the title instead of
                    // crowding it on one line.
                    child: wide
                        ? Row(children: [Expanded(child: title), ?count])
                        : Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              title,
                              if (count != null) ...[
                                const SizedBox(height: 4),
                                count,
                              ],
                            ],
                          ),
                  );
                }

                return ListView(
                  padding: EdgeInsets.fromLTRB(
                      16, 0, 16, scrollEndPadding(context)),
                  children: [
                    caption(
                      next.isEmpty
                          ? 'RESULTS'
                          : done.isEmpty
                              ? 'SCHEDULE'
                              : 'ON FIELD & UP NEXT',
                      quals.isEmpty
                          ? null
                          : 'QUALIFICATIONS · $qualsPlayed / ${quals.length} PLAYED',
                    ),
                    if (wide) MatchTile.header(context),
                    GroupedColumn(children: [
                      for (final m in next.isEmpty ? results : next) tile(m),
                    ]),
                    if (live) ...[
                      caption('RESULTS · NEWEST FIRST'),
                      if (wide) MatchTile.header(context),
                      GroupedColumn(
                          children: [for (final m in results) tile(m)]),
                    ],
                  ],
                );
              }).animate().fadeIn(duration: 200.ms);
            },
          ),
        ),
      ],
    );
  }

  Widget _rankingsTab() {
    final division = _division;
    if (division == null) {
      return const EmptyState(
        icon: Icons.format_list_numbered_rounded,
        message: 'No rankings published for this event yet.',
      );
    }
    final myTeamId = ref.watch(myTeamProvider).value?.data.id;
    return Column(
      children: [
        _divisionPicker(),
        Expanded(
          child: FutureBuilder<(List<Ranking>, List<VexMatch>, List<SkillRun>)>(
            future: _rankBundleFor(division.id),
            builder: (context, snap) {
              if (snap.connectionState != ConnectionState.done) {
                return const SkeletonList(count: 8);
              }
              if (snap.hasError) {
                return ErrorState(error: snap.error, onRetry: _retry);
              }
              final (rawRankings, matches, skills) = snap.data ??
                  (const <Ranking>[], const <VexMatch>[], const <SkillRun>[]);
              final rankings = rawRankings.toList()
                ..sort((a, b) => a.rank.compareTo(b.rank));
              if (rankings.isEmpty) {
                return const EmptyState(
                  icon: Icons.format_list_numbered_rounded,
                  message:
                      'No rankings in this division yet — check back once '
                      'qualification matches begin.',
                );
              }
              final engine = PredictionEngine.build(
                  matches: matches,
                  skills: skills,
                  rankings: rankings,
                  priorRatings: _priors.$1,
                  priorPlayed: _priors.$2,
                  params: ref.watch(engineParamsProvider),
                  net: ref.watch(learnedNetProvider));
              final projected = engine.hasSignal
                  ? engine.projectedRankByTeam(
                      matches: matches, rankings: rankings)
                  : const <int, int>{};
              final names = ref
                      .watch(teamNamesProvider(
                          teamNamesKey(rankings.map((r) => r.team.id))))
                      .value ??
                  const <int, String>{};
              return ListView.builder(
                padding: EdgeInsets.fromLTRB(16, 12, 16, scrollEndPadding(context)),
                itemCount: rankings.length,
                itemBuilder: grouped(rankings.length, (context, i) => RankingTile(
                  ranking: rankings[i],
                  teamName: names[rankings[i].team.id],
                  highlighted: rankings[i].team.id == myTeamId,
                  projectedRank: projected[rankings[i].team.id],
                  onTap: () => _openTeam(teamId: rankings[i].team.id),
                )),
              ).animate().fadeIn(duration: 200.ms);
            },
          ),
        ),
      ],
    );
  }

  /// Any team shown on this screen taps through to its detail page — rows
  /// that only carry a lightweight ref pass the id and the screen hydrates.
  void _openTeam({Team? team, int? teamId}) {
    AppNav.openTeam(context, team: team, teamId: teamId);
  }

  Widget _teamsTab() {
    final theme = Theme.of(context);
    final glass = GlassPalette.of(context);
    return FutureBuilder<List<Team>>(
      future: _teamsFuture,
      builder: (context, snap) {
        if (snap.connectionState != ConnectionState.done) {
          return const SkeletonList(count: 8);
        }
        if (snap.hasError) {
          return ErrorState(error: snap.error, onRetry: _retry);
        }
        final teams = snap.data ?? const <Team>[];
        if (teams.isEmpty) {
          return const EmptyState(
            icon: Icons.groups_rounded,
            message: 'No team list available for this event.',
          );
        }
        return ListView.builder(
          padding: EdgeInsets.fromLTRB(16, 12, 16, scrollEndPadding(context)),
          itemCount: teams.length,
          itemBuilder: grouped(teams.length, (context, i) {
            final t = teams[i];
            return GlassContainer(
              onTap: () => _openTeam(team: t),
              margin: const EdgeInsets.only(bottom: 8),
              padding:
                  const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              bevel: 10,
              child: LayoutBuilder(builder: (context, constraints) {
                // Desktop: organisation, full location and grade inline.
                final wide = constraints.maxWidth >= Breakpoints.wideRow;
                final secondary = theme.textTheme.bodySmall
                    ?.copyWith(color: glass.textSecondary);
                return Row(
                  children: [
                    SizedBox(
                      width: wide ? 96 : 74,
                      child: Text(t.number,
                          style: theme.textTheme.titleMedium
                              ?.copyWith(fontWeight: FontWeight.w700)),
                    ),
                    Expanded(
                      flex: 3,
                      child: Text(
                        t.teamName ?? '—',
                        style: theme.textTheme.bodyMedium,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    if (wide) ...[
                      Expanded(
                        flex: 3,
                        child: Text(
                          t.organization ?? '',
                          style: secondary,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      Expanded(
                        flex: 3,
                        child: Text(
                          t.location.display,
                          style: secondary,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      SizedBox(
                        width: 104,
                        child: Text(
                          t.grade ?? '',
                          style: secondary,
                          textAlign: TextAlign.end,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ] else if (t.location.city != null)
                      Text(
                        t.location.city!,
                        style: secondary,
                      ),
                    const SizedBox(width: 6),
                    Icon(Icons.chevron_right_rounded,
                        size: 18, color: glass.textSecondary),
                  ],
                );
              }),
            );
          }),
        );
      },
    );
  }

  Widget _skillsTab() {
    return FutureBuilder<List<SkillRun>>(
      future: _skillsFuture,
      builder: (context, snap) {
        if (snap.connectionState != ConnectionState.done) {
          return const SkeletonList(count: 8);
        }
        if (snap.hasError) {
          return ErrorState(error: snap.error, onRetry: _retry);
        }
        final standings = SkillsStanding.fromRuns(snap.data ?? const []);
        if (standings.isEmpty) {
          return const EmptyState(
            icon: Icons.leaderboard_rounded,
            message: 'No skills runs recorded at this event yet.',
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
            onTap: () => _openTeam(teamId: standings[i].team.id),
          )),
        );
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
        final awards = (snap.data ?? const <Award>[]).toList()
          ..sort((a, b) => (a.order ?? 999).compareTo(b.order ?? 999));
        if (awards.isEmpty) {
          return const EmptyState(
            icon: Icons.emoji_events_rounded,
            message: 'Awards haven\'t been announced yet.',
          );
        }
        return ListView.builder(
          padding: EdgeInsets.fromLTRB(16, 12, 16, scrollEndPadding(context)),
          itemCount: awards.length,
          itemBuilder: grouped(awards.length, (context, i) {
            final a = awards[i];
            return GlassContainer(
              margin: const EdgeInsets.only(bottom: 8),
              padding:
                  const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
              bevel: 10,
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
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
                        Text(a.cleanTitle,
                            style: theme.textTheme.titleSmall),
                        // An award listed before the ceremony has no winner
                        // yet — say so instead of leaving a bare title.
                        if (a.teamWinners.isEmpty &&
                            a.individualWinners.isEmpty) ...[
                          const SizedBox(height: 3),
                          Text('Not awarded yet',
                              style: theme.textTheme.bodySmall
                                  ?.copyWith(color: glass.textSecondary)),
                        ],
                        if (a.individualWinners.isNotEmpty) ...[
                          const SizedBox(height: 3),
                          Text(a.individualWinners.join(', '),
                              style: theme.textTheme.bodySmall
                                  ?.copyWith(color: glass.textSecondary)),
                        ],
                        if (a.teamWinners.isNotEmpty) ...[
                          const SizedBox(height: 6),
                          Wrap(
                            spacing: 6,
                            runSpacing: 6,
                            children: [
                              // Each winner is a chip through to the team.
                              for (final w in a.teamWinners)
                                TapTarget(
                                  onTap: w.team.id != 0
                                      ? () =>
                                          _openTeam(teamId: w.team.id)
                                      : null,
                                  child: GlassChip(
                                    padding: const EdgeInsets.symmetric(
                                        horizontal: 10, vertical: 5),
                                    child: Text(
                                      w.team.name,
                                      style: theme.textTheme.labelSmall
                                          ?.copyWith(
                                        letterSpacing: 0.6,
                                        color: glass.textPrimary,
                                      ),
                                    ),
                                  ),
                                ),
                            ],
                          ),
                        ],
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
                                      letterSpacing: 0.4,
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
