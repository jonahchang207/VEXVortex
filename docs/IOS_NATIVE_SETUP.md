# iOS native setup — Live Activities, Dynamic Island, Siri

The native pieces (ActivityKit Live Activity, widget extension, App Intents)
are wired **automatically on CodeMagic** by `scripts/add_live_activity_extension.rb`,
which runs before every build (see `codemagic.yaml`). Nothing to do by hand
for a normal CI build.

This doc covers what the script does, plus the manual fallback and the
sideloading caveats.

## What the Ruby script does

1. Adds these files to the **Runner** target's compile sources:
   - `ios/Runner/NativeBridge.swift` — the two Flutter method channels
     (`vexvortex/live_activity`, `vexvortex/siri_snapshot`)
   - `ios/Runner/LiveActivityManager.swift` — ActivityKit lifecycle
   - `ios/Runner/VexActivityAttributes.swift` — shared activity data model
   - `ios/Runner/AppIntents.swift` — Siri App Intents + App Shortcuts
2. Sets `CODE_SIGN_ENTITLEMENTS = Runner/Runner.entitlements`
   (App Group `group.com.vexvortex.shared`).
3. Creates the **VexVortexWidgets** app-extension target (iOS 16.1) from
   `ios/VexVortexWidgets/`, compiles `VexActivityAttributes.swift` into it
   too, and embeds it in Runner ("Embed Foundation Extensions").

## Manual fallback (Xcode)

If the script ever fails, replicate it in Xcode:

1. Open `ios/Runner.xcworkspace`.
2. Drag the four Swift files above into the Runner group → check "Runner"
   target membership. For `VexActivityAttributes.swift` also check the widget
   target once it exists.
3. File → New → Target… → **Widget Extension**, name `VexVortexWidgets`,
   uncheck "Include Configuration App Intent". Delete the template sources and
   add `VexVortexWidgetsBundle.swift` + `VexLiveActivityWidget.swift`.
4. Both targets → Signing & Capabilities → **+ App Groups** →
   `group.com.vexvortex.shared`.
5. Runner target → Info: confirm `NSSupportsLiveActivities = YES` (already in
   the checked-in Info.plist).

## Sideloadly caveats (important for this team's distribution)

- **Free Apple ID signing rewrites App Group IDs** (they get prefixed per
  team). The Live Activity itself still works, but the Runner ↔ widget ↔
  Siri snapshot sharing through `group.com.vexvortex.shared` can break.
  Sideloadly has an option to keep app-group entitlements consistent when all
  users sideload with the *same* Apple ID; with a **paid** developer account
  this is a non-issue.
- App extensions must be signed with the same identity as the host app —
  Sideloadly handles this automatically for embedded `.appex` bundles.
- Sideloaded apps expire (7 days free / 1 year paid) — re-sideload as needed.

## Siri usage

After the first launch (and once tournament mode has run at least once so a
snapshot exists), these phrases work — Siri's on-device model also matches
close paraphrases on iOS 18+:

- "What's my next match in VEX Vortex?"
- "Where are we ranked in VEX Vortex?"
- "How's my team doing in VEX Vortex?"
