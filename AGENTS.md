# Ducko

A native, open-source XMPP client for the Mac.

## Tech Stack

- Swift 6.2, macOS 26+ on Apple Silicon (arm64), SwiftPM (no Xcode project)
- SwiftUI, SwiftData (metadata only), Sparkle, WebRTC
- Custom XMPP implementation (no libpurple, no XMPPFramework)
- All types use Swift strict concurrency (`Sendable`, actors, structured concurrency)
- Messages stored as append-only JSONL transcript files (`FileTranscriptStore`), not SwiftData

## Module Boundaries

```
DuckoXMPP   # standalone XMPP library, depends on CLibxml2 + CDnssd (system libs), swift-log, SwiftNIO + NIOSSL
DuckoCore   # depends on DuckoXMPP only
DuckoData   # depends on DuckoCore, DuckoXMPP
DuckoUI     # depends on DuckoCore
DuckoMedia  # depends on DuckoCore, WebRTC (binary target) + CWebRTCAudio (system lib); only DuckoApp links it
DuckoApp    # depends on all + Sparkle
DuckoCLI    # depends on DuckoCore, DuckoData, DuckoXMPP + swift-argument-parser
DuckoStatusIconHelper   # standalone, no dependencies; the executable of the bundled status icon apps
```

These boundaries are strict. The build can let a forbidden import through, so the `*_module_imports` rules in `.swiftlint.yml` check DuckoXMPP, DuckoCore, DuckoData, DuckoUI and DuckoCLI for the modules they must not import.

## Feature Parity

DuckoApp (GUI) and DuckoCLI (CLI) are independent consumers of DuckoCore. When adding features:

- **CLI formatters**: Update `ANSIFormatter`, `PlainFormatter`, and `JSONFormatter` for any new `XMPPEvent` cases or changed event semantics. In JSON, give one concept one snake_case key across every record type: a `command_result` that echoes an event reuses the event's key for the same value, such as `original_id` for the message a retraction targets.
- **REPL commands**: Add corresponding REPL commands (e.g., `/pm`, `/moderate`) when the GUI gets new interactive features. Add the case to `REPLCommand` in `Sources/DuckoCLI/REPL/`, then the handler in the matching `REPL*Commands.swift` file there, which `REPL.swift` dispatches to.
- **ducko-ui scripts**: Add automation scripts in `Skills/ducko-ui/scripts/` for new UI elements (buttons, context menu items, sheets). Update the ducko-ui skill's script inventory and accessibility identifier list. When an existing element changes its place or behavior, search the skill for it and correct what it says.
- **DOAP**: `ducko.doap` lists the RFCs and XEPs Ducko implements for xmpp.org's software list, which fetches it from `main`. When a change adds a XEP, closes a gap a DOAP note names, or opens a new one, update that entry's status and note. `complete` means the client side of the spec's MUSTs is met and reachable. Before setting it, check every client-side MUST in the spec text, not only the gap the old note named. A XEP whose wire format does not match the spec stays out of the file rather than being listed as `partial`.
- **Website reference states**: When a change alters how a state in the website's reference manifest looks, run the demo-screenshots reference mode after the change lands, and update the website's recreation of that window in `ducko-im/ducko-im.github.io` to match. Do both right after landing, however small the difference, rather than noting them in the backlog.
- **Automatic network side effects**: gate a service's automatic network actions, such as bookmark auto-join, behind a flag that defaults to off, like `BookmarksService.autoJoinEnabled`. This covers actions that others or the user's other devices notice. Reads that only refresh what Ducko shows, such as fetching avatars or bookmarks at sign-in or after an event, need no flag. The app turns such a flag on, and one-shot CLI commands leave it off through `CLIBootstrap`. The interactive REPL turns it on too, except for `ReadStateService.syncsReadState`: showing a chat in a `ducko` command does not mark it as read, so a command has no read position of its own to share. It also leaves `PresenceService.setSharesIdle(_:)` off, so only the app turns the user to Away and shares their idle time.

## Build & Test

