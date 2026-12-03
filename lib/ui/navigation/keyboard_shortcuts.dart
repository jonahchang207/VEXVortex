import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:go_router/go_router.dart';

import '../widgets/top_search.dart';
import 'app_nav.dart';
import 'app_routes.dart';

/// The search field's focus node, shared so `/` can jump into it from
/// anywhere.
final searchFieldFocus = FocusNode(debugLabel: 'search-field');

/// Desktop keyboard shortcuts, app-wide:
///
///  * `1`–`4` switch tabs (Home, Search, Ranks, Settings)
///  * `/` jumps to Search and focuses the field
///  * `Esc` pops a pushed page — or closes the detail pane of a split
///
/// Letters typed into a text field are never stolen: `1–4` and `/` only act
/// when no editable text has focus. Installed via `MaterialApp.router`'s
/// builder, above the navigator, and inert on a touch-only phone.
class AppKeyboardShortcuts extends StatefulWidget {
  final GoRouter router;
  final Widget child;

  const AppKeyboardShortcuts({
    super.key,
    required this.router,
    required this.child,
  });

  /// Whether keyboard focus is in an editable text field right now.
  static bool get typing {
    final ctx = FocusManager.instance.primaryFocus?.context;
    if (ctx == null) return false;
    if (ctx.widget is EditableText) return true;
    return ctx.findAncestorWidgetOfExactType<EditableText>() != null;
  }

  /// Pure key → action mapping, for tests.
  static ShortcutAction? actionFor(LogicalKeyboardKey key,
      {required bool typing}) {
    if (key == LogicalKeyboardKey.escape) return ShortcutAction.back;
    if (typing) return null;
    if (key == LogicalKeyboardKey.slash ||
        key == LogicalKeyboardKey.numpadDivide) {
      return ShortcutAction.focusSearch;
    }
    final digits = {
      LogicalKeyboardKey.digit1: AppTab.home,
      LogicalKeyboardKey.digit2: AppTab.search,
      LogicalKeyboardKey.digit3: AppTab.ranks,
      LogicalKeyboardKey.digit4: AppTab.settings,
      LogicalKeyboardKey.numpad1: AppTab.home,
      LogicalKeyboardKey.numpad2: AppTab.search,
      LogicalKeyboardKey.numpad3: AppTab.ranks,
      LogicalKeyboardKey.numpad4: AppTab.settings,
    };
    final tab = digits[key];
    return tab == null ? null : ShortcutAction.tab(tab);
  }

  @override
  State<AppKeyboardShortcuts> createState() => _AppKeyboardShortcutsState();
}

class ShortcutAction {
  final String kind;
  final AppTab? tab;

  const ShortcutAction._(this.kind) : tab = null;
  static const back = ShortcutAction._('back');
  static const focusSearch = ShortcutAction._('search');
  const ShortcutAction.tab(AppTab this.tab) : kind = 'tab';

  @override
  bool operator ==(Object other) =>
      other is ShortcutAction && other.kind == kind && other.tab == tab;

  @override
  int get hashCode => Object.hash(kind, tab);
}

class _AppKeyboardShortcutsState extends State<AppKeyboardShortcuts> {
  @override
  void initState() {
    super.initState();
    HardwareKeyboard.instance.addHandler(_onKey);
  }

  @override
  void dispose() {
    HardwareKeyboard.instance.removeHandler(_onKey);
    super.dispose();
  }

  bool _onKey(KeyEvent event) {
    if (event is! KeyDownEvent) return false;
    final keys = HardwareKeyboard.instance;
    // Leave browser/OS chords (Ctrl+1, Cmd+/ …) alone.
    if (keys.isControlPressed || keys.isMetaPressed || keys.isAltPressed) {
      return false;
    }
    final typing = AppKeyboardShortcuts.typing;
    final action =
        AppKeyboardShortcuts.actionFor(event.logicalKey, typing: typing);
    if (action == null) return false;
    final router = widget.router;

    switch (action.kind) {
      case 'tab':
        router.go(TabMemory.locationFor(action.tab!));
        return true;
      case 'search':
        // Desktop: the top bar's field is on every page — type in place.
        if (topSearchFocus.context?.mounted ?? false) {
          topSearchFocus.requestFocus();
          return true;
        }
        router.go(TabMemory.locationFor(AppTab.search));
        _focusSearchSoon();
        return true;
      case 'back':
        if (typing) {
          // First Esc leaves the text field; the next one navigates.
          FocusManager.instance.primaryFocus?.unfocus();
          return true;
        }
        if (router.canPop()) {
          router.pop();
          return true;
        }
        final here = ShellRouteState.fromUri(router.state.uri);
        if (here?.selection != null) {
          router.go(here!.copyWith(clearSelection: true).location);
          return true;
        }
        return false;
    }
    return false;
  }

  /// Focus the search field once the Search tab is actually showing. The
  /// router applies `go()` asynchronously, and until the shell has rebuilt,
  /// the field is still inside the hidden tab's `ExcludeFocus` — a single
  /// post-frame request lands there and is silently dropped (verified in the
  /// browser: `/` switched tabs but typing went nowhere). So retry on the
  /// following frames until focus sticks, bounded.
  void _focusSearchSoon([int framesLeft = 12]) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || searchFieldFocus.hasFocus || framesLeft <= 0) return;
      searchFieldFocus.requestFocus();
      WidgetsBinding.instance.scheduleFrame();
      _focusSearchSoon(framesLeft - 1);
    });
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
