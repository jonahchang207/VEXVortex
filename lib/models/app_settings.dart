/// Dynamic Island / Live Activity display modes the user can toggle.
enum LiveActivityMode {
  nextMatchCountdown('Time to next match'),
  leaderboardPosition('Current leaderboard position'),
  rankDelta('Rank change (+/- spots)');

  final String label;
  const LiveActivityMode(this.label);
}

/// Everything configurable in Settings, persisted locally as JSON.
class AppSettings {
  final String teamNumber;
  final bool notificationsEnabled;
  final bool notifyMatchUpdates;
  final bool notifyRankChanges;
  final bool notifyAwards;
  final bool tournamentAutoRefresh;
  final int refreshIntervalSeconds;
  final Set<LiveActivityMode> liveActivityModes;

  const AppSettings({
    this.teamNumber = '',
    this.notificationsEnabled = true,
    this.notifyMatchUpdates = true,
    this.notifyRankChanges = true,
    this.notifyAwards = true,
    this.tournamentAutoRefresh = true,
    this.refreshIntervalSeconds = 60,
    this.liveActivityModes = const {
      LiveActivityMode.nextMatchCountdown,
      LiveActivityMode.leaderboardPosition,
    },
  });

  AppSettings copyWith({
    String? teamNumber,
    bool? notificationsEnabled,
    bool? notifyMatchUpdates,
    bool? notifyRankChanges,
    bool? notifyAwards,
    bool? tournamentAutoRefresh,
    int? refreshIntervalSeconds,
    Set<LiveActivityMode>? liveActivityModes,
  }) =>
      AppSettings(
        teamNumber: teamNumber ?? this.teamNumber,
        notificationsEnabled: notificationsEnabled ?? this.notificationsEnabled,
        notifyMatchUpdates: notifyMatchUpdates ?? this.notifyMatchUpdates,
        notifyRankChanges: notifyRankChanges ?? this.notifyRankChanges,
        notifyAwards: notifyAwards ?? this.notifyAwards,
        tournamentAutoRefresh:
            tournamentAutoRefresh ?? this.tournamentAutoRefresh,
        refreshIntervalSeconds:
            refreshIntervalSeconds ?? this.refreshIntervalSeconds,
        liveActivityModes: liveActivityModes ?? this.liveActivityModes,
      );

  Map<String, dynamic> toJson() => {
        'teamNumber': teamNumber,
        'notificationsEnabled': notificationsEnabled,
        'notifyMatchUpdates': notifyMatchUpdates,
        'notifyRankChanges': notifyRankChanges,
        'notifyAwards': notifyAwards,
        'tournamentAutoRefresh': tournamentAutoRefresh,
        'refreshIntervalSeconds': refreshIntervalSeconds,
        'liveActivityModes':
            liveActivityModes.map((m) => m.name).toList(growable: false),
      };

  factory AppSettings.fromJson(Map<String, dynamic> json) => AppSettings(
        // A saved 'themeMode' from before the app went dark-only is ignored.
        teamNumber: json['teamNumber'] as String? ?? '',
        notificationsEnabled: json['notificationsEnabled'] as bool? ?? true,
        notifyMatchUpdates: json['notifyMatchUpdates'] as bool? ?? true,
        notifyRankChanges: json['notifyRankChanges'] as bool? ?? true,
        notifyAwards: json['notifyAwards'] as bool? ?? true,
        tournamentAutoRefresh: json['tournamentAutoRefresh'] as bool? ?? true,
        refreshIntervalSeconds:
            (json['refreshIntervalSeconds'] as num?)?.toInt() ?? 60,
        liveActivityModes: (json['liveActivityModes'] as List? ?? const [])
            .whereType<String>()
            .map((name) => LiveActivityMode.values
                .where((m) => m.name == name)
                .firstOrNull)
            .whereType<LiveActivityMode>()
            .toSet(),
      );
}