```
swift build
swift build --build-tests            # compile test targets without running them
swift test --filter CustomStatusTests   # iterate on one suite or target
timeout -s INT -k 30 900 swift test  # full gate
./Scripts/test_bundles.sh            # build, then run the unit tests in parallel processes, each serial; also takes targets
swift run DuckoApp                   # run GUI
swift run DuckoCLI                   # run CLI
```

Note: `swift build` only compiles executable and library targets. Use `swift build --build-tests` to verify test target compilation.

After `swift build`, binaries are directly runnable from `.build/debug/` (e.g., `.build/debug/DuckoCLI`).

Bound every full `swift test` with `timeout -s INT -k 30`, as CI bounds its test step to 15 minutes; the local bound also covers the build. A hung run otherwise never ends. Every later `swift` command in the same tree then waits on its `.build` lock ("Another instance of SwiftPM is already running"), so never start a second `swift` command in a tree while one runs.

SIGINT also ends the run's `swiftpm-testing-helper`, while a run ended by SIGTERM or SIGKILL can leave it idle for up to an hour. After such a run, check `pgrep -fl swiftpm-testing-helper` and kill a helper under this checkout's `.build` before the next run. CI runs the suite with `--no-parallel`, so rerun a failure seen only in a parallel local run that way before blaming the change.

GUI automation (smoke tests, the ducko-ui scripts, the `UILayer` integration suites) runs in the Lume VM, so the user's Mac is not disturbed. Run a ducko-ui script with `zsh Skills/lume-vm/scripts/vm.sh ui <script> [args]` and the integration suites with `vm.sh itest [swift test args]`. Both first copy the working tree into the VM. Run them on the Mac only when the user asks for that, with `DUCKO_UI_HOST=1`. `/preview` runs on the Mac. When another session holds the VM, wait or ask the user; never fall back to the Mac.

`Sources/DuckoTestSupport/` is a regular library target that hosts shared test mocks and helpers (`MockPersistenceStore`, `MockTranscriptStore`, `NullCredentialStore`, `PreferencesFixture`, `boundedOutcome`). The `DuckoXMPPTests`, `DuckoCoreTests`, `DuckoDataTests`, `DuckoMediaTests`, `DuckoUITests`, `DuckoAppTests` and `DuckoCLITests` targets depend on it via plain `import DuckoTestSupport`. Add new shared fakes here when more than one test target needs them — single-target fakes stay in the target's own folder. When a test needs more from `MockTransport` (a counter, a connect-failure timing, a held send), add a narrow opt-in hook to it rather than an `XMPPTransport` conformer that forwards to it.

### TLS integration fixtures

Before running or changing TLS or transport tests, or updating swift-nio-ssl, read DEVELOPMENT.md, "TLS integration fixtures". Never install fixture trust into a developer's normal keychains.

### Integration Tests

Run the live-server suites in `IntegrationTests/`, a package of its own, with `zsh Skills/lume-vm/scripts/vm.sh itest [swift test args]`. Before running them any other way, or writing or debugging one, read DEVELOPMENT.md, "Integration Tests". When they need a helper from DuckoXMPP, DuckoCore or DuckoData, make it plain `public` and say in its doc comment that it is test-only.

## Packaging

Ducko packages the app and embedded CLI for arm64 only. Upstream Sparkle binaries retain their supplied architecture slices. WebRTC comes for arm64 alone from https://github.com/ducko-im/webrtc-build, which builds Google's source. To update it, follow "Updates" in `Resources/ThirdPartyLicenses/README.md`.

`version.env` is the single source of truth for app metadata (`APP_NAME`, `BUNDLE_ID`, `EXEC_NAME`, `CLI_NAME`). All scripts source it.

```
Scripts/package_app.sh [debug|release]   # build + assemble .app bundle
Scripts/compile_and_run.sh               # package + launch (dev loop)
Scripts/create_dmg.sh                    # wrap .app in DMG
Scripts/release.sh                       # build, sign, notarize, DMG, zip
```

