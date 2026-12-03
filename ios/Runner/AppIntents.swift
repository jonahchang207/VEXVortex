import AppIntents
import Foundation

/// Siri / Shortcuts integration.
///
/// These intents answer instantly from the JSON snapshot Flutter writes to the
/// App Group UserDefaults (see NativeBridge + SiriSnapshotService.dart) — no
/// Flutter engine boot required. iOS 16+; on iOS 18+ Siri's LLM layer can
/// invoke them conversationally.
@available(iOS 16.0, *)
struct SiriSnapshot {
  let teamNumber: String
  let eventName: String?
  let nextMatchName: String?
  let nextMatchEpoch: Double?
  let nextMatchField: String?
  let rank: Int?
  let totalTeams: Int?
  let record: String?
  let topTeamNumber: String?
  let updatedEpoch: Double?

  static func load() -> SiriSnapshot? {
    guard
      let defaults = UserDefaults(suiteName: VexVortexNative.appGroup),
      let data = defaults.data(forKey: VexVortexNative.siriSnapshotKey),
      let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    else { return nil }
    return SiriSnapshot(
      teamNumber: json["teamNumber"] as? String ?? "your team",
      eventName: json["eventName"] as? String,
      nextMatchName: json["nextMatchName"] as? String,
      nextMatchEpoch: (json["nextMatchEpoch"] as? NSNumber)?.doubleValue,
      nextMatchField: json["nextMatchField"] as? String,
      rank: (json["rank"] as? NSNumber)?.intValue,
      totalTeams: (json["totalTeams"] as? NSNumber)?.intValue,
      record: json["record"] as? String,
      topTeamNumber: json["topTeamNumber"] as? String,
      updatedEpoch: (json["updatedEpoch"] as? NSNumber)?.doubleValue
    )
  }

  var nextMatchTimeDescription: String? {
    guard let ms = nextMatchEpoch else { return nil }
    let date = Date(timeIntervalSince1970: ms / 1000.0)
    let mins = Int(date.timeIntervalSinceNow / 60.0)
    if mins <= 0 { return "right now" }
    if mins < 60 { return "in \(mins) minutes" }
    let formatter = DateFormatter()
    formatter.timeStyle = .short
    return "at \(formatter.string(from: date))"
  }
}

@available(iOS 16.0, *)
struct NextMatchIntent: AppIntent {
  static var title: LocalizedStringResource = "Next Match"
  static var description = IntentDescription(
    "Tells you your team's next scheduled match at the current tournament.")

  @MainActor
  func perform() async throws -> some IntentResult & ProvidesDialog {
    guard let snap = SiriSnapshot.load() else {
      return .result(dialog: "Open VEX Vortex and enable tournament mode first — I don't have live data yet.")
    }
    guard let match = snap.nextMatchName else {
      return .result(dialog: "\(snap.teamNumber) has no matches queued right now\(snap.eventName.map { " at \($0)" } ?? "").")
    }
    var line = "\(snap.teamNumber)'s next match is \(match)"
    if let when = snap.nextMatchTimeDescription { line += " \(when)" }
    if let field = snap.nextMatchField { line += " on field \(field)" }
    return .result(dialog: "\(line).")
  }
}

@available(iOS 16.0, *)
struct StandingsIntent: AppIntent {
  static var title: LocalizedStringResource = "Tournament Standing"
  static var description = IntentDescription(
    "Tells you where your team currently ranks at the tournament.")

  @MainActor
  func perform() async throws -> some IntentResult & ProvidesDialog {
    guard let snap = SiriSnapshot.load(), let rank = snap.rank else {
      return .result(dialog: "I don't have live standings — start tournament mode in VEX Vortex first.")
    }
    var line = "\(snap.teamNumber) is ranked number \(rank)"
    if let total = snap.totalTeams { line += " of \(total)" }
    if let record = snap.record { line += " with a \(record) record" }
    if let top = snap.topTeamNumber, rank != 1 {
      line += ". \(top) currently holds first place"
    }
    return .result(dialog: "\(line).")
  }
}

@available(iOS 16.0, *)
struct TeamStatusIntent: AppIntent {
  static var title: LocalizedStringResource = "Team Status"
  static var description = IntentDescription(
    "A quick summary: rank, record, and next match.")

  @MainActor
  func perform() async throws -> some IntentResult & ProvidesDialog {
    guard let snap = SiriSnapshot.load() else {
      return .result(dialog: "No live data yet — enable tournament mode in VEX Vortex.")
    }
    var parts: [String] = []
    if let rank = snap.rank {
      var s = "ranked #\(rank)"
      if let total = snap.totalTeams { s += " of \(total)" }
      parts.append(s)
    }
    if let record = snap.record { parts.append("record \(record)") }
    if let match = snap.nextMatchName {
      var s = "next up \(match)"
      if let when = snap.nextMatchTimeDescription { s += " \(when)" }
      parts.append(s)
    }
    let summary = parts.isEmpty
      ? "no live stats available yet"
      : parts.joined(separator: ", ")
    return .result(dialog: "\(snap.teamNumber): \(summary).")
  }
}

@available(iOS 16.0, *)
struct VexVortexShortcuts: AppShortcutsProvider {
  static var appShortcuts: [AppShortcut] {
    AppShortcut(
      intent: NextMatchIntent(),
      phrases: [
        "What's my next match in \(.applicationName)",
        "When do we play next in \(.applicationName)",
        "\(.applicationName) next match",
      ],
      shortTitle: "Next Match",
      systemImageName: "clock.badge.checkmark"
    )
    AppShortcut(
      intent: StandingsIntent(),
      phrases: [
        "Where are we ranked in \(.applicationName)",
        "Who's number one in \(.applicationName)",
        "\(.applicationName) standings",
      ],
      shortTitle: "Standings",
      systemImageName: "list.number"
    )
    AppShortcut(
      intent: TeamStatusIntent(),
      phrases: [
        "How's my team doing in \(.applicationName)",
        "\(.applicationName) team status",
      ],
      shortTitle: "Team Status",
      systemImageName: "chart.line.uptrend.xyaxis"
    )
  }
}
