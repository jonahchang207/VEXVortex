import 'package:flutter/material.dart';

import '../../../models/live_event_data.dart';
import '../../../models/match.dart';
import '../../../models/scout_note.dart';
import '../../../services/forecast_service.dart';
import '../../../services/tournament_brief.dart';
import '../../../utils/date_helpers.dart';
import '../../theme/colors.dart';
import '../flap.dart';
import '../glass_container.dart';
import '../leaderboard_tile.dart';
import '../scouting.dart';
import 'ticking.dart';

// The live board's panels. Every number is Barlow Condensed (the theme's
// label/title styles), sentences are Barlow body, panels are steel, lists are
// one grouped board, and amber appears only for what is on field / live /
// yours: the lamp, ON FIELD / QUEUE NOW, your rank on its flaps.

TextStyle? _caption(BuildContext context) =>
    Theme.of(context).textTheme.labelMedium?.copyWith(
          letterSpacing: 1.6,
          color: GlassPalette.of(context).textSecondary,
        );

TextStyle? _body(BuildContext context) => Theme.of(context)
    .textTheme
    .bodyMedium
    ?.copyWith(color: GlassPalette.of(context).textSecondary);

/// A probability as a board percentage: never a flat 0 % or 100 %.
String pctLabel(double p) {
  if (p < 0.01) return '<1%';
  if (p > 0.99) return '>99%';
  return '${(p * 100).round()}%';
}

String _fixed(double? v, {bool signed = false}) {
  if (v == null) return '—';
  final s = v.toStringAsFixed(1);
  return signed && v > 0 ? '+$s' : s;
}

String _field(String? f) {
  final s = (f ?? '').trim();
  if (s.isEmpty) return '';
  return int.tryParse(s) != null ? 'FIELD $s' : s.toUpperCase();
}

/// The 3 px alliance rule in front of a team or alliance. Red and blue mean
/// the VEX alliances and nothing else.
class AllianceRule extends StatelessWidget {
  final String? color;
  final double height;

  const AllianceRule(this.color, {super.key, this.height = 18});

  @override
  Widget build(BuildContext context) => Container(
        width: 3,
        height: height,
        color: switch (color) {
          'red' => VortexColors.allianceRed,
          'blue' => VortexColors.allianceBlue,
          _ => GlassPalette.of(context).border,
        },
      );
}

/// A steel level-tag plate: YOU, PARTNER, PICKS YOU.
class BoardTag extends StatelessWidget {
  final String text;

  const BoardTag(this.text, {super.key});

  @override
  Widget build(BuildContext context) {
    final glass = GlassPalette.of(context);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
      decoration: BoxDecoration(
        borderRadius: VortexShapes.chip,
        border: Border.all(color: glass.border),
      ),
      child: Text(
        text,
        style: Theme.of(context)
            .textTheme
            .labelSmall
            ?.copyWith(color: glass.textSecondary),
      ),
    );
  }
}

/// A caption over a value, the unit of the lead panel's strips.
class _Block extends StatelessWidget {
  final String caption;
  final Widget value;
  final String? sub;
  final Color? subColor;

  const _Block(this.caption, this.value, {this.sub, this.subColor});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final glass = GlassPalette.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(caption, style: _caption(context)),
        const SizedBox(height: 6),
        value,
        if (sub != null) ...[
          const SizedBox(height: 6),
          Text(
            sub!,
            style: theme.textTheme.labelMedium
                ?.copyWith(color: subColor ?? glass.textSecondary),
          ),
        ],
      ],
    );
  }
}

// ───────────────────────────── NEXT MATCH ─────────────────────────────

/// The lead panel: my next match on flaps with a minute-resolution
/// countdown, how many matches are ahead and on which field, the division's
/// pace, and my rank / record / odds underneath.
class NextMatchPanel extends StatelessWidget {
  final LiveEventData data;
  final TournamentBrief? brief;
  final String? teamNumber;

  const NextMatchPanel({
    super.key,
    required this.data,
    required this.brief,
    this.teamNumber,
  });

