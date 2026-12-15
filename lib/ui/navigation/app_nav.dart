import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import '../../models/event.dart';
import '../../models/team.dart';
import 'app_routes.dart';

/// Present above the master list and the detail pane of a master–detail
/// split (Search / Ranks on wide windows). While it is in scope, "open this
/// team/event" swaps the pane's content instead of pushing a full page.
class DetailPaneScope extends InheritedWidget {
  final void Function(PaneSelection selection, Object? extra) select;
  final VoidCallback close;

  /// True for the pane itself (not the master list), so detail screens can
  /// offer a close button.
  final bool isPane;

  const DetailPaneScope({
    super.key,
    required this.select,
    required this.close,
    this.isPane = false,
    required super.child,
  });

  static DetailPaneScope? maybeOf(BuildContext context) =>
      context.getInheritedWidgetOfExactType<DetailPaneScope>();

  /// Leading close button for a detail screen shown inside the pane; null
  /// elsewhere (the AppBar then keeps its normal back button).
  static Widget? closeButton(BuildContext context) {
    final scope = maybeOf(context);
    if (scope == null || !scope.isPane) return null;
    return IconButton(
      tooltip: 'Close',
      icon: const Icon(Icons.close_rounded),
      onPressed: scope.close,
    );
  }

  @override
  bool updateShouldNotify(DetailPaneScope oldWidget) =>
      isPane != oldWidget.isPane;
}

/// Remembers the last URL of every tab, so returning to a tab (rail, `1–4`,
/// bottom nav) restores its search text / board / selection, and knows which
/// tab is underneath a pushed page (for the rail highlight there).
class TabMemory {
  TabMemory._();

  static final Map<AppTab, String> _last = {};
  static final ValueNotifier<AppTab> current = ValueNotifier(AppTab.home);

  static void record(ShellRouteState state) {
    _last[state.tab] = state.location;
    current.value = state.tab;
  }

  static String locationFor(AppTab tab) => _last[tab] ?? tab.path;

  @visibleForTesting
  static void reset() {
    _last.clear();
    current.value = AppTab.home;
  }
}

/// Every in-app navigation goes through here, so each one has a real URL
/// (deep links, browser Back/Forward, refresh) and master–detail splits get
/// to intercept drill-downs.
abstract final class AppNav {
  static void openTeam(
    BuildContext context, {
    Team? team,
    int? teamId,
    String? teamNumber,
  }) {
    final id = team?.id ?? teamId;
    final key = (id != null && id > 0) ? '$id' : (teamNumber ?? '');
    if (key.isEmpty) return;
    final pane = DetailPaneScope.maybeOf(context);
    if (pane != null) {
      pane.select(PaneSelection.team(key), team);
      return;
    }
    GoRouter.of(context).push(AppPaths.team(key), extra: team);
  }

  static void openEvent(BuildContext context, {VexEvent? event, int? eventId}) {
    final id = event?.id ?? eventId;
    if (id == null || id <= 0) return;
    final pane = DetailPaneScope.maybeOf(context);
    if (pane != null) {
      pane.select(PaneSelection.event('$id'), event);
      return;
    }
    GoRouter.of(context).push(AppPaths.event(id), extra: event);
  }

  /// Tournament Mode is always a full page — it is the screen people leave
  /// open on a second monitor. [replace] swaps out the current page (the
  /// event page's "Enter Tournament Mode" did a pushReplacement on mobile).
  static void openTournament(
    BuildContext context,
    VexEvent event, {
    bool replace = false,
  }) {
    final router = GoRouter.of(context);
    final location = AppPaths.tournament(event.id);
    if (replace && router.canPop()) {
      router.pushReplacement(location, extra: event);
    } else {
      router.push(location, extra: event);
    }
  }

  /// The what-if matchup predictor, optionally prefilled with team numbers.
  static void openMatchup(
    BuildContext context, {
    List<String> red = const [],
    List<String> blue = const [],
  }) =>
      GoRouter.of(context).push(AppPaths.matchup(red: red, blue: blue));

  static void openAuth(BuildContext context) =>
      GoRouter.of(context).push(AppPaths.auth);

  /// Switch tab, restoring that tab's last URL. Pops any pushed pages.
  static void goTab(BuildContext context, AppTab tab) =>
      GoRouter.of(context).go(TabMemory.locationFor(tab));

  /// Back out of the current page; from a deep link with nothing beneath,
  /// land on Home rather than doing nothing.
  static void back(BuildContext context) {
    final router = GoRouter.of(context);
    if (router.canPop()) {
      router.pop();
    } else {
      router.go(AppTab.home.path);
    }
  }
}
