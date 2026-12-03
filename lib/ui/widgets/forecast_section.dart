import 'package:flutter/material.dart';

import '../layout/breakpoints.dart';
import '../../services/forecast_service.dart';
import '../../utils/trueskill.dart';
import '../theme/colors.dart';
import 'common.dart';
import 'glass_container.dart';
import 'leaderboard_tile.dart';

/// The Forecast tab of an event: projected standings, alliances, title odds
/// and the next matches — all from the same engine as the match win-bars.
///
/// Everything numeric animates *to* its value ([_Grow]), so the first paint
/// sweeps in and every live refresh glides rather than jumps. With Reduce
/// Motion on, values simply appear.
class ForecastSection extends StatefulWidget {
  final EventForecast forecast;
  final Map<int, String> names;
  final ModelRecord? record;
  final bool live;

  /// Pre-schedule forecast of an event with several divisions: teams aren't
  /// split into divisions yet, so the whole field is ranked together.
  final bool multiDivisionField;
  final VoidCallback? onRefresh;
  final void Function(int teamId) onOpenTeam;

  const ForecastSection({
    super.key,
    required this.forecast,
    required this.names,
    required this.onOpenTeam,
    this.record,
    this.live = false,
    this.multiDivisionField = false,
    this.onRefresh,
  });

  @override
  State<ForecastSection> createState() => _ForecastSectionState();
}

class _ForecastSectionState extends State<ForecastSection> {
  static const _collapsedRows = 12;
  bool _showAll = false;