  @override
  Widget build(BuildContext context) {
    final glass = GlassPalette.of(context);
    final b = brief;
    final next = b?.next;
    return GlassContainer(
      emphasized: true,
      padding: const EdgeInsets.fromLTRB(18, 16, 18, 18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(child: Text('NEXT MATCH', style: _caption(context))),
              if (teamNumber != null)
                Text(teamNumber!.toUpperCase(), style: _caption(context)),
            ],
          ),
          const SizedBox(height: 12),
          if (b == null)
            Text('Reading the schedule…', style: _body(context))
          else if (next == null)
            _NoNextMatch(brief: b, teamNumber: teamNumber)
          else
            _NextMatchClock(brief: b, match: next),
          const SizedBox(height: 16),
          Container(height: 1, color: glass.border),
          const SizedBox(height: 14),
          _StandingStrip(data: data, brief: b),
        ],
      ),
    );
  }
}

/// The time-dependent part of the lead panel — the only piece on a timer.
class _NextMatchClock extends StatelessWidget {
  final TournamentBrief brief;
  final VexMatch match;

  const _NextMatchClock({required this.brief, required this.match});

  String _queueLine() {
    final ahead = brief.matchesAhead;
    final onField = match.started != null && !match.hasResult;
    return [
      if (onField)
        'PLAYING NOW'
      else if (ahead != null)
        ahead == 0
            ? 'NEXT UP'
            : ahead == 1
                ? '1 MATCH AHEAD'
                : '$ahead MATCHES AHEAD',
      if (_field(match.field).isNotEmpty) _field(match.field),
    ].join(' · ');
  }

  String _timingLine() {
    final slot = match.scheduled;
    final pace = brief.pace;
    if (slot == null) return 'NO SCHEDULED TIME · ${pace.label}';
    final eta = brief.nextEta;
    return [
      'SCHEDULED ${DateHelpers.time(slot).toUpperCase()}',
      if (eta != null && pace.known && !pace.onTime)
        'ETA ${DateHelpers.time(eta).toUpperCase()}',
      pace.label,
    ].join(' · ');
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final glass = GlassPalette.of(context);
    return Ticking(
      builder: (context, now) {
        final state = NextMatchClock.state(
          match: match,
          matchesAhead: brief.matchesAhead,
          eta: brief.nextEta,
          now: now,
        );
        final countdown = state == NextMatchState.onField
            ? (value: 'NOW', unit: 'ON FIELD')
            : NextMatchClock.countdown(brief.nextEta, now);
        final lit = state.lit;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      FlapText(match.shortCode,
                          size: 26, minCells: 4, padLeft: false),
                      const SizedBox(height: 10),
                      Row(
                        children: [
                          if (lit) ...[
                            const Lamp(size: 9),
                            const SizedBox(width: 6),
                          ],
                          Text(
                            state.label,
                            style: lit
                                ? theme.textTheme.titleSmall?.copyWith(
                                    color: theme.colorScheme.primary)
                                : theme.textTheme.labelLarge
                                    ?.copyWith(color: glass.textSecondary),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 12),
                Column(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    FlapText(
                      countdown.value,
                      size: 26,
                      minCells: 4,
                      ink: lit ? VortexColors.live : null,
                    ),
                    const SizedBox(height: 10),
                    Text(countdown.unit, style: _caption(context)),
                  ],
                ),
              ],
            ),
            const SizedBox(height: 14),
            Text(_queueLine(),
                style: theme.textTheme.labelLarge
                    ?.copyWith(color: glass.textPrimary, letterSpacing: 1.2)),
            const SizedBox(height: 4),
            Text(_timingLine(),
                style: theme.textTheme.labelMedium
                    ?.copyWith(color: glass.textSecondary)),
          ],
        );
      },
    );
  }
}

class _NoNextMatch extends StatelessWidget {
  final TournamentBrief brief;
  final String? teamNumber;

  const _NoNextMatch({required this.brief, this.teamNumber});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final who = teamNumber ?? 'your team';
    final (title, body) = brief.qualsComplete
        ? (
            'QUALS COMPLETE',
            'Every qualification match is played. Alliance selection is '
                'next — the outlook below says who is likely to pick whom.',
          )
        : (
            'NOTHING SCHEDULED',
            'No upcoming match for $who in this division yet. The schedule '
                'may not be posted, or the next round hasn\'t been drawn.',
          );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(title, style: theme.textTheme.headlineSmall),
        const SizedBox(height: 4),
        Text(body, style: _body(context)),
      ],
    );
  }
}

