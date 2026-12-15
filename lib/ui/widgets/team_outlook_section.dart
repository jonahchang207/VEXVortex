import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../layout/breakpoints.dart';
import '../../models/event.dart';
import '../../services/event_stats.dart';
import '../../services/team_outlook_service.dart';
import '../theme/colors.dart';
import 'board_motion.dart';
import 'common.dart';
import 'flap.dart';
import 'glass_container.dart';

/// The Outlook tab of a team: where the model rates the team this season,
/// how that rating moved event to event, and what it expects next — plus,
/// when they can be reached, the next event's forecast for this team (rank
/// odds, title odds) and its OPR/DPR/CCWM at its latest event.
///
/// Motion: headline numbers roll on [BoardStat] when the page opens; the
/// percentile gauge and the form line ease in under 300 ms. Reduce Motion
/// shows them at rest. Nothing here is red or green — a rating is not live.
class TeamOutlookSection extends StatelessWidget {
  final TeamOutlook outlook;
  final String seasonName;
  final void Function(VexEvent event) onOpenEvent;

  /// The next event's forecast reduced to this team (null result: the event
  /// can't be forecast yet). Omit to leave the panel out.
  final Future<TeamForecastView?>? nextForecast;

  /// OPR/DPR/CCWM at the team's latest finished event, and that event.
  final Future<TeamEventAdvanced?>? lastEventStats;
  final VexEvent? lastEvent;

  const TeamOutlookSection({
    super.key,
    required this.outlook,
    required this.seasonName,
    required this.onOpenEvent,
    this.nextForecast,
    this.lastEventStats,
    this.lastEvent,
  });

