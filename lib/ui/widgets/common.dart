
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

/// The [SelectionArea] is only live while its route is the top one. A page
/// covered by another route is offstage and never laid out, but its
/// SelectionArea keeps collecting selectables as data lands — and sorting
/// them reads their transforms, which throws "RenderBox was not laid out"
/// (seen in the browser console on a cold `/event/<id>/tournament` deep
/// link, where the event page sits offstage under Tournament Mode). The
/// child sits under a GlobalKey so toggling the area on/off reparents it
/// with all its state (tabs, scroll, loaded data) intact.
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
    // isCurrentOf registers a dependency, so this rebuilds when a route is
    // pushed over (or popped off) this one. No route (a bare test harness)
    // counts as current.
    final current = ModalRoute.isCurrentOf(context) ?? true;
    return current ? SelectionArea(child: content) : content;
  }
}

/// Pointer + keyboard affordances for a bare tap target (chips, small
/// controls) that isn't a [GlassContainer]: click cursor, Enter/Space
/// activation, and a 2 px river-teal focus ring traced around [shape] when
/// reached by keyboard. Inert on touch — the child renders exactly as before.
class TapTarget extends StatefulWidget {
  final VoidCallback? onTap;
  final Widget child;
  final BorderRadius shape;
  final String? tooltip;

  const TapTarget({
    super.key,
    required this.onTap,
    required this.child,
    this.shape = VortexShapes.chip,
    this.tooltip,
  });

  @override
  State<TapTarget> createState() => _TapTargetState();
}

class _TapTargetState extends State<TapTarget> {
  bool _focused = false;

  @override
  Widget build(BuildContext context) {
    final onTap = widget.onTap;
    Widget child = GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: widget.child,
    );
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
      child: DecoratedBox(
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
        child: child,
      ),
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


/// 38x38 solid-colour circular stone badge: the identity marker for a row
/// or section header, shaped like everything else the river has rounded.
class IconChip extends StatelessWidget {
  final IconData icon;
  final Color color;

  const IconChip({super.key, required this.icon, required this.color});

  /// The glyph colour that reads on a [fill]. A hardcoded white glyph is
  /// fine on the deep river hues but fails on light fills like the
  /// glacial-teal dark-mode primary — and callers pass `colorScheme.primary`
  /// whenever an event has no level. Flutter already makes this call for its
  /// own widgets, so use its threshold.
  /// Whichever ink — white or flap black — has the higher measured
  /// contrast on [fill]. (Flutter's brightness estimate calls the board's
  /// amber "dark" and puts white on it at 2.8:1.)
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
    // its hue. (Amber can't be singled out here: dark mode's primary IS the
    // lamp colour, so callers passing primary would light every badge.)
    final glass = GlassPalette.of(context);
    final keep = color == VortexColors.alertRed;
    final fill = keep ? color : glass.fillStrong;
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

/// One-shot "cascade in" entrance for a stack of cards: fade + rise,
/// delayed by [index] (capped at 8 steps of 60ms), backed by flutter_animate
/// (already a project dependency — no new one added). Honors Reduce Motion:
/// under it, the widget just appears instantly with no offset.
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
      // Green = on time; amber is reserved for live matches.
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

/// Centered hint for empty states (ported from the tracker's
/// `EmptyStateView`): a soft icon circle, message below, wrapped in a card.
/// A failed load — distinct from [EmptyState] on purpose. Several tabs used to
/// show `snap.data ?? const []`, so a network error or an exception looked
/// exactly like "no matches yet" and nobody (including us) could tell the two
/// apart. This says something went wrong, keeps the reason visible for bug
/// reports, and offers a retry.
class ErrorState extends StatelessWidget {
  final Object? error;
  final VoidCallback onRetry;
  final String message;

  const ErrorState({
    super.key,
    required this.onRetry,
    this.error,
    this.message = "Couldn't load this right now.",
  });

  @override
  Widget build(BuildContext context) {
    final glass = GlassPalette.of(context);
    final theme = Theme.of(context);
    final detail = error == null ? null : '$error'.replaceAll('\n', ' ');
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
                  color: VortexColors.alertRed.withValues(alpha: 0.14),
                  shape: BoxShape.circle,
                ),
                child: Icon(Icons.cloud_off_rounded,
                    size: 24,
                    color: VortexColors.onTint(context, VortexColors.alertRed)),
              ),
              const SizedBox(height: 12),
              Text(message,
                  textAlign: TextAlign.center,
                  style: theme.textTheme.bodyMedium
                      ?.copyWith(color: glass.textSecondary)),
              if (detail != null) ...[
                const SizedBox(height: 6),
                ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 360),
                  child: Text(
                    detail,
                    textAlign: TextAlign.center,
                    maxLines: 3,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.labelSmall
                        ?.copyWith(color: glass.textSecondary),
                  ),
                ),
              ],
              const SizedBox(height: 16),
              FilledButton.icon(
                onPressed: onRetry,
                icon: const Icon(Icons.refresh_rounded, size: 18),
                label: const Text('Try again'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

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