/// Rank (amber flaps: it is yours and live), its latest move, record, and
/// the model's odds for the next match.
class _StandingStrip extends StatelessWidget {
  final LiveEventData data;
  final TournamentBrief? brief;

  const _StandingStrip({required this.data, required this.brief});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final glass = GlassPalette.of(context);
    final ranking = data.rankingFor(data.teamId);
    final rank = ranking != null && ranking.rank > 0 ? ranking.rank : null;
    final move = data.rankMove;
    final field = data.rankings.length;
    final moveText = move == null || rank == null
        ? null
        : move.delta > 0
            ? '▲${move.delta} FROM #${move.from}'
            : '▼${-move.delta} FROM #${move.from}';
    final win = brief?.brief?.winProbability;
    return Wrap(
      spacing: 32,
      runSpacing: 14,
      children: [
        _Block(
          field > 0 ? 'RANK OF $field' : 'RANK',
          FlapText(rank == null ? '–' : '$rank',
              size: 22, minCells: 2, ink: VortexColors.live),
          sub: moveText ?? (rank == null ? 'NOT RANKED YET' : 'NO MOVE YET'),
          // Up reads in full ink, down in steel: direction, not a hue.
          subColor: move != null && move.delta > 0 ? glass.textPrimary : null,
        ),
        _Block(
          'RECORD',
          Text(ranking?.record ?? '0-0-0',
              style: theme.textTheme.headlineSmall),
          sub: ranking == null
              ? 'W-L-T'
              : 'WP ${ranking.wp} · AP ${ranking.ap} · SP ${ranking.sp}',
        ),
        if (win != null)
          _Block(
            'WIN ${brief!.next!.shortCode}',
            FlapText(pctLabel(win), size: 22, minCells: 3),
            sub: 'MODEL ODDS',
          ),
      ],
    );
  }
}

// ───────────────────────────── MATCH BRIEF ─────────────────────────────

/// The four teams of my next match as one board: my alliance first (me,
/// then my partner), each behind its alliance rule, with rank, record,
/// TrueSkill (conservative), OPR and CCWM from this event's quals.
class MatchBriefBoard extends StatelessWidget {
  final MatchBrief brief;
  final Map<int, String> names;
  final void Function(int teamId)? onOpenTeam;

  /// The scouts' summary of a team, for the badge beside its name.
  final ScoutSummary? Function(int teamId)? scoutOf;

  const MatchBriefBoard({
    super.key,
    required this.brief,
    required this.names,
    this.onOpenTeam,
    this.scoutOf,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final glass = GlassPalette.of(context);
    final win = brief.winProbability;
    final color = brief.myColor;
    final summary = Padding(
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
      child: Row(
        children: [
          AllianceRule(color),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              color == null
                  ? brief.match.shortCode
                  : '${brief.match.shortCode} · YOU ARE ${color.toUpperCase()}',
              style: theme.textTheme.labelLarge
                  ?.copyWith(color: glass.textPrimary, letterSpacing: 1.2),
            ),
          ),
          if (win != null) ...[
            Text('WIN', style: _caption(context)),
            const SizedBox(width: 8),
            FlapText(pctLabel(win), size: 18, minCells: 3),
          ] else
            Text('NO ODDS YET', style: _caption(context)),
        ],
      ),
    );
    return GroupedColumn(
      children: [
        summary,
        for (final t in [...brief.mine, ...brief.opponents])
          _BriefTeamRow(
            team: t,
            name: names[t.teamId],
            scout: scoutOf?.call(t.teamId),
            onTap: onOpenTeam == null ? null : () => onOpenTeam!(t.teamId),
          ),
      ],
    );
  }
}

class _BriefTeamRow extends StatelessWidget {
  final BriefTeam team;
  final String? name;
  final ScoutSummary? scout;
  final VoidCallback? onTap;

