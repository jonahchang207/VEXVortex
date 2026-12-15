import 'package:flutter/material.dart';

import '../layout/breakpoints.dart';
import '../../services/forecast_service.dart';
import '../../utils/trueskill.dart';
import '../theme/colors.dart';
import 'board_motion.dart';
import 'common.dart';
import 'glass_container.dart';
import 'leaderboard_tile.dart';

/// The Forecast tab of an event: projected standings, alliances, title odds
/// and the next matches — all from the same engine as the match win-bars.
///
/// Motion is the board's: headline numbers roll on [BoardStat] when the page
/// opens, gauges grow to their value in under 300 ms ([_Grow]) and glide on
/// a live refresh, rows fall open via their grouped board. Nothing is lit
/// here — a forecast is neither live nor selected. With Reduce Motion on,
/// values simply appear.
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

    // Headline numbers roll in on the board's drum when the page opens
    // (BoardStat); a live refresh just shows the new value.
    final tiles = <Widget>[
      tile('TEAMS', BoardStat('${f.standings.length}')),
      if (f.preSchedule)
        tile('WITH SEASON FORM',
            BoardStat('${f.ratedTeams}/${f.standings.length}'))
      else
        tile('PLAYED', BoardStat('${f.matchesPlayed}/${f.matchesTotal}')),
      tile(
        'PROJECTED #1',
        Text(seed1?.number ?? '—',
            maxLines: 1, overflow: TextOverflow.ellipsis),
        sub: seed1 == null ? null : widget.names[seed1.teamId],
      ),
      if (fav != null)
        tile(
          'TITLE ODDS',
          BoardStat('${(fav.titleOdds * 100).round()}%'),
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
              const IconChip(icon: Icons.auto_graph_rounded),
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
            _SteelNote(
              icon: Icons.shuffle_rounded,
              text: 'Odds simulate random schedules of ~${f.assumedMatches} '
                  'qualification matches each'
                  '${widget.multiDivisionField ? ', with every division together' : ''}. '
                  'Switches to the real schedule once it is published.',
            ),
          ] else ...[
            const SizedBox(height: 14),
            // Schedule progress: a steel gauge (green is for what is live,
            // red for what is selected).
            _Grow(
              value: progress,
              builder: (v) => _Bar(value: v, height: 5),
            ),
          ],
          if (f.eliminationsPlayed > 0 && f.alliances.isNotEmpty) ...[
            const SizedBox(height: 12),
            const _SteelNote(
              icon: Icons.flag_rounded,
              text: 'Eliminations have begun — alliances and title odds '
                  'below are the pre-bracket expectation.',
            ),
          ],
          if (record != null && record.total > 0) ...[
            const SizedBox(height: 12),
            _SteelNote(
              icon: Icons.verified_rounded,
              text: 'Called ${record.correct} of ${record.total} matches '
                  '(${(record.accuracy * 100).round()}%) before they were '
                  'played',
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
                      value: 0.12 + 0.88 * ((t.rating - minR) / span),
                      builder: (v) => _Bar(value: v, height: 4),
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
        ),
        ),
      if (f.standings.length > _collapsedRows)
        Center(
          child: TextButton(
            style: TextButton.styleFrom(foregroundColor: glass.textPrimary),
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
      // One board, a row per alliance (not a stack of cards).
      for (final (i, a) in f.alliances.indexed)
        GroupedRow(
          index: i,
          count: f.alliances.length,
          child: GlassContainer(
          padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
          bevel: 10,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text('ALLIANCE ${a.seed}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.labelSmall?.copyWith(
                            color: glass.textSecondary, letterSpacing: 1.2)),
                  ),
                  const SizedBox(width: 8),
                  Text(
                    '${_pct(a.titleOdds)} TO WIN',
                    maxLines: 1,
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: glass.textPrimary,
                      fontWeight: FontWeight.w800,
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
              // Green belongs to the connection dot alone: strength is a
              // letter-white gauge on the frame rule.
              _Grow(
                value: top <= 0 ? 0 : (a.strength / top).clamp(0.0, 1.0),
                builder: (v) => _Bar(value: v, height: 5, strong: true),
              ),
              const SizedBox(height: 4),
              Text('COMBINED STRENGTH ${a.strength.toStringAsFixed(1)}',
                  style: theme.textTheme.labelSmall
                      ?.copyWith(color: glass.textSecondary)),
            ],
          ),
        ),
        ),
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
                        style: theme.textTheme.labelLarge
                            ?.copyWith(fontWeight: FontWeight.w700),
                      ),
                    ),
                    Expanded(
                      child: _Grow(
                        value: maxOdds <= 0 ? 0 : a.titleOdds / maxOdds,
                        builder: (v) =>
                            _Bar(value: v, height: 10, strong: i == 0),
                      ),
                    ),
                    SizedBox(
                      width: 52,
                      child: Text(
                        _pct(a.titleOdds),
                        textAlign: TextAlign.end,
                        style: theme.textTheme.labelMedium?.copyWith(
                          color: glass.textSecondary,
                          fontFeatures: const [FontFeature.tabularFigures()],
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
        GroupedRow(
          index: i,
          count: f.upcoming.length,
          child: GlassContainer(
          padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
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
              // Alliances behind their 3 px rules, numbers in ink (the
              // Alliance Rule: red/blue mark the alliance, not the text).
              Row(
                children: [
                  Container(
                      width: 3, height: 16, color: VortexColors.allianceRed),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(teams(u.match.red!.teams),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.labelLarge?.copyWith(
                            color: glass.textPrimary,
                            fontWeight: FontWeight.w700)),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(teams(u.match.blue!.teams),
                        maxLines: 1,
                        textAlign: TextAlign.end,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.labelLarge?.copyWith(
                            color: glass.textPrimary,
                            fontWeight: FontWeight.w700)),
                  ),
                  const SizedBox(width: 6),
                  Container(
                      width: 3, height: 16, color: VortexColors.allianceBlue),
                ],
              ),
              const SizedBox(height: 8),
              _Grow(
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
        ),
        ),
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

/// "34%", "<1%", ">99%": a probability that never rounds to an impossible 0
/// or 100 while the outcome is open.
String _pct(double p) {
  if (p <= 0) return '0%';
  if (p >= 1) return '100%';
  if (p < 0.01) return '<1%';
  if (p > 0.99) return '>99%';
  return '${(p * 100).round()}%';
}

/// Grows a gauge from 0 (or its previous value) to [value]: ease-out,
/// under 300 ms — a live refresh glides rather than jumps. Numbers never
/// count up here; they roll on [BoardStat]. Reduce Motion: no animation.
class _Grow extends StatelessWidget {
  final double value;
  final Widget Function(double v) builder;

  const _Grow({required this.value, required this.builder});

  @override
  Widget build(BuildContext context) {
    final reduce = MediaQuery.of(context).disableAnimations;
    return TweenAnimationBuilder<double>(
      tween: Tween<double>(begin: reduce ? value : 0, end: value),
      duration: reduce ? Duration.zero : const Duration(milliseconds: 280),
      curve: Curves.easeOutCubic,
      builder: (_, v, _) => builder(v),
    );
  }
}

/// A flat steel gauge on the frame rule: steel-light fill, or letter white
/// when [strong]. No red (not selected), no green (not live).
class _Bar extends StatelessWidget {
  final double value;
  final double height;
  final bool strong;

  const _Bar({required this.value, required this.height, this.strong = false});

  @override
  Widget build(BuildContext context) {
    final glass = GlassPalette.of(context);
    return ClipRRect(
      borderRadius: VortexShapes.chip,
      child: LinearProgressIndicator(
        value: value.clamp(0.0, 1.0),
        minHeight: height,
        backgroundColor: glass.border,
        valueColor: AlwaysStoppedAnimation(
            strong ? glass.textPrimary : glass.textSecondary),
      ),
    );
  }
}

/// A steel note chip (an untinted plate with steel ink): context about the
/// forecast, which is neither live nor selected, so never red or green.
class _SteelNote extends StatelessWidget {
  final IconData icon;
  final String text;

  const _SteelNote({required this.icon, required this.text});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final glass = GlassPalette.of(context);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        borderRadius: VortexShapes.chip,
        border: Border.all(color: glass.border),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 14, color: glass.textSecondary),
          const SizedBox(width: 6),
          Flexible(
            child: Text(text,
                style: theme.textTheme.labelMedium
                    ?.copyWith(color: glass.textPrimary)),
          ),
        ],
      ),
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
    // Steel, not red/green: the arrow and ink weight carry the direction.
    final color = up ? glass.textPrimary : glass.textSecondary;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(up ? Icons.arrow_upward_rounded : Icons.arrow_downward_rounded,
            size: 13, color: color),
        const SizedBox(width: 2),
        Text('${c.abs()}',
            style: theme.textTheme.labelMedium?.copyWith(
                color: color,
                fontWeight: up ? FontWeight.w800 : FontWeight.w600)),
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
      borderRadius: VortexShapes.droplet,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 3),
        child: Row(
          children: [
            // C / P on a steel cell (circles are reserved for the lamp and
            // the connection dot).
            Container(
              width: 22,
              height: 22,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: glass.fillStrong,
                borderRadius: VortexShapes.chip,
                border: Border.all(color: glass.border),
              ),
              child: Text(role,
                  style: theme.textTheme.labelSmall?.copyWith(
                      color: glass.textPrimary, fontWeight: FontWeight.w800)),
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
