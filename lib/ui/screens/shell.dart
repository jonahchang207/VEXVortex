import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../models/event.dart';
import '../../models/team.dart';
import '../../providers/data_providers.dart';
import '../../providers/leaderboard_providers.dart';
import '../../providers/tournament_provider.dart';
import '../layout/breakpoints.dart';
import '../navigation/app_nav.dart';
import '../navigation/app_routes.dart';
import '../theme/colors.dart';
import '../widgets/app_title.dart';
import '../widgets/board_motion.dart';
import '../widgets/common.dart';
import '../widgets/dot_mesh_background.dart';
import '../widgets/glass_container.dart';
import '../widgets/desktop_chrome.dart';
import 'event_detail_screen.dart';
import 'home_screen.dart';
import 'leaderboards_screen.dart';
import 'search_screen.dart';
import 'settings_screen.dart';
import 'team_detail_screen.dart';

/// Root shell: the running-water backdrop, IndexedStack of the four tabs,
/// and the navigation — the floating stepping-stone row at the bottom on a
/// phone, a stone rail down the left edge from 700 px up. A persistent
/// "LIVE" banner appears while tournament mode is running.
///
/// The tab (and, on wide windows, the master–detail selection) comes from
/// the URL: the router hands the parsed [route] in, and tab switches are
/// navigations, so Back/Forward and deep links walk tabs too. A null [route]
/// means "a page is pushed on top — keep whatever tab is showing".
class AppShell extends ConsumerStatefulWidget {
  final ShellRouteState? route;

  /// The object (a [Team] / [VexEvent]) a pane selection was made with, so
  /// the pane can render instantly instead of hydrating from the id.
  final Object? extra;

  const AppShell({super.key, this.route, this.extra});

  @override
  ConsumerState<AppShell> createState() => _AppShellState();
}

