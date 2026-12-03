import 'package:flutter/material.dart';

import 'board_motion.dart';

/// The app's page transition, in the board's motion grammar
/// ([BoardMotion]): the incoming page drops into place from just above
/// while it fades in; the page it covers dims back. One transition for
/// pushes, deep links and the detail pane alike.
class FluidPageRoute<T> extends PageRouteBuilder<T> {
  FluidPageRoute({required WidgetBuilder builder})
      : super(
          transitionDuration: transitionDurationIn,
          reverseTransitionDuration: transitionDurationOut,
          pageBuilder: (context, animation, secondaryAnimation) =>
              builder(context),
          transitionsBuilder: (context, animation, secondaryAnimation, child) =>
              buildTransition(animation, secondaryAnimation, child),
        );

  static const transitionDurationIn = BoardMotion.page;
  static const transitionDurationOut = BoardMotion.pageOut;

  /// The transition itself, shared with the router's pages ([FluidTransition])
  /// so a URL-driven push looks exactly like the old imperative one.
  static Widget buildTransition(
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) {
    final curved = CurvedAnimation(
      parent: animation,
      curve: BoardMotion.ease,
      reverseCurve: Curves.easeInCubic,
    );
    final covered = CurvedAnimation(
      parent: secondaryAnimation,
      curve: Curves.easeOut,
    );
    return FadeTransition(
      opacity: curved,
      child: SlideTransition(
        position: Tween(
          begin: const Offset(0, -BoardMotion.pageDrop),
          end: Offset.zero,
        ).animate(curved),
        child: FadeTransition(
          // The covered page dims back rather than shrinking.
          opacity: Tween(begin: 1.0, end: 0.6).animate(covered),
          child: child,
        ),
      ),
    );
  }
}

/// Applies [FluidPageRoute]'s transition to [child] using the enclosing
/// route's animations. Lets a page animate only *part* of itself — on
/// desktop the navigation rail stays put while the content flows in.
class FluidTransition extends StatelessWidget {
  final Widget child;

  const FluidTransition({super.key, required this.child});

  @override
  Widget build(BuildContext context) {
    final route = ModalRoute.of(context);
    final animation = route?.animation;
    final secondary = route?.secondaryAnimation;
    if (animation == null || secondary == null) return child;
    return FluidPageRoute.buildTransition(animation, secondary, child);
  }
}
