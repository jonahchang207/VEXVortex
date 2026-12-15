import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../../models/scout_note.dart';
import '../../providers/auth_provider.dart';
import '../../providers/scouting_provider.dart';
import '../navigation/app_nav.dart';
import '../navigation/app_routes.dart';
import '../theme/colors.dart';
import 'common.dart';
import 'flap.dart';
import 'glass_container.dart';

/// What your scouts have written about one team: each note's rating on a
/// flap, its tags and text, who wrote it and when. Your own notes open in
/// the editor; "Add note" writes a new one (tagged with [eventId] when the
/// panel sits on an event's page).
class ScoutNotesPanel extends ConsumerWidget {
  final int teamId;
  final String teamNumber;
  final int? eventId;

  const ScoutNotesPanel({
    super.key,
    required this.teamId,
    required this.teamNumber,
    this.eventId,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final glass = GlassPalette.of(context);
    final scouting = ref.watch(scoutingProvider);
    final notes = scouting.forTeam(teamId);
    final summary = ScoutSummary.of(notes);

    void add() => showScoutNoteEditor(context,
        teamId: teamId, teamNumber: teamNumber, eventId: eventId);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SectionHeader(
          'Scouting notes',
          trailing: TapTarget(
            onTap: add,
            semanticLabel: 'Add a note on $teamNumber',
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 12),
              child: Text(
                '+ ADD NOTE',
                style: theme.textTheme.labelMedium?.copyWith(letterSpacing: 1.2),
              ),
            ),
          ),
        ),
        if (summary != null) ...[
          _SummaryLine(summary),
          const SizedBox(height: 8),
        ],
        if (notes.isEmpty)
          GlassContainer(
            onTap: add,
            child: Text(
              scouting.loading
                  ? 'Loading notes…'
                  : 'No notes on $teamNumber yet. What did you see?',
              style: theme.textTheme.bodyMedium
                  ?.copyWith(color: glass.textSecondary),
            ),
          )
        else
          GroupedColumn(
            children: [
              for (final n in notes)
                _NoteRow(
                  note: n,
                  mine: ref.read(scoutingProvider.notifier).canEdit(n),
                  here: eventId != null && n.eventId == eventId,
                ),
            ],
          ),
        const SizedBox(height: 8),
        Text(
          scouting.shared
              ? 'Shared with ${scouting.group!.name}.'
              : 'Kept on this device. Join your team\'s scouting group in '
                  'Settings to share notes with your scouts.',
          style: theme.textTheme.bodySmall?.copyWith(color: glass.textSecondary),
        ),
        if (!scouting.shared)
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton(
              onPressed: () => AppNav.goTab(context, AppTab.settings),
              child: const Text('SCOUTING GROUP'),
            ),
          ),
      ],
    );
  }
}

class _SummaryLine extends StatelessWidget {
  final ScoutSummary summary;

  const _SummaryLine(this.summary);

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final glass = GlassPalette.of(context);
    final parts = [
      '${summary.notes} note${summary.notes == 1 ? '' : 's'}',
      if (summary.rating != null)
        'rated ${summary.rating!.toStringAsFixed(1)} of 5',
      ...summary.topTags,
    ];
    return Text(
      parts.join(' · ').toUpperCase(),
      style: theme.textTheme.labelSmall
          ?.copyWith(color: glass.textSecondary, letterSpacing: 1.2),
    );
  }
}

class _NoteRow extends StatelessWidget {
  final ScoutNote note;
  final bool mine;

  /// Written at the event this page is about.
  final bool here;

