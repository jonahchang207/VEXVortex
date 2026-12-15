
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../providers/app_providers.dart';
import '../../services/data_sync_service.dart';
import '../../utils/date_helpers.dart';
import '../theme/colors.dart';
import 'board_motion.dart';
import 'glass_container.dart';

/// A tooltip on the web (hover), nothing on the phone — where a tooltip
/// would only hijack the long-press.
Widget webTooltip(String message, Widget child) =>
    kIsWeb ? Tooltip(message: message, child: child) : child;

/// Detail screens' text is selectable with a mouse on the web (copy a team
/// name, an SKU, a score). The phone keeps its plain, scroll-first touch
/// behaviour.
Widget webSelectable(Widget child) =>
    kIsWeb ? _WebSelectable(child: child) : child;

/// The [SelectionArea] is only live while the page is on screen. A page
/// covered by a full-screen route goes offstage and is never laid out, but
/// its SelectionArea keeps collecting selectables as data lands — and
/// sorting them reads their transforms, which throws "RenderBox was not laid
/// out" (seen in the browser console on a cold `/event/<id>/tournament` deep
/// link, where the event page sits offstage under Tournament Mode). The
/// child sits under a GlobalKey so toggling the area on/off reparents it
/// with all its state (tabs, scroll, loaded data) intact.
///
/// "On screen" is the page's ticker mode, which the navigator turns off only
/// for routes hidden under an opaque one. A sheet or dialog over the page
/// leaves it on screen; dropping the area then tore down the selection
/// containers of every list row under it ("Null check operator" from
/// `_SelectionKeepAliveState.remove`) the moment a sheet opened.
class _WebSelectable extends StatefulWidget {
  final Widget child;
  const _WebSelectable({required this.child});

  @override
  State<_WebSelectable> createState() => _WebSelectableState();
}

class _WebSelectableState extends State<_WebSelectable> {
  final _subtree = GlobalKey(debugLabel: 'web-selectable');

  @override
  Widget build(BuildContext context) {
    final content = KeyedSubtree(key: _subtree, child: widget.child);
    // valuesOf registers a dependency, so this rebuilds when the page goes
    // offstage under a full-screen route or comes back.
    final onScreen = TickerMode.valuesOf(context).enabled;
    return onScreen ? SelectionArea(child: content) : content;
  }
}

/// Pointer + keyboard affordances for a bare tap target (chips, small
/// controls) that isn't a [GlassContainer]: click cursor, Enter/Space
/// activation, and a 2 px red focus ring traced around [shape] when
/// reached by keyboard. Inert on touch — the child renders exactly as before.
///
/// [hitPadding] grows the touch area around the visual without moving the
/// focus ring or changing how the child looks (a 30 px chip still takes a
/// 44 px thumb). [semanticLabel] / [selected] describe it to screen readers
/// as a button.
class TapTarget extends StatefulWidget {
  final VoidCallback? onTap;
  final Widget child;
  final BorderRadius shape;
  final String? tooltip;
  final EdgeInsets hitPadding;
  final String? semanticLabel;
  final bool? selected;

  const TapTarget({
    super.key,
    required this.onTap,
    required this.child,
    this.shape = VortexShapes.chip,
    this.tooltip,
    this.hitPadding = EdgeInsets.zero,
    this.semanticLabel,
    this.selected,
  });

  @override
  State<TapTarget> createState() => _TapTargetState();
}

class _TapTargetState extends State<TapTarget> {
  bool _focused = false;

  @override
  Widget build(BuildContext context) {
    final onTap = widget.onTap;
    Widget visual = widget.child;
    if (onTap != null) {
      visual = DecoratedBox(
        position: DecorationPosition.foreground,
        decoration: ShapeDecoration(
          shape: RoundedRectangleBorder(
            borderRadius: widget.shape,
            side: _focused
                ? BorderSide(
                    color: Theme.of(context).colorScheme.primary,
                    width: 2,
                    strokeAlign: BorderSide.strokeAlignOutside,
                  )
                : BorderSide.none,
          ),
        ),
        child: visual,
      );
    }
    Widget child = GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: widget.hitPadding == EdgeInsets.zero
          ? visual
          : Padding(padding: widget.hitPadding, child: visual),
    );
    if (widget.semanticLabel != null || widget.selected != null) {
      child = Semantics(
        button: onTap != null,
        selected: widget.selected,
        label: widget.semanticLabel,
        child: child,
      );
    }
    if (onTap == null) return child;
    child = FocusableActionDetector(
      mouseCursor: SystemMouseCursors.click,
      shortcuts: kActivateShortcuts,
      onShowFocusHighlight: (v) => setState(() => _focused = v),
      actions: {
        ActivateIntent: CallbackAction<ActivateIntent>(
          onInvoke: (_) {
            onTap();
            return null;
          },
        ),
      },
      child: child,
    );
    final tip = widget.tooltip;
    return tip == null ? child : webTooltip(tip, child);
  }
}

