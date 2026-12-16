import 'package:flutter/material.dart';

import 'board_tabs.dart';

/// Phone detail pages (event, team): the identity header scrolls away and
/// the [BoardTabBar] stays pinned under the app bar, so a list gets the
/// whole screen below ~100 px of chrome. A NestedScrollView lays the page
/// out; this file holds the pieces its tabs share.
///
/// [NestedTabsScope] marks the tabs' subtree as that NestedScrollView's body.
/// The pinned bar is absorbed as overlap, so every tab has to start below it:
/// [TabScroll] does that with a SliverOverlapInjector, [TabPad] for a scroll
/// view this app doesn't own (the forecast, the stat boards).
class NestedTabsScope extends InheritedWidget {
  /// How much of the body's top the pinned tab bar covers; null = not nested.
  final double? overlap;

  const NestedTabsScope({super.key, required this.overlap, required super.child});

  /// Not nested: for a subtree that already made room for the tab bar.
  const NestedTabsScope.none({super.key, required super.child})
      : overlap = null;

  static NestedTabsScope? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<NestedTabsScope>();

  @override
  bool updateShouldNotify(NestedTabsScope old) => overlap != old.overlap;
}

/// One tab's scroll view. On a phone its first sliver is the overlap
/// injector and it takes the NestedScrollView's primary controller (none of
/// its own); on desktop it is a plain scroll view. [storageKey] keeps each
/// tab's offset while another tab is open.
class TabScroll extends StatelessWidget {
  final String storageKey;
  final List<Widget> slivers;

  const TabScroll({super.key, required this.storageKey, required this.slivers});

  @override
  Widget build(BuildContext context) {
    final nested = NestedTabsScope.maybeOf(context)?.overlap != null;
    return CustomScrollView(
      key: PageStorageKey(storageKey),
      slivers: [
        if (nested)
          SliverOverlapInjector(
            handle: NestedScrollView.sliverOverlapAbsorberHandleFor(context),
          ),
        ...slivers,
      ],
    );
  }
}

/// A tab's loading / error / empty state as a scrollable, so on a phone the
/// header can still be dragged away over it and nothing sits under the pinned
/// bar. On desktop it is the state itself, as before.
class TabState extends StatelessWidget {
  final Widget child;

  /// Loading skeletons size themselves; empty and error states fill the tab.
  final bool fill;

  const TabState({super.key, required this.child, this.fill = true});

  @override
  Widget build(BuildContext context) {
    if (NestedTabsScope.maybeOf(context)?.overlap == null) return child;
    return TabScroll(
      storageKey: 'state-${child.runtimeType}',
      slivers: [
        fill
            ? SliverFillRemaining(hasScrollBody: false, child: child)
            : SliverToBoxAdapter(child: child),
      ],
    );
  }
}

/// Pushes a tab that owns a scroll view this app can't change below the
/// pinned bar. Inside, the tab is no longer "nested": the room is made.
class TabPad extends StatelessWidget {
  final Widget child;

  const TabPad({super.key, required this.child});

  @override
  Widget build(BuildContext context) {
    final overlap = NestedTabsScope.maybeOf(context)?.overlap;
    if (overlap == null) return child;
    return Padding(
      padding: EdgeInsets.only(top: overlap),
      child: NestedTabsScope.none(child: child),
    );
  }
}

/// The tab bar pinned on the page's own colour, so lists scroll under it
/// rather than through it. 8 px of air above the bar, as in the header.
class PinnedTabsDelegate extends SliverPersistentHeaderDelegate {
  final Widget child;
  final Color background;

  const PinnedTabsDelegate({required this.child, required this.background});

  // The bar's real height is its tabs plus the TabBar's 2 px indicator weight.
  static const double height = 8 + BoardTabBar.height + 2;

  @override
  double get minExtent => height;

  @override
  double get maxExtent => height;

  @override
  Widget build(BuildContext context, double shrinkOffset, bool overlaps) =>
      ColoredBox(
        color: background,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
          child: child,
        ),
      );

  @override
  bool shouldRebuild(PinnedTabsDelegate old) =>
      old.child != child || old.background != background;
}
