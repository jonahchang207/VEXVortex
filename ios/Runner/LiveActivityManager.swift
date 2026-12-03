import ActivityKit
import Foundation

/// Owns the single VEX Vortex Live Activity for the running tournament.
@available(iOS 16.1, *)
final class LiveActivityManager {
  static let shared = LiveActivityManager()
  private init() {}

  private var activity: Activity<VexActivityAttributes>?

  func start(args: [String: Any]) {
    guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }
    end() // one tournament at a time

    let attributes = VexActivityAttributes(
      eventName: args["eventName"] as? String ?? "VEX Event",
      teamNumber: args["teamNumber"] as? String ?? "",
      modes: args["modes"] as? [String] ?? []
    )
    let state = VexActivityAttributes.ContentState()
    do {
      activity = try Activity.request(
        attributes: attributes,
        contentState: state,
        pushType: nil
      )
    } catch {
      NSLog("VexVortex: Live Activity start failed: \(error)")
    }
  }

  func update(args: [String: Any]) {
    guard let activity else { return }
    let state = VexActivityAttributes.ContentState(
      nextMatchName: args["nextMatchName"] as? String,
      nextMatchEpoch: (args["nextMatchEpoch"] as? NSNumber)?.doubleValue,
      nextMatchField: args["nextMatchField"] as? String,
      rank: (args["rank"] as? NSNumber)?.intValue,
      totalTeams: (args["totalTeams"] as? NSNumber)?.intValue,
      rankDelta: (args["rankDelta"] as? NSNumber)?.intValue,
      record: args["record"] as? String
    )
    Task { await activity.update(using: state) }
  }

  func end() {
    guard let current = activity else { return }
    activity = nil
    Task { await current.end(dismissalPolicy: .immediate) }
  }
}