  @override
  Widget build(BuildContext context) {
    final f = widget.forecast;
    return LayoutBuilder(builder: (context, constraints) {
      final wide = constraints.maxWidth >= 900;
      final standings = _standings(context, f);
      final side = [
        if (f.alliances.isNotEmpty) ..._alliances(context, f),
        if (f.alliances.isNotEmpty) ..._odds(context, f),
        if (f.upcoming.isNotEmpty) ..._upNext(context, f),
        _footnote(context),
      ];
      return ListView(
        padding: EdgeInsets.fromLTRB(16, 12, 16, scrollEndPadding(context, 32)),
        children: [
          _hero(context, f),
          if (wide)
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(flex: 5, child: Column(children: standings)),
                const SizedBox(width: 20),
                Expanded(flex: 4, child: Column(children: side)),
              ],
            )
          else ...[...standings, ...side],
        ],
      );
    });
  }

  // ───────────────────────────── hero ─────────────────────────────

  Widget _hero(BuildContext context, EventForecast f) {
    final theme = Theme.of(context);
    final glass = GlassPalette.of(context);
    final fav = f.favorite;
    final progress =
        f.matchesTotal == 0 ? 0.0 : f.matchesPlayed / f.matchesTotal;
    final seed1 = f.standings.isEmpty ? null : f.standings.first;
    final record = widget.record;

    Widget tile(String caption, Widget value, {String? sub}) => Padding(
          padding: const EdgeInsets.symmetric(horizontal: 4),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              DefaultTextStyle.merge(
                style: theme.textTheme.titleLarge
                    ?.copyWith(fontWeight: FontWeight.w800),
                child: value,
              ),
              const SizedBox(height: 2),
              Text(caption,
                  style: theme.textTheme.labelSmall
                      ?.copyWith(color: glass.textSecondary, letterSpacing: 0.8)),
              if (sub != null)
                Text(sub,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodySmall
                        ?.copyWith(color: glass.textSecondary)),
            ],
          ),
        );

    final tiles = <Widget>[
      tile(
        'TEAMS',
        _Grow(
          value: f.standings.length.toDouble(),
          builder: (v) => Text('${v.round()}'),
        ),
      ),
      if (f.preSchedule)
        tile(
          'WITH SEASON FORM',
          _Grow(
            value: f.ratedTeams.toDouble(),
            builder: (v) => Text('${v.round()}/${f.standings.length}'),
          ),
        )
      else
        tile(
          'PLAYED',
          _Grow(
            value: f.matchesPlayed.toDouble(),
            builder: (v) => Text('${v.round()}/${f.matchesTotal}'),
          ),
        ),
      tile(
        'TOP SEED',
        Text(seed1?.number ?? '—', overflow: TextOverflow.ellipsis),
        sub: seed1 == null ? null : widget.names[seed1.teamId],
      ),
      if (fav != null)
        tile(
          'TITLE ODDS',
          _Grow(
            value: fav.titleOdds * 100,
            builder: (v) => Text('${v.round()}%'),
          ),
          sub: '#${fav.seed} ${fav.captain.number} + ${fav.partner.number}',
        ),
    ];

    return GlassContainer(
      emphasized: true,
      margin: const EdgeInsets.only(top: 4),
      padding: const EdgeInsets.fromLTRB(16, 18, 16, 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              IconChip(
                  icon: Icons.auto_graph_rounded,
                  color: theme.colorScheme.primary),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('Forecast', style: theme.textTheme.titleMedium),
                    Text(
                      f.preSchedule
                          ? 'No schedule yet — the field ranked by season form'
                          : widget.live
                              ? 'Updating live from every result'
                              : 'TrueSkill + neural net, from this event’s data',
                      style: theme.textTheme.bodySmall
                          ?.copyWith(color: glass.textSecondary),
                    ),
                  ],
                ),
              ),
              if (widget.onRefresh != null)
                IconButton(
                  tooltip: 'Refresh forecast',
                  onPressed: widget.onRefresh,
                  icon: const Icon(Icons.refresh_rounded, size: 20),
                ),
            ],
          ),
          const SizedBox(height: 16),
          LayoutBuilder(builder: (context, c) {
            // Four tiles in one line need ~520 px; narrower (a phone) wraps
            // them into a 2x2 grid instead of clipping "113/113" and team
            // numbers.
            if (c.maxWidth >= 520) {
              return Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [for (final t in tiles) Expanded(child: t)],
              );
            }
            final w = (c.maxWidth - 8) / 2;
            return Wrap(
              runSpacing: 14,
              spacing: 8,
              children: [for (final t in tiles) SizedBox(width: w, child: t)],
            );
          }),
          if (f.preSchedule) ...[
            const SizedBox(height: 12),
            GlassChip(
              color: theme.colorScheme.primary,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.shuffle_rounded,
                      size: 13,
                      color: VortexColors.onTint(
                          context, theme.colorScheme.primary)),
                  const SizedBox(width: 5),
                  Flexible(
                    child: Text(
                      'Odds simulate random schedules of ~${f.assumedMatches} '
                      'qualification matches each'
                      '${widget.multiDivisionField ? ', with every division together' : ''}. '
                      'Switches to the real schedule once it is published.',
                      style: theme.textTheme.labelSmall?.copyWith(
                          color: VortexColors.onTint(
                              context, theme.colorScheme.primary)),
                    ),
                  ),
                ],
              ),
            ),
          ] else ...[
          const SizedBox(height: 14),
          _Grow(
            value: progress,
            builder: (v) => ClipRRect(
              borderRadius: BorderRadius.circular(4),
              child: LinearProgressIndicator(
                value: v,
                minHeight: 5,
                backgroundColor:
                    theme.colorScheme.primary.withValues(alpha: 0.14),
                valueColor: AlwaysStoppedAnimation(theme.colorScheme.primary),
              ),
            ),
          ),
          ],
          if (f.eliminationsPlayed > 0 && f.alliances.isNotEmpty) ...[
            const SizedBox(height: 12),
            GlassChip(
              color: VortexColors.warmOrange,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.flag_rounded,
                      size: 13,
                      color: VortexColors.onTint(
                          context, VortexColors.warmOrange)),
                  const SizedBox(width: 5),
                  Flexible(
                    child: Text(
                      'Eliminations have begun — alliances and title odds '
                      'below are the pre-bracket expectation.',
                      style: theme.textTheme.labelSmall?.copyWith(
                          color: VortexColors.onTint(
                              context, VortexColors.warmOrange)),
                    ),
                  ),
                ],
              ),
            ),
          ],
          if (record != null && record.total > 0) ...[
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              runSpacing: 6,
              children: [
                GlassChip(
                  color: VortexColors.live,
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(Icons.verified_rounded,
                          size: 13,
                          color: VortexColors.onTint(context, VortexColors.live)),
                      const SizedBox(width: 5),
                      Text(
                        'Called ${record.correct} of ${record.total} matches '
                        '(${(record.accuracy * 100).round()}%) before they were played',
                        style: theme.textTheme.labelSmall?.copyWith(
                            color: VortexColors.onTint(
                                context, VortexColors.live)),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ],
        ],
      ),
    ).staggeredAppear(context, 0);
  }

  // ─────────────────────────── standings ──────────────────────────

  List<Widget> _standings(BuildContext context, EventForecast f) {
    final theme = Theme.of(context);
    final glass = GlassPalette.of(context);
    final shown = _showAll
        ? f.standings
        : f.standings.take(_collapsedRows).toList(growable: false);
    final maxR = f.standings.map((t) => t.rating).fold(0.0, (a, b) => a > b ? a : b);
    final minR = f.standings.map((t) => t.rating).fold(double.infinity, (a, b) => a < b ? a : b);
    final span = (maxR - minR).abs() < 1e-6 ? 1.0 : maxR - minR;

    return [
      const SectionHeader('Projected standings'),
      for (final (i, t) in shown.indexed)
        GroupedRow(
          index: i,
          count: shown.length,
          child: GlassContainer(
          onTap: () => widget.onOpenTeam(t.teamId),
          margin: const EdgeInsets.only(bottom: 6),
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          bevel: 10,
          child: Row(
            children: [
              RankBadge(t.projectedRank),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    TeamIdentity(number: t.number, name: widget.names[t.teamId]),
                    const SizedBox(height: 6),
                    _Grow(
                      index: i,
                      value: 0.12 + 0.88 * ((t.rating - minR) / span),
                      builder: (v) => ClipRRect(
                        borderRadius: BorderRadius.circular(3),
                        child: LinearProgressIndicator(
                          value: v,
                          minHeight: 4,
                          backgroundColor:
                              theme.colorScheme.primary.withValues(alpha: 0.12),
                          valueColor:
                              AlwaysStoppedAnimation(theme.colorScheme.primary),
                        ),
                      ),
                    ),
                    if (t.odds != null) ...[
                      const SizedBox(height: 5),
                      _OddsLine(
            odds: t.odds!,
            captainSpots: f.captainSpots,
            unrated: f.preSchedule && t.sigma >= TrueSkill.sigma0 - 1e-9,
          ),
                    ],
                  ],
                ),
              ),
              const SizedBox(width: 12),
              Column(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  _RankChange(t.rankChange),
                  const SizedBox(height: 3),
                  Text(
                    '${t.expectedWp.toStringAsFixed(1)} WP',
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: glass.textSecondary,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                ],
              ),
            ],
          ),
        ).staggeredAppear(context, i + 1),
        ),
      if (f.standings.length > _collapsedRows)
        Center(
          child: TextButton(
            onPressed: () => setState(() => _showAll = !_showAll),
            child: Text(_showAll
                ? 'Show top $_collapsedRows'
                : 'Show all ${f.standings.length} teams'),
          ),
        ),
    ];
  }

  // ──────────────────────────── alliances ─────────────────────────

  List<Widget> _alliances(BuildContext context, EventForecast f) {
    final theme = Theme.of(context);
    final glass = GlassPalette.of(context);
    final top = f.alliances.map((a) => a.strength).fold(0.0, (a, b) => a > b ? a : b);
    return [
      SectionHeader('Projected alliances',
          trailing: Text('${f.alliances.length} captains',
              style: theme.textTheme.labelSmall
                  ?.copyWith(color: glass.textSecondary))),
      for (final (i, a) in f.alliances.indexed)
        GlassContainer(
          margin: const EdgeInsets.only(bottom: 8),
          padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
          bevel: 10,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Text('Alliance ${a.seed}',
                      style: theme.textTheme.labelSmall?.copyWith(
                          color: glass.textSecondary, letterSpacing: 1)),
                  const Spacer(),
                  _Grow(
                    index: i,
                    value: a.titleOdds * 100,
                    builder: (v) => Text(
                      '${v < 1 && v > 0 ? '<1' : v.round().toString()}% to win',
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: theme.colorScheme.primary,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              _AllianceTeamLine(
                  role: 'C',
                  team: a.captain,
                  name: widget.names[a.captain.teamId],
                  onTap: () => widget.onOpenTeam(a.captain.teamId)),
              const SizedBox(height: 4),
              _AllianceTeamLine(
                  role: 'P',
                  team: a.partner,
                  name: widget.names[a.partner.teamId],
                  onTap: () => widget.onOpenTeam(a.partner.teamId)),
              const SizedBox(height: 10),
              _Grow(
                index: i,
                value: top <= 0 ? 0 : (a.strength / top).clamp(0.0, 1.0),
                builder: (v) => ClipRRect(
                  borderRadius: BorderRadius.circular(3),
                  child: LinearProgressIndicator(
                    value: v,
                    minHeight: 5,
                    backgroundColor:
                        theme.colorScheme.primary.withValues(alpha: 0.12),
                    valueColor:
                        AlwaysStoppedAnimation(VortexColors.brandSecondary),
                  ),
                ),
              ),
              const SizedBox(height: 4),
              Text('Combined strength ${a.strength.toStringAsFixed(1)}',
                  style: theme.textTheme.labelSmall
                      ?.copyWith(color: glass.textSecondary)),
            ],
          ),
        ).staggeredAppear(context, i + 1),
    ];
  }

  // ───────────────────────────── title odds ────────────────────────

  List<Widget> _odds(BuildContext context, EventForecast f) {
    final theme = Theme.of(context);
    final glass = GlassPalette.of(context);
    final ranked = [...f.alliances]
      ..sort((a, b) => b.titleOdds.compareTo(a.titleOdds));
    final shown = ranked.take(6).toList();
    final maxOdds = shown.isEmpty ? 1.0 : shown.first.titleOdds;
    return [
      const SectionHeader('Title odds'),
      GlassContainer(
        padding: const EdgeInsets.fromLTRB(14, 14, 14, 10),
        bevel: 10,
        child: Column(
          children: [
            for (final (i, a) in shown.indexed)
              Padding(
                padding: const EdgeInsets.only(bottom: 10),
                child: Row(
                  children: [
                    SizedBox(
                      width: 92,
                      child: Text(
                        '#${a.seed} ${a.captain.number}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodySmall
                            ?.copyWith(fontWeight: FontWeight.w700),
                      ),
                    ),
                    Expanded(
                      child: _Grow(
                        index: i,
                        value: maxOdds <= 0 ? 0 : a.titleOdds / maxOdds,
                        builder: (v) => ClipRRect(
                          borderRadius: BorderRadius.circular(4),
                          child: LinearProgressIndicator(
                            value: v,
                            minHeight: 10,
                            backgroundColor: theme.colorScheme.primary
                                .withValues(alpha: 0.10),
                            valueColor: AlwaysStoppedAnimation(
                                theme.colorScheme.primary),
                          ),
                        ),
                      ),
                    ),
                    SizedBox(
                      width: 52,
                      child: _Grow(
                        index: i,
                        value: a.titleOdds * 100,
                        builder: (v) => Text(
                          '${v < 1 && v > 0 ? '<1' : v.round().toString()}%',
                          textAlign: TextAlign.end,
                          style: theme.textTheme.labelMedium?.copyWith(
                            color: glass.textSecondary,
                            fontFeatures: const [FontFeature.tabularFigures()],
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
          ],
        ),
      ).staggeredAppear(context, 2),
    ];
  }

  // ───────────────────────────── up next ───────────────────────────

  List<Widget> _upNext(BuildContext context, EventForecast f) {
    final theme = Theme.of(context);
    final glass = GlassPalette.of(context);
    String teams(List<dynamic> ts) =>
        ts.map((t) => t.team.name as String).join(' · ');
    return [
      const SectionHeader('Up next'),
      for (final (i, u) in f.upcoming.indexed)
        GlassContainer(
          margin: const EdgeInsets.only(bottom: 8),
          padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
          bevel: 10,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Text(u.match.name.isEmpty ? 'Match' : u.match.name,
                      style: theme.textTheme.titleSmall),
                  const Spacer(),
                  if (u.match.scheduled != null)
                    Text(
                      _clock(u.match.scheduled!.toLocal()),
                      style: theme.textTheme.labelSmall
                          ?.copyWith(color: glass.textSecondary),
                    ),
                ],
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  Expanded(
                    child: Text(teams(u.match.red!.teams),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodySmall?.copyWith(
                            color: VortexColors.onTint(
                                context, VortexColors.allianceRed),
                            fontWeight: FontWeight.w700)),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(teams(u.match.blue!.teams),
                        maxLines: 1,
                        textAlign: TextAlign.end,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodySmall?.copyWith(
                            color: VortexColors.onTint(
                                context, VortexColors.allianceBlue),
                            fontWeight: FontWeight.w700)),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              _Grow(
                index: i,
                value: u.redWinProbability,
                builder: (p) {
                  final red = (p * 100).round().clamp(1, 99);
                  return Row(
                    children: [
                      Text('$red%',
                          style: theme.textTheme.labelSmall?.copyWith(
                              color: VortexColors.onTint(
                                  context, VortexColors.allianceRed),
                              fontWeight: FontWeight.w800)),
                      const SizedBox(width: 8),
                      Expanded(
                        child: ClipRRect(
                          borderRadius: BorderRadius.circular(3),
                          child: SizedBox(
                            height: 6,
                            child: Row(
                              children: [
                                Expanded(
                                    flex: red,
                                    child: const ColoredBox(
                                        color: VortexColors.allianceRed)),
                                Expanded(
                                    flex: 100 - red,
                                    child: const ColoredBox(
                                        color: VortexColors.allianceBlue)),
                              ],
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Text('${100 - red}%',
                          style: theme.textTheme.labelSmall?.copyWith(
                              color: VortexColors.onTint(
                                  context, VortexColors.allianceBlue),
                              fontWeight: FontWeight.w800)),
                    ],
                  );
                },
              ),
            ],
          ),
        ).staggeredAppear(context, i + 1),
    ];
  }

  String _clock(DateTime t) {
    final h = t.hour % 12 == 0 ? 12 : t.hour % 12;
    final m = t.minute.toString().padLeft(2, '0');
    return '$h:$m ${t.hour >= 12 ? 'PM' : 'AM'}';
  }

  Widget _footnote(BuildContext context) {
    final glass = GlassPalette.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 18, 4, 8),
      child: Text(
        'Estimates, not promises. Alliances assume each captain takes the '
        'highest-rated team still available, with one captain per four teams '
        '(at most eight); title odds are exact over a seeded single-elimination '
        'bracket with a best-of-three final. Real selections and brackets vary.'
        '${widget.forecast.preSchedule ? ' Before a schedule exists, teams are '
            'ranked by their season TrueSkill from finished events; teams '
            'without results this season start at the default rating.' : ''}',
        style: Theme.of(context)
            .textTheme
            .bodySmall
            ?.copyWith(color: glass.textSecondary),
      ),
    );
  }
}

// ───────────────────────────── small pieces ─────────────────────────────

/// Animates from 0 (or the previous value) to [value]. A changed [value] —
/// a live refresh — glides to the new number instead of jumping. [index]
/// staggers the entrance a little down a list. Reduce Motion: no animation.
class _Grow extends StatelessWidget {
  final double value;
  final int index;
  final Widget Function(double v) builder;

  const _Grow({required this.value, required this.builder, this.index = 0});

  @override
  Widget build(BuildContext context) {
    final reduce = MediaQuery.of(context).disableAnimations;
    return TweenAnimationBuilder<double>(
      tween: Tween<double>(begin: reduce ? value : 0, end: value),
      duration: reduce
          ? Duration.zero
          : Duration(milliseconds: 650 + 45 * index.clamp(0, 12)),
      curve: Curves.easeOutCubic,
      builder: (_, v, _) => builder(v),
    );
  }
}

class _RankChange extends StatelessWidget {
  final int? change; // positive = moving up

  const _RankChange(this.change);

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final glass = GlassPalette.of(context);
    final c = change;
    if (c == null || c == 0) {
      return Text('—',
          style: theme.textTheme.labelMedium?.copyWith(color: glass.textSecondary));
    }
    final up = c > 0;
    final color = VortexColors.onTint(
        context, up ? VortexColors.live : VortexColors.alertRed);
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(up ? Icons.arrow_upward_rounded : Icons.arrow_downward_rounded,
            size: 13, color: color),
        const SizedBox(width: 2),
        Text('${c.abs()}',
            style: theme.textTheme.labelMedium
                ?.copyWith(color: color, fontWeight: FontWeight.w800)),
      ],
    );
  }
}

class _AllianceTeamLine extends StatelessWidget {
  final String role; // 'C' captain / 'P' partner
  final ForecastTeam team;
  final String? name;
  final VoidCallback onTap;

  const _AllianceTeamLine({
    required this.role,
    required this.team,
    required this.name,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final glass = GlassPalette.of(context);
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(8),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 3),
        child: Row(
          children: [
            Container(
              width: 22,
              height: 22,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: theme.colorScheme.primary.withValues(alpha: 0.14),
                shape: BoxShape.circle,
              ),
              child: Text(role,
                  style: theme.textTheme.labelSmall?.copyWith(
                      color: theme.colorScheme.primary,
                      fontWeight: FontWeight.w800)),
            ),
            const SizedBox(width: 10),
            Expanded(child: TeamIdentity(number: team.number, name: name)),
            Text('#${team.projectedRank}',
                style: theme.textTheme.labelSmall
                    ?.copyWith(color: glass.textSecondary)),
          ],
        ),
      ),
    );
  }
}

