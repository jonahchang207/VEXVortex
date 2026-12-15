/// URL vocabulary of the app — pure parsing/formatting, no widgets, so it is
/// unit-testable and shared by the router, the shell and the keyboard
/// shortcuts.
///
///   /                         Home
///   /search?q=…               Search (optionally with a detail selection)
///   /ranks?tab=trueskill|season
///                             Ranks  (optionally with a detail selection)
///   /settings                 Settings
///   /team/{id or number}      Team detail (pushed page)
///   /event/{id}               Event detail (pushed page)
///   /event/{id}/tournament    Tournament Mode for that event
///   /matchup?red=1698V,252A&blue=…  Matchup predictor (pushed page)
///   /auth                    Sign in / create account
///
/// On wide (≥1100 px) layouts Search and Ranks are master–detail splits; the
/// selected team/event rides along as `team=` / `event=` on the tab's URL so
/// the split is deep-linkable and Back/Forward walk through selections.
library;

enum AppTab {
  home('/', 'Home'),
  search('/search', 'Search'),
  ranks('/ranks', 'Ranks'),
  settings('/settings', 'Settings');

  final String path;
  final String label;
  const AppTab(this.path, this.label);
}

enum PaneKind { team, event }

/// The boards on Ranks, in tab order. [param] is the `tab=` value; the
/// default board (Skills runs) has none.
enum RanksBoard {
  skills(null),
  trueSkill('trueskill'),
  season('season');

  final String? param;
  const RanksBoard(this.param);

  static RanksBoard fromParam(String? p) =>
      RanksBoard.values.where((b) => b.param == p).firstOrNull ??
      RanksBoard.skills;
}

/// What the right-hand pane of a master–detail split is showing. [id] is a
/// string so `/search?team=1698V` (a number, not an id) works too.
class PaneSelection {
  final PaneKind kind;
  final String id;

  const PaneSelection(this.kind, this.id);
  const PaneSelection.team(this.id) : kind = PaneKind.team;
  const PaneSelection.event(this.id) : kind = PaneKind.event;

  /// Numeric id when the selection is one (teams may be selected by number).
  int? get numericId => int.tryParse(id);

  @override
  bool operator ==(Object other) =>
      other is PaneSelection && other.kind == kind && other.id == id;

  @override
  int get hashCode => Object.hash(kind, id);

  @override
  String toString() => '${kind.name}:$id';
}

/// The state encoded in a tab URL.
class ShellRouteState {
  final AppTab tab;

  /// Search text (`q=`); Search only.
  final String query;

  /// Which board is open on Ranks (`tab=trueskill|season`; none = skills).
  final RanksBoard board;

  final PaneSelection? selection;

  const ShellRouteState(
    this.tab, {
    this.query = '',
    bool trueSkill = false,
    RanksBoard? board,
    this.selection,
  }) : board = board ?? (trueSkill ? RanksBoard.trueSkill : RanksBoard.skills);

  /// Whether the TrueSkill board is the open one.
  bool get trueSkill => board == RanksBoard.trueSkill;

  /// Parses a tab URL, or returns null when [uri] is not one of the four tab
  /// paths (e.g. a pushed detail page's location).
  static ShellRouteState? fromUri(Uri uri) {
    var path = uri.path;
    if (path.length > 1 && path.endsWith('/')) {
      path = path.substring(0, path.length - 1);
    }
    if (path.isEmpty) path = '/';
    final tab = AppTab.values.where((t) => t.path == path).firstOrNull;
    if (tab == null) return null;

    final q = uri.queryParameters;
    PaneSelection? selection;
    if (tab == AppTab.search || tab == AppTab.ranks) {
      final team = q['team']?.trim() ?? '';
      final event = q['event']?.trim() ?? '';
      if (team.isNotEmpty) {
        selection = PaneSelection.team(team);
      } else if (event.isNotEmpty) {
        selection = PaneSelection.event(event);
      }
    }
    return ShellRouteState(
      tab,
      query: tab == AppTab.search ? (q['q'] ?? '').trim() : '',
      board: tab == AppTab.ranks
          ? RanksBoard.fromParam(q['tab'])
          : RanksBoard.skills,
      selection: selection,
    );
  }

  Uri toUri() {
    final params = <String, String>{
      if (tab == AppTab.search && query.isNotEmpty) 'q': query,
      if (tab == AppTab.ranks && board.param != null) 'tab': board.param!,
      if (selection != null) selection!.kind.name: selection!.id,
    };
    return Uri(path: tab.path, queryParameters: params.isEmpty ? null : params);
  }

  String get location => toUri().toString();

  ShellRouteState copyWith({
    String? query,
    RanksBoard? board,
    PaneSelection? selection,
    bool clearSelection = false,
  }) =>
      ShellRouteState(
        tab,
        query: query ?? this.query,
        board: board ?? this.board,
        selection: clearSelection ? null : (selection ?? this.selection),
      );

  /// Browser tab title for this location.
  String get title => tab == AppTab.home
      ? AppPaths.appTitle
      : AppPaths.titled(tab == AppTab.search && query.isNotEmpty
          ? 'Search “$query”'
          : tab.label);

  @override
  bool operator ==(Object other) =>
      other is ShellRouteState &&
      other.tab == tab &&
      other.query == query &&
      other.board == board &&
      other.selection == selection;

  @override
  int get hashCode => Object.hash(tab, query, board, selection);
}

/// Locations of the pushed (non-tab) pages.
abstract final class AppPaths {
  static const appTitle = 'VEX Vortex';

  static String titled(String page) => '$page · $appTitle';

  /// [key] is a numeric team id, or a team number like `1698V`.
  static String team(String key) => '/team/${Uri.encodeComponent(key)}';
  static String event(int id) => '/event/$id';
  static String tournament(int eventId) => '/event/$eventId/tournament';
  static const auth = '/auth';

  /// Matchup predictor, prefilled with team numbers (up to two per side).
  static String matchup({
    List<String> red = const [],
    List<String> blue = const [],
  }) {
    String side(List<String> l) => l.map(Uri.encodeQueryComponent).join(',');
    final q = [
      if (red.isNotEmpty) 'red=${side(red)}',
      if (blue.isNotEmpty) 'blue=${side(blue)}',
    ];
    return q.isEmpty ? '/matchup' : '/matchup?${q.join('&')}';
  }
}