Before changing the packaging scripts, the app's resources or its `Info.plist`, or building or testing a release build, read DEVELOPMENT.md, "Packaging". Run release packaging and `Scripts/tests/release_smoke_test.sh` only in a throwaway clone, never in the checkout.

## Logging

Uses `swift-log` as a facade with dual backends:

- **OSLog backend** (`OSLogHandler`) — forwards to Apple's unified logging for Console.app/Xcode debugging, with message text left at OSLog's default `<private>` redaction so JIDs and stanza fragments stay out of Console.app and sysdiagnose archives (use the file log for message text)
- **File backend** (`FileLogHandler`) — writes to `~/Library/Application Support/<app-dir>/Logs/ducko.log` with size-based rotation (5 MB, 5 archives)

Logger labels use dot notation: `Logger(label: "im.ducko.xmpp.client")` — last component is the category (flat lowercase), rest is the subsystem.

`LoggingConfiguration.bootstrap()` is called once at launch (DuckoApp.init / CLIBootstrap.setUp). File log verbosity is controlled by the `advancedLogLevel` UserDefaults key (UI: Preferences > Advanced > Log Level) — "default" → info, "debug" → debug, "verbose" → trace.

**Privacy policy**: error/warning/info/notice must never contain sensitive data (passwords, tokens, keys). Only debug/trace may contain JIDs, stanza fragments, SDP and network addresses. That includes interpolated WebRTC errors, which can quote a call's SDP. It also includes any error from a request that the server or a contact answers, since it can carry their text: log a plain warning, then the error in a debug line. An error that only this Mac's code throws, such as from a plain stanza send, the store or the Keychain, stays in the warning. Ultra-sensitive data is never logged.

**Export**: `ducko logs` CLI subcommand, Help > Export Logs… in GUI.

## Dev/Prod Isolation

`BuildEnvironment` (in DuckoCore) centralizes `#if DEBUG` config. Debug builds use separate storage to avoid polluting production data:

| Component | Prod | Dev |
|-----------|------|-----|
| SwiftData (metadata) | `~/Library/Application Support/Ducko/` | `~/Library/Application Support/Ducko-Dev/` |
| Transcripts (JSONL) | `~/Library/Application Support/Ducko/Transcripts/` | `~/Library/Application Support/Ducko-Dev/Transcripts/` |
| Credentials | macOS Keychain | `Ducko-Dev/credentials.json` (file-based) |
| UserDefaults | `.standard` | `UserDefaults(suiteName: "im.ducko.dev")` |

Set `DUCKO_USE_KEYCHAIN=1` to use real Keychain in debug builds.

Set `DUCKO_CALL_SYNTHETIC_MEDIA=1` to run calls without audio hardware or a camera in debug builds, or `except-screen` in place of the 1 to share the real screen (details in the lume-vm skill, Calls).

Set `DUCKO_PROFILE=<name>` to run multiple isolated instances side by side. The name is appended to the Dev folder and to the UserDefaults suite, as in `Ducko-Dev-alice/` and `im.ducko.dev.alice`.

With `DUCKO_PREFERENCES_IN_PROFILE=1` as well, a debug build keeps its UserDefaults in `Preferences.plist` inside the profile's folder, so deleting the folder removes them. `ThrowawayProfile`, `CLIProcess` and `AppAccessor` set it for the CLI and app processes they launch.

## Lint & Format

SwiftFormat and SwiftLint are installed via Homebrew, and CI installs the exact release each pins. SwiftLint is pinned via `swiftlint_version` in `.swiftlint.yml`, which fails lint on any other version. SwiftFormat is pinned via `--minversion` in `.swiftformat`, which locally is only a floor, so `lint.sh` warns when the local SwiftFormat differs. When Homebrew moves past a pin, bump it and fix any new violations in the same commit.

`file_length` and `type_body_length` are a ratchet. A `// swiftlint:disable` marker for either rule names that file or type as a split candidate, not an exemption, and the set of markers only shrinks. When code trips a limit, split it rather than raising the limit or adding a marker. Both counts exclude comment-only and blank lines, so `wc -l` overstates them.

