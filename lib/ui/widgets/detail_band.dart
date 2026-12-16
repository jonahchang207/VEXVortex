import 'package:flutter/material.dart';

import '../navigation/app_nav.dart';
import '../theme/colors.dart';
import 'board_tabs.dart';

/// The row at the top of a wide detail page's sidebar: back/close at the
/// left, the page's actions at the right, exactly as tall as the
/// [BoardTabBar] beside it and with the same 1 px hairline underneath, so
/// the two read as one band across the page. Replaces the second 56 px
/// title bar the page used to draw under the app's top bar.
class DetailBand extends StatelessWidget {
  /// The tab bar's real height: its tabs are [BoardTabBar.height] and
  /// the TabBar adds its 2 px indicator weight below them.
  static const double height = BoardTabBar.height + 2;

  /// Between the leading button and the actions; blank when null.
  final Widget? title;
  final List<Widget> actions;

  /// How far the hairline stops short of the band's left / right edges, to
  /// line it up with the cards below it.
  final EdgeInsets hairlineInset;

  const DetailBand({
    super.key,
    this.title,
    this.actions = const [],
    this.hairlineInset = const EdgeInsets.only(left: 16),
  });

  /// The page's way out: the pane's close button, else the back button of a
  /// pushed page, else nothing (a deep-linked first page has nowhere to go).
  static Widget? leadingOf(BuildContext context) {
    final close = DetailPaneScope.closeButton(context);
    if (close != null) return close;
    return (ModalRoute.of(context)?.canPop ?? false)
        ? const BackButton()
        : null;
  }

  @override
  Widget build(BuildContext context) {
    final glass = GlassPalette.of(context);
    final leading = leadingOf(context);
    return SizedBox(
      height: height,
      child: Stack(
        children: [
          Positioned.fill(
            child: Padding(
              padding: EdgeInsets.only(left: leading == null ? 16 : 4, right: 4),
              child: Row(
                children: [
                  ?leading,
                  if (title != null)
                    Expanded(
                      child: Padding(
                        padding: EdgeInsets.only(left: leading == null ? 0 : 8),
                        child: title,
                      ),
                    )
                  else
                    const Spacer(),
                  ...actions,
                ],
              ),
            ),
          ),
          Positioned(
            left: hairlineInset.left,
            right: hairlineInset.right,
            bottom: 0,
            height: 1,
            child: ColoredBox(color: glass.border),
          ),
        ],
      ),
    );
  }
}
