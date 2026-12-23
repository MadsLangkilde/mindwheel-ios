# CLAUDE.md

MindWheel for iPhone and iPad: the iOS companion to MindWheel on the Mac, with the same purpose, screens and names as
the Android app. The Mac is the server; the contract is `docs/remote-api.md` in the kb repo
(`~/projects/claude_plugins/kb`). The Android app (`~/projects/mindwheel-android`, its own repo) is the reference for behaviour: port it, don't invent.

## Layout

- `MindWheelCore/`: Swift package with all logic that can be tested without a phone (protocol, connection, pairing,
  models, parsers, voice turn-taking). Tests run on the Mac with `swift test`. Put logic here and cover it.
- `MindWheel/`: the SwiftUI app (iOS 18+). `App/` (model, storage), `UI/` (screens by area), `Voice/`.
- `MindWheel.xcodeproj`: hand-written, folder-synchronised: new files under `MindWheel/` are picked up without editing it.
- `Scripts/fake-mac/`: a pretend Mac with invented data for the simulator. `fixtures_*.py` modules add answers.
- `Scripts/sim.sh [screen] [mode] [out.png]`: build, install, open a screen against the fake Mac, screenshot.

## Build and test

- `swift test` in `MindWheelCore/`.
- `xcodebuild -project MindWheel.xcodeproj -scheme MindWheel -destination 'generic/platform=iOS Simulator' -derivedDataPath build/DerivedData build CODE_SIGNING_ALLOWED=NO`
- Commit only when asked. Never write test data to `~/knowledgebase` or the user's repos.

## Rules

- No API keys or signing credentials on the phone; the device token lives in the Keychain only.
- Nothing is cut off or squeezed at any width (check ~350 pt). Chip and button rows wrap whole (`FlowLayout`,
  `ButtonRow`), never scroll sideways. Lists and empty states are top-aligned (`ListEmptyState`).
- Messages about what happened (errors, results, a reached limit) are snackbars from the bottom (`SnackbarHost`): they
  go by themselves and have a close button. Nothing else of ours floats over content, apart from the offline overlay,
  the sessions menu and live voice. No fixed bars over lists: what sits above a list scrolls with it (`listHeader`,
  `ListHeaderSection`).
- Same names as Android (Home, Sessions, Ask MindWheel, Backlog, Facts, Follow-ups, Meetings, Factories, Test…).
- Numbers in `Text` with string interpolation get locale grouping ("#4.211"): use `Text(verbatim:)` for ids.
- Loading from the Mac: `Loading { … } content: { value, reload in … }` reloads on `index.changed` and pull to
  refresh. Calls: `app.call(method, params)`, actions: `app.runAction` / `app.runAndReport`.
- No comments that restate code.