  @override
  Widget build(BuildContext context) {
    final o = outlook;
    return LayoutBuilder(builder: (context, constraints) {
      final wide = constraints.maxWidth >= 900;
      final left = <Widget>[
        _rating(context).staggeredAppear(context, 0),
        if (o.next != null) ...[
          const SectionHeader('Next event'),
          _next(context, o.next!).staggeredAppear(context, 1),
        ],
        if (nextForecast != null)
          _NextForecastPanel(
            future: nextForecast!,
            eventName: o.next?.event.name,
          ),
      ];
      final right = <Widget>[
        if (o.formValues.length >= 2) ...[
          if (wide) const SizedBox(height: 4) else const SectionHeader('Form'),
          _form(context).staggeredAppear(context, 2),
        ],
        if (lastEventStats != null && lastEvent != null)
          _LastEventPanel(
            future: lastEventStats!,
            event: lastEvent!,
            onOpenEvent: onOpenEvent,
          ),
        _footnote(context),
      ];
      return ListView(
        padding: EdgeInsets.fromLTRB(16, 12, 16, scrollEndPadding(context, 32)),
        children: [
          if (wide)
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(child: Column(children: left)),
                const SizedBox(width: 20),
                Expanded(child: Column(children: right)),
              ],
            )
          else ...[...left, ...right],
        ],
      );
    });
  }

  // ───────────────────────────── rating ─────────────────────────────

  Widget _rating(BuildContext context) {
    final theme = Theme.of(context);
    final glass = GlassPalette.of(context);
    final o = outlook;
    final r = o.rating;
    final pct = o.percentile;

    Widget stat(String caption, Widget value) => Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            DefaultTextStyle.merge(
              style: theme.textTheme.titleLarge
                  ?.copyWith(fontWeight: FontWeight.w800),
              child: value,
            ),
            const SizedBox(height: 2),
            Text(caption,
                style: theme.textTheme.labelSmall?.copyWith(
                    color: glass.textSecondary, letterSpacing: 0.8)),
          ],
        );

    return GlassContainer(
      emphasized: true,
      margin: const EdgeInsets.only(top: 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const SizedBox(height: 10),
          Text('${seasonName.toUpperCase()} TRUESKILL',
              style: theme.textTheme.labelMedium
                  ?.copyWith(color: glass.textSecondary)),
          const SizedBox(height: 6),
          if (r == null)
            Text(
              'Not rated yet — the team has no qualification results '
              'this season.',
              style: theme.textTheme.bodyMedium,
            )
          else ...[
            Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                BoardStat(r.conservative.toStringAsFixed(1),
                    style: theme.textTheme.displaySmall?.copyWith(
                        fontWeight: FontWeight.w800, letterSpacing: -1)),
                const SizedBox(width: 10),
                Flexible(
                  child: Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: Text(
                      'μ ${r.mu.toStringAsFixed(1)}  ·  σ ${r.sigma.toStringAsFixed(1)}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.labelMedium
                          ?.copyWith(color: glass.textSecondary),
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 14),
            Wrap(
              spacing: 28,
              runSpacing: 12,
              children: [
                if (o.rank != null)
                  stat('OF ${o.ratedTeams} TEAMS', BoardStat('#${o.rank}')),
                if (pct != null) stat('PERCENTILE', Text(_topLabel(pct))),
                stat('QUAL MATCHES', BoardStat('${o.played}')),
                if (o.formDelta != null)
                  stat('SINCE FIRST EVENT', _Delta(o.formDelta!)),
              ],
            ),
            if (pct != null) ...[
              const SizedBox(height: 14),
              _PercentileBar(pct),
            ],
          ],
        ],
      ),
    );
  }

  static String _topLabel(double pct) {
    final top = (1 - pct) * 100;
    if (top < 1) return 'TOP 1%';
    if (top >= 50) return 'BOTTOM ${(100 - top).ceil().clamp(1, 50)}%';
    return 'TOP ${top.ceil()}%';
  }

  // ───────────────────────────── form ─────────────────────────────

  Widget _form(BuildContext context) {
    final theme = Theme.of(context);
    final glass = GlassPalette.of(context);
    final form = outlook.form;
    final recent = form.reversed.take(6).toList();
    final value = theme.textTheme.titleSmall?.copyWith(
        fontWeight: FontWeight.w800,
        fontFeatures: const [FontFeature.tabularFigures()]);
    return GlassContainer(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
              outlook.formNow != null
                  ? 'Rating carried into each event, and now'
                  : 'Rating carried into each event',
              style: theme.textTheme.bodySmall
                  ?.copyWith(color: glass.textSecondary)),
          const SizedBox(height: 12),
          SizedBox(
            height: 120,
            child: _FormChart(values: outlook.formValues),
          ),
          const SizedBox(height: 10),
          if (outlook.formNow != null) ...[
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text('NOW',
                            style: theme.textTheme.labelLarge
                                ?.copyWith(fontWeight: FontWeight.w700)),
                        Text('after ${form.last.event.name}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.bodySmall
                                ?.copyWith(color: glass.textSecondary)),
                      ],
                    ),
                  ),
                  const SizedBox(width: 10),
                  Text(outlook.formNow!.conservative.toStringAsFixed(1),
                      style: value),
                ],
              ),
            ),
            Divider(height: 1, color: glass.border),
          ],
          for (final (i, p) in recent.indexed) ...[
            if (i > 0) Divider(height: 1, color: glass.border),
            InkWell(
              onTap: () => onOpenEvent(p.event),
              borderRadius: VortexShapes.droplet,
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 8),
                child: Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(p.event.name,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.bodyMedium),
                          Text(
                            p.played == 0
                                ? '${p.event.dateLabel} · first event, unrated going in'
                                : '${p.event.dateLabel} · ${p.played} matches before',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.bodySmall
                                ?.copyWith(color: glass.textSecondary),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 10),
                    Text(p.conservative.toStringAsFixed(1), style: value),
                  ],
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  // ───────────────────────────── next event ─────────────────────────────

  Widget _next(BuildContext context, NextEventOutlook n) {
    final theme = Theme.of(context);
    final glass = GlassPalette.of(context);

    Widget big(String caption, int value, String suffix) => Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            BoardStat('#$value',
                style: theme.textTheme.headlineSmall
                    ?.copyWith(fontWeight: FontWeight.w800)),
            Text('$caption$suffix',
                style: theme.textTheme.labelSmall?.copyWith(
                    color: glass.textSecondary, letterSpacing: 0.6)),
          ],
        );

    return GlassContainer(
      onTap: () => onOpenEvent(n.event),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(n.event.name,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.titleSmall
                        ?.copyWith(fontWeight: FontWeight.w700)),
              ),
              // The event is on today: the lamp is lit.
              if (n.live) ...[
                const Lamp(size: 8),
                const SizedBox(width: 6),
                Text('LIVE',
                    style: theme.textTheme.labelMedium?.copyWith(
                        color: theme.colorScheme.primary)),
              ],
            ],
          ),
          Text(n.event.dateLabel,
              style: theme.textTheme.bodySmall
                  ?.copyWith(color: glass.textSecondary)),
          const SizedBox(height: 14),
          Wrap(
            spacing: 28,
            runSpacing: 12,
            children: [
              if (n.projectedRank != null)
                big('PROJECTED FINISH', n.projectedRank!,
                    n.fieldSize > 0 ? ' OF ${n.fieldSize}' : ''),
              if (n.currentRank != null)
                big('RANKED NOW', n.currentRank!, ''),
              if (n.fieldRatingRank != null)
                big('RATING IN FIELD', n.fieldRatingRank!,
                    ' OF ${n.ratedInField} RATED'),
            ],
          ),
          const SizedBox(height: 10),
          Text(
            n.projectedRank != null
                ? 'Projection from the published schedule — open the event\'s '
                    'Forecast tab for alliances and title odds.'
                : 'No schedule yet, so this is how the team\'s season rating '
                    'compares with the registered teams. A projected finish '
                    'appears once matches are posted.',
            style: theme.textTheme.bodySmall
                ?.copyWith(color: glass.textSecondary),
          ),
        ],
      ),
    );
  }

  Widget _footnote(BuildContext context) {
    final theme = Theme.of(context);
    final glass = GlassPalette.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 18, 4, 0),
      child: Text(
        'Ratings are TrueSkill from qualification matches only; the headline '
        'number is the conservative score (μ − 3σ), which starts at 0 and '
        'rises as the team proves itself. The form line is the prediction '
        'model\'s own season rating at the start of each event, so it uses '
        'slightly different tuning from the leaderboard. OPR is the points a '
        'team adds to its alliance, DPR the points its opponents score, and '
        'CCWM (OPR − DPR) its contribution to the winning margin.',
        style: theme.textTheme.bodySmall?.copyWith(color: glass.textSecondary),
      ),
    );
  }
}

