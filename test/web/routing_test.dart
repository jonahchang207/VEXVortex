// Responsive breakpoints, URL parsing and keyboard-shortcut mapping for the
// web/desktop layer (pure logic — no widgets pumped).
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vex_vortex/ui/layout/breakpoints.dart';
import 'package:vex_vortex/ui/navigation/app_routes.dart';
import 'package:vex_vortex/ui/navigation/keyboard_shortcuts.dart';

void main() {
  group('Breakpoints', () {
    test('phone / rail / desktop split at 700 and 1100', () {
      expect(Breakpoints.of(390), LayoutSize.compact);
      expect(Breakpoints.of(699.9), LayoutSize.compact);
      expect(Breakpoints.of(700), LayoutSize.medium);
      expect(Breakpoints.of(1099), LayoutSize.medium);
      expect(Breakpoints.of(1100), LayoutSize.expanded);
      expect(Breakpoints.of(2560), LayoutSize.expanded);
    });

    test('rail from medium up; content capped only off the phone', () {
      expect(LayoutSize.compact.hasRail, isFalse);
      expect(LayoutSize.medium.hasRail, isTrue);
      expect(Breakpoints.contentMax(LayoutSize.compact), isNull);
      expect(Breakpoints.contentMax(LayoutSize.medium), 860);
      expect(Breakpoints.contentMax(LayoutSize.expanded), 1280);
    });
  });

  group('ShellRouteState', () {
    test('parses the four tab paths, trailing slash tolerated', () {
      expect(ShellRouteState.fromUri(Uri.parse('/'))!.tab, AppTab.home);
      expect(ShellRouteState.fromUri(Uri.parse('/search/'))!.tab, AppTab.search);
      expect(ShellRouteState.fromUri(Uri.parse('/ranks'))!.tab, AppTab.ranks);
      expect(ShellRouteState.fromUri(Uri.parse('/settings'))!.tab,
          AppTab.settings);
    });

    test('pushed pages are not tab URLs', () {
      for (final p in ['/team/1698V', '/event/1', '/event/1/tournament', '/auth']) {
        expect(ShellRouteState.fromUri(Uri.parse(p)), isNull, reason: p);
      }
    });

    test('query, board and pane selection round-trip through the URL', () {
      final s = ShellRouteState.fromUri(
          Uri.parse('/search?q=lobster%20bowl&event=64987'))!;
      expect(s.query, 'lobster bowl');
      expect(s.selection, const PaneSelection.event('64987'));
      expect(ShellRouteState.fromUri(s.toUri()), s);

      final r =
          ShellRouteState.fromUri(Uri.parse('/ranks?tab=trueskill&team=1698Z'))!;
      expect(r.trueSkill, isTrue);
      expect(r.selection, const PaneSelection.team('1698Z'));
      expect(r.selection!.numericId, isNull);
      expect(r.copyWith(clearSelection: true).location, '/ranks?tab=trueskill');
    });

    test('the Season board is linkable; unknown tab values mean Skills', () {
      final s = ShellRouteState.fromUri(Uri.parse('/ranks?tab=season'))!;
      expect(s.board, RanksBoard.season);
      expect(s.trueSkill, isFalse);
      expect(s.location, '/ranks?tab=season');
      expect(ShellRouteState.fromUri(s.toUri()), s);
      expect(
        ShellRouteState.fromUri(Uri.parse('/ranks?tab=nope'))!.board,
        RanksBoard.skills,
      );
      expect(const ShellRouteState(AppTab.ranks).location, '/ranks');
      expect(
        const ShellRouteState(AppTab.ranks, trueSkill: true).board,
        RanksBoard.trueSkill,
      );
    });

    test('parameters that do not belong to a tab are dropped', () {
      final h = ShellRouteState.fromUri(Uri.parse('/?q=x&team=1&tab=trueskill'))!;
      expect(h.location, '/');
      expect(ShellRouteState.fromUri(Uri.parse('/ranks?q=x'))!.query, isEmpty);
    });

    test('titles name the page', () {
      expect(const ShellRouteState(AppTab.home).title, 'VEX Vortex');
      expect(const ShellRouteState(AppTab.search, query: 'lobstah').title,
          'Search “lobstah” · VEX Vortex');
    });
  });

  group('AppPaths', () {
    test('deep links', () {
      expect(AppPaths.team('1698V'), '/team/1698V');
      expect(AppPaths.event(64987), '/event/64987');
      expect(AppPaths.tournament(64926), '/event/64926/tournament');
    });
  });

  group('keyboard shortcuts', () {
    test('1–4 and / act only when not typing; Esc always', () {
      expect(
          AppKeyboardShortcuts.actionFor(LogicalKeyboardKey.digit3,
              typing: false),
          const ShortcutAction.tab(AppTab.ranks));
      expect(
          AppKeyboardShortcuts.actionFor(LogicalKeyboardKey.digit3,
              typing: true),
          isNull);
      expect(
          AppKeyboardShortcuts.actionFor(LogicalKeyboardKey.slash,
              typing: false),
          ShortcutAction.focusSearch);
      expect(
          AppKeyboardShortcuts.actionFor(LogicalKeyboardKey.slash,
              typing: true),
          isNull);
      expect(
          AppKeyboardShortcuts.actionFor(LogicalKeyboardKey.escape,
              typing: true),
          ShortcutAction.back);
      expect(
          AppKeyboardShortcuts.actionFor(LogicalKeyboardKey.keyA,
              typing: false),
          isNull);
    });
  });
}
