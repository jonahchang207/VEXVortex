import 'package:flutter/material.dart';

import '../../models/event.dart';
import '../theme/colors.dart';
import 'flap.dart';
import 'glass_container.dart';

const _months = [
  'JAN', 'FEB', 'MAR', 'APR', 'MAY', 'JUN',
  'JUL', 'AUG', 'SEP', 'OCT', 'NOV', 'DEC',
];

/// Whole calendar days from today to the event's start (null when the
/// event has no date or has already started).
int? _daysUntil(VexEvent event) {
  final start = event.start?.toLocal();
  if (start == null || !event.isUpcoming) return null;
  final now = DateTime.now();
  return DateTime(start.year, start.month, start.day)
      .difference(DateTime(now.year, now.month, now.day))
      .inDays;
}

/// An event on the board. In a list it is a departure row — the date block,
/// the event and its venue, and a status column (TODAY with the lamp,
/// IN 33 DAYS, PAST) beside its level. As the [hero] it is the board's
/// lead panel: the name large, and the countdown on split flaps.
class CompetitionCard extends StatelessWidget {
  final VexEvent event;
  final VoidCallback? onTap;
  final VoidCallback? onEnterTournamentMode;
  final bool hero;

  /// When set, the card morphs into the event-detail header on push.
  /// Must be unique within the screen (skip it for lists that can repeat
  /// an event already shown elsewhere on the same screen).
  final Object? heroTag;

  const CompetitionCard({
    super.key,
    required this.event,
    this.onTap,
    this.onEnterTournamentMode,
    this.hero = false,
    this.heroTag,
  });

  @override
  Widget build(BuildContext context) {
    final card = hero ? _lead(context) : _row(context);
    if (heroTag == null) return card;
    return Hero(
      tag: heroTag!,
      child: Material(type: MaterialType.transparency, child: card),
    );
  }

  /// Status text for the right-hand column, and whether the lamp is lit.
  (String, bool) _status() {
    if (event.isToday) return (event.isMultiWeek ? 'ONGOING' : 'TODAY', true);
    if (event.isPast) return ('PAST', false);
    final days = _daysUntil(event);
    if (days == null) return ('DATE TBD', false);
    if (days == 1) return ('TOMORROW', false);
    if (days <= 60) return ('IN $days DAYS', false);
    return ('', false);
  }

  /// Days to go when it is worth a flap countdown (2–60), else null.
  int? get _countdownDays {
    final d = _daysUntil(event);
    return d != null && d > 1 && d <= 60 ? d : null;
  }

  String? get _level {
    final l = event.level;
    if (l == null || l.isEmpty || l.toLowerCase() == 'other') return null;
    return l.toUpperCase();
  }

  Widget _row(BuildContext context) {
    final theme = Theme.of(context);
    final glass = GlassPalette.of(context);
    final start = event.start?.toLocal();
    final (status, lit) = _status();
    final past = event.isPast;
    return GlassContainer(
      onTap: onTap,
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      child: Row(
        children: [
          // Date block: the day on flaps over the month, a timetable column.
          SizedBox(
            width: 48,
            child: Column(
              children: [
                FlapText(start == null ? '–' : '${start.day}',
                    size: 18,
                    minCells: 2,
                    ink: past ? VortexColors.inkSecondaryDark : null),
                const SizedBox(height: 4),
                Text(start == null ? 'TBD' : _months[start.month - 1],
                    style: theme.textTheme.labelSmall),
              ],
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  event.name,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.titleMedium?.copyWith(
                      color: past ? glass.textSecondary : null),
                ),
                const SizedBox(height: 2),
                Text(
                  [event.dateLabel, event.location.display]
                      .where((s) => s.isNotEmpty)
                      .join(' · '),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodySmall
                      ?.copyWith(color: glass.textSecondary),
                ),
              ],
            ),
          ),
          const SizedBox(width: 12),
          Column(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              if (_countdownDays != null)
                // The countdown is a destination: its number on flaps.
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text('IN ',
                        style: theme.textTheme.labelMedium
                            ?.copyWith(color: glass.textSecondary)),
                    FlapText('$_countdownDays', size: 14, minCells: 2),
                    Text(' DAYS',
                        style: theme.textTheme.labelMedium
                            ?.copyWith(color: glass.textSecondary)),
                  ],
                )
              else if (status.isNotEmpty)
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (lit) ...[const Lamp(), const SizedBox(width: 6)],
                    Text(
                      status,
                      style: (lit
                              ? theme.textTheme.titleSmall
                              : theme.textTheme.labelMedium)
                          ?.copyWith(
                        color: lit
                            ? theme.colorScheme.primary
                            : glass.textSecondary,
                      ),
                    ),
                  ],
                ),
              if (_level != null) ...[
                const SizedBox(height: 4),
                _LevelTag(_level!),
              ],
            ],
          ),
        ],
      ),
    );
  }

  Widget _lead(BuildContext context) {
    final theme = Theme.of(context);
    final glass = GlassPalette.of(context);
    final days = _daysUntil(event);
    final (status, lit) = _status();
    return GlassContainer(
      onTap: onTap,
      emphasized: true,
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.fromLTRB(18, 16, 18, 18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Text(
                  event.name.toUpperCase(),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.titleLarge,
                ),
              ),
              if (_level != null) ...[
                const SizedBox(width: 12),
                _LevelTag(_level!),
              ],
            ],
          ),
          const SizedBox(height: 6),
          Text(
            [event.dateLabel, event.location.display]
                .where((s) => s.isNotEmpty)
                .join(' · '),
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.bodySmall
                ?.copyWith(color: glass.textSecondary),
          ),
          const SizedBox(height: 14),
          // The countdown is the board's destination: on flaps.
          Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              if (days != null && days > 0) ...[
                FlapText('$days', size: 20, minCells: 2),
                const SizedBox(width: 10),
                Text(days == 1 ? 'DAY TO GO' : 'DAYS TO GO',
                    style: theme.textTheme.labelLarge
                        ?.copyWith(color: glass.textSecondary)),
              ] else if (status.isNotEmpty) ...[
                if (lit) ...[const Lamp(size: 8), const SizedBox(width: 8)],
                // Lit = live: the green lamp's colour.
                Text(status,
                    style: theme.textTheme.titleMedium?.copyWith(
                        color: lit ? VortexColors.live : null)),
              ],
            ],
          ),
          if (onEnterTournamentMode != null) ...[
            const SizedBox(height: 16),
            SizedBox(
              width: double.infinity,
              child: OutlinedButton.icon(
                onPressed: onEnterTournamentMode,
                icon: const Icon(Icons.bolt),
                label: const Text('ENTER TOURNAMENT MODE'),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// An event's level as a small steel plate (the same for every level).
class _LevelTag extends StatelessWidget {
  final String level;
  const _LevelTag(this.level);

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final glass = GlassPalette.of(context);
    final tint = VortexColors.levelColor(
        level[0] + level.substring(1).toLowerCase());
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
      decoration: BoxDecoration(
        borderRadius: VortexShapes.chip,
        border: Border.all(
            color: tint == null ? glass.border : tint.withValues(alpha: 0.7)),
      ),
      child: Text(
        level,
        style: theme.textTheme.labelSmall?.copyWith(
          color: tint == null
              ? glass.textSecondary
              : VortexColors.onTint(context, tint),
        ),
      ),
    );
  }
}
