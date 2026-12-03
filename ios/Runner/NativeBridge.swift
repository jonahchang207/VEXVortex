import Flutter
import Foundation

/// Shared constants for the native side.
enum VexVortexNative {
  /// Must match the App Group registered in both entitlements files.
  static let appGroup = "group.com.vexvortex.shared"
  /// UserDefaults key holding the Siri snapshot JSON.
  static let siriSnapshotKey = "vexvortex.siri.snapshot"
}

/// Registers the two VEX Vortex method channels:
///  - vexvortex/live_activity → ActivityKit Live Activity lifecycle
///  - vexvortex/siri_snapshot → JSON snapshot for the Siri App Intents
final class NativeBridge {
  static func register(with messenger: FlutterBinaryMessenger) {
    let liveActivityChannel = FlutterMethodChannel(
      name: "vexvortex/live_activity", binaryMessenger: messenger)
    liveActivityChannel.setMethodCallHandler { call, result in
      guard #available(iOS 16.1, *) else {
        result(FlutterError(
          code: "unsupported", message: "Live Activities need iOS 16.1+", details: nil))
        return
      }
      let args = call.arguments as? [String: Any] ?? [:]
      switch call.method {
      case "start":
        LiveActivityManager.shared.start(args: args)
        result(nil)
      case "update":
        LiveActivityManager.shared.update(args: args)
        result(nil)
      case "end":
        LiveActivityManager.shared.end()
        result(nil)
      default:
        result(FlutterMethodNotImplemented)
      }
    }

    let siriChannel = FlutterMethodChannel(
      name: "vexvortex/siri_snapshot", binaryMessenger: messenger)
    siriChannel.setMethodCallHandler { call, result in
      switch call.method {
      case "update":
        guard let args = call.arguments as? [String: Any],
              let defaults = UserDefaults(suiteName: VexVortexNative.appGroup),
              let json = try? JSONSerialization.data(
                withJSONObject: args, options: [])
        else {
          result(FlutterError(
            code: "snapshot_failed", message: "Could not persist Siri snapshot",
            details: nil))
          return
        }
        defaults.set(json, forKey: VexVortexNative.siriSnapshotKey)
        result(nil)
      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }
}