  const _NoteRow({required this.note, required this.mine, required this.here});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final glass = GlassPalette.of(context);
    final when = DateFormat.MMMd().format(note.updatedAt.toLocal());
    final who = mine ? 'you' : (note.authorName.isEmpty ? 'a scout' : note.authorName);
    return GlassContainer(
      onTap: mine
          ? () => showScoutNoteEditor(context,
              teamId: note.teamId,
              teamNumber: note.teamNumber,
              eventId: note.eventId,
              note: note)
          : null,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // The rating on a flap; an unrated note keeps the blank cell so
          // the text column lines up.
          FlapText(note.rating == null ? ' ' : '${note.rating}',
              size: 14, intro: false),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (note.tags.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 6),
                    child: Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: [
                        for (final t in note.tags)
                          GlassChip(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 8, vertical: 3),
                            child: Text(t.toUpperCase(),
                                style: theme.textTheme.labelSmall
                                    ?.copyWith(letterSpacing: 1)),
                          ),
                      ],
                    ),
                  ),
                if (note.body.isNotEmpty)
                  Text(note.body, style: theme.textTheme.bodyMedium),
                const SizedBox(height: 4),
                Text(
                  [who, when, if (here) 'this event'].join(' · ').toUpperCase(),
                  style: theme.textTheme.labelSmall?.copyWith(
                      color: glass.textSecondary, letterSpacing: 1.1),
                ),
              ],
            ),
          ),
          if (mine)
            Icon(Icons.edit_rounded, size: 16, color: glass.textSecondary),
        ],
      ),
    );
  }
}

/// A compact read of the scouts' view of a team for a board row: the mean
/// rating and how many notes. Nothing when there are none. Boards take the
/// summary as data (`scoutOf`), so they stay plain widgets.
class ScoutBadge extends StatelessWidget {
  final ScoutSummary? summary;

  const ScoutBadge(this.summary, {super.key});

  @override
  Widget build(BuildContext context) {
    final summary = this.summary;
    if (summary == null) return const SizedBox.shrink();
    final theme = Theme.of(context);
    final glass = GlassPalette.of(context);
    final label = summary.rating == null
        ? '${summary.notes} NOTE${summary.notes == 1 ? '' : 'S'}'
        : 'SCOUT ${summary.rating!.toStringAsFixed(1)} · ${summary.notes}';
    return webTooltip(
      [
        '${summary.notes} scouting note${summary.notes == 1 ? '' : 's'}',
        if (summary.rating != null)
          'rated ${summary.rating!.toStringAsFixed(1)} of 5',
        ...summary.topTags,
      ].join(' · '),
      DecoratedBox(
        decoration: BoxDecoration(
          color: glass.fillStrong,
          borderRadius: const BorderRadius.all(Radius.circular(3)),
          border: Border.all(color: glass.border),
        ),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
          child: Text(
            label,
            maxLines: 1,
            style: theme.textTheme.labelSmall?.copyWith(
              color: glass.textPrimary,
              letterSpacing: 0.8,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
        ),
      ),
    );
  }
}

/// Writes a new note on a team, or edits [note] (the author's own).
Future<void> showScoutNoteEditor(
  BuildContext context, {
  required int teamId,
  required String teamNumber,
  int? eventId,
  ScoutNote? note,
}) {
  final glass = GlassPalette.of(context);
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    backgroundColor: glass.fill,
    constraints: const BoxConstraints(maxWidth: 560),
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(6)),
    ),
    builder: (_) => _NoteEditor(
      teamId: teamId,
      teamNumber: teamNumber,
      eventId: eventId,
      note: note,
    ),
  );
}

class _NoteEditor extends ConsumerStatefulWidget {
  final int teamId;
  final String teamNumber;
  final int? eventId;
  final ScoutNote? note;

  const _NoteEditor({
    required this.teamId,
    required this.teamNumber,
    this.eventId,
    this.note,
  });

  @override
  ConsumerState<_NoteEditor> createState() => _NoteEditorState();
}

class _NoteEditorState extends ConsumerState<_NoteEditor> {
  late final _body = TextEditingController(text: widget.note?.body ?? '');
  late int? _rating = widget.note?.rating;
  late final _tags = <String>{...?widget.note?.tags};
  bool _busy = false;