/// A stat on a panel: the number in the board's voice over its caption.
class _Figure extends StatelessWidget {
  final String value;
  final String caption;
  const _Figure(this.value, this.caption);

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final glass = GlassPalette.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        BoardStat(value,
            style: theme.textTheme.headlineSmall
                ?.copyWith(fontWeight: FontWeight.w800)),
        Text(caption,
            style: theme.textTheme.labelSmall
                ?.copyWith(color: glass.textSecondary, letterSpacing: 0.6)),
      ],
    );
  }
}

String _pct(double p) {
  if (p <= 0) return '0%';
  if (p >= 1) return '100%';
  if (p < 0.01) return '<1%';
  if (p > 0.99) return '>99%';
  return '${(p * 100).round()}%';
}

/// The next event's forecast for this team: rank odds, captain odds and,
/// when the team is projected into an alliance, that alliance's title odds.
/// Renders nothing while loading or when the event can't be forecast.
class _NextForecastPanel extends StatelessWidget {
  final Future<TeamForecastView?> future;
  final String? eventName;

  const _NextForecastPanel({required this.future, this.eventName});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final glass = GlassPalette.of(context);
    return FutureBuilder<TeamForecastView?>(
      future: future,
      builder: (context, snap) {
        final v = snap.data;
        if (v == null) return const SizedBox.shrink();
        final t = v.team;
        final odds = t.odds;
        final alliance = v.alliance;
        final range = odds == null
            ? null
            : odds.likelyBest == odds.likelyWorst
                ? '#${odds.likelyBest}'
                : '#${odds.likelyBest}–${odds.likelyWorst}';
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const SectionHeader('Next event forecast'),
            GlassContainer(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Wrap(
                    spacing: 28,
                    runSpacing: 12,
                    children: [
                      _Figure('#${t.projectedRank}',
                          'PROJECTED OF ${v.fieldSize}'),
                      if (range != null) _Figure(range, 'LIKELY RANGE'),
                      if (odds != null && odds.first > 0)
                        _Figure(_pct(odds.first), '#1 SEED'),
                      if (odds != null && odds.captain > 0)
                        _Figure(_pct(odds.captain), 'CAPTAIN SPOT'),
                      if (alliance != null)
                        _Figure(_pct(alliance.titleOdds), 'TITLE ODDS'),
                    ],
                  ),
                  const SizedBox(height: 10),
                  Text(
                    [
                      if (alliance != null)
                        v.isCaptain
                            ? 'Projected captain of alliance ${alliance.seed}, '
                                'picking ${alliance.partner.number}.'
                            : 'Projected pick of alliance ${alliance.seed} '
                                '(${alliance.captain.number}).'
                      else
                        'Not projected into an alliance.',
                      v.preSchedule
                          ? 'No schedule yet: simulated over random schedules '
                              'from season form.'
                          : 'From ${eventName ?? 'the event'}\'s schedule and '
                              'results so far.',
                    ].join(' '),
                    style: theme.textTheme.bodySmall
                        ?.copyWith(color: glass.textSecondary),
                  ),
                ],
              ),
            ),
          ],
        );
      },
    );
  }
}