`IntegrationTests/.swiftlint.yml` inherits the root `.swiftlint.yml` through `parent_config`, and `lint.sh` and `format.sh` run it in a second pass. It holds only what differs for that package, each with its reason.

Before installing Periphery, which checks for unused code, or changing its version, its license sign-in or its CI run, read DEVELOPMENT.md, "Periphery".

Use `// periphery:ignore` only for real false positives: C callback parameters, properties read only through synthesized `Encodable` or `Equatable`, test properties that keep a weak reference alive, tokens held only to keep an observation alive, such as `NSKeyValueObservation`, and objects held only because a framework refers to them weakly, such as a delegate. Wire up or delete everything else. A feature being specced but not yet wired is not a reason to ignore it.

```
./Scripts/format.sh            # Auto-format + autocorrect
./Scripts/lint.sh              # Check format + lint + unused code (read-only)
./Scripts/periphery.sh         # Check unused code only (read-only)
./Scripts/install-hooks.sh     # install pre-commit hook (runs lint.sh unless a commit stages no code or lint config)
```

Lint needs Xcode 27, because Periphery reports different unused properties under Xcode 26. CI runs on the `xcode-27` runner image, and each macOS job in `ci.yml`, `release-build.yml` and `release.yml` names the local Xcode in `DEVELOPER_DIR`. Bump all three workflows together with the local Xcode.

## Agent Skills

All project-visible agent skills live under `Skills/`. `.claude/skills` and `.agents/skills` are single top-level symlinks pointing at `../Skills`, so adding a new skill is just `mkdir Skills/<name>` — nothing else to wire up.

See `Skills/ATTRIBUTION.md` for the upstream sources and copyright notices of skills not written for this repo.

Skills are public. Write accounts as the placeholders `USER_JID`, `CHAT_PARTNER_JID` and `PASSWORD_HERE`, never a real test account, server or password. The Lume VM fixture's accounts and fixture-only passwords in `Skills/lume-vm/fixture` are the exception, since they exist only inside the disposable VM.

## Git Workflow

Ducko works trunk-based. Commit fixes, CI, lint and tooling fixes included, directly on `main` and check CI on the pushed commit. Don't open a branch or draft PR just to pre-check CI; when CI fails, fix forward with another commit on `main`. A push that changes only files `ci.yml` lists under `paths-ignore`, such as a skill's `SKILL.md`, gets no CI run, so there is none to check.

`ci.yml` builds only the debug configuration. `release-build.yml` packages the release build on pushes that change its packaging inputs, and on demand with `gh workflow run release-build.yml`. Other pushes never build release, so a break in release-only code can go unnoticed until the release skill builds it locally before tagging.

## Code Conventions