  const _BriefTeamRow({required this.team, this.name, this.scout, this.onTap});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final glass = GlassPalette.of(context);
    final t = team;
    final tag = t.isMe
        ? const BoardTag('YOU')
        : t.isPartner
            ? const BoardTag('PARTNER')
            : null;
    return GlassContainer(
      onTap: onTap,
      emphasized: t.isMe,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      child: LayoutBuilder(
        builder: (context, box) {
          final identity = TeamIdentity(number: t.number, name: name);
          if (box.maxWidth >= 560) {
            return Row(
              children: [
                AllianceRule(t.color),
                const SizedBox(width: 10),
                Expanded(child: identity),
                ScoutBadge(scout),
                const SizedBox(width: 8),
                if (tag != null) ...[tag, const SizedBox(width: 8)],
                StatCell(t.rank == null ? '—' : '#${t.rank}',
                    caption: 'rank', width: 56),
                StatCell(t.record ?? '—', caption: 'W-L-T', width: 76),
                StatCell(_fixed(t.trueSkill), caption: 'TrueSkill', width: 72),
                StatCell(_fixed(t.opr), caption: 'OPR', width: 60),
                StatCell(_fixed(t.ccwm, signed: true),
                    caption: 'CCWM', width: 64),
              ],
            );
          }
          return Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: AllianceRule(t.color),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Flexible(child: identity),
                        if (tag != null) ...[const SizedBox(width: 8), tag],
                        const SizedBox(width: 8),
                        ScoutBadge(scout),
                      ],
                    ),
                    const SizedBox(height: 3),
                    Text(
                      [
                        t.record ?? '0-0-0',
                        'TS ${_fixed(t.trueSkill)}',
                        'OPR ${_fixed(t.opr)}',
                        'CCWM ${_fixed(t.ccwm, signed: true)}',
                      ].join(' · '),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.labelMedium
                          ?.copyWith(color: glass.textSecondary),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Text(t.rank == null ? '—' : '#${t.rank}',
                  style: theme.textTheme.titleMedium),
            ],
          );
        },
      ),
    );
  }
}

// ───────────────────────────── MY MATCHES ─────────────────────────────

/// My next few matches: code on flaps, partner and opponents behind my
/// alliance's rule, likely start, my win odds and expected win points.
class MyMatchesBoard extends StatelessWidget {
  final List<MyMatchOutlook> matches;

  /// The board's first line: quals left and the win points they're worth.
  final String? summary;

  const MyMatchesBoard({super.key, required this.matches, this.summary});

  @override
  Widget build(BuildContext context) => GroupedColumn(children: [
        if (summary != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 10, 16, 8),
            child: Text(summary!, style: _caption(context)),
          ),
        for (final m in matches) _MyMatchRow(m),
      ]);
}

class _MyMatchRow extends StatelessWidget {
  final MyMatchOutlook m;