/// Section title in full ink weight, trailed by a ripple: a sine stroke
/// flowing out of the title and fading downstream — the riverbed design's
/// section divider.
class SectionHeader extends StatelessWidget {
  final String title;
  final Widget? trailing;

  const SectionHeader(this.title, {super.key, this.trailing});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    // A board caption: tracked condensed capitals in steel, like the
    // labels over each panel of a concourse board.
    final style = theme.textTheme.labelLarge?.copyWith(
      letterSpacing: 1.8,
      color: GlassPalette.of(context).textSecondary,
    );
    // A plain heading: more room above (it closes the group before it) than
    // below (it belongs to what follows). The water lives in the backdrop;
    // headings stay quiet.
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 28, 4, 10),
      child: Row(
        children: [
          Expanded(child: Text(title.toUpperCase(), style: style)),
          if (trailing != null) ...[const SizedBox(width: 10), trailing!],
        ],
      ),
    );
  }
}


/// 34x34 steel icon plate: the identity marker for a row or panel head.
/// Plates are steel — only an alert keeps its hue, so [color] matters only
/// when it is [VortexColors.alertRed]; leave it out otherwise.
class IconChip extends StatelessWidget {
  final IconData icon;
  final Color? color;

  const IconChip({super.key, required this.icon, this.color});

  /// Whichever ink — white or flap black — has the higher measured
  /// contrast on [fill]. (Flutter's brightness estimate calls the board's
  /// red "dark" and puts white on it at 2.8:1.)
  static Color glyphOn(Color fill) {
    final l = fill.computeLuminance();
    final onWhite = 1.05 / (l + 0.05);
    final onInk =
        (l + 0.05) / (VortexColors.inkPrimaryLight.computeLuminance() + 0.05);
    return onWhite >= onInk ? VortexColors.white : VortexColors.inkPrimaryLight;
  }

  @override
  Widget build(BuildContext context) {
    // A steel plate, like the board's button faces. Only an alert keeps
    // its hue. (Red can't be singled out here: primary is the selected
    // colour, so callers passing primary would light every badge.)
    final glass = GlassPalette.of(context);
    final keep = color == VortexColors.alertRed;
    final fill = keep ? VortexColors.alertRed : glass.fillStrong;
    return Container(
      width: 34,
      height: 34,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: fill,
        borderRadius: VortexShapes.droplet,
        border: keep ? null : Border.all(color: glass.border),
      ),
      child: Icon(icon,
          size: 17, color: keep ? glyphOn(fill) : glass.textSecondary),
    );
  }
}

/// One-shot entrance for a panel when its page opens ([FlapDrop]): only on
/// page open, never for scrolled-in content, and not at all under Reduce
/// Motion. Don't use it on a grouped row (the board already drops its rows).
extension StaggeredEntrance on Widget {
  /// The board's card entrance: a flap falling open on its top hinge,
  /// cascading by [index] (see [FlapDrop]).
  Widget staggeredAppear(BuildContext context, int index) =>
      FlapDrop(index: index, child: this);
}

/// Colored dot + label for the live/cached/offline connection state.
class ConnectionDot extends ConsumerWidget {
  final bool withLabel;

  const ConnectionDot({super.key, this.withLabel = false});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final sync = ref.watch(dataSyncProvider);
    final status =
        ref.watch(connectionStatusProvider).value ?? sync.status;
    final (color, label) = switch (status) {
      // Green = connected and on time, the same lamp green as live matches.
      ConnectionStatus.live =>
        (VortexColors.brandSecondary, 'Live — VEX API connected'),
      ConnectionStatus.cached => (VortexColors.stale, 'Cached — API offline'),
      ConnectionStatus.offline => (VortexColors.offline, 'Offline'),
    };
    final dot = Container(
      width: 9,
      height: 9,
      decoration: BoxDecoration(
        color: color,
        shape: BoxShape.circle,
      ),
    );
    if (!withLabel) return dot;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        dot,
        const SizedBox(width: 8),
        Flexible(
          child: Text(label, style: Theme.of(context).textTheme.bodyMedium),
        ),
      ],
    );
  }
}

/// Banner shown whenever data on screen came from the cache instead of the
/// live API. Honest staleness beats silent staleness.
class StaleDataBanner extends StatelessWidget {
  final DateTime? lastUpdated;

  const StaleDataBanner({super.key, this.lastUpdated});

  @override
  Widget build(BuildContext context) {
    return GlassContainer(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      // Plain colour — GlassContainer applies the 12% tint blend itself.
      tint: VortexColors.stale,
      bevel: 10,
      child: Row(
        children: [
          Icon(Icons.cloud_off_rounded,
              size: 18,
              color: VortexColors.onTint(context, VortexColors.stale)),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              'VEX API unreachable — showing cached data, last updated '
              '${DateHelpers.relative(lastUpdated)}.',
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ),
        ],
      ),
    );
  }
}

