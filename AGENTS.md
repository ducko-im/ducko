# Ducko

A native macOS XMPP client — spiritual successor to Adium.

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
DuckoData   # depends on DuckoCore
DuckoUI     # depends on DuckoCore
DuckoMedia  # depends on DuckoCore, WebRTC (binary target) + CWebRTCAudio (system lib); only DuckoApp links it
DuckoApp    # depends on all + Sparkle
DuckoCLI    # depends on DuckoCore, DuckoData, DuckoXMPP + swift-argument-parser
DuckoStatusIconHelper   # standalone, no dependencies; the executable of the bundled status icon apps
```

These boundaries are strict:
- DuckoXMPP must never import other Ducko modules
- DuckoCore must never import DuckoData, DuckoMedia or DuckoUI
- DuckoUI must never import DuckoData, DuckoMedia or DuckoXMPP
- DuckoCLI must never import DuckoMedia, DuckoUI or Sparkle

## Feature Parity

DuckoApp (GUI) and DuckoCLI (CLI) are independent consumers of DuckoCore. When adding features:

- **CLI formatters**: Update `ANSIFormatter`, `PlainFormatter`, and `JSONFormatter` for any new `XMPPEvent` cases or changed event semantics. In JSON, give one concept one snake_case key across every record type: a `command_result` that echoes an event reuses the event's key for the same value, such as `original_id` for the message a retraction targets.
- **REPL commands**: Add corresponding REPL commands (e.g., `/pm`, `/moderate`) when the GUI gets new interactive features. Add the case to `REPLCommand` in `Sources/DuckoCLI/REPL/`, then the handler in the matching `REPL*Commands.swift` file there, which `REPL.swift` dispatches to.
- **ducko-ui scripts**: Add automation scripts in `Skills/ducko-ui/scripts/` for new UI elements (buttons, context menu items, sheets). Update the ducko-ui skill's script inventory and accessibility identifier list. When an existing element changes its place or behavior, search the skill for it and correct what it says.
- **DOAP**: `ducko.doap` lists the RFCs and XEPs Ducko implements for xmpp.org's software list, which fetches it from `main`. When a change adds a XEP, closes a gap a DOAP note names, or opens a new one, update that entry's status and note. `complete` means the client side of the spec's MUSTs is met and reachable. Before setting it, check every client-side MUST in the spec text, not only the gap the old note named. A XEP whose wire format does not match the spec stays out of the file rather than being listed as `partial`.
- **Website reference states**: When a change alters how a state in the website's reference manifest looks, run the demo-screenshots reference mode after the change lands, and update the website's recreation of that window in `ducko-im/ducko-im.github.io` to match. Do both right after landing, however small the difference, rather than noting them in the backlog.
- **Automatic network side effects**: gate a service's automatic network actions, such as bookmark auto-join, behind a flag that defaults to off, like `BookmarksService.autoJoinEnabled`. This covers actions that others or the user's other devices notice. Reads that only refresh what Ducko shows, such as fetching avatars or bookmarks at sign-in or after an event, need no flag. The app turns such a flag on, and one-shot CLI commands leave it off through `CLIBootstrap`. The interactive REPL turns it on too, except for `ReadStateService.syncsReadState`: no `ducko` command marks anything as read, so none shares how far chats were read.

## Build & Test

```
swift build
swift build --build-tests            # compile test targets without running them
swift test --filter CustomStatusTests   # iterate on one suite or target
timeout 900 swift test               # full gate
swift run DuckoApp                   # run GUI
swift run DuckoCLI                   # run CLI
```

Note: `swift build` only compiles executable and library targets. Use `swift build --build-tests` to verify test target compilation.

After `swift build`, binaries are directly runnable from `.build/debug/` (e.g., `.build/debug/DuckoCLI`).

Bound every full `swift test` with `timeout`, as CI bounds its test step to 10 minutes; the local bound also covers the build. A hung run otherwise never ends. Every later `swift` command in the same tree then waits on its `.build` lock ("Another instance of SwiftPM is already running"), so never start a second `swift` command in a tree while one runs.

A run that a timeout or a kill ended can leave its `swiftpm-testing-helper` idle for up to an hour. Check `pgrep -fl swiftpm-testing-helper` and kill a helper under this checkout's `.build` before the next run. CI runs the suite with `--no-parallel`, so rerun a failure seen only in a parallel local run that way before blaming the change.

GUI automation (smoke tests, the ducko-ui scripts, the `UILayer` integration suites) runs in the Lume VM, so the user's Mac is not disturbed. Run a ducko-ui script with `zsh Skills/lume-vm/scripts/vm.sh ui <script> [args]` and the integration suites with `vm.sh itest [swift test args]`. Both first copy the working tree into the VM. Run them on the Mac only when the user asks for that, with `DUCKO_UI_HOST=1`. `/preview` runs on the Mac. When another session holds the VM, wait or ask the user; never fall back to the Mac.

`Sources/DuckoTestSupport/` is a regular library target that hosts shared test mocks and helpers (`MockPersistenceStore`, `MockTranscriptStore`, `NullCredentialStore`, `PreferencesFixture`, `boundedOutcome`). The `DuckoXMPPTests`, `DuckoCoreTests`, `DuckoDataTests`, `DuckoMediaTests`, `DuckoUITests`, `DuckoAppTests` and `DuckoCLITests` targets depend on it via plain `import DuckoTestSupport`. Add new shared fakes here when more than one test target needs them — single-target fakes stay in the target's own folder. When a test needs more from `MockTransport` (a counter, a connect-failure timing, a held send), add a narrow opt-in hook to it rather than an `XMPPTransport` conformer that forwards to it.

### TLS integration fixtures

Transport fixtures use a local Python peer and fresh test certificates. Run the TLS policy cases with a Python linked to modern OpenSSL (including TLS 1.3), and the `tls-exporter` interop cases with an OpenSSL 3 or later binary:

```sh
DUCKO_TLS_PYTHON=/opt/homebrew/bin/python3 DUCKO_TLS_OPENSSL=/opt/homebrew/bin/openssl swift test --filter 'NIO|Transport|TLSInfo'
```

`NIOProtocolVersionTests` is skipped when `DUCKO_TLS_PYTHON` is unset, and `NIOExporterInteropTests` when `DUCKO_TLS_OPENSSL` is unset; report either skip rather than treating it as coverage.

Ducko reads the TLS 1.3 exporter secret through swift-nio-ssl's key-log callback. If a swift-nio-ssl update changes that callback, the `tls-exporter` binding disappears, but the TLS handshake still succeeds. Ducko then binds with `tls-server-end-point` where the server also lists it. It refuses sign-in to servers that offer `-PLUS` but list only `tls-exporter`, which includes Prosody in its default setup. `NIOExporterCaptureTests` catches a broken capture on every test run. After any swift-nio-ssl update, also run `NIOExporterInteropTests`, which checks the binding against OpenSSL's, and the live `AuthenticationTests`.

The other opt-in fixtures require a disposable environment: `DUCKO_TLS_INSTALLED_ROOT=1` exercises a root already installed there, `DUCKO_TLS_EXPECT_UNTRUSTED=1` checks its removal, and `DUCKO_TLS_SRV_FIXTURE=1` exercises a configured local SRV fixture. `DUCKO_TLS_FIXTURE_DIRECTORY` selects that environment's certificate files.

`zsh Skills/lume-vm/scripts/vm.sh tlstest [swift test args]` is that environment. In the Lume VM it runs the ordinary matrix first. It then trusts a fresh root and adds the SRV resolver entry for the installed-root and SRV cases, and removes both for the untrusted case. When a run was cut short, its next start removes them again.

Never install fixture trust into a developer's normal keychains. Ordinary tests inject roots without modifying trust stores.

### Integration Tests

Integration tests live in a sibling SwiftPM package at `IntegrationTests/` so a plain `swift test` at the repo root never runs them. They run against live XMPP servers.

Run them with `zsh Skills/lume-vm/scripts/vm.sh itest [swift test args]`. It copies the working tree into the Lume VM, packages the debug app, and resets the VM's own Prosody, ejabberd and coturn, which `vm.sh provision` sets up (see the lume-vm skill's Test servers). It then runs every suite there with the values in `Skills/lume-vm/fixture/fixture.env`. The reset recreates the test accounts and their baseline before every run, so no state drifts between runs.

The fixture turns on the opt-in suites: the destructive `account register`/`unregister` round-trip in `CLIAccountTests` (`DUCKO_TEST_REGISTRATION=1`), the XEP-0480 SCRAM upgrade in `SASLUpgradeTests` against the fixture's ejabberd, and the XEP-0493 browser sign-in in `CLISSOTests` (`DUCKO_TEST_SSO=1`), which acts as the browser against the fixture's OAuth provider. It also turns on the call tests that need the fixture's TURN relay (`DUCKO_TEST_RELAY_COMMAND`) or two accounts on a server without one (`DUCKO_TEST_NO_RELAY_PORT`). When the arguments select the proxy-only file transfer, it runs in a second pass under `DUCKO_JINGLE_PROXY_ONLY=1`. `sync`, `ui`, `itest`, `tlstest`, `fixture reset` and the test-server part of `provision` run one at a time under a guest lock. A second one exits with the holder's name.

The VM also runs Openfire for `openfire.ducko.test`. `itest --server openfire` resets it and runs the Protocol and CLI layers against it with `Skills/lume-vm/fixture/openfire.env` on top of `fixture.env`. `--server all` runs the Prosody passes, then the Openfire ones. Without `--server`, `itest` and `fixture reset` leave Openfire alone. See the lume-vm skill's Openfire section for its coverage and known issues.

```
zsh Skills/lume-vm/scripts/vm.sh itest
zsh Skills/lume-vm/scripts/vm.sh itest --filter AvatarTests
zsh Skills/lume-vm/scripts/vm.sh itest --filter "Alice connects to server"
zsh Skills/lume-vm/scripts/vm.sh itest --server all             # Prosody, then Openfire
zsh Skills/lume-vm/scripts/vm.sh fixture reset     # reset Prosody, ejabberd and coturn without testing
zsh Skills/lume-vm/scripts/vm.sh fixture reset --server openfire
```

On the Mac, `swift test --package-path IntegrationTests` skips the credential-gated suites with a reason naming `vm.sh itest`, and still runs the credential-free ones.

To run them on the Mac against a server you host, with a publicly trusted certificate, copy `IntegrationTests/.env.test.example` to `IntegrationTests/.env.test` (git-ignored) and fill it in. `TestCredentials` auto-loads that file on first access, and values set in the shell win. The test domain and MUC service follow Alice's JID. Such a server gets no reset, so it must hold the baseline `TestCredentials` documents.

A linked git worktree has no copy of the file, so the suites skip there; symlink the main checkout's file into the worktree rather than copying or reading it. `vm.sh sync` keeps the file out of the VM's build folder, so VM runs never read it. The VM's read-only share of the checkout still exposes it to the guest.

The `UILayer` suites launch the app and take the foreground, so on the Mac they skip unless `DUCKO_UI_HOST=1` is set. To inspect a failing UI test's accessibility tree, set `DUCKO_HOLD_ON_FAILURE=1`: the harness keeps the app open for 60 seconds before terminating it. Never set it in CI.

On the Mac, the CLI suites spawn the root package's `.build/debug/DuckoCLI`, which `swift test --package-path IntegrationTests` does not rebuild. Run `swift build --product DuckoCLI` after changing CLI code, or the suites drive a stale binary. Likewise, a Mac run of the `UILayer` suites launches the repo-root `Ducko.app`, so run `Scripts/package_app.sh debug` after changing app code. `vm.sh itest` builds both itself: packaging the app also builds the DuckoCLI the CLI suites spawn.

When IntegrationTests needs a helper from DuckoXMPP, DuckoCore or DuckoData, make it plain `public` and say in its doc comment that it is test-only. Don't use `@_spi(Testing)` or add a test-support product: `@testable` doesn't reach across package boundaries.

## Packaging

Ducko packages the app and embedded CLI for arm64 only. Upstream Sparkle binaries retain their supplied architecture slices, while `Scripts/package_app.sh` thins WebRTC to arm64.

`version.env` is the single source of truth for app metadata (`APP_NAME`, `BUNDLE_ID`, `EXEC_NAME`, `CLI_NAME`). All scripts source it.

```
Scripts/package_app.sh [debug|release]   # build + assemble .app bundle
Scripts/compile_and_run.sh               # package + launch (dev loop)
Scripts/create_dmg.sh                    # wrap .app in DMG
Scripts/release.sh                       # build, sign, notarize, DMG, zip
```

`Resources/Entitlements.plist` holds app entitlements. `Resources/Assets.car` is the precompiled Liquid Glass icon. `Resources/StatusIcons/` holds one such catalog per status face the Dock shows. `Scripts/package_app.sh` wraps each in a helper app under `Contents/Helpers`, because the system draws only an app's icon in the user's icon style. `Resources/MenuBar/` holds the menu bar templates.

`Scripts/package_app.sh` injects `<key>DuckoBuildConfiguration</key><string>${CONF}</string>` (`debug` or `release`) into the bundle's `Info.plist`. The integration-test UI harness (`AppAccessor.assertDebugBundle`) reads this pre-launch and refuses to spawn a release-built bundle, since release ignores `DUCKO_PROFILE` and would route test credentials into the production Keychain and `~/Library/Application Support/Ducko/`.

Run `Scripts/tests/release_smoke_test.sh` and `Scripts/package_app.sh release` from a throwaway `git clone` in `$TMPDIR`, never in the checkout. The smoke test refuses to run while a packaged `Ducko.app` sits at the repo root, and release packaging overwrites the debug bundle the UI harness checks. To test uncommitted work, carry it over with `git -C <repo> diff --cached --binary | git -C <clone> apply --index`.

## Logging

Uses `swift-log` as a facade with dual backends:

- **OSLog backend** (`OSLogHandler`) — forwards to Apple's unified logging for Console.app/Xcode debugging, with message text left at OSLog's default `<private>` redaction so JIDs and stanza fragments stay out of Console.app and sysdiagnose archives (use the file log for message text)
- **File backend** (`FileLogHandler`) — writes to `~/Library/Application Support/<app-dir>/Logs/ducko.log` with size-based rotation (5 MB, 5 archives)

Logger labels use dot notation: `Logger(label: "im.ducko.xmpp.client")` — last component is the category (flat lowercase), rest is the subsystem.

`LoggingConfiguration.bootstrap()` is called once at launch (DuckoApp.init / CLIBootstrap.setUp). File log verbosity is controlled by the `advancedLogLevel` UserDefaults key (UI: Preferences > Advanced > Log Level) — "default" → info, "debug" → debug, "verbose" → trace.

**Privacy policy**: error/warning/info/notice must never contain sensitive data (passwords, tokens, keys). Only debug/trace may contain JIDs, stanza fragments, SDP and network addresses. That includes interpolated WebRTC errors, which can quote a call's SDP. Ultra-sensitive data is never logged.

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

Set `DUCKO_CALL_SYNTHETIC_MEDIA=1` to run calls without audio hardware or a camera in debug builds. The app then sends a tone instead of the microphone and plays nothing. It lists three cameras that draw a picture, one of them upright like a phone, and shares a drawn screen without the system's picker. It asks for no access to any of them. With `except-screen` in place of the 1, sharing uses the system's picker and the real screen.

Set `DUCKO_PROFILE=<name>` to run multiple isolated instances side by side:

| Component | Default Dev | `DUCKO_PROFILE=alice` |
|-----------|-------------|----------------------|
| SwiftData (metadata) | `Ducko-Dev/` | `Ducko-Dev-alice/` |
| Transcripts (JSONL) | `Ducko-Dev/Transcripts/` | `Ducko-Dev-alice/Transcripts/` |
| Credentials | `Ducko-Dev/credentials.json` | `Ducko-Dev-alice/credentials.json` |
| UserDefaults | `im.ducko.dev` | `im.ducko.dev.alice` |

With `DUCKO_PREFERENCES_IN_PROFILE=1` as well, a debug build keeps its UserDefaults in `Preferences.plist` inside the profile's folder, so deleting the folder removes them. `ThrowawayProfile`, `CLIProcess` and `AppAccessor` set it for the CLI and app processes they launch.

## Lint & Format

SwiftFormat and SwiftLint are installed via Homebrew, and CI installs the exact release each pins. SwiftLint is pinned via `swiftlint_version` in `.swiftlint.yml`, which fails lint on any other version. SwiftFormat is pinned via `--minversion` in `.swiftformat`, which locally is only a floor, so `lint.sh` warns when the local SwiftFormat differs. When Homebrew moves past a pin, bump it and fix any new violations in the same commit.

`file_length` and `type_body_length` are a ratchet. A `// swiftlint:disable` marker for either rule names that file or type as a split candidate, not an exemption, and the set of markers only shrinks. When code trips a limit, split it rather than raising the limit or adding a marker. Both counts exclude comment-only and blank lines, so `wc -l` overstates them.