/// "#1 seed 34% · captain 81% · likely #3–#9" under a standings row, from the
/// simulated rank distribution. Percentages say "<1%"/">99%" rather than
/// rounding to an impossible 0 or 100 while the outcome is still open.
class _OddsLine extends StatelessWidget {
  final RankOdds odds;
  final int captainSpots;

  /// No results this season yet — ranked at the default rating.
  final bool unrated;

  const _OddsLine(
      {required this.odds, required this.captainSpots, this.unrated = false});

  String _pct(double p) {
    if (p <= 0) return '0%';
    if (p >= 1) return '100%';
    if (p < 0.01) return '<1%';
    if (p > 0.99) return '>99%';
    return '${(p * 100).round()}%';
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final glass = GlassPalette.of(context);
    final range = odds.likelyBest == odds.likelyWorst
        ? '#${odds.likelyBest}'
        : '#${odds.likelyBest}–#${odds.likelyWorst}';
    final parts = <String>[
      if (unrated) 'no results yet this season',
      if (odds.first > 0) '#1 seed ${_pct(odds.first)}',
      if (captainSpots > 0) 'captain ${_pct(odds.captain)}',
      'likely $range',
    ];
    return Text(
      parts.join('  ·  '),
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: theme.textTheme.labelSmall?.copyWith(color: glass.textSecondary),
    );
  }
}
