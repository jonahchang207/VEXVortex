import ActivityKit
import SwiftUI
import WidgetKit

/// The tournament Live Activity: lock-screen card + Dynamic Island.
/// Which stats appear is driven by the modes toggled in the app's Settings
/// (attributes.showsCountdown / showsPosition / showsDelta).
struct VexLiveActivityWidget: Widget {
  var body: some WidgetConfiguration {
    ActivityConfiguration(for: VexActivityAttributes.self) { context in
      LockScreenView(context: context)
        .activityBackgroundTint(Color.black.opacity(0.85))
        .activitySystemActionForegroundColor(.white)
    } dynamicIsland: { context in
      DynamicIsland {
        DynamicIslandExpandedRegion(.leading) {
          VStack(alignment: .leading, spacing: 2) {
            Text(context.attributes.teamNumber)
              .font(.headline).fontWeight(.heavy)
              .foregroundStyle(.white)
            if context.attributes.showsPosition, let rank = context.state.rank {
              HStack(spacing: 3) {
                Text("#\(rank)")
                  .font(.title2).fontWeight(.heavy)
                  .foregroundStyle(Color.cyan)
                DeltaBadge(context: context)
              }
            }
          }
          .padding(.leading, 6)
        }
        DynamicIslandExpandedRegion(.trailing) {
          if context.attributes.showsCountdown,
             let date = context.state.nextMatchDate {
            VStack(alignment: .trailing, spacing: 2) {
              Text(context.state.nextMatchName ?? "Next match")
                .font(.caption2).foregroundStyle(.gray)
              Text(timerInterval: Date()...max(date, Date()), countsDown: true)
                .font(.title3).fontWeight(.bold).monospacedDigit()
                .foregroundStyle(.white)
                .frame(maxWidth: 70)
                .multilineTextAlignment(.trailing)
            }
            .padding(.trailing, 6)
          }
        }
        DynamicIslandExpandedRegion(.bottom) {
          HStack {
            if let record = context.state.record {
              Label(record, systemImage: "flag.checkered")
                .font(.caption).foregroundStyle(.gray)
            }
            Spacer()
            if let field = context.state.nextMatchField {
              Label(field, systemImage: "sportscourt")
                .font(.caption).foregroundStyle(.gray)
            }
          }
          .padding(.horizontal, 6)
        }
      } compactLeading: {
        if context.attributes.showsPosition, let rank = context.state.rank {
          Text("#\(rank)")
            .font(.caption).fontWeight(.heavy)
            .foregroundStyle(Color.cyan)
        } else {
          Image(systemName: "bolt.fill").foregroundStyle(Color.cyan)
        }
      } compactTrailing: {
        if context.attributes.showsCountdown,
           let date = context.state.nextMatchDate, date > Date() {
          Text(timerInterval: Date()...date, countsDown: true)
            .font(.caption).monospacedDigit()
            .foregroundStyle(.white)
            .frame(maxWidth: 44)
        } else if context.attributes.showsDelta,
                  let delta = context.state.rankDelta, delta != 0 {
          Text(delta > 0 ? "▲\(delta)" : "▼\(-delta)")
            .font(.caption).fontWeight(.bold)
            .foregroundStyle(delta > 0 ? .green : .red)
        }
      } minimal: {
        Image(systemName: "bolt.fill").foregroundStyle(Color.cyan)
      }
    }
  }
}

private struct DeltaBadge: View {
  let context: ActivityViewContext<VexActivityAttributes>

  var body: some View {
    if context.attributes.showsDelta,
       let delta = context.state.rankDelta, delta != 0 {
      Text(delta > 0 ? "▲\(delta)" : "▼\(-delta)")
        .font(.caption2).fontWeight(.bold)
        .foregroundStyle(delta > 0 ? .green : .red)
    }
  }
}

private struct LockScreenView: View {
  let context: ActivityViewContext<VexActivityAttributes>

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack {
        Image(systemName: "bolt.fill").foregroundStyle(Color.cyan)
        Text(context.attributes.eventName)
          .font(.caption).foregroundStyle(.gray)
          .lineLimit(1)
        Spacer()
        Text(context.attributes.teamNumber)
          .font(.caption).fontWeight(.heavy)
          .foregroundStyle(.white)
      }
      HStack(alignment: .center, spacing: 16) {
        if context.attributes.showsPosition, let rank = context.state.rank {
          VStack(alignment: .leading, spacing: 0) {
            Text("RANK").font(.system(size: 9)).kerning(1.5)
              .foregroundStyle(.gray)
            HStack(spacing: 4) {
              Text("#\(rank)")
                .font(.title).fontWeight(.heavy)
                .foregroundStyle(Color.cyan)
              DeltaBadge(context: context)
            }
            if let total = context.state.totalTeams {
              Text("of \(total)").font(.caption2).foregroundStyle(.gray)
            }
          }
        }
        Spacer()
        if context.attributes.showsCountdown,
           let date = context.state.nextMatchDate {
          VStack(alignment: .trailing, spacing: 0) {
            Text(context.state.nextMatchName ?? "NEXT MATCH")
              .font(.system(size: 9)).kerning(1.5)
              .foregroundStyle(.gray)
            Text(timerInterval: Date()...max(date, Date()), countsDown: true)
              .font(.title2).fontWeight(.bold).monospacedDigit()
              .foregroundStyle(.white)
              .frame(maxWidth: 90)
              .multilineTextAlignment(.trailing)
            if let field = context.state.nextMatchField {
              Text(field).font(.caption2).foregroundStyle(.gray)
            }
          }
        }
      }
      if let record = context.state.record {
        Text("Record \(record)")
          .font(.caption2).foregroundStyle(.gray)
      }
    }
    .padding(14)
  }
}
