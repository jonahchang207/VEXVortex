import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../config/constants.dart';
import '../../models/team.dart';
import '../../providers/app_providers.dart';
import '../../providers/data_providers.dart';
import '../../services/engine_params.dart';
import '../../utils/matchup.dart';
import '../../utils/trueskill.dart';
import '../layout/breakpoints.dart';
import '../navigation/app_nav.dart';
import '../navigation/app_routes.dart';
import '../theme/colors.dart';
import '../widgets/app_title.dart';
import '../widgets/common.dart';
import '../widgets/dot_mesh_background.dart';
import '../widgets/flap.dart';
import '../widgets/glass_container.dart';

/// One of the four alliance slots: a team, its season rating and rank.
class _Slot {
  final controller = TextEditingController();
  Team? team;
  TrueSkillRating? rating; // null = no results this season
  int? rank;
  int total = 0;
  bool loading = false;
  String? error;

  void clear() {
    team = null;
    rating = null;
    rank = null;
    total = 0;
    loading = false;
    error = null;
    controller.clear();
  }
}

/// `/matchup?red=1698V,252A&blue=…` — pick any two alliances and see who the
/// model favours. Pure what-if: nothing here is a real match.
class MatchupScreen extends ConsumerStatefulWidget {
  final List<String> red;
  final List<String> blue;

  const MatchupScreen({super.key, this.red = const [], this.blue = const []});

  @override
  ConsumerState<MatchupScreen> createState() => _MatchupScreenState();
}

class _MatchupScreenState extends ConsumerState<MatchupScreen> {
  // Red 1, Red 2, Blue 1, Blue 2.
  final _slots = List.generate(4, (_) => _Slot());

  @override
  void initState() {
    super.initState();
    final wanted = [
      for (var i = 0; i < 2; i++) i < widget.red.length ? widget.red[i] : '',
      for (var i = 0; i < 2; i++) i < widget.blue.length ? widget.blue[i] : '',
    ];
    for (final (i, n) in wanted.indexed) {
      if (n.isEmpty) continue;
      _slots[i].controller.text = n;
      _resolve(_slots[i], n);
    }
  }

  @override
  void dispose() {
    for (final s in _slots) {
      s.controller.dispose();
    }
    super.dispose();
  }

  /// Looks the number up, then loads its season rating and rank. Works on the
  /// slot object (not an index) so a swap mid-flight lands in the right place.
  Future<void> _resolve(_Slot slot, String input) async {
    final number = input.trim().toUpperCase();
    if (number.isEmpty) return;
    setState(() {
      slot.loading = true;
      slot.error = null;
    });
    try {
      final team = await ref
          .read(vexApiProvider)
          .getTeamByNumber(number, programId: AppConstants.v5rcProgramId);
      if (!mounted) return;
      if (team == null) {
        setState(() {
          slot.loading = false;
          slot.error = 'No team $number';
        });
        return;
      }
      setState(() {
        slot.team = team;
        slot.rating = null;
        slot.rank = null;
        slot.total = 0;
      });
      final season = await ref
          .read(activeSeasonProvider.future)
          .then((s) => s, onError: (_) => null);
      TrueSkillRating? rating;
      int? rank;
      var total = 0;
      if (season != null) {
        final r = await ref
            .read(supabaseServiceProvider)
            .getTeamSeasonRating(season.id, team.id);
        rating = r.$1;
        rank = r.$3;
        total = r.$4;
      }
      if (!mounted || slot.team?.id != team.id) return;
      setState(() {
        slot.rating = rating;
        slot.rank = rank;
        slot.total = total;
        slot.loading = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        slot.loading = false;
        slot.error = 'Couldn\'t look up $number';
      });
    }
  }

  void _swap() => setState(() {
        final red = _slots.sublist(0, 2), blue = _slots.sublist(2);
        _slots.setAll(0, blue);
        _slots.setAll(2, red);
      });

  void _clear(_Slot s) => setState(s.clear);

  static const _unrated = TrueSkillRating();

  TrueSkillRating _ratingOf(_Slot s) => s.rating ?? _unrated;

