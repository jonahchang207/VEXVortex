import 'package:flutter/material.dart';

import '../../models/id_info.dart';
import '../../models/match.dart';
import '../../utils/date_helpers.dart';
import '../navigation/app_nav.dart';
import '../theme/colors.dart';
import 'common.dart';
import 'flap.dart';
import 'glass_container.dart';

/// One match as a departure-board row: the match code on split flaps, red
/// and blue alliances behind their coloured rules, and a status column —
/// FINAL with the score once played, the model's odds and the clock before.
/// A match on the field now lights the green lamp. Wide rows put everything
/// on one line; narrow rows (phone) stack the alliances under the code.
///
/// Tapping the row opens a sheet listing the four teams — the row itself is
/// too dense for per-team hit targets, so the sheet is where a team becomes
/// tappable through to its detail page.
class MatchTile extends StatelessWidget {
  final VexMatch match;
  final int? myTeamId;
  final double? redWinProbability;

  /// A finished upset: the winner's PRE-match chance (e.g. 0.28). Shown as a
  /// steel UPSET tag beside the winning alliance; null for no tag.
  final double? upsetWinnerOdds;

  /// Where [upsetWinnerOdds] came from, for the tag's tooltip and label
  /// (e.g. "the server's frozen pre-match prediction").
  final String? upsetSource;

  const MatchTile({
    super.key,
    required this.match,
    this.myTeamId,
    this.redWinProbability,
    this.upsetWinnerOdds,
    this.upsetSource,
  });

  /// Rows switch to the one-line board layout at this inner width (the
  /// fixed columns plus room for both alliances). Below it they stack.
  static const double wideRowWidth = 760;

  /// Whether rows in a list [listWidth] wide (16 px list padding each side,
  /// inside a grouped panel) use the one-line layout — so a list shows
  /// [header] exactly when its rows are columnar.
  static bool wideIn(double listWidth) => listWidth - 32 - 8 - 24 >= wideRowWidth;

  /// Board status for an unplayed match, from the clock.
  static String _clock(VexMatch m) {
    if (m.scheduled == null) return 'UNSCHEDULED';
    final until = DateHelpers.until(m.scheduled);
    return switch (until) {
      'now' => 'ON FIELD',
      'running late' => 'RUNNING LATE',
      'no result yet' => 'NO RESULT',
      _ => DateHelpers.time(m.scheduled!).toUpperCase(),
    };
  }

  @override
  Widget build(BuildContext context) {
    final mine = myTeamId != null && match.involvesTeam(myTeamId!);
    return GlassContainer(
      onTap: () => _showTeamsSheet(context),
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      bevel: 10,
      emphasized: mine,
      child: LayoutBuilder(
        builder: (context, box) => box.maxWidth >= wideRowWidth
            ? _wide(context)
            : _narrow(context),
      ),
    );
  }

  Widget _code(BuildContext context, double size) =>
      FlapText(match.shortCode, size: size, minCells: 3, padLeft: false);

  // Board columns, shared by the rows and [header] so they line up. The
  // alliances and field share what is left (flex 5 · 5 · 2), so a row never
  // runs past its panel between the breakpoint and a full desktop width.
  static const double _codeW = 132, _statusW = 240;
  static const int _allianceFlex = 5, _fieldFlex = 2;