  const _MyMatchRow(this.m);

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final glass = GlassPalette.of(context);
    final partners = m.partners, opponents = m.opponents;
    final when = m.eta == null ? 'TBD' : DateHelpers.time(m.eta!).toUpperCase();
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
      child: Row(
        children: [
          ConstrainedBox(
            constraints: const BoxConstraints(minWidth: 70),
            child: FlapText(m.match.shortCode,
                size: 16, minCells: 3, padLeft: false),
          ),
          const SizedBox(width: 10),
          AllianceRule(m.myColor, height: 32),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  partners.isEmpty ? 'NO PARTNER' : 'WITH ${partners.join(' · ')}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.titleSmall,
                ),
                Text(
                  'VS ${opponents.join(' · ')}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.labelMedium
                      ?.copyWith(color: glass.textSecondary),
                ),
              ],
            ),
          ),
          const SizedBox(width: 10),
          // Yields width before the teams do: it is the shorter column.
          Flexible(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Text(
                  m.winProbability == null
                      ? 'WIN —'
                      : 'WIN ${pctLabel(m.winProbability!)}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.titleSmall,
                ),
                Text(
                  [
                    when,
                    if (m.expectedWp != null)
                      '+${m.expectedWp!.toStringAsFixed(1)} WP',
                  ].join(' · '),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.labelMedium
                      ?.copyWith(color: glass.textSecondary),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

// ───────────────────────────── PROJECTION ─────────────────────────────

/// Where I stand now (amber flaps — mine, live) and where the model expects
/// me to finish, with the simulated odds behind it.
class ProjectionPanel extends StatelessWidget {
  final ProjectionOutlook? projection;
  final bool predictive;

  const ProjectionPanel({
    super.key,
    required this.projection,
    required this.predictive,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final glass = GlassPalette.of(context);
    final p = projection;
    if (p == null) {
      return GlassContainer(
        child: Text(
          predictive
              ? 'No projection for your team yet — it appears once you are '
                  'in the standings.'
              : 'Too early to project. Projections start once there are '
                  'skills scores or about ten match results.',
          style: _body(context),
        ),
      );
    }
    final odds = p.odds;
    return GlassContainer(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Wrap(
            spacing: 28,
            runSpacing: 14,
            crossAxisAlignment: WrapCrossAlignment.end,
            children: [
              _Block(
                'NOW',
                FlapText(
                    p.currentRank == null || p.currentRank! <= 0
                        ? '–'
                        : '${p.currentRank}',
                    size: 22,
                    minCells: 2,
                    ink: VortexColors.live),
              ),
              _Block(
                'PROJECTED',
                FlapText('${p.projectedRank}', size: 22, minCells: 2),
              ),
              _Block(
                'FINAL WP',
                Text(p.expectedFinalWp.toStringAsFixed(1),
                    style: theme.textTheme.headlineSmall),
              ),
            ],
          ),
          if (odds != null) ...[
            const SizedBox(height: 14),
            Container(height: 1, color: glass.border),
            const SizedBox(height: 12),
            Wrap(
              spacing: 28,
              runSpacing: 10,
              children: [
                _Block(
                  '#1 SEED',
                  Text(pctLabel(odds.first),
                      style: theme.textTheme.titleLarge),
                ),
                if (p.captainSpots > 0)
                  _Block(
                    'TOP ${p.captainSpots} (CAPTAIN)',
                    Text(pctLabel(odds.captain),
                        style: theme.textTheme.titleLarge),
                  ),
                _Block(
                  'LIKELY FINISH',
                  Text(
                    odds.likelyBest == odds.likelyWorst
                        ? '#${odds.likelyBest}'
                        : '#${odds.likelyBest}–#${odds.likelyWorst}',
                    style: theme.textTheme.titleLarge,
                  ),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}

// ───────────────────────────── SKILLS ─────────────────────────────

class SkillsPanel extends StatelessWidget {
  final SkillsOutlook? skills;
  final String? teamNumber;

  const SkillsPanel({super.key, required this.skills, this.teamNumber});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final s = skills;
    if (s == null) {
      return GlassContainer(
        child: Text(
          'No skills runs for ${teamNumber ?? 'your team'} at this event yet.',
          style: _body(context),
        ),
      );
    }
    final st = s.standing;
    return GlassContainer(
      child: Wrap(
        spacing: 32,
        runSpacing: 14,
        children: [
          _Block('SKILLS RANK', FlapText('${s.rank}', size: 22, minCells: 2),
              sub: 'OF ${s.of}'),
          _Block(
            'BEST COMBINED',
            Text('${st.combined}', style: theme.textTheme.headlineSmall),
            sub: 'DRIVER ${st.driverBest} · AUTO ${st.programmingBest}',
          ),
          _Block(
            'RUNS',
            Text('${st.driverAttempts + st.programmingAttempts}',
                style: theme.textTheme.headlineSmall),
            sub: 'DRIVER ${st.driverAttempts} · AUTO ${st.programmingAttempts}',
          ),
        ],
      ),
    );
  }
}

// ───────────────────────── ALLIANCE SELECTION ─────────────────────────

/// Projected captains and their likely picks (from the event forecast),
/// then the strongest teams left on the board by rating + OPR.
class AllianceOutlookBoards extends StatelessWidget {
  final AllianceOutlook outlook;
  final Map<int, String> names;
  final String? teamNumber;
  final void Function(int teamId)? onOpenTeam;

  const AllianceOutlookBoards({
    super.key,
    required this.outlook,
    required this.names,
    this.teamNumber,
    this.onOpenTeam,
  });

  String _summary() {
    final who = teamNumber ?? 'Your team';
    final mine = outlook.mine;
    if (outlook.iAmCaptain && mine != null) {
      return '$who is projected to captain alliance ${mine.seed}; its '
          'strongest available pick would be ${mine.partner.number}.';
    }
    final by = outlook.pickedBy;
    if (by != null) {
      return 'Most likely picked by the #${by.seed} seed, '
          '${by.captain.number}.';
    }
    final k = outlook.myPickRank;
    return k == null
        ? '$who is not in a projected alliance.'
        : '$who is not in a projected alliance — #$k on the picks board.';
  }

  @override
  Widget build(BuildContext context) {
    final me = outlook.teamId;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        GroupedColumn(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
              child: Text(_summary(), style: _body(context)),
            ),
            for (final a in outlook.alliances)
              _CaptainRow(
                alliance: a,
                me: me,
                captainName: names[a.captain.teamId],
                onTap: onOpenTeam == null
                    ? null
                    : () => onOpenTeam!(a.captain.teamId),
              ),
          ],
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(4, 22, 4, 10),
          child: Row(
            children: [
              Expanded(
                  child: Text('PICKS BOARD',
                      style: _caption(context)?.copyWith(letterSpacing: 1.8))),
              Text('BY RATING + OPR', style: _caption(context)),
            ],
          ),
        ),
        GroupedColumn(
          children: [
            for (final (i, c) in outlook.bestAvailable.indexed)
              _PickRow(
                place: i + 1,
                pick: c,
                name: names[c.teamId],
                onTap: onOpenTeam == null ? null : () => onOpenTeam!(c.teamId),
              ),
          ],
        ),
      ],
    );
  }
}

class _CaptainRow extends StatelessWidget {
  final ForecastAlliance alliance;
  final int me;
  final String? captainName;
  final VoidCallback? onTap;

  const _CaptainRow({
    required this.alliance,
    required this.me,
    this.captainName,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final glass = GlassPalette.of(context);
    final a = alliance;
    final mine = a.captain.teamId == me || a.partner.teamId == me;
    return GlassContainer(
      onTap: onTap,
      emphasized: mine,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      child: Row(
        children: [
          SizedBox(
            width: 40,
            child: Align(
              alignment: Alignment.centerLeft,
              child: FlapText('${a.seed}', size: 18, minCells: 1),
            ),
          ),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                TeamIdentity(number: a.captain.number, name: captainName),
                Text(
                  'LIKELY PICK ${a.partner.number}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.labelMedium
                      ?.copyWith(color: glass.textSecondary),
                ),
              ],
            ),
          ),
          if (a.captain.teamId == me)
            const BoardTag('YOU')
          else if (a.partner.teamId == me)
            const BoardTag('PICKS YOU'),
          StatCell(pctLabel(a.titleOdds), caption: 'title', width: 60),
        ],
      ),
    );
  }
}

class _PickRow extends StatelessWidget {
  final int place;
  final PickCandidate pick;
  final String? name;
  final VoidCallback? onTap;

  const _PickRow({
    required this.place,
    required this.pick,
    this.name,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final glass = GlassPalette.of(context);
    final c = pick;
    return GlassContainer(
      onTap: onTap,
      emphasized: c.isMe,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      child: Row(
        children: [
          SizedBox(
            width: 32,
            child: Text('$place',
                style: theme.textTheme.titleMedium
                    ?.copyWith(color: glass.textSecondary)),
          ),
          Expanded(child: TeamIdentity(number: c.number, name: name)),
          if (c.isMe) ...[const BoardTag('YOU'), const SizedBox(width: 6)],
          StatCell(c.rank == null ? '—' : '#${c.rank}',
              caption: 'rank', width: 50),
          StatCell(c.rating.toStringAsFixed(1), caption: 'rating', width: 56),
          StatCell(_fixed(c.opr), caption: 'OPR', width: 52),
        ],
      ),
    );
  }
}