`IntegrationTests/.swiftlint.yml` inherits the root `.swiftlint.yml` through `parent_config`, and `lint.sh` and `format.sh` run it in a second pass. It holds only what differs for that package, each with its reason.

Periphery is the commercial Periphery Pro CLI, free for open-source projects. Install it with `brew install periphery-pro/tap/periphery-cli`, which conflicts with the archived `periphery` formula, so uninstall that first. Every scan validates the license over the network, so sign in once locally with `periphery auth login`. The tap only offers the latest release, so CI installs the exact version pinned as `PERIPHERY_VERSION` in `ci.yml`. When the tap moves past the pin, bump it and fix any new findings in the same commit. CI authenticates with the `PERIPHERY_TOKEN` repo secret.

CI runs the scan with `Scripts/periphery.sh` in its Build & Test job, which reuses that job's build. Its Lint job sets `SKIP_PERIPHERY` for `lint.sh`. GitHub withholds secrets from fork pull requests, so CI skips the scan for them.

Use `// periphery:ignore` only for real false positives: C callback parameters, properties read only through synthesized `Encodable` or `Equatable`, test properties that keep a weak reference alive, tokens held only to keep an observation alive, such as `NSKeyValueObservation`, and objects held only because a framework refers to them weakly, such as a delegate. Wire up or delete everything else. A feature being specced but not yet wired is not a reason to ignore it.