/// OPR / DPR / CCWM at the team's latest finished event, with where its OPR
/// and CCWM ranked in that division.
class _LastEventPanel extends StatelessWidget {
  final Future<TeamEventAdvanced?> future;
  final VexEvent event;
  final void Function(VexEvent event) onOpenEvent;

  const _LastEventPanel({
    required this.future,
    required this.event,
    required this.onOpenEvent,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final glass = GlassPalette.of(context);
    return FutureBuilder<TeamEventAdvanced?>(
      future: future,
      builder: (context, snap) {
        final a = snap.data;
        if (a == null) return const SizedBox.shrink();
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const SectionHeader('Latest event'),
            GlassContainer(
              onTap: () => onOpenEvent(event),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(event.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.titleSmall),
                  const SizedBox(height: 12),
                  Wrap(
                    spacing: 28,
                    runSpacing: 12,
                    children: [
                      _Figure(a.stats.opr.toStringAsFixed(1),
                          'OPR · #${a.oprRank} OF ${a.teams}'),
                      _Figure(a.stats.dpr.toStringAsFixed(1), 'DPR'),
                      _Figure(
                          '${a.stats.ccwm >= 0 ? '+' : '−'}'
                              '${a.stats.ccwm.abs().toStringAsFixed(1)}',
                          'CCWM · #${a.ccwmRank} OF ${a.teams}'),
                      _Figure('${a.stats.matches}', 'QUAL MATCHES'),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Text('Computed from that division\'s qualification results.',
                      style: theme.textTheme.bodySmall
                          ?.copyWith(color: glass.textSecondary)),
                ],
              ),
            ),
          ],
        );
      },
    );
  }
}

/// Eases a gauge to [value] in under 300 ms; Reduce Motion shows it at rest.
/// Numbers never count up — they roll on [BoardStat].
class Grow extends StatelessWidget {
  final double value;
  final Widget Function(double v) builder;

  const Grow({super.key, required this.value, required this.builder});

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

class _Delta extends StatelessWidget {
  final double delta;
  const _Delta(this.delta);

  @override
  Widget build(BuildContext context) {
    final glass = GlassPalette.of(context);
    final up = delta >= 0;
    // Steel: the arrow and ink weight say which way, not red or green.
    final color = up ? glass.textPrimary : glass.textSecondary;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(up ? Icons.trending_up_rounded : Icons.trending_down_rounded,
            size: 20, color: color),
        const SizedBox(width: 4),
        Text('${up ? '+' : '−'}${delta.abs().toStringAsFixed(1)}',
            style: TextStyle(
                color: color,
                fontWeight: up ? FontWeight.w800 : FontWeight.w600)),
      ],
    );
  }
}

/// A slim flat gauge with the fill at the team's percentile.
class _PercentileBar extends StatelessWidget {
  final double pct;
  const _PercentileBar(this.pct);