/// A failed load — distinct from [EmptyState] on purpose. Several tabs used to
/// show `snap.data ?? const []`, so a network error or an exception looked
/// exactly like "no matches yet" and nobody (including us) could tell the two
/// apart. This says what went wrong in plain words and offers a retry; the
/// raw reason stays one tap away ("Details") for bug reports instead of an
/// exception printed at the user.
class ErrorState extends StatefulWidget {
  final Object? error;
  final VoidCallback onRetry;

  /// Overrides the sentence derived from [error].
  final String? message;

  const ErrorState({
    super.key,
    required this.onRetry,
    this.error,
    this.message,
  });

  /// A short human sentence for [error].
  static String describe(Object? error) {
    final text = '$error';
    final lower = text.toLowerCase();
    if (text.startsWith('FeedMiss')) {
      return 'The server is still fetching this. Try again in a moment.';
    }
    if (text.startsWith('FeedUnreachable') ||
        lower.contains('socket') ||
        lower.contains('connection') ||
        lower.contains('network') ||
        lower.contains('timed out') ||
        lower.contains('timeout') ||
        lower.contains('failed host lookup') ||
        lower.contains('xmlhttprequest')) {
      return "Couldn't reach the server. Check your connection and try again.";
    }
    if (lower.contains('not found') || lower.contains('404')) {
      return "This wasn't found. It may have been removed.";
    }
    if (lower.contains('429') || lower.contains('rate limit')) {
      return 'The data source is busy right now. Try again shortly.';
    }
    return "Couldn't load this right now.";
  }

  @override
  State<ErrorState> createState() => _ErrorStateState();
}

class _ErrorStateState extends State<ErrorState> {
  bool _details = false;

  @override
  Widget build(BuildContext context) {
    final glass = GlassPalette.of(context);
    final theme = Theme.of(context);
    final error = widget.error;
    final detail = error == null ? '' : '$error'.trim();
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: GlassContainer(
          padding: const EdgeInsets.symmetric(vertical: 28, horizontal: 24),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 420),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 56,
                  height: 56,
                  decoration: BoxDecoration(
                    color: VortexColors.alertRed.withValues(alpha: 0.14),
                    shape: BoxShape.circle,
                  ),
                  child: Icon(Icons.cloud_off_rounded,
                      size: 24,
                      color:
                          VortexColors.onTint(context, VortexColors.alertRed)),
                ),
                const SizedBox(height: 12),
                Text(widget.message ?? ErrorState.describe(error),
                    textAlign: TextAlign.center,
                    style: theme.textTheme.bodyMedium
                        ?.copyWith(color: glass.textSecondary)),
                const SizedBox(height: 16),
                Wrap(
                  alignment: WrapAlignment.center,
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    // The steel plate: retrying is not a live action.
                    OutlinedButton.icon(
                      onPressed: widget.onRetry,
                      icon: const Icon(Icons.refresh_rounded, size: 18),
                      label: const Text('TRY AGAIN'),
                    ),
                    if (detail.isNotEmpty)
                      TextButton(
                        style: TextButton.styleFrom(
                            foregroundColor: glass.textSecondary),
                        onPressed: () => setState(() => _details = !_details),
                        child: Text(_details ? 'HIDE DETAILS' : 'DETAILS'),
                      ),
                  ],
                ),
                if (_details && detail.isNotEmpty) ...[
                  const SizedBox(height: 10),
                  SelectableText(
                    detail,
                    textAlign: TextAlign.center,
                    style: theme.textTheme.bodySmall
                        ?.copyWith(color: glass.textSecondary),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Centered hint for empty states: a soft icon well, the message below,
/// wrapped in a panel.

class EmptyState extends StatelessWidget {
  final IconData icon;
  final String message;

  /// Optional next step under the message (a button).
  final Widget? action;

  const EmptyState({
    super.key,
    required this.icon,
    required this.message,
    this.action,
  });

  @override
  Widget build(BuildContext context) {
    final glass = GlassPalette.of(context);
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: GlassContainer(
          padding: const EdgeInsets.symmetric(vertical: 28, horizontal: 24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 56,
                height: 56,
                decoration: BoxDecoration(
                  color: glass.textSecondary.withValues(alpha: 0.12),
                  shape: BoxShape.circle,
                ),
                child: Icon(icon, size: 24, color: glass.textSecondary),
              ),
              const SizedBox(height: 12),
              Text(
                message,
                textAlign: TextAlign.center,
                style: Theme.of(context)
                    .textTheme
                    .bodyMedium
                    ?.copyWith(color: glass.textSecondary),
              ),
              if (action != null) ...[
                const SizedBox(height: 12),
                action!,
              ],
            ],
          ),
        ),
      ),
    );
  }
}