  @override
  Widget build(BuildContext context) {
    final anyFilled = _slots.any((s) => s.team != null);
    final red = [for (final s in _slots.sublist(0, 2)) if (s.team != null) s];
    final blue = [for (final s in _slots.sublist(2)) if (s.team != null) s];
    final redR = [for (final s in red) _ratingOf(s)];
    final blueR = [for (final s in blue) _ratingOf(s)];
    final result =
        predictMatchup(redR, blueR, beta: EngineParams.defaults.beta);

    final redCol = _AllianceColumn(
      label: 'RED ALLIANCE',
      name: 'Red',
      color: VortexColors.allianceRed,
      slots: _slots.sublist(0, 2),
      onSubmit: _resolve,
      onClear: _clear,
    );
    final blueCol = _AllianceColumn(
      label: 'BLUE ALLIANCE',
      name: 'Blue',
      color: VortexColors.allianceBlue,
      slots: _slots.sublist(2),
      onSubmit: _resolve,
      onClear: _clear,
    );

    return AppTitle(
      title: AppPaths.titled('Matchup'),
      child: DotMeshBackground(
        child: Scaffold(
          appBar: AppBar(
            leading: DetailPaneScope.closeButton(context),
            title: const Text('Matchup'),
            actions: [
              IconButton(
                icon: const Icon(Icons.swap_horiz_rounded),
                tooltip: 'Swap red and blue',
                onPressed: anyFilled ? _swap : null,
              ),
            ],
          ),
          body: SafeArea(
            bottom: false,
            child: LayoutBuilder(builder: (context, box) {
              final wide = box.maxWidth >= 640;
              return ListView(
                padding:
                    EdgeInsets.fromLTRB(16, 12, 16, scrollEndPadding(context)),
                children: [
                  _ResultPanel(
                    result: result,
                    red: red,
                    blue: blue,
                    redRatings: redR,
                    blueRatings: blueR,
                  ),
                  const SizedBox(height: 12),
                  if (wide)
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Expanded(child: redCol),
                        const SizedBox(width: 12),
                        Expanded(child: blueCol),
                      ],
                    )
                  else ...[
                    redCol,
                    blueCol,
                  ],
                ],
              );
            }),
          ),
        ),
      ),
    );
  }
}

class _AllianceColumn extends StatelessWidget {
  final String label;
  final String name;
  final Color color;
  final List<_Slot> slots;
  final Future<void> Function(_Slot, String) onSubmit;
  final void Function(_Slot) onClear;

  const _AllianceColumn({
    required this.label,
    required this.name,
    required this.color,
    required this.slots,
    required this.onSubmit,
    required this.onClear,
  });

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SectionHeader(label),
        GroupedColumn(children: [
          for (final (i, s) in slots.indexed)
            _SlotRow(
              slot: s,
              color: color,
              hint: '$name ${i + 1}',
              onSubmit: onSubmit,
              onClear: onClear,
            ),
        ]),
      ],
    );
  }
}

class _SlotRow extends StatelessWidget {
  final _Slot slot;
  final Color color;
  final String hint;
  final Future<void> Function(_Slot, String) onSubmit;
  final void Function(_Slot) onClear;

  const _SlotRow({
    required this.slot,
    required this.color,
    required this.hint,
    required this.onSubmit,
    required this.onClear,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final glass = GlassPalette.of(context);
    final team = slot.team;
    final steel =
        theme.textTheme.labelLarge?.copyWith(color: glass.textSecondary);

    Widget body;
    if (team == null) {
      body = TextField(
        controller: slot.controller,
        textCapitalization: TextCapitalization.characters,
        textInputAction: TextInputAction.search,
        enabled: !slot.loading,
        onSubmitted: (v) => onSubmit(slot, v),
        decoration: InputDecoration(
          hintText: '$hint · team number',
          isDense: true,
          errorText: slot.error,
          suffixIcon: slot.loading
              ? const Padding(
                  padding: EdgeInsets.all(12),
                  child: SizedBox(
                      width: 14,
                      height: 14,
                      child: CircularProgressIndicator(strokeWidth: 2)),
                )
              : IconButton(
                  tooltip: 'Look up team',
                  icon: const Icon(Icons.arrow_forward_rounded, size: 18),
                  onPressed: () => onSubmit(slot, slot.controller.text),
                ),
        ),
      );
    } else {
      final rating = slot.rating;
      final rankText =
          slot.rank != null ? formatRank(slot.rank!, slot.total) : null;
      body = Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(children: [
            Flexible(
              child: FittedBox(
                fit: BoxFit.scaleDown,
                alignment: Alignment.centerLeft,
                child: FlapText(team.number, size: 18),
              ),
            ),
            const Spacer(),
            IconButton(
              tooltip: 'Clear ${team.number}',
              visualDensity: VisualDensity.compact,
              icon: const Icon(Icons.close_rounded, size: 18),
              onPressed: () => onClear(slot),
            ),
          ]),
          if ((team.teamName ?? '').isNotEmpty)
            Text(team.teamName!,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodyMedium),
          const SizedBox(height: 2),
          if (slot.loading)
            Text('LOADING RATING…', style: steel)
          else if (rating == null)
            Text('NO RESULTS THIS SEASON', style: steel)
          else
            Text(
              'TRUESKILL ${rating.conservative.toStringAsFixed(1)}'
              '${rankText != null ? '  ·  $rankText' : ''}',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: steel,
            ),
        ],
      );
    }

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
              width: 3,
              height: 18,
              margin: const EdgeInsets.only(top: 4),
              color: color),
          const SizedBox(width: 8),
          Expanded(child: body),
        ],
      ),
    );
  }
}