  @override
  void dispose() {
    _body.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (_body.text.trim().isEmpty && _tags.isEmpty && _rating == null) {
      Navigator.of(context).pop();
      return;
    }
    setState(() => _busy = true);
    final email = ref.read(userEmailProvider);
    final existing = widget.note;
    final note = existing?.copyWith(
          body: _body.text.trim(),
          tags: _tags.toList(),
          rating: () => _rating,
          updatedAt: DateTime.now(),
        ) ??
        ScoutNote(
          id: '',
          teamId: widget.teamId,
          teamNumber: widget.teamNumber,
          eventId: widget.eventId,
          authorName: email == null ? '' : email.split('@').first,
          body: _body.text.trim(),
          tags: _tags.toList(),
          rating: _rating,
          updatedAt: DateTime.now(),
        );
    final ok = await ref.read(scoutingProvider.notifier).save(note);
    if (!mounted) return;
    if (ok) {
      Navigator.of(context).pop();
    } else {
      setState(() => _busy = false);
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text("Couldn't save the note. Check your connection.")));
    }
  }

  Future<void> _delete() async {
    final note = widget.note;
    if (note == null) return;
    setState(() => _busy = true);
    await ref.read(scoutingProvider.notifier).delete(note);
    if (mounted) Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final glass = GlassPalette.of(context);
    final label = theme.textTheme.labelMedium?.copyWith(
        color: glass.textSecondary, letterSpacing: 1.4);
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(20, 16, 20, 20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  FlapText(widget.teamNumber, size: 14, intro: false),
                  const SizedBox(width: 12),
                  Text(widget.note == null ? 'New note' : 'Edit note',
                      style: theme.textTheme.titleMedium),
                ],
              ),
              const SizedBox(height: 16),
              Text('RATING', style: label),
              const SizedBox(height: 6),
              Wrap(
                spacing: 6,
                children: [
                  for (var r = 1; r <= 5; r++)
                    _Plate(
                      label: '$r',
                      on: _rating == r,
                      semantic: 'Rate $r of 5',
                      onTap: () => setState(() => _rating = _rating == r ? null : r),
                    ),
                ],
              ),
              const SizedBox(height: 16),
              Text('TAGS', style: label),
              const SizedBox(height: 6),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  for (final t in ScoutNote.quickTags)
                    _Plate(
                      label: t.toUpperCase(),
                      on: _tags.contains(t),
                      semantic: t,
                      onTap: () => setState(
                          () => _tags.contains(t) ? _tags.remove(t) : _tags.add(t)),
                    ),
                ],
              ),
              const SizedBox(height: 16),
              TextField(
                controller: _body,
                minLines: 3,
                maxLines: 8,
                maxLength: 2000,
                textCapitalization: TextCapitalization.sentences,
                decoration: const InputDecoration(
                  hintText: 'Drive, auton, strategy, reliability, how they '
                      'played with partners…',
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  if (widget.note != null)
                    TextButton(
                      onPressed: _busy ? null : _delete,
                      child: const Text('DELETE'),
                    ),
                  const Spacer(),
                  TextButton(
                    onPressed: _busy ? null : () => Navigator.of(context).pop(),
                    child: const Text('CANCEL'),
                  ),
                  const SizedBox(width: 8),
                  FilledButton(
                    onPressed: _busy ? null : _save,
                    child: const Text('SAVE'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// A toggle plate: steel, lit with the amber frame while selected (selected
/// is one of the three things amber means). Press dips the opacity.
class _Plate extends StatelessWidget {
  final String label;
  final bool on;
  final String semantic;
  final VoidCallback onTap;

  const _Plate({
    required this.label,
    required this.on,
    required this.semantic,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final glass = GlassPalette.of(context);
    final amber = theme.colorScheme.primary;
    return Semantics(
      button: true,
      toggled: on,
      label: semantic,
      excludeSemantics: true,
      child: TapTarget(
        onTap: onTap,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 44, minWidth: 44),
          child: Center(
            widthFactor: 1,
            // No alignment on the plate: in a Wrap that would stretch it to
            // the full row. It hugs its label instead.
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 120),
              curve: Curves.easeOut,
              height: 32,
              padding: const EdgeInsets.symmetric(horizontal: 10),
              constraints: const BoxConstraints(minWidth: 36),
              decoration: BoxDecoration(
                color: on
                    ? Color.alphaBlend(amber.withValues(alpha: 0.10), glass.fillStrong)
                    : glass.fillStrong,
                borderRadius: const BorderRadius.all(Radius.circular(3)),
                border: Border.all(color: on ? amber : glass.border),
              ),
              child: Center(
                widthFactor: 1,
                child: Text(
                  label,
                  style: theme.textTheme.labelMedium?.copyWith(
                    letterSpacing: 1.1,
                    color:
                        on ? VortexColors.onTint(context, amber) : glass.textPrimary,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Settings: the scouting group notes are shared in — its code to share,
/// switching between groups, creating, joining and leaving.
class ScoutGroupCard extends ConsumerStatefulWidget {
  const ScoutGroupCard({super.key});

  @override
  ConsumerState<ScoutGroupCard> createState() => _ScoutGroupCardState();
}

class _ScoutGroupCardState extends ConsumerState<ScoutGroupCard> {
  final _code = TextEditingController();
  final _name = TextEditingController();
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _code.dispose();
    _name.dispose();
    super.dispose();
  }

  Future<void> _run(Future<String?> Function() op) async {
    setState(() {
      _busy = true;
      _error = null;
    });
    final err = await op();
    if (!mounted) return;
    setState(() {
      _busy = false;
      _error = err;
    });
    if (err == null) {
      _code.clear();
      _name.clear();
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final glass = GlassPalette.of(context);
    final signedIn = ref.watch(signedInProvider);
    final scouting = ref.watch(scoutingProvider);
    final notifier = ref.read(scoutingProvider.notifier);
    final group = scouting.group;
    final muted = theme.textTheme.bodySmall?.copyWith(color: glass.textSecondary);

    if (!signedIn) {
      return GlassContainer(
        child: Text(
          'Notes you write are kept on this device. Sign in to share them '
          'with your team\'s scouts in a scouting group.',
          style: muted,
        ),
      );
    }

    return GlassContainer(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (group != null) ...[
            Text(group.name, style: theme.textTheme.titleMedium),
            const SizedBox(height: 6),
            Row(
              children: [
                Text('JOIN CODE',
                    style: theme.textTheme.labelSmall?.copyWith(
                        color: glass.textSecondary, letterSpacing: 1.4)),
                const SizedBox(width: 10),
                FlapText(group.joinCode, size: 12, intro: false),
                const SizedBox(width: 4),
                IconButton(
                  tooltip: 'Copy the join code',
                  icon: const Icon(Icons.copy_rounded, size: 18),
                  onPressed: () {
                    Clipboard.setData(ClipboardData(text: group.joinCode));
                    ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
                        content: Text('Join code copied')));
                  },
                ),
              ],
            ),
            Text(
              'Share the code with your scouts; everyone in the group sees '
              'and adds notes on any team.',
              style: muted,
            ),
            if (scouting.groups.length > 1) ...[
              const SizedBox(height: 10),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  for (final g in scouting.groups)
                    _Plate(
                      label: g.name.toUpperCase(),
                      on: g.id == group.id,
                      semantic: 'Use ${g.name}',
                      onTap: () => notifier.select(g),
                    ),
                ],
              ),
            ],
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton(
                onPressed: _busy ? null : () => _run(() async {
                  await notifier.leave();
                  return null;
                }),
                child: const Text('LEAVE GROUP'),
              ),
            ),
            Divider(height: 24, color: glass.border),
          ] else ...[
            Text(
              'Notes are on this device only. Join your team\'s scouting '
              'group to share them; your notes come along.',
              style: muted,
            ),
            const SizedBox(height: 12),
          ],
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _code,
                  textCapitalization: TextCapitalization.characters,
                  decoration: const InputDecoration(
                    labelText: 'Join with a code',
                    border: OutlineInputBorder(),
                    isDense: true,
                  ),
                  onSubmitted: (v) => _run(() => notifier.join(v)),
                ),
              ),
              const SizedBox(width: 8),
              OutlinedButton(
                onPressed: _busy ? null : () => _run(() => notifier.join(_code.text)),
                child: const Text('JOIN'),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _name,
                  decoration: const InputDecoration(
                    labelText: 'Or start a group (e.g. 1698 Scouts)',
                    border: OutlineInputBorder(),
                    isDense: true,
                  ),
                  onSubmitted: (v) => _run(() => notifier.create(v)),
                ),
              ),
              const SizedBox(width: 8),
              OutlinedButton(
                onPressed:
                    _busy ? null : () => _run(() => notifier.create(_name.text)),
                child: const Text('CREATE'),
              ),
            ],
          ),
          if (_error != null) ...[
            const SizedBox(height: 8),
            Text(_error!,
                style: theme.textTheme.bodySmall
                    ?.copyWith(color: VortexColors.alertRed)),
          ],
        ],
      ),
    );
  }
}