  @override
  Widget build(BuildContext context) {
    final glass = GlassPalette.of(context);
    return Grow(
      value: pct,
      builder: (v) => ClipRRect(
        borderRadius: VortexShapes.chip,
        child: Stack(
          children: [
            Container(height: 8, color: glass.border),
            FractionallySizedBox(
              widthFactor: v.clamp(0.0, 1.0),
              // Flat letter white — no gradient on a panel.
              child: Container(height: 8, color: glass.textPrimary),
            ),
          ],
        ),
      ),
    );
  }
}

/// The form line: eases in left to right, dots at each event, the latest
/// point emphasised.
class _FormChart extends StatelessWidget {
  final List<double> values;
  const _FormChart({required this.values});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final glass = GlassPalette.of(context);
    final reduce = MediaQuery.of(context).disableAnimations;
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: reduce ? 1 : 0, end: 1),
      duration: reduce ? Duration.zero : const Duration(milliseconds: 300),
      curve: Curves.easeOutCubic,
      builder: (context, t, _) => CustomPaint(
        size: Size.infinite,
        painter: _FormPainter(
          values: values,
          progress: t,
          line: glass.textPrimary,
          grid: glass.border,
          label: glass.textSecondary,
          labelStyle: theme.textTheme.labelSmall,
        ),
      ),
    );
  }
}

class _FormPainter extends CustomPainter {
  final List<double> values;
  final double progress;
  final Color line, grid, label;
  final TextStyle? labelStyle;

  _FormPainter({
    required this.values,
    required this.progress,
    required this.line,
    required this.grid,
    required this.label,
    required this.labelStyle,
  });

  @override
  void paint(Canvas canvas, Size size) {
    if (values.length < 2) return;
    var lo = values.reduce(math.min), hi = values.reduce(math.max);
    if (hi - lo < 2) {
      final mid = (hi + lo) / 2;
      lo = mid - 1;
      hi = mid + 1;
    }
    const padL = 4.0, padR = 34.0, padT = 10.0, padB = 10.0;
    final w = size.width - padL - padR, h = size.height - padT - padB;
    Offset at(int i) => Offset(
          padL + w * i / (values.length - 1),
          padT + h * (1 - (values[i] - lo) / (hi - lo)),
        );

    // Faint guides at the top and bottom of the range, labelled.
    final guide = Paint()
      ..color = grid
      ..strokeWidth = 1;
    for (final (y, v) in [(padT, hi), (padT + h, lo)]) {
      canvas.drawLine(Offset(padL, y), Offset(padL + w, y), guide);
      final tp = TextPainter(
        text: TextSpan(
            text: v.toStringAsFixed(0),
            style: labelStyle?.copyWith(color: label)),
        textDirection: TextDirection.ltr,
      )..layout();
      tp.paint(canvas, Offset(size.width - tp.width, y - tp.height / 2));
    }

    final pts = [for (var i = 0; i < values.length; i++) at(i)];
    final path = Path()..moveTo(pts.first.dx, pts.first.dy);
    for (var i = 1; i < pts.length; i++) {
      final a = pts[i - 1], b = pts[i];
      final mx = (a.dx + b.dx) / 2;
      path.cubicTo(mx, a.dy, mx, b.dy, b.dx, b.dy);
    }

    final revealX = padL + w * progress;
    canvas.save();
    canvas.clipRect(Rect.fromLTRB(0, 0, revealX + 6, size.height));

    // A flat, faint fill under the line (no gradient on a panel).
    final fill = Path.from(path)
      ..lineTo(pts.last.dx, padT + h)
      ..lineTo(pts.first.dx, padT + h)
      ..close();
    canvas.drawPath(fill, Paint()..color = line.withValues(alpha: 0.08));
    canvas.drawPath(
      path,
      Paint()
        ..color = line
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2
        ..strokeCap = StrokeCap.round,
    );
    for (var i = 0; i < pts.length; i++) {
      if (pts[i].dx > revealX + 1) break;
      final last = i == pts.length - 1;
      canvas.drawCircle(pts[i], last ? 4.5 : 3, Paint()..color = line);
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(_FormPainter old) =>
      old.progress != progress ||
      old.values != values ||
      old.line != line ||
      old.grid != grid;
}