- **No Objective-C**: pure Swift, no `@objc`, no NSObject subclasses. The exceptions:
  - NSObject subclasses conforming to a system framework's delegate protocols, or to another of its protocols that requires an NSObject (e.g. `AppDelegate`, `NotificationManager`, the contact-list `Coordinator`, the camera's `FrameReceiver`, the screen sharing's `SystemScreenUnit`, Quick Look's `QuickLookItem`)
  - AppKit view subclasses where an override or a hosted cell is the only hook (e.g. `HostingTableCellView`, `ContactListTableControl`, `QuickLookHostView`, `JumpButtonHost`)
  - A minimal `@objc` target/action trampoline where AppKit requires a selector (e.g. `NSMenuItem.action`, which can't take a closure)
  - NSObject adapters for WebRTC's delegate, audio-device, renderer and codec protocols, inside `DuckoMedia` only
- **Value types preferred**: structs and enums over classes, except where reference semantics are required (`@Observable`, `@Model`, actors)
- **XMLElement naming**: our `XMLElement` struct (in DuckoXMPP) conflicts with Foundation's `NSXMLElement`. In DuckoCore files (which always import Foundation), use `DuckoXMPP.XMLElement` to disambiguate.
- **Testing**: use Swift Testing (`import Testing`, `@Test`, `#expect`, `#require`). Struct-based suites, parameterized tests via `@Test(arguments:)`. For preferences, use `PreferencesFixture`.
- **Concurrency**: value types (struct/enum) are automatically `Sendable`. Use actors for mutable shared state.
- **libxml2 / CLibxml2**: DuckoXMPP uses libxml2 via a `CLibxml2` system library target (`Sources/CLibxml2/`). For C callbacks that need a back-reference to a Swift class, use the `Unmanaged.passUnretained(self).toOpaque()` pattern — do not use NSObject or `@objc`.
- **CryptoKit**: On macOS 26 it does not re-export Foundation, so `some DataProtocol` is out of scope in DuckoXMPP. Use `[UInt8]` for parameters that feed `HashFunction.hash(data:)`.
- **Exhaustive switches**: Never use `default:` when switching on project-defined enums. List all cases explicitly so the compiler catches new cases at build time.
- **Compiler warnings**: Ducko's own targets treat warnings as errors (`Package.swift`, `IntegrationTests/Package.swift`). Fix a warning; don't downgrade it with `treatWarning(_:as:)` or `-suppress-warnings`. Concurrency diagnostics at a call to a `@preconcurrency` API, such as SwiftUI's `Binding(get:set:)`, stay warnings even so. They don't fail the build, so look for them in the compiler's output.
- **Single-line text**: in DuckoUI, limit a `Text` to one line with `singleLine()` instead of `lineLimit(1)`. `singleLine()` shows the full text as a tooltip while the line is too wide to fit. Build the `Text` with `Text(joiningLines:)` when the string may hold line breaks, such as a status message or a room subject, because a one-line label otherwise ends at the first break. For a name, use a contact's `displayName`, a conversation's `title(with:)` or an account's `displayTitle`, which are already on one line. Never put a raw `name` or `localAlias`, or the `displayName` of a conversation or account, in a label. Keep `lineLimit(1)` where the text shrinks to fit instead of being cut off, or where the surrounding control already shows the full text as its own tooltip, as a chat tab does.
- **SIGPIPE**: DuckoApp does not ignore SIGPIPE, so a send on a peer-reset socket would terminate it. NIO owns XMPP channel sockets and their SIGPIPE suppression. Open raw TCP/SOCKS5 sockets through `connectTCPSocket` and call `disableSIGPIPE` on accepted sockets. A test that writes to a child process's pipe sets `F_SETNOSIGPIPE` on its write end, as `ThrowawayProfile` does, so a child that exits without reading fails the write rather than killing the test runner.
- **Secret files**: write credentials, keys and tokens with `Data.writeOwnerOnly(to:)`, and create their directories with `FileManager.createOwnerOnlyDirectory(at:)`. Never write with `.atomic` and chmod afterwards.
- **Chat history deletion is opt-in**: every surface asks the user, or needs an explicit flag, before it deletes transcripts.
- **Probe servers only with committed input**: a network check that a text field drives, such as whether a server offers browser sign-in, runs once the input is committed (focus leaves the field, or Return), never on a debounce while typing. A half-typed domain would otherwise receive the user's full address.
- **American English**: write new user-facing text and docs in American spelling ("canceled", "license") and with the Oxford comma. Identifiers and JSON values keep the spelling they have.
- **User-facing error text**: each layer adds only context it uniquely knows. DuckoXMPP error payloads and `displayText` carry bare, readable detail, including the phrases for its typed protocol conditions and failure reasons. That detail has no API names, no numeric status codes, and no repeated failure label. The DuckoCore `LocalizedError` extension adds the single summary label. DuckoUI and DuckoCLI show that text without an operation label like "Error:" or "Failed:" and signal error state visually instead. The CLI's human-readable formatters add only a single lowercase `error:` severity marker, and JSON signals severity through its `type` field. swift-argument-parser's own `Error: ` prefix on errors thrown out of a command is left to that library. When an event carries raw pieces that must be combined into one message (e.g. a stream error's condition and text), DuckoCore composes it once in a helper that GUI and CLI share, while JSON output keeps the raw structured fields.
