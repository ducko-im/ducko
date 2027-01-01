# Development

Details for single tasks. `AGENTS.md` names the task most sections are for. To build and run Ducko, see the [README](README.md).

## Code Style

[SwiftFormat](https://github.com/nicklockwood/SwiftFormat) and [SwiftLint](https://github.com/realm/SwiftLint) enforce code style, and Periphery Pro flags unused code (see [Periphery](#periphery)). Install them via Homebrew:

```sh
brew install swiftlint swiftformat periphery-pro/tap/periphery-cli
periphery auth login              # Periphery Pro license, free for open source
./Scripts/install-hooks.sh        # Pre-commit hook (run once after cloning)
./Scripts/format.sh               # Auto-format + autocorrect
./Scripts/lint.sh                 # Check format + lint + unused code (read-only)
./Scripts/periphery.sh            # Check unused code only (read-only)
```

## Agent Skills

Project-specific [agent skills](https://agentskills.io/) live in `Skills/`. Each one's `SKILL.md` says what it is for.

## TLS integration fixtures

Transport fixtures use a local Python peer and fresh test certificates. Run the TLS policy cases with a Python linked to modern OpenSSL (including TLS 1.3), and the `tls-exporter` interop cases with an OpenSSL 3 or later binary:

```sh
DUCKO_TLS_PYTHON=/opt/homebrew/bin/python3 DUCKO_TLS_OPENSSL=/opt/homebrew/bin/openssl swift test --filter 'NIO|Transport|TLSInfo'
```

`NIOProtocolVersionTests` is skipped when `DUCKO_TLS_PYTHON` is unset, and `NIOExporterInteropTests` when `DUCKO_TLS_OPENSSL` is unset; report either skip rather than treating it as coverage.

Ducko reads the TLS 1.3 exporter secret through swift-nio-ssl's key-log callback. If a swift-nio-ssl update changes that callback, the `tls-exporter` binding disappears, but the TLS handshake still succeeds. Ducko then binds with `tls-server-end-point` where the server also lists it. It refuses sign-in to servers that offer `-PLUS` but list only `tls-exporter`, which includes Prosody in its default setup. `NIOExporterCaptureTests` catches a broken capture on every test run. After any swift-nio-ssl update, also run `NIOExporterInteropTests`, which checks the binding against OpenSSL's, and the live `AuthenticationTests`.

The other opt-in fixtures require a disposable environment: `DUCKO_TLS_INSTALLED_ROOT=1` exercises a root already installed there, `DUCKO_TLS_EXPECT_UNTRUSTED=1` checks its removal, and `DUCKO_TLS_SRV_FIXTURE=1` exercises a configured local SRV fixture. `DUCKO_TLS_FIXTURE_DIRECTORY` selects that environment's certificate files.

`zsh Skills/lume-vm/scripts/vm.sh tlstest [swift test args]` is that environment. In the Lume VM it runs the ordinary matrix first. It then trusts a fresh root and adds the SRV resolver entry for the installed-root and SRV cases, and removes both for the untrusted case. When a run was cut short, its next start removes them again.

Never install fixture trust into a developer's normal keychains. Ordinary tests inject roots without modifying trust stores.

## Integration Tests

Integration tests live in a sibling SwiftPM package at `IntegrationTests/` so a plain `swift test` at the repo root never runs them. They run against live XMPP servers.

Run them with `zsh Skills/lume-vm/scripts/vm.sh itest [swift test args]`. It copies the working tree into the Lume VM, packages the debug app, and resets the VM's own Prosody, ejabberd and coturn, which `vm.sh provision` sets up (see the lume-vm skill's Test servers, and its "Creating the VM from scratch" for the VM itself). It then runs every suite there with the values in `Skills/lume-vm/fixture/fixture.env`. The reset recreates the test accounts and their baseline before every run, so no state drifts between runs.

The fixture turns on the opt-in suites. These are the destructive `account register`/`unregister` round-trip in `CLIAccountTests` (`DUCKO_TEST_REGISTRATION=1`), the XEP-0480 SCRAM upgrade in `SASLUpgradeTests` against the fixture's ejabberd, and the XEP-0493 browser sign-in in `CLISSOTests` (`DUCKO_TEST_SSO=1`). The last acts as the browser against the fixture's OAuth provider. It also turns on the call tests that need the fixture's TURN relay (`DUCKO_TEST_RELAY_COMMAND`) or two accounts on a server without one (`DUCKO_TEST_NO_RELAY_PORT`). When the arguments select the proxy-only file transfer, it runs in a second pass under `DUCKO_JINGLE_PROXY_ONLY=1`.

`sync`, `ui`, `itest`, `tlstest`, `fixture reset` and the test-server part of `provision` run one at a time under a guest lock. A second one exits with the holder's name.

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

For a helper IntegrationTests needs (see AGENTS.md, "Integration Tests"), don't use `@_spi(Testing)` or add a test-support product: `@testable` doesn't reach across package boundaries.

## Packaging

`Resources/Entitlements.plist` holds app entitlements. `Resources/Assets.car` is the precompiled Liquid Glass icon. `Resources/StatusIcons/` holds one such catalog per status face the Dock shows. `Scripts/package_app.sh` wraps each in a helper app under `Contents/Helpers`, because the system draws only an app's icon in the user's icon style. `Resources/MenuBar/` holds the menu bar templates.

`Scripts/package_app.sh` injects `<key>DuckoBuildConfiguration</key><string>${CONF}</string>` (`debug` or `release`) into the bundle's `Info.plist`. The integration-test UI harness (`AppAccessor.assertDebugBundle`) reads this pre-launch and refuses to spawn a release-built bundle, since release ignores `DUCKO_PROFILE` and would route test credentials into the production Keychain and `~/Library/Application Support/Ducko/`.

Only a release bundle's `Info.plist` declares the `xmpp` scheme, so only that one can open `xmpp:` links from other apps. A debug bundle has the same bundle ID, `im.ducko`, so with the scheme it could catch the links meant for an installed Ducko. To try links from other apps with a debug build, use the `DuckoUITest` copy in the Lume VM: `ducko-launch.sh` gives it a bundle ID of its own and adds the scheme (the ducko-ui skill).

Run `Scripts/tests/release_smoke_test.sh` and `Scripts/package_app.sh release` from a throwaway `git clone` in `$TMPDIR`, never in the checkout. The smoke test refuses to run while a packaged `Ducko.app` sits at the repo root, and release packaging overwrites the debug bundle the UI harness checks. To test uncommitted work, carry it over with `git -C <repo> diff --cached --binary | git -C <clone> apply --index`.

## Periphery

Periphery is the commercial Periphery Pro CLI, free for open-source projects. Install it with `brew install periphery-pro/tap/periphery-cli`, which conflicts with the archived `periphery` formula, so uninstall that first. Every scan validates the license over the network, so sign in once locally with `periphery auth login`. The tap only offers the latest release, so CI installs the exact version pinned as `PERIPHERY_VERSION` in `ci.yml`. When the tap moves past the pin, bump it and fix any new findings in the same commit. CI authenticates with the `PERIPHERY_TOKEN` repo secret.

CI runs the scan with `Scripts/periphery.sh` in its Build & Test job, which reuses that job's build. Its Lint job sets `SKIP_PERIPHERY` for `lint.sh`. GitHub withholds secrets from fork pull requests, so CI skips the scan for them.
