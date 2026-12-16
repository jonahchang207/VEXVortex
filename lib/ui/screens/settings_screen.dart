import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../layout/breakpoints.dart';
import '../../config/constants.dart';
import '../../models/app_settings.dart';
import '../../providers/app_providers.dart';
import '../../providers/auth_provider.dart';
import '../../providers/data_providers.dart';
import '../../providers/settings_provider.dart';
import '../../services/live_activity_service.dart';
import '../../services/notification_service.dart';
import '../../services/vex_api_service.dart';
import '../navigation/app_nav.dart';
import '../theme/colors.dart';
import '../widgets/common.dart';
import '../widgets/glass_container.dart';
import '../widgets/scouting.dart';

class SettingsScreen extends ConsumerStatefulWidget {
  const SettingsScreen({super.key});

  @override
  ConsumerState<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends ConsumerState<SettingsScreen> {
  late final TextEditingController _teamController = TextEditingController(
    text: ref.read(settingsProvider).teamNumber,
  );

  @override
  void dispose() {
    _teamController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final glass = GlassPalette.of(context);
    final settings = ref.watch(settingsProvider);
    final notifier = ref.read(settingsProvider.notifier);
    final sync = ref.watch(dataSyncProvider);
    final team = ref.watch(myTeamProvider).valueOrNull?.data;
    final signedIn = ref.watch(signedInProvider);

    final account = <Widget>[
          // ---- Account -----------------------------------------------------
          const SectionHeader('Account'),
          GlassContainer(
            child: ref.watch(signedInProvider)
                ? Row(
                    children: [
                      IconChip(
                        icon: Icons.verified_user_rounded,
                        color: theme.colorScheme.primary,
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text('Signed in',
                                style: theme.textTheme.titleMedium),
                            Text(
                              ref.watch(userEmailProvider) ?? '',
                              style: theme.textTheme.bodySmall
                                  ?.copyWith(color: glass.textSecondary),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ],
                        ),
                      ),
                      TextButton(
                        onPressed: () =>
                            ref.read(authControllerProvider).signOut(),
                        child: const Text('Sign out'),
                      ),
                    ],
                  )
                : Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('Not signed in',
                          style: theme.textTheme.titleMedium),
                      const SizedBox(height: 4),
                      Text(
                        // The web has no notifications or Dynamic Island,
                        // and watches Tournament Mode without an account —
                        // saving is all an account adds there.
                        kIsWeb
                            ? 'Sign in to save teams & events to your '
                                'account.'
                            : 'Sign in to save teams & events and unlock '
                                'Tournament Mode, notifications, and the '
                                'Dynamic Island.',
                        style: theme.textTheme.bodySmall
                            ?.copyWith(color: glass.textSecondary),
                      ),
                      const SizedBox(height: 12),
                      SizedBox(
                        width: double.infinity,
                        child: FilledButton(
                          onPressed: () => AppNav.openAuth(context),
                          style: FilledButton.styleFrom(
                            padding:
                                const EdgeInsets.symmetric(vertical: 12),
                          ),
                          child: const Text('Sign In / Create Account'),
                        ),
                      ),
                    ],
                  ),
          ),
    ];

    final myTeam = <Widget>[
          // ---- Account / team --------------------------------------------
          const SectionHeader('My Team'),
          GlassContainer(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('Team number', style: theme.textTheme.titleMedium),
                const SizedBox(height: 8),
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: _teamController,
                        textCapitalization: TextCapitalization.characters,
                        style: theme.textTheme.bodyLarge,
                        decoration: InputDecoration(
                          hintText: 'e.g. 1698V',
                          hintStyle: theme.textTheme.bodyLarge
                              ?.copyWith(color: glass.textSecondary),
                          isDense: true,
                          border: InputBorder.none,
                        ),
                        onSubmitted: notifier.setTeamNumber,
                      ),
                    ),
                    FilledButton(
                      onPressed: () =>
                          notifier.setTeamNumber(_teamController.text),
                      style: FilledButton.styleFrom(
                      ),
                      child: const Text('Save'),
                    ),
                  ],
                ),
                if (team != null) ...[
                  const SizedBox(height: 8),
                  Text(
                    '${team.displayName}'
                    '${team.organization != null ? ' — ${team.organization}' : ''}',
                    style: theme.textTheme.bodySmall
                        ?.copyWith(color: glass.textSecondary),
                  ),
                ],
              ],
            ),
          ),
    ];

    final scouting = <Widget>[
          // ---- Scouting --------------------------------------------------
          const SectionHeader('Scouting group'),
          const ScoutGroupCard(),
    ];

    final notifications = <Widget>[
          // ---- Notifications -----------------------------------------------
          const SectionHeader('Notifications'),
          if (!NotificationService.supported)
            _iPhoneOnlyCard(
              Icons.notifications_off_outlined,
              'Match, rank and award notifications come from the iPhone '
              'app — the web version doesn\'t send them.',
            )
          else if (!signedIn)
            _lockedCard('Notifications')
          else
          GlassContainer(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
            child: Column(
              children: [
                SwitchListTile.adaptive(
                  value: settings.notificationsEnabled,
                  onChanged: (v) async {
                    notifier.update((s) => s.copyWith(
                        notificationsEnabled: v));
                    if (v) {
                      final service =
                          ref.read(notificationServiceProvider);
                      await service.init();
                      await service.requestPermission();
                    }
                  },
                  contentPadding: EdgeInsets.zero,
                  title:
                      Text('Enable notifications', style: theme.textTheme.bodyLarge),
                ),
                if (settings.notificationsEnabled) ...[
                  _subToggle(
                    'Match updates',
                    settings.notifyMatchUpdates,
                    (v) => notifier
                        .update((s) => s.copyWith(notifyMatchUpdates: v)),
                  ),
                  _subToggle(
                    'Rank changes',
                    settings.notifyRankChanges,
                    (v) => notifier
                        .update((s) => s.copyWith(notifyRankChanges: v)),
                  ),
                  _subToggle(
                    'Awards',
                    settings.notifyAwards,
                    (v) =>
                        notifier.update((s) => s.copyWith(notifyAwards: v)),
                  ),
                ],
              ],
            ),
          ),
    ];

    final tournament = <Widget>[
          // ---- Tournament mode ----------------------------------------------
          const SectionHeader('Tournament Mode'),
          if (!signedIn && !kIsWeb)
            _lockedCard('Tournament Mode')
          else
          GlassContainer(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SwitchListTile.adaptive(
                  value: settings.tournamentAutoRefresh,
                  onChanged: (v) => notifier
                      .update((s) => s.copyWith(tournamentAutoRefresh: v)),
                  contentPadding: EdgeInsets.zero,
                  title: Text('Auto-refresh live data',
                      style: theme.textTheme.bodyLarge),
                  subtitle: Text(
                    'Poll the VEX API while at an event',
                    style: theme.textTheme.bodySmall
                        ?.copyWith(color: glass.textSecondary),
                  ),
                ),
                if (settings.tournamentAutoRefresh)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 10),
                    child: Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        Text('Interval',
                            style: theme.textTheme.bodyLarge),
                        for (final secs
                            in AppConstants.tournamentRefreshChoicesSeconds)
                          TapTarget(
                            onTap: () => notifier.update((s) =>
                                s.copyWith(refreshIntervalSeconds: secs)),
                            // A steel plate; the chosen one framed in red
                            // (selected), not tinted — a wash muddies red.
                            child: AnimatedContainer(
                              duration: const Duration(milliseconds: 120),
                              curve: Curves.easeOut,
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 10, vertical: 5),
                              decoration: BoxDecoration(
                                color: glass.fillStrong,
                                borderRadius:
                                    const BorderRadius.all(Radius.circular(3)),
                                border: Border.all(
                                  color: settings.refreshIntervalSeconds == secs
                                      ? theme.colorScheme.primary
                                      : glass.border,
                                ),
                              ),
                              child: Text(
                                secs >= 60 ? '${secs ~/ 60}m' : '${secs}s',
                                style: theme.textTheme.labelSmall?.copyWith(
                                  letterSpacing: 0.5,
                                  color: settings.refreshIntervalSeconds ==
                                          secs
                                      ? glass.textPrimary
                                      : glass.textSecondary,
                                ),
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
              ],
            ),
          ),
    ];

    final liveActivity = <Widget>[
          // ---- Live Activities ----------------------------------------------
          const SectionHeader('Dynamic Island'),
          if (!LiveActivityService.supported)
            _iPhoneOnlyCard(
              Icons.phone_iphone_rounded,
              'Live Activities on the Lock Screen and Dynamic Island are '
              'iPhone only. On the web, keep Tournament Mode open — on a '
              'second monitor it\'s a live board of its own.',
            )
          else if (!signedIn)
            _lockedCard('the Dynamic Island')
          else
          GlassContainer(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.only(top: 8, bottom: 4),
                  child: Text(
                    'Choose what the Live Activity shows during a tournament.',
                    style: theme.textTheme.bodySmall
                        ?.copyWith(color: glass.textSecondary),
                  ),
                ),
                for (final mode in LiveActivityMode.values)
                  CheckboxListTile(
                    value: settings.liveActivityModes.contains(mode),
                    onChanged: (v) => notifier.toggleLiveActivityMode(
                        mode, v ?? false),
                    contentPadding: EdgeInsets.zero,
                    dense: true,
                    controlAffinity: ListTileControlAffinity.leading,
                    title:
                        Text(mode.label, style: theme.textTheme.bodyLarge),
                  ),
              ],
            ),
          ),
    ];

    final connection = <Widget>[
          // ---- Connection ---------------------------------------------------
          const SectionHeader('Connection'),
          GlassContainer(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const ConnectionDot(withLabel: true),
                const SizedBox(height: 8),
                Text(
                  'Last synced: '
                  '${sync.lastSync != null ? TimeOfDay.fromDateTime(sync.lastSync!.toLocal()).format(context) : 'not yet this session'}',
                  style: theme.textTheme.bodySmall
                      ?.copyWith(color: glass.textSecondary),
                ),
                const SizedBox(height: 4),
                Text(
                  VexApiService.proxied
                      ? 'API keys: held server-side by the VEX API proxy'
                      : 'API keys loaded: ${ref.watch(apiKeyRotatorProvider).keyCount}',
                  style: theme.textTheme.bodySmall
                      ?.copyWith(color: glass.textSecondary),
                ),
              ],
            ),
          ),
    ];

    final footer = <Widget>[
      const SizedBox(height: 24),
      Center(
        child: Text(
          'VEX Vortex 1.0.0 · data: VEX Events API + Supabase',
          style: theme.textTheme.bodySmall?.copyWith(color: glass.textSecondary),
        ),
      ),
    ];

    return SafeArea(
      bottom: false,
      // Two columns decided from the page's OWN width (it can be handed the
      // full desktop content width or a narrow pane): the account and team
      // groups left, the device and live-event groups right, each column as
      // tall as its content. One column, today's order, below that.
      child: Stack(
        fit: StackFit.expand,
        children: [
          // Desktop: the top bar's lit SETTINGS names the page, so no title
          // row; screen readers still get the heading (a 1 px node: an
          // empty one is dropped from the semantics tree).
          if (context.layoutSize.hasRail)
            Positioned(
              left: 0,
              top: 0,
              width: 1,
              height: 1,
              child: Semantics(
                header: true,
                label: 'Settings',
                child: const SizedBox.expand(),
              ),
            ),
          LayoutBuilder(
            builder: (context, constraints) {
              // On a phone the title is the first item of the list and scrolls
              // away with it.
              final railed = context.layoutSize.hasRail;
              final title = Semantics(
                header: true,
                child: Text('Settings', style: theme.textTheme.headlineMedium),
              );
              final padding = EdgeInsets.fromLTRB(
                  16, railed ? 16 : 12, 16, scrollEndPadding(context));
              if (constraints.maxWidth >= 1000) {
                return ListView(
                  padding: padding,
                  children: [
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [...account, ...myTeam, ...scouting],
                          ),
                        ),
                        const SizedBox(width: 24),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              ...notifications,
                              ...tournament,
                              ...liveActivity,
                              ...connection,
                            ],
                          ),
                        ),
                      ],
                    ),
                    ...footer,
                  ],
                );
              }
              return ListView(
                padding: padding,
                children: [
                  if (!railed) title,
                  ...account,
                  ...myTeam,
                  ...scouting,
                  ...notifications,
                  ...tournament,
                  ...liveActivity,
                  ...connection,
                  ...footer,
                ],
              );
            },
          ),
        ],
      ),
    );
  }


  /// Placeholder card shown for advanced features while signed out.
  Widget _lockedCard(String featureName) {
    final theme = Theme.of(context);
    final glass = GlassPalette.of(context);
    return GlassContainer(
      onTap: () => AppNav.openAuth(context),
      child: Row(
        children: [
          IconChip(
            icon: Icons.lock_outline_rounded,
            color: glass.textSecondary,
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              'Sign in to use $featureName.',
              style: theme.textTheme.bodyMedium
                  ?.copyWith(color: glass.textSecondary),
            ),
          ),
          Icon(Icons.chevron_right_rounded,
              size: 20, color: glass.textSecondary),
        ],
      ),
    );
  }

  /// Replaces a section whose feature the web build cannot offer — an
  /// explanation instead of toggles that would silently do nothing.
  Widget _iPhoneOnlyCard(IconData icon, String message) {
    final theme = Theme.of(context);
    final glass = GlassPalette.of(context);
    return GlassContainer(
      child: Row(
        children: [
          IconChip(icon: icon, color: glass.textSecondary),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('iPhone only', style: theme.textTheme.titleMedium),
                const SizedBox(height: 2),
                Text(
                  message,
                  style: theme.textTheme.bodySmall
                      ?.copyWith(color: glass.textSecondary),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _subToggle(String label, bool value, ValueChanged<bool> onChanged) {
    final theme = Theme.of(context);
    return SwitchListTile.adaptive(
      value: value,
      onChanged: onChanged,
      contentPadding: const EdgeInsets.only(left: 16),
      dense: true,
      title: Text(label, style: theme.textTheme.bodyMedium),
    );
  }
}
