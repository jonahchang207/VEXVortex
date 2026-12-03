import ActivityKit
import Foundation

/// Shared between the Runner target and the VexVortexWidgets extension —
/// the CI script (scripts/add_live_activity_extension.rb) compiles this file
/// into both targets. Keep it dependency-free.
struct VexActivityAttributes: ActivityAttributes {
  public struct ContentState: Codable, Hashable {
    var nextMatchName: String?
    /// Milliseconds since epoch of the next match's scheduled time.
    var nextMatchEpoch: Double?
    var nextMatchField: String?
    var rank: Int?
    var totalTeams: Int?
    /// Positive = moved up since the previous refresh.
    var rankDelta: Int?
    /// "W-L-T" record string.
    var record: String?

    var nextMatchDate: Date? {
      guard let ms = nextMatchEpoch else { return nil }
      return Date(timeIntervalSince1970: ms / 1000.0)
    }
  }

  // Fixed for the lifetime of the activity.
  var eventName: String
  var teamNumber: String
  /// Enabled display modes (names of the Dart LiveActivityMode enum values:
  /// nextMatchCountdown, leaderboardPosition, rankDelta).
  var modes: [String]

  var showsCountdown: Bool { modes.contains("nextMatchCountdown") }
  var showsPosition: Bool { modes.contains("leaderboardPosition") }
  var showsDelta: Bool { modes.contains("rankDelta") }
}