```
./Scripts/format.sh            # Auto-format + autocorrect
./Scripts/lint.sh              # Check format + lint + unused code (read-only)
./Scripts/periphery.sh         # Check unused code only (read-only)
./Scripts/install-hooks.sh     # install pre-commit hook (runs lint.sh unless a commit stages no code or lint config)
```

Lint needs Xcode 27. The macOS 27 SDK declares `@State` as a macro, so Periphery reports different unused properties than under Xcode 26, and `--strict` fails on either toolchain's leftovers. CI (`ci.yml`, `release-build.yml`, `release.yml`) runs on the `xcode-27` runner image. Its default Xcode can differ from the local one, so each macOS job names the local Xcode in `DEVELOPER_DIR`. Bump all three workflows together with the local Xcode.

## Agent Skills

All project-visible agent skills live under `Skills/`. `.claude/skills` and `.agents/skills` are single top-level symlinks pointing at `../Skills`, so adding a new skill is just `mkdir Skills/<name>` — nothing else to wire up.

The set is a mix of Ducko-original skills written for this repo and upstream-derived skills merged from open-source catalogs. See `Skills/ATTRIBUTION.md` for per-skill upstream sources and MIT copyright notices.

Skills are public. Write accounts as the placeholders `USER_JID`, `CHAT_PARTNER_JID` and `PASSWORD_HERE`, never a real test account, server or password. The Lume VM fixture's accounts and fixture-only passwords in `Skills/lume-vm/fixture` are the exception, since they exist only inside the disposable VM.