class _AppShellState extends ConsumerState<AppShell>
    with SingleTickerProviderStateMixin {
  /// Last URL state per tab — each tab keeps its own search text, board and
  /// selection while you are elsewhere.
  late final Map<AppTab, ShellRouteState> _routes = {
    for (final t in AppTab.values) t: ShellRouteState(t),
  };
  late AppTab _tab = widget.route?.tab ?? AppTab.home;
  Object? _paneExtra;

  // Master lists keep their state (search text, scroll, tab) when the split
  // opens or closes around them.
  final _searchKey = GlobalKey(debugLabel: 'search-master');
  final _ranksKey = GlobalKey(debugLabel: 'ranks-master');

  int get _index => _tab.index;

  /// Runs on every tab change: the incoming tab fades in and settles up.
  late final AnimationController _tabTransition = AnimationController(
    vsync: this,
    duration: BoardMotion.page,
    value: 1,
  );

  @override
  void initState() {
    super.initState();
    final route = widget.route;
    if (route != null) {
      _routes[route.tab] = route;
      _paneExtra = widget.extra;
    }
    TabMemory.record(_routes[_tab]!);
    // Warm the season-wide event index in the background so the first
    // search doesn't pay the multi-page API walk, and kick the TrueSkill
    // corpus + self-tuner so the model improves with every launch.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      ref.read(eventIndexProvider.future).ignore();
      ref.read(trueSkillLeaderboardProvider.future).ignore();
    });
  }

  @override
  void didUpdateWidget(AppShell oldWidget) {
    super.didUpdateWidget(oldWidget);
    final next = widget.route;
    if (next == null) return;
    final tabChanged = next.tab != _tab;
    if (!tabChanged && next == _routes[next.tab]) return;
    setState(() {
      _routes[next.tab] = next;
      _tab = next.tab;
      _paneExtra = widget.extra;
    });
    TabMemory.record(next);
    if (tabChanged) _tabTransition.forward(from: 0);
  }

  @override
  void dispose() {
    _tabTransition.dispose();
    super.dispose();
  }

  void _selectTab(int i) {
    if (i == _index) return;
    AppNav.goTab(context, AppTab.values[i]);
  }

  /// Open/replace/close the detail pane of [tab]'s split — a navigation, so
  /// it lands in the URL and the browser history.
  void _select(AppTab tab, PaneSelection? selection, Object? extra) {
    final next = _routes[tab]!.copyWith(
      selection: selection,
      clearSelection: selection == null,
    );
    GoRouter.of(context).go(next.location, extra: extra);
  }

  @override
  Widget build(BuildContext context) {
    final glass = GlassPalette.of(context);
    final activeTournament = ref.watch(tournamentActiveProvider);
    final layout = context.layoutSize;
    final rail = layout.hasRail;

    final body = Builder(builder: (context) {
      final curved = CurvedAnimation(
        parent: _tabTransition,
        curve: BoardMotion.ease,
      );
      final screens = [
        // Full bleed: the map runs edge to edge; the board caps itself.
        const HomeScreen(),
        _split(
          AppTab.search,
          layout,
          SearchScreen(
            key: _searchKey,
            urlQuery: _routes[AppTab.search]!.query,
          ),
        ),
        _split(
          AppTab.ranks,
          layout,
          LeaderboardsScreen(
            key: _ranksKey,
            urlTrueSkill: _routes[AppTab.ranks]!.trueSkill,
          ),
        ),
        // A form, not a feed: Settings keeps the medium cap even on a wide
        // window.
        const ContentCap(
          maxWidth: Breakpoints.mediumContentMax,
          child: SettingsScreen(),
        ),
      ];
      return FadeTransition(
        opacity: curved,
        child: SlideTransition(
          position: Tween(
            begin: const Offset(0, -BoardMotion.pageDrop),
            end: Offset.zero,
          ).animate(curved),
          child: IndexedStack(
            index: _index,
            children: [
              // HeroMode keeps hidden tabs' heroes out of flight
              // discovery (duplicate tags across tabs would assert).
              // ExcludeFocus: keyboard Tab traversal must stay on the
              // visible tab, not wander into the three hidden ones.
              for (var i = 0; i < screens.length; i++)
                HeroMode(
                  enabled: _index == i,
                  child: ExcludeFocus(
                    excluding: _index != i,
                    child: screens[i],
                  ),
                ),
            ],
          ),
        ),
      );
    });


    return AppTitle(
      title: _routes[_tab]!.title,
      child: DotMeshBackground(
        child: Scaffold(
          // One structure at every width, so crossing the 700 px breakpoint
          // while resizing never rebuilds the tabs from scratch.
          body: Column(
            children: [
              // Desktop: the board's header — flap wordmark, the four tabs,
              // live search.
              if (rail)
                DesktopTopBar(
                  selected: _tab,
                  onSelect: (t) => _selectTab(t.index),
                  showSearch: _tab != AppTab.search,
                ),
              if (rail && activeTournament != null)
                ContentCap(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(16, 10, 16, 0),
                    child: _liveBanner(activeTournament),
                  ),
                ),
              Expanded(child: body),
            ],
          ),
          // Phone: the board's own tab bar, with the live banner riding on
          // top of it while Tournament Mode runs.
          bottomNavigationBar: rail
              ? null
              : Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (activeTournament != null)
                      Padding(
                        padding: const EdgeInsets.fromLTRB(12, 0, 12, 6),
                        child: _liveBanner(activeTournament),
                      ),
                    DecoratedBox(
                      decoration: BoxDecoration(
                        border: Border(top: BorderSide(color: glass.border)),
                      ),
                      child: NavigationBar(
                        selectedIndex: _index,
                        onDestinationSelected: _selectTab,
                        labelBehavior:
                            NavigationDestinationLabelBehavior.alwaysShow,
                        destinations: const [
                          NavigationDestination(
                              icon: Icon(Icons.space_dashboard_outlined),
                              selectedIcon: Icon(Icons.space_dashboard),
                              label: 'HOME'),
                          NavigationDestination(
                              icon: Icon(Icons.search), label: 'SEARCH'),
                          NavigationDestination(
                              icon: Icon(Icons.leaderboard_outlined),
                              selectedIcon: Icon(Icons.leaderboard),
                              label: 'RANKS'),
                          NavigationDestination(
                              icon: Icon(Icons.tune), label: 'SETTINGS'),
                        ],
                      ),
                    ),
                  ],
                ),
        ),
      ),
    );
  }

  Widget _liveBanner(VexEvent event) => GestureDetector(
        onTap: () => AppNav.openTournament(context, event),
        child: MouseRegion(
          cursor: SystemMouseCursors.click,
          child: _LiveBanner(eventName: event.name),
        ),
      );

  /// Search and Ranks on a wide window: the list on the left, the selected
  /// team/event on the right — instead of full-screen pushes. With nothing
  /// selected the list takes the whole content width. Narrower windows get
  /// the phone behaviour (no scope → drill-downs push full pages).
  Widget _split(AppTab tab, LayoutSize layout, Widget master) {
    if (!layout.isExpanded) return ContentCap(child: master);
    final selection = _routes[tab]!.selection;
    void select(PaneSelection s, Object? extra) => _select(tab, s, extra);
    void close() => _select(tab, null, null);
    return DetailPaneScope(
      select: select,
      close: close,
      child: ContentCap(
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (selection == null)
              Expanded(child: master)
            else ...[
              SizedBox(width: Breakpoints.masterWidth, child: master),
              const _PaneDivider(),
              Expanded(
                child: DetailPaneScope(
                  select: select,
                  close: close,
                  isPane: true,
                  // The pane shares a route with the list beside it, so
                  // equal hero tags would collide if a flight started.
                  child: HeroMode(
                    enabled: false,
                    child: _pane(selection),
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _pane(PaneSelection selection) {
    final id = selection.numericId;
    final extra = _paneExtra;
    switch (selection.kind) {
      case PaneKind.team:
        return TeamDetailScreen(
          key: ValueKey('pane-team-${selection.id}'),
          team: extra is Team && extra.id == id ? extra : null,
          teamId: id,
          teamNumber: id == null ? selection.id : null,
        );
      case PaneKind.event:
        if (id == null) {
          return const EmptyState(
            icon: Icons.event_busy_rounded,
            message: 'That event link isn\'t valid.',
          );
        }
        return EventDetailScreen(
          key: ValueKey('pane-event-$id'),
          event: extra is VexEvent && extra.id == id ? extra : null,
          eventId: id,
        );
    }
  }
}

/// Hairline between the master list and the detail pane.
class _PaneDivider extends StatelessWidget {
  const _PaneDivider();

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 16),
      child: Container(width: 0.5, color: GlassPalette.of(context).border),
    );
  }
}

class _LiveBanner extends StatelessWidget {
  final String eventName;

  const _LiveBanner({required this.eventName});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
      decoration: ShapeDecoration(
        color: VortexColors.live.withValues(alpha: 0.16),
        shape: RoundedRectangleBorder(
          borderRadius: VortexShapes.droplet,
          side: BorderSide(
            color: VortexColors.live.withValues(alpha: 0.4),
            width: 0.75,
          ),
        ),
      ),
      child: Row(
        children: [
          Container(
            width: 8,
            height: 8,
            decoration: const BoxDecoration(
              color: VortexColors.live,
              shape: BoxShape.circle,
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              'TOURNAMENT MODE · $eventName',
              style: theme.textTheme.labelSmall?.copyWith(
                color: VortexColors.onTint(context, VortexColors.live),
                letterSpacing: 1.2,
              ),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          Icon(Icons.chevron_right_rounded,
              size: 18,
              color: VortexColors.onTint(context, VortexColors.live)),
        ],
      ),
    );
  }
}