class _ResultPanel extends StatelessWidget {
  final MatchupResult? result;
  final List<_Slot> red;
  final List<_Slot> blue;
  final List<TrueSkillRating> redRatings;
  final List<TrueSkillRating> blueRatings;

  const _ResultPanel({
    required this.result,
    required this.red,
    required this.blue,
    required this.redRatings,
    required this.blueRatings,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final glass = GlassPalette.of(context);
    final r = result;
    final redInk = VortexColors.onTint(context, VortexColors.allianceRed);
    final blueInk = VortexColors.onTint(context, VortexColors.allianceBlue);

    if (r == null) {
      return GlassContainer(
        emphasized: true,
        child: Text(
          'Add at least one team to each alliance to see the odds.',
          style:
              theme.textTheme.bodyMedium?.copyWith(color: glass.textSecondary),
        ),
      );
    }

    final side = r.redFavoured ? 'Red' : 'Blue';
    final verdict = switch (r.verdict) {
      MatchupVerdict.tossUp => 'Toss-up',
      MatchupVerdict.favoured => '$side favoured',
      MatchupVerdict.strong => 'Strong $side favourite',
    };
    final pctStyle = theme.textTheme.headlineSmall;
    final redFlex = r.redPct.clamp(1, 99);

    return GlassContainer(
      emphasized: true,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(verdict.toUpperCase(), style: theme.textTheme.headlineSmall),
          const SizedBox(height: 10),
          Row(children: [
            Text('${r.redPct}%', style: pctStyle?.copyWith(color: redInk)),
            const Spacer(),
            Text('${r.bluePct}%', style: pctStyle?.copyWith(color: blueInk)),
          ]),
          const SizedBox(height: 6),
          ClipRRect(
            borderRadius: VortexShapes.chip,
            child: SizedBox(
              height: 6,
              child: Row(children: [
                Expanded(
                    flex: redFlex,
                    child: const ColoredBox(color: VortexColors.allianceRed)),
                const SizedBox(width: 2),
                Expanded(
                    flex: math.max(1, 100 - redFlex),
                    child: const ColoredBox(color: VortexColors.allianceBlue)),
              ]),
            ),
          ),
          const SizedBox(height: 14),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                  child: _SideStats(
                      label: 'RED',
                      ink: redInk,
                      slots: red,
                      ratings: redRatings)),
              const SizedBox(width: 12),
              Expanded(
                  child: _SideStats(
                      label: 'BLUE',
                      ink: blueInk,
                      slots: blue,
                      ratings: blueRatings)),
            ],
          ),
        ],
      ),
    );
  }
}

class _SideStats extends StatelessWidget {
  final String label;
  final Color ink;
  final List<_Slot> slots;
  final List<TrueSkillRating> ratings;

  const _SideStats({
    required this.label,
    required this.ink,
    required this.slots,
    required this.ratings,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final glass = GlassPalette.of(context);
    final steel =
        theme.textTheme.labelLarge?.copyWith(color: glass.textSecondary);
    final carrier = carrierIndex(ratings);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('$label RATING', style: steel),
        Text(allianceRating(ratings).toStringAsFixed(1),
            style: theme.textTheme.titleLarge?.copyWith(color: ink)),
        const SizedBox(height: 4),
        Text(
          carrier == null
              ? (slots.length < 2 ? 'ONE TEAM' : 'EVENLY MATCHED')
              : 'CARRIED BY ${slots[carrier].team!.number}',
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: steel,
        ),
      ],
    );
  }
}