`AGENTS.md` is the shared instructions file; `.claude/CLAUDE.md` is symlinked to it so Claude Code picks up the same content.

`.mcp.json` configures `sosumi` (`https://sosumi.ai/mcp`) for live Apple developer documentation lookups.

## Git Workflow

Ducko works trunk-based. Commit fixes, CI, lint and tooling fixes included, directly on `main` and check CI on the pushed commit. Don't open a branch or draft PR just to pre-check CI; when CI fails, fix forward with another commit on `main`. A push that changes only files `ci.yml` lists under `paths-ignore`, such as a skill's `SKILL.md`, gets no CI run, so there is none to check.

`ci.yml` builds only the debug configuration. `release-build.yml` packages the release build on pushes that change its packaging inputs, and on demand with `gh workflow run release-build.yml`. Other pushes never build release, so a break in release-only code can go unnoticed until the release skill builds it locally before tagging.

## Code Conventions

- **No Objective-C**: pure Swift, no `@objc`, no NSObject subclasses. The exceptions:
  - NSObject subclasses conforming to a system framework's delegate protocols (e.g. `AppDelegate`, `NotificationManager`, the contact-list `Coordinator`, the camera's `FrameReceiver`, the screen sharing's `SystemScreenUnit`)
  - AppKit view subclasses where an override or a hosted cell is the only hook (e.g. `HostingTableCellView`, `ContactListTableControl`, `QuickLookHostView`, `JumpButtonHost`)
  - A minimal `@objc` target/action trampoline where AppKit requires a selector (e.g. `NSMenuItem.action`, which can't take a closure)
  - NSObject adapters for WebRTC's delegate, audio-device, renderer and codec protocols, inside `DuckoMedia` only
- **Value types preferred**: structs and enums over classes, except where reference semantics are required (`@Observable`, `@Model`, actors)
- **XMLElement naming**: our `XMLElement` struct (in DuckoXMPP) conflicts with Foundation's `NSXMLElement`. In DuckoXMPP files, do not `import Foundation` — use stdlib alternatives instead. In DuckoCore files (which always import Foundation), use `DuckoXMPP.XMLElement` to disambiguate.
- **Testing**: use Swift Testing (`import Testing`, `@Test`, `#expect`, `#require`), not XCTest. Struct-based suites, parameterized tests via `@Test(arguments:)`. For preferences, use `PreferencesFixture` and never create a named `UserDefaults(suiteName:)`, because the preferences daemon writes an empty property list back to `~/Library/Preferences` seconds after the suite is removed, even when the file was deleted in between.
- **Concurrency**: value types (struct/enum) are automatically `Sendable`. Never use `@unchecked Sendable`. Use actors for mutable shared state.
- **libxml2 / CLibxml2**: DuckoXMPP uses libxml2 via a `CLibxml2` system library target (`Sources/CLibxml2/`). For C callbacks that need a back-reference to a Swift class, use the `Unmanaged.passUnretained(self).toOpaque()` pattern — do not use NSObject or `@objc`.
- **CryptoKit**: On macOS 26 it does not re-export Foundation, so `some DataProtocol` is out of scope in DuckoXMPP. Use `[UInt8]` for parameters that feed `HashFunction.hash(data:)`.
- **Exhaustive switches**: Never use `default:` when switching on project-defined enums. List all cases explicitly so the compiler catches new cases at build time.
- **Compiler warnings**: Ducko's own targets treat warnings as errors (`Package.swift`, `IntegrationTests/Package.swift`). Fix a warning; don't downgrade it with `treatWarning(_:as:)` or `-suppress-warnings`.
- **Single-line text**: in DuckoUI, limit a `Text` to one line with `singleLine()` instead of `lineLimit(1)`. `singleLine()` shows the full text as a tooltip while the line is too wide to fit. Build the `Text` with `Text(joiningLines:)` when the string may hold line breaks, such as a status message or a room subject, because a one-line label otherwise ends at the first break. For a name, use a contact's `displayName`, a conversation's `title(with:)` or an account's `displayTitle`, which are already on one line. Never put a raw `name` or `localAlias`, or the `displayName` of a conversation or account, in a label. Keep `lineLimit(1)` where the text shrinks to fit instead of being cut off, or where the surrounding control already shows the full text as its own tooltip, as a chat tab does.
- **SIGPIPE**: DuckoApp does not ignore SIGPIPE, so a send on a peer-reset socket would terminate it. NIO owns XMPP channel sockets and their SIGPIPE suppression. Open raw TCP/SOCKS5 sockets through `connectTCPSocket` and call `disableSIGPIPE` on accepted sockets. Never call `signal(SIGPIPE, SIG_IGN)` in tests, since it masks that crash. A test that writes to a child process's pipe sets `F_SETNOSIGPIPE` on its write end instead, as `ThrowawayProfile` does, so a child that exits without reading fails the write rather than killing the test runner.
- **Secret files**: write credentials, keys and tokens with `Data.writeOwnerOnly(to:)`, and create their directories with `FileManager.createOwnerOnlyDirectory(at:)`. Never write with `.atomic` and chmod afterwards.
- **Chat history deletion is opt-in**: never give an `includeHistory` parameter a default, let alone `true`. Every surface asks the user, or needs an explicit flag, before it deletes transcripts.
- **Probe servers only with committed input**: a network check that a text field drives, such as whether a server offers browser sign-in, runs once the input is committed (focus leaves the field, or Return), never on a debounce while typing. A half-typed domain would otherwise receive the user's full address.
- **User-facing error text**: each layer adds only context it uniquely knows. DuckoXMPP error payloads and `displayText` carry bare, readable detail, including the phrases for its typed protocol conditions and failure reasons. That detail has no API names, no numeric status codes, and no repeated failure label. The DuckoCore `LocalizedError` extension adds the single summary label. DuckoUI and DuckoCLI show that text without an operation label like "Error:" or "Failed:" and signal error state visually instead. The CLI's human-readable formatters add only a single lowercase `error:` severity marker, and JSON signals severity through its `type` field. swift-argument-parser's own `Error: ` prefix on errors thrown out of a command is left to that library. When an event carries raw pieces that must be combined into one message (e.g. a stream error's condition and text), DuckoCore composes it once in a helper that GUI and CLI share, while JSON output keeps the raw structured fields.