  /// The board's column header for wide rows: MATCH · RED · BLUE · FIELD ·
  /// STATUS, inset to line up with rows inside a grouped panel.
  static Widget header(BuildContext context) {
    final theme = Theme.of(context);
    final glass = GlassPalette.of(context);
    final style = theme.textTheme.labelSmall
        ?.copyWith(letterSpacing: 1.6, color: glass.textSecondary);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
      child: Row(
        children: [
          SizedBox(width: _codeW + 12, child: Text('MATCH', style: style)),
          Expanded(
              flex: _allianceFlex, child: Text('RED', style: style)),
          const SizedBox(width: 16),
          Expanded(
              flex: _allianceFlex, child: Text('BLUE', style: style)),
          const SizedBox(width: 16),
          Expanded(flex: _fieldFlex, child: Text('FIELD', style: style)),
          const SizedBox(width: 12),
          SizedBox(
              width: _statusW,
              child: Text('STATUS', textAlign: TextAlign.end, style: style)),
        ],
      ),
    );
  }

  /// One line: code · red · blue · field · status.
  Widget _wide(BuildContext context) {
    final theme = Theme.of(context);
    final glass = GlassPalette.of(context);
    return Row(
      children: [
        // A long elimination code ("R16 3-2") shrinks to its column rather
        // than running into the red alliance.
        SizedBox(
            width: _codeW,
            child: FittedBox(
                fit: BoxFit.scaleDown,
                alignment: Alignment.centerLeft,
                child: _code(context, 22))),
        const SizedBox(width: 12),
        Expanded(
            flex: _allianceFlex,
            child: _alliance(context, match.red, VortexColors.allianceRed)),
        const SizedBox(width: 16),
        Expanded(
            flex: _allianceFlex,
            child: _alliance(context, match.blue, VortexColors.allianceBlue)),
        const SizedBox(width: 16),
        Expanded(
          flex: _fieldFlex,
          child: Text(
            (match.field ?? '').toUpperCase(),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.labelMedium
                ?.copyWith(color: glass.textSecondary),
          ),
        ),
        const SizedBox(width: 12),
        SizedBox(
          width: _statusW,
          // Never wider than its column: a long clock + odds, or WIN +
          // UPSET + FINAL + score, scales down instead of overflowing.
          child: FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.centerRight,
            child: _status(context, alignEnd: true, upsetTag: true),
          ),
        ),
      ],
    );
  }

  /// The steel UPSET tag: "UPSET 28%" — the winner's pre-match chance.
  Widget? _upsetTag(BuildContext context) {
    final odds = upsetWinnerOdds;
    if (odds == null) return null;
    final theme = Theme.of(context);
    final glass = GlassPalette.of(context);
    final pct = (odds * 100).round().clamp(1, 99);
    final source = upsetSource ?? 'the pre-match prediction';
    return Semantics(
      label: 'Upset: the winner had a $pct percent chance before the match, '
          'from $source',
      excludeSemantics: true,
      child: webTooltip(
        'Upset — the winner had a $pct% chance before the match ($source)',
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
          decoration: BoxDecoration(
            borderRadius: VortexShapes.chip,
            border: Border.all(color: glass.border),
          ),
          child: Text('UPSET $pct%',
              style: theme.textTheme.labelSmall?.copyWith(
                  color: glass.textPrimary, fontWeight: FontWeight.w700)),
        ),
      ),
    );
  }

  /// Two lines: code + status, then the two alliances with their scores.
  Widget _narrow(BuildContext context) {
    final theme = Theme.of(context);
    final glass = GlassPalette.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            _code(context, 18),
            const SizedBox(width: 10),
            // The status keeps its natural size and the field takes what is
            // left; on a 320 px phone a long status ("RUNNING LATE" + odds
            // beside an elimination code) scales down instead of overflowing.
            Expanded(
              child: LayoutBuilder(
                builder: (context, box) => Row(
                  children: [
                    if ((match.field ?? '').isNotEmpty)
                      Expanded(
                        child: Text(
                          match.field!.toUpperCase(),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.labelSmall
                              ?.copyWith(color: glass.textSecondary),
                        ),
                      )
                    else
                      const Spacer(),
                    ConstrainedBox(
                      constraints: BoxConstraints(maxWidth: box.maxWidth),
                      child: FittedBox(
                        fit: BoxFit.scaleDown,
                        alignment: Alignment.centerRight,
                        child:
                            _status(context, alignEnd: true, compact: true),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),
        _alliance(context, match.red, VortexColors.allianceRed,
            withScore: true),
        const SizedBox(height: 4),
        _alliance(context, match.blue, VortexColors.allianceBlue,
            withScore: true),
      ],
    );
  }

  /// FINAL + score, or the clock + the model's odds; green lamp when the
  /// match is on the field.
  Widget _status(BuildContext context,
      {bool alignEnd = false, bool compact = false, bool upsetTag = false}) {
    final theme = Theme.of(context);
    final glass = GlassPalette.of(context);
    final label = theme.textTheme.labelMedium;
    if (match.hasResult) {
      final r = match.red?.score ?? 0, b = match.blue?.score ?? 0;
      final result = myTeamId != null ? match.resultFor(myTeamId!) : null;
      final tag = upsetTag ? _upsetTag(context) : null;
      return Row(
        mainAxisAlignment:
            alignEnd ? MainAxisAlignment.end : MainAxisAlignment.start,
        children: [
          if (tag != null) ...[tag, const SizedBox(width: 8)],
          if (result != null) ...[
            Text(
              switch (result) { 'W' => 'WIN', 'L' => 'LOSS', _ => 'TIE' },
              style: label?.copyWith(
                color: result == 'W' ? glass.textPrimary : glass.textSecondary,
              ),
            ),
            const SizedBox(width: 8),
          ],
          Text('FINAL', style: label?.copyWith(color: glass.textSecondary)),
          if (!compact) ...[
            const SizedBox(width: 10),
            Text.rich(
              TextSpan(children: [
                TextSpan(
                    text: '$r',
                    style: TextStyle(
                        color: r > b
                            ? VortexColors.onTint(
                                context, VortexColors.allianceRed)
                            : null)),
                const TextSpan(text: ' – '),
                TextSpan(
                    text: '$b',
                    style: TextStyle(
                        color: b > r
                            ? VortexColors.onTint(
                                context, VortexColors.allianceBlue)
                            : null)),
              ]),
              style: theme.textTheme.titleLarge,
            ),
          ],
        ],
      );
    }
    final clock = _clock(match);
    final onField = clock == 'ON FIELD';
    final p = redWinProbability;
    final redPct = p == null ? null : (p * 100).round().clamp(1, 99);
    return Row(
      mainAxisAlignment:
          alignEnd ? MainAxisAlignment.end : MainAxisAlignment.start,
      children: [
        if (onField) ...[const Lamp(size: 9), const SizedBox(width: 6)],
        // ON FIELD is the lit word on the board: row weight, green.
        Text(
          clock,
          style: (onField ? theme.textTheme.titleSmall : label)?.copyWith(
            color: onField
                ? Theme.of(context).colorScheme.primary
                : glass.textSecondary,
          ),
        ),
        if (redPct != null) ...[
          const SizedBox(width: 10),
          // Labelled and in steel at label size, so the model's odds never
          // read as a score.
          Text('ODDS ',
              style: label?.copyWith(color: glass.textSecondary)),
          Text.rich(
            TextSpan(children: [
              TextSpan(
                  text: '$redPct',
                  style: TextStyle(
                      color: VortexColors.onTint(
                          context, VortexColors.allianceRed))),
              const TextSpan(text: '–'),
              TextSpan(
                  text: '${100 - redPct}',
                  style: TextStyle(
                      color: VortexColors.onTint(
                          context, VortexColors.allianceBlue))),
            ]),
            style: label,
          ),
        ],
      ],
    );
  }

  /// One alliance behind its 3 px rule. Winner in full ink, loser muted.
  Widget _alliance(BuildContext context, Alliance? alliance, Color color,
      {bool withScore = false}) {
    final theme = Theme.of(context);
    final glass = GlassPalette.of(context);
    if (alliance == null) return const SizedBox.shrink();
    final r = match.red?.score ?? 0, b = match.blue?.score ?? 0;
    final decided = match.hasResult && r != b;
    final isWinner = decided && ((alliance.color == 'red') == (r > b));
    final dim = decided && !isWinner;
    // Phone rows carry the UPSET tag beside the alliance that pulled it off.
    final tag = withScore && isWinner ? _upsetTag(context) : null;
    return Row(
      children: [
        Container(width: 3, height: 18, color: color),
        const SizedBox(width: 8),
        Expanded(
          child: Text.rich(
            TextSpan(children: [
              for (final (i, t) in alliance.teams.indexed) ...[
                if (i > 0) const TextSpan(text: '  ·  '),
                TextSpan(
                  text: t.team.name,
                  style: TextStyle(
                    decoration: myTeamId != null && t.team.id == myTeamId
                        ? TextDecoration.underline
                        : null,
                    decorationColor: Theme.of(context).colorScheme.primary,
                    decorationThickness: 2,
                  ),
                ),
              ],
            ]),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.titleMedium?.copyWith(
              color: dim ? glass.textSecondary : glass.textPrimary,
              fontWeight: isWinner ? FontWeight.w700 : FontWeight.w600,
            ),
          ),
        ),
        if (tag != null) ...[const SizedBox(width: 8), tag],
        if (withScore && match.hasResult) ...[
          const SizedBox(width: 8),
          Text(
            '${alliance.score ?? '—'}',
            style: theme.textTheme.titleLarge?.copyWith(
              color: dim ? glass.textSecondary : glass.textPrimary,
            ),
          ),
        ],
      ],
    );
  }

  /// The teams in this match, one tappable row each, split by alliance.
  void _showTeamsSheet(BuildContext context) {
    final theme = Theme.of(context);
    final glass = GlassPalette.of(context);
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: glass.fill,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(6)),
      ),
      builder: (sheetContext) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 16, 20, 20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(match.name, style: theme.textTheme.titleMedium),
              const SizedBox(height: 12),
              for (final (alliance, color) in [
                (match.red, VortexColors.allianceRed),
                (match.blue, VortexColors.allianceBlue),
              ])
                if (alliance != null)
                  for (final t in alliance.teams)
                    _sheetTeamRow(sheetContext, context, t.team, color),
            ],
          ),
        ),
      ),
    );
  }

  /// [tileContext] is the tile's own context, not the sheet's: the sheet
  /// lives on the root overlay, outside any desktop master–detail pane, so
  /// navigating from the tile's context is what keeps a drill-down inside
  /// the pane it started in.
  Widget _sheetTeamRow(
    BuildContext context,
    BuildContext tileContext,
    IdInfo team,
    Color color,
  ) {
    final theme = Theme.of(context);
    final glass = GlassPalette.of(context);
    final tappable = team.id != 0;
    return TapTarget(
      shape: VortexShapes.droplet,
      onTap: tappable
          ? () {
              Navigator.of(context).pop();
              AppNav.openTeam(tileContext, teamId: team.id);
            }
          : null,
      child: Padding(
        // 14 + 16 + 14: a 44 px row, the minimum thumb target.
        padding: const EdgeInsets.symmetric(vertical: 14),
        child: Row(
          children: [
            // The alliance rule: a square 3 px bar, as in the rows.
            Container(width: 3, height: 16, color: color),
            const SizedBox(width: 10),
            Expanded(
              child: Text(team.name, style: theme.textTheme.titleSmall),
            ),
            if (tappable)
              Icon(Icons.chevron_right_rounded,
                  size: 18, color: glass.textSecondary),
          ],
        ),
      ),
    );
  }
}
