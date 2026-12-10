---
name: lume-vm
description: "Run Ducko UI work inside a disposable Lume macOS VM instead of on the host desktop: start and stop the VM, run commands in its logged-in GUI session (Accessibility, screencapture, posted CGEvents, open), switch Light/Dark, and copy builds in and captures out. Use when a UI run would otherwise move the real pointer, bring windows to the front, flip the host's appearance, or capture whatever is on the host screen: demo-screenshots reference captures, smoke tests, ducko-ui end-to-end runs, the integration suites (`vm.sh itest`, also against Openfire with `--server`) and the TLS trust-store cases (`vm.sh tlstest`) against the VM's own XMPP test servers, or when the user asks to \"use the VM\", \"run it in the VM\", \"start the Lume VM\", or \"rebuild the VM\"."
---

# Lume UI-Test VM

A disposable macOS VM for UI automation that must not touch the host desktop, and the home of the XMPP test servers the integration suites run against. Everything goes through `scripts/vm.sh` on the host. Run it with `zsh`, since Bash cannot set the executable bit under `Skills/`. Run it outside the Bash sandbox too, because `lume` and its SSH connection need that.

```sh
vm() { zsh Skills/lume-vm/scripts/vm.sh "$@"; }
vm start
vm gui 'screencapture -x /tmp/s.png'
vm stop
```

Define `vm` in every Bash call that uses it, since shell functions do not carry over between calls. Where the session's command guard refuses a function definition, as in a worktree-isolated session, call `zsh Skills/lume-vm/scripts/vm.sh <cmd>` directly instead, one plain command per call.

## The VM

| | |
|---|---|
| Name, storage | `ducko` in lume's `home` storage (`~/.lume`) |
| System | macOS 27.0.1 (26A434); 6 CPUs, 12 GB; user `lume`, password `lume`, auto-login |
| Display | 2880×1800 pixels, 1440×900 points, backing scale 2.0 |
| Tools | Xcode at `/Applications/Xcode.app`, copied from the host and selected with `xcode-select`, and the Command Line Tools (Swift 6.4, Python 3.9.6). The Peekaboo CLI and Peekaboo.app, copied from the host's installs. The CLI gives the same results whether or not the app runs. Homebrew, with the formulae the test servers need (see Test servers) |
| Desktop | Light appearance, solid `Stone` wallpaper, no hot corners, no desktop widgets, click-wallpaper-to-show-desktop off, host time zone, no screen saver or sleep, update checks and Spotlight indexing off |
| Security | SIP off, so `provision` can write TCC grants; passwordless `sudo`. The published `lume` login and the whole-checkout share are accepted for this local VM |

Python in the VM is 3.9: keep scripts meant to run there free of `match` and of `X | None` annotations evaluated at runtime. That system `python3` is linked against LibreSSL and negotiates TLS 1.2, so a STARTTLS check run with it, such as `scripts/fixture-binding.py`, reports `tls-unique` instead of the bindings a TLS 1.3 client sees. Run such checks with Homebrew's `/opt/homebrew/bin/python3`, which `fixture-guest.sh` picks up by putting Homebrew first on `PATH`.

Website reference captures rely on the Stone wallpaper; switch to another one only for the length of a run that needs it, such as marketing scenes, and set Stone back afterwards. Pick one of the stills on the VM's disk: `Sonoma.heic`, `Mac Blue.heic` (also Pink, Purple, Yellow), `Radial Sky Blue.heic` or the `iMac *.heic` set. The current macOS default is only a download through System Settings › Wallpaper, and `Sonoma.heic` stays light in Dark appearance. Switch with:

```sh
vm gui "osascript -e 'tell application \"System Events\" to tell every desktop to set picture to POSIX file \"/System/Library/Desktop Pictures/Sonoma.heic\"'"
```

To set Stone back, run the same command with `/System/Library/Desktop Pictures/Solid Colors/Stone.png`; `provision` sets it too.

## Commands

| Command | Does |
|---|---|
| `start` | Boot headless, wait for the GUI session, and mute the guest, whose sound plays through the host's speakers. Shares the repo **read-only** and `.build/vm-exchange` read-write |
| `stop` | Shut the guest down, then end the VM process |
| `status`, `view` | Show the lume state; open a viewer window to watch (the user can run it with `!`). The window stays open as long as the VM runs, and only `stop` closes it |
| `sh '<cmd>'` | Run in an SSH shell, in a Background session |
| `gui '<cmd>'` | Run in the GUI session as `lume`, in a login `zsh` started in the home folder |
| `sync` | Copy the working tree into `/Users/lume/work/ducko`, the VM's build folder, keeping its `.build` folders and leaving out `IntegrationTests/.env.test` and `.claude/worktrees`. Refuses when the VM was started from another checkout |
| `ui <script> [args]` | `sync`, then run a `Skills/ducko-ui/scripts` script from the build folder in the GUI session, passing `DUCKO_PROFILE` through |
| `itest [--server prosody\|openfire\|all] [swift test args]` | `sync`, package the debug app, reset Prosody, then run `swift test --package-path IntegrationTests` in the build folder against the test servers. Every suite runs unless the arguments filter them. When the arguments select the proxy-only file transfer, a second pass runs it under `DUCKO_JINGLE_PROXY_ONLY=1`. `--server openfire` builds only DuckoCLI, resets Openfire and runs the Protocol and CLI layers against it (see Openfire). `--server all` runs the Prosody passes, then the Openfire passes, even when Prosody's failed. Exits with the first failing pass's status |
| `tlstest [swift test args]` | `sync`, then run `DuckoXMPPTests`' TLS matrix, then the cases that trust a root in the System keychain or follow a service record, installing that root and record for them and removing them again. A `--filter` replaces the matrix's own filter, and the other arguments go to every pass. Exits with the first failing pass's status |
| `fixture reset [--server prosody\|openfire\|all]` | `sync`, then reset the selected test servers, Prosody by default, to their baseline |
| `push <host> <guest>`, `pull <guest> <host>` | Copy a file or bundle in or out through the exchange folder |
| `screenshot <host png>` | Capture the whole VM screen |
| `appearance light\|dark` | Switch the system appearance |
| `allow` | Press Allow on pending consent alerts |
| `ax list`, `ax press <process> <title>` | List or press buttons and menu items in any app's windows |
| `provision` | Reapply the setup and the test servers; safe to re-run |

SwiftPM writes each Swift Testing report beside its `--xunit-output` path as `<name>-swift-testing.xml`. `itest` adds `-proxy` before the extension for its second pass, and `-openfire` and `-openfire-proxy` for the Openfire passes. `tlstest` adds `-installed-root` and `-removed-root` for its trust-store passes. So `vm itest --xunit-output /tmp/it.xml` leaves `/tmp/it-swift-testing.xml` and `/tmp/it-proxy-swift-testing.xml` in the guest.

`sh` and `gui` pass the remote exit status through. Remote stderr arrives on stdout. Commands run without a timeout; set `DUCKO_VM_TIMEOUT=<seconds>` to bound one. A call cut by that timeout leaves its remote command running, so check with `pgrep -f` on part of the command that it has finished before running it again.

Inside the VM, the shares are at:

- `/Volumes/My Shared Files/<checkout folder name>/`: the repo, read-only, so scripts run straight from it.
- `/Volumes/My Shared Files/vm-exchange/`: the host's `.build/vm-exchange/`.

Shares are fixed when the VM boots, so start it from the checkout whose files you need. Only one session can use the VM at a time. `start` records the checkout it booted from, and `sync` refuses to copy from any other. That refusal most likely means the VM serves another session. When you can message other sessions, ask the one working in the checkout the refusal names, and wait for its answer. When you cannot, or the refusal names no checkout, or no session there answers, wait or ask the user. A session can run under another Claude account and be missing from your list of sessions, so not finding the holder does not mean it ended. A pitfall below covers a VM left over from a finished worktree. Restart the VM from this checkout (`vm stop && vm start`) only once that session or the user confirms it is free. When another session asks to be told once the VM is free, tell it once you are done with the VM and have run `vm fixture reset`, with `--server all` when you used Openfire.

`sync`, `ui`, `itest`, `tlstest`, `fixture reset` and the test-server part of `provision` each run their guest work as one command under the guest's run lock (`scripts/vm-locked.sh`, a kernel `flock` on `/Users/lume/.ducko-vm-lock`), so one session cannot copy over the build folder or reset the servers under another's run. While one holds the lock, any other exits 1 before it copies or changes anything, and prints the holder's checkout, subcommand and start time. The lock lasts as long as that guest command. Interrupting the host's `vm.sh` leaves the command running in the guest, holding the lock, until it ends. Its output is in `/Users/lume/.ducko-vm-lock.log`. To end it early, kill its process group in the guest.

## Running work in the GUI session

- **Permissions.** TCC charges every `sh` and `gui` command to the sshd binaries, which hold Screen Recording, Accessibility and event posting. A freshly rebuilt tool needs no new grant.
- **`gui` versus `sh`.** On this build, capture, AX reads, posted events and `open` work from both. A process executed directly from `sh`, though, lives in the Background session, so launch apps and anything they spawn through `gui`.
- **Swift tools.** Compile on the host into `.build/vm-exchange/bin/` under a new name whenever the source changes, then run it from `/Volumes/My Shared Files/vm-exchange/bin/` through `gui`. A rebuild under the same name can be read stale through the share (see Pitfalls), so `vm.sh` names its own helpers `<tool>-<first 12 hex digits of the source's SHA-256>`. The VM's `swiftc` works too.
- **Pasteboard.** The pasteboard a paste test reads is the GUI session's. To put a file URL or an image on it, write `NSPasteboard.general` from a small Swift tool, built as under Swift tools and run through `gui`.
- **ducko-ui scripts.** `vm ui ducko-launch.sh` builds and launches the `DuckoUITest` copy inside the VM, and every other script then runs as `vm ui <script> [args]` (see the `/ducko-ui` skill). The scripts run only in the VM, or on the host with `DUCKO_UI_HOST=1`, which is only for when the user asks for a run on their Mac. `ducko-import-account.sh` runs only in the VM. `ui` sets `DUCKO_UI_OUTPUT_DIR` to the exchange folder's `ducko-ui/`, so `ducko-screenshot.sh <name>.png` lands in the host's `.build/vm-exchange/ducko-ui/`.
- **Integration tests.** `vm itest` runs every layer (Protocol, CLI, `UILayer`) against the test servers below, with the values in `fixture/fixture.env` exported. `vm itest --server openfire` runs the Protocol and CLI layers with `fixture/openfire.env` exported on top. `sync` also deletes any `IntegrationTests/.env.test` left in the build folder, but the read-only share of the checkout still exposes the file to the guest. The `UILayer` suites skip on the host without `DUCKO_UI_HOST=1`.
- **The app.** Copy a host build onto the VM's disk, for example `vm push "$WORK/DuckoDemo.app" /Users/lume/work/DuckoDemo.app`, and keep work folders on the VM's disk rather than on a share. Launch it through `gui` with the usual environment, such as `DUCKO_PROFILE=… /Users/lume/work/DuckoDemo.app/Contents/MacOS/DuckoApp`.
- **Sparkle's prompt.** From its second launch under a bundle ID whose defaults hold no answer, a packaged Ducko opens with Sparkle's "Check for updates automatically?" prompt, which holds back the Welcome window. `provision` answers it for `im.ducko`, the integration suites' bundle. Answer it for another bundle ID with `vm sh 'defaults write <bundle id> SUEnableAutomaticChecks -bool false'`, or set `SUEnableAutomaticChecks` to false in the copy's `Info.plist`, as the demo and `DuckoUITest` copies do.
- **Where a script runs.** `sysctl -n kern.hv_vmm_present` prints `1` in the VM and `0` on the host.
- **Long-running processes.** A background job such as the stub server or the app keeps the SSH call open as long as it holds the call's output. Detach it through `gui` with `nohup <cmd> >/path/log 2>&1 &`, or launch apps with `open`. A job detached the same way in a `sh` call dies once that call's remote shell exits and its SSH session closes.
- **Automation consent.** The first Apple Event to each target app raises an Allow alert, which stalls `osascript` until answered. Run `vm allow` from a second shell while the call waits, and the call goes on. A call bounded by `DUCKO_VM_TIMEOUT` that timed out is still waiting in the VM, so `vm allow` lets it finish; don't repeat it. The answer persists, and System Events and Finder are already allowed. The user TCC database stays unreadable even with SIP off, so these grants cannot be written in advance.

## Test servers

`provision` sets up the XMPP servers the integration suites, the ducko-ui scripts and the smoke-test party run against, natively in the guest under `/Users/lume/fixture`. Their configs, seed and pins live in `fixture/`, and `scripts/fixture-guest.sh` holds the guest side.

| | |
|---|---|
| Prosody | Prosody 13 built from the pinned tarball against Homebrew's `lua@5.4`, with the community modules `versions.env` names. `ducko.test` (test accounts, open registration, OAuth provider at `https://ducko.test:5281`), `conference.ducko.test`, `upload.ducko.test` (HTTP upload on 5281), `proxy.ducko.test` (Proxy65), and `interop.ducko.test` with `conference.interop.ducko.test`. c2s on 5222 |
| ejabberd | Homebrew's ejabberd, pinned, for `ejabberd.ducko.test`: c2s on 5322, the SCRAM-SHA-256 upgrade (XEP-0480), and registration for `ducko-it-*` names behind a CAPTCHA, whose page is on 5380 |
| Openfire | A pinned Openfire build on Homebrew's `openjdk@21`, with the REST API, Monitoring and HTTP File Upload plugins, for `openfire.ducko.test` and `conference.openfire.ducko.test`: c2s on 5422 (STARTTLS required), BOSH and HTTP upload on 7070 and 7443, proxy65 on 7777, and the admin console and REST API on `127.0.0.1:9090` |
| DNS stub | `scripts/fixture-dns.py` on `127.0.0.1:53536`, which `/etc/resolver/openfire.ducko.test` points at. It answers `_xmpp-client._tcp.openfire.ducko.test` with `0 0 5422 openfire.ducko.test`, so clients reach Openfire without a host or port override |
| Trust and names | A fixture CA, trusted only in the guest's System keychain, issues one leaf for every name. `/etc/hosts` maps the names to `127.0.0.1` in a marked block |
| Daemons | LaunchDaemons `im.ducko.fixture.prosody`, `im.ducko.fixture.ejabberd`, `im.ducko.fixture.openfire` and `im.ducko.fixture.dns`, running as `lume`. Logs are in `/Users/lume/fixture/logs`, and Openfire's own in `/Users/lume/fixture/openfire/logs` |
| Accounts | alice, bob, carol and dave on `ducko.test`, with the passwords in `fixture/fixture.env`. The same four on `openfire.ducko.test`, with the same passwords in `fixture/openfire.env`, which also holds Openfire's `admin` password. The persistent interop accounts are in `fixture/interop-accounts` |

Edit the configs in `fixture/`, since every `provision`, `itest` and `fixture reset` replaces the guest's copies with them. Lines appended to the end of `fixture/prosody.cfg.lua` land in its last `VirtualHost` or `Component` section, not the global scope. Put a global option before the first `VirtualHost`. A second `ssl` assignment replaces the whole table rather than merging into it, so the global `ssl` block, which holds the leaf's certificate and key, overrides an earlier TLS line. Add TLS options such as `protocol` inside that block.

Every `itest` and `fixture reset`, unless given `--server openfire`, deletes `ducko.test`'s data, then seeds alice ↔ bob and alice ↔ carol at `subscription=both`, dave on no roster, a vCard for alice, and the public room `lobby@conference.ducko.test`. So work that needs data to survive belongs on the interop accounts, which no reset touches. Before any test runs, a storage check confirms that baseline. A STARTTLS check also confirms that `ducko.test` advertises the `tls-exporter` channel binding and no other, so a broken exporter capture fails the live `AuthenticationTests` rather than falling back to `tls-server-end-point`. The reset, including the one `provision` ends with, refuses to start while a `DuckoUITest` copy or a DuckoCLI process runs in the VM, since either would reconnect with the fixture accounts.

`SASLUpgradeTests` runs `/Users/lume/fixture/etc/ejabberd-reset-upgrade.sh`, which leaves the upgrade account with only its SCRAM-SHA-1 credential. To offer a proof of work with ejabberd's registration CAPTCHA, run `vm gui 'zsh /Users/lume/work/ducko/Skills/lume-vm/scripts/fixture-guest.sh captcha-pow 4'`, and `captcha-pow off` afterwards.

Ducko logs no stanzas. To see what it sends Prosody, turn Prosody's logging up to debug with `vm sh 'sed -i "" -e "/min = /s/info/debug/" /Users/lume/fixture/etc/prosody.cfg.lua && kill -HUP $(cat /Users/lume/fixture/data/prosody/prosody.pid)'`. Take the log's line count with `vm sh 'wc -l < /Users/lume/fixture/logs/prosody.log'`, run the steps under test, and read only the later lines with `tail -n +<count + 1>`. The next `itest`, or `fixture reset` without `--server openfire`, restores the config and restarts Prosody. A `Received[c2s]` line shows only a stanza's opening tag, so match a module's own line instead. For example, mod_mam logs each query as `Archive query by alice … with=bob@ducko.test when=…<end> rsm={max=50;before=true}`. There `before=true` is an empty `<before/>`, which asks for the newest page in range, and the `when=` end bound places that page before the messages the client holds. A page before a known archive ID shows that ID in place of `true`. `with=*` is a query without a `with` filter.

To stage a server-side event clients cannot send — a kick with actor and reason (`room:set_role(actor_jid, occupant_jid, 'none', reason)`), a destroy with a reason, a mediated invitation, an injected room stanza, or two PEP changes with no gap between them — run one Lua chunk inside Prosody with `prosodyctl shell "> <lua>"`, using the `PATH`, `LUA_PATH`, `LUA_CPATH` and `--config` that `fixture-guest.sh` and its `prosodyctl` wrapper set. To keep the chunk's quotes clear of `vm sh '…'`, put it in a guest file and run `> return dofile('<file>')`, as the reset does with `seed.lua`. A raised Lua error prints as a line starting with `!` while the exit status still reads success, so check the output for one. Two separate CLI commands leave a gap of over 100 ms. A raw newline in an attribute value arrives as a space, so put multi-line text in element text, and test line flattening of attribute text with U+2028.

A first `provision` downloads and builds Prosody, which takes a while. A later run rebuilds nothing whose pin is unchanged, upgrades no formula, and replaces the hosts block and the trusted CA rather than adding a second. `provision` sets Openfire up last. When that fails, as with a pin no longer downloadable, Prosody and ejabberd are still set up and reset. `provision` then ends with "Prosody and ejabberd are ready; Openfire is not" and exits non-zero.

### Openfire

Every `vm.sh fixture reset --server openfire` (or `all`), and every Openfire pass of `itest`, rebuilds Openfire from an empty install of the pinned build, so no state carries over. Its autosetup creates the four accounts from `fixture/openfire.env`, with alice ↔ bob and alice ↔ carol at `subscription=both`. The reset then seeds alice's vCard and the public room `lobby@conference.openfire.ducko.test` through the REST API. A check confirms the accounts, the rosters (dave on none), the vCard, the room, that `tls-server-end-point` is among the advertised channel bindings, and that Openfire serves the fixture leaf. Run that check alone with `vm gui 'zsh /Users/lume/work/ducko/Skills/lume-vm/scripts/fixture-guest.sh check-openfire'`.

A broken Openfire never affects Prosody or ejabberd. A plain `vm.sh itest` or `vm.sh fixture reset` leaves Openfire alone. `--server all` handles Prosody first, then reports a failed Openfire reset and exits non-zero.

The Openfire passes run only the Protocol and CLI layers. `openfire.env` also skips the SSO and SASL upgrade suites, whose services only Prosody and ejabberd offer, and the two MUC moderation tests, since Openfire offers no XEP-0425. Two Openfire bugs show as known issues, and each such test fails once its bug stops showing:

- Both bookmark tests in `BookmarksTests`: Openfire refuses a PEP publish to an existing node whose publish options name `pubsub#send_last_published_item`, a field its node configuration form lacks. Reported to Openfire's Jira as OF-____ (number pending).
- The catch-up test in `MUCMAMTests`: the Monitoring plugin archives a room message under another id than the stanza-id on its live copy, so the catch-up stores it twice. Reported to the Monitoring plugin's GitHub issues as #____ (number pending).

`OPENFIRE_*` in `fixture/versions.env` pins a daily build of `main`, since 5.1.2 never answers the PEP publish OMEMO setup sends. Daily builds stay downloadable for about six days, and an existing VM keeps its downloaded copy, so only a VM provisioned from scratch needs a newer pin. To bump it, take the newest `openfire_<date>.tar.gz` from `https://download.igniterealtime.org/openfire/dailybuilds/`, set `OPENFIRE_BUILD`, `OPENFIRE_URL` and `OPENFIRE_SHA256` (`shasum -a 256`), and run `vm provision`. Once 5.2.0 ships, pin its release tarball the same way. The plugins are pinned by URL and SHA-256 in `OPENFIRE_PLUGINS`.

To see the stanzas Openfire exchanges, turn its packet audit on: `vm gui 'curl -u admin:<password> -H "Content-Type: application/json" -d "{\"key\":\"xmpp.audit.active\",\"value\":\"true\"}" http://127.0.0.1:9090/plugins/restapi/v1/system/properties'`, then the same for `xmpp.audit.message`, `xmpp.audit.presence` and `xmpp.audit.iq`. It writes `/Users/lume/fixture/openfire/logs/jive.audit-*.log`, and the next reset turns it off again. The audit records stanzas only. To see a failure before stream features, capture the guest's loopback during the run with `vm gui 'sudo -n nohup tcpdump -l -A -i lo0 tcp port 5222 or tcp port 5422 > /tmp/lo0.log 2>&1 &'` and stop it with `vm sh 'sudo -n pkill -x tcpdump'`. Everything up to `<proceed/>` is plaintext.

## Interop clients

Clients on the Mac reach the test servers by the VM's IP, which `vm status` shows, without the Mac trusting the fixture CA: each client accepts the fixture certificate in its own trust prompt. Use the accounts in `fixture/interop-accounts`, and rooms on `conference.interop.ducko.test`, which every reset leaves alone. Ducko has no such prompt, so a debug Ducko on the Mac, such as a `/preview` instance, cannot sign in to the test servers: point it at the `/demo-screenshots` stub instead.

- **Conversations** in the Android emulator: add an interop account, and under its server settings set the hostname to the VM's IP and the port to 5222. Accept the certificate when Conversations asks.
- **Profanity** on the Mac: `/connect <interop jid> server <vm ip>`, then `/tls allow` (or `always`) at its certificate prompt. Nothing is added to the Mac keychain.

From the Mac, HTTP upload is out of reach: the interop host offers none, and `ducko.test`'s upload URLs name a host that resolves only in the guest, with a certificate trusted only there. Proxy65 streamhosts carry fixture names the Mac cannot resolve either, so Jingle transfers with a Mac client fall back to in-band bytestreams.

## Updating Xcode

`provision` copies Xcode in only when the VM has none, since any Xcode that builds Ducko will do. To move the VM to the host's newer Xcode, run `vm sh 'sudo rm -rf /Applications/Xcode.app'`, then `vm provision`.

## Creating the VM from scratch

The VM has no baseline copy, so starting fresh means rebuilding it. That is needed when the VM is gone, when its state has drifted past what `provision` repairs, or when a new macOS build is wanted. Delete the old VM first with `lume delete ducko --storage home --force`.

1. Get the IPSW URL with `lume ipsw`, then download it with `curl -fL -C -`. The 27.0.1 image is 26.6 GB. `lume create` installs into a temporary folder in its default storage, `~/.lume`, and the finished VM takes about 30 GB, so check free space where the image goes and in `~/.lume`.
2. `lume create ducko --storage home --ipsw <file> --unattended tahoe --cpu 6 --memory 12 --disk-size 80 --display 2880x1800`
3. Turn off SIP. This needs the user: `lume sip off` cannot read a German Recovery. Have them run `lume run ducko --storage home --recovery-mode true`, choose Options, then Utilities › Terminal (Dienstprogramme › Terminal), run `csrutil disable` with `lume`/`lume`, and shut down.
4. `vm start`, then `vm provision`.
5. Walk Setup Assistant, which reopens at every login until finished. Quitting it logs the session out instead. Read the buttons with `vm ax list`, check each page with `vm screenshot`, and press `vm ax press "Setup Assistant" "<title>"` through: Not Now (Accessibility), Other Sign-In Options, Sign in Later in Settings, Skip, Adult, 18 or older, Continue (analytics left unchecked), Not Now and Continue (FileVault), Only Download Automatically, Continue (Liquid Glass), Get Started.

## Pitfalls

- `lume run --shared-dir path:ro` mangles the path (`…/ducko:ro` becomes `…/duckoo`). `vm.sh` passes `path/:ro`.
- `screencapture -v` records until it is stopped, so a `gui` command running it never returns (`-V <seconds>` is untried). To see an animation frame by frame, run a small ScreenCaptureKit recorder, built as under Swift tools and run through `gui`, that saves every frame it is given. Frames arrive only when the screen changes, so a few seconds yield tens of frames. `defaults write -g NSWindowResizeTime 1.0` in the GUI session before launching the app slows window resizes enough to catch; delete it with `defaults delete -g NSWindowResizeTime` afterwards. Record this way before a preview whenever a change widens a contact-list row or moves rows between sections, since end states miss mid-animation flicker. Rename a fixture contact so its row is the widest and the change makes the window grow, while staying under the contact list's Maximum Width setting, where the window stops resizing. The fixture's short names never truncate mid-resize, and the next `fixture reset` restores them.
- The guest cannot resolve relative symlinks read straight off a share (`Too many levels of symbolic links` on a framework's `Versions/Current`). Copy bundles with `push`, which sends folders as one `ditto` archive, rather than running them from the share.
- After the host replaces a file, as editors do on save, the share can answer the next lookup of it with the old file. That lookup refreshes it, so the one after sees the new file. `sync` walks the tree once with a dry run before copying. Read a just-edited file twice when reading it off the share some other way.
- `vm.sh` stages files in the `.build/vm-exchange` of the checkout it runs from, while the VM's `vm-exchange` share belongs to the checkout that started it. With a VM started from another checkout, `sync`, `ui`, `itest`, `tlstest`, `fixture reset` and `provision` refuse, but `push`, `pull` and `screenshot` fail with `No such file or directory` on a `push-…`, `pull-…` or `screen-…` path, and `ax` and `allow` can fail the same way on `bin/axbuttons-…`. `vm sh 'cat "/Volumes/My Shared Files/vm-exchange/vm-checkout"'` prints the checkout that started the VM. When that is another session's checkout, treat the VM as busy, as the paragraph on shares under Commands says. When it is this session's own, such as the main checkout while working in a worktree, run that checkout's `vm.sh` for copies, or restart the VM from the current checkout.
- `vm-checkout` lives in the `.build/vm-exchange` of the checkout that started the VM, so it is gone once that checkout or its `.build` is removed, while the VM keeps running. Then `vm sh 'ls "/Volumes/My Shared Files/"'` lists the repository share under that checkout's folder name. When `git worktree list` shows no checkout of that name, or only a `prunable` entry, the VM is left over from a finished session. Confirm that `vm sh 'pgrep -fl "DuckoApp|DuckoUITest|stub.py|swift"'` prints nothing, then ask the user before restarting the VM from the current checkout.
- `lume stop` ends the VM process without a guest shutdown. `vm.sh stop` shuts the guest down first.
- lume can lose track of a running VM while its `lume run` process is still alive. `vm.sh status` then shows the VM as not running, `sh`, `gui` and the copy commands fail with "VM 'ducko' is not running", and `sync`, `ui`, `itest`, `tlstest`, `fixture reset` and `provision` say "the VM is not running; run vm.sh start". `vm.sh stop` exits quietly, and `vm.sh start` ends with "no GUI session after 3 minutes" while that process lives. Once the user confirms nothing uses the VM, find that process with `pgrep -fl "lume run ducko"` and `kill -TERM` it, both outside the sandbox like `vm.sh`, confirm it has exited, then run `vm.sh start`.
- `lume ssh` defaults to a 60 s timeout. `vm.sh` turns it off.
- `sh` and `gui` output reaches the host only when the guest command ends, so a long command looks stuck while it runs. For progress, have the command log to a file in the guest and read that file from another call. This holds for the locked commands too, which already log to `/Users/lume/.ducko-vm-lock.log`. The Monitor tool runs sandboxed, where `vm.sh` fails, so poll a guest log with separate `vm sh` calls.
- `lldb -b -o run …` through `vm gui` hangs without starting the program and blocks that call. Bound it with `DUCKO_VM_TIMEOUT`, or end it from a second call with `vm sh 'pkill -f "lldb -b"'`, which a timed-out call also needs. `-NSApplicationCrashOnExceptions YES` crash reports from the guest carry no exception reason either, so log the reason from inside the program under test.
- `start` mutes the guest, so a beep during a VM UI run is heard only when `start` printed "could not mute the guest". The sound server's log below records it either way. A beep usually means the app rejected an input event. That can be a failing UI test, but `UIRosterOutcomeTests` beeps once in any run that includes it, on purpose: it presses ⌘⌫ with no contact selected to check that nothing happens. Read the run's result before naming a cause. To tie a beep to its input, stream the sound server's log during the run, which records every alert sound with the process that played it, even while the guest is muted: `vm gui 'nohup /usr/bin/log stream --style compact --level info --predicate "process == \"systemsoundserverd\" AND eventMessage CONTAINS \"clientPID\"" > /tmp/beeps.log 2>&1 &'`. Give `log` its full path, since zsh's `log` builtin shadows it. Stop the stream afterwards with `vm sh 'pkill -f "/usr/bin/log stream"'`. The harness logs no timestamped inputs, so add temporary tracing of the test's key presses and clicks to match against. The stream prints local time, while Swift's default `Date` and ISO 8601 formats print UTC.
- The guest (macOS 27.0.1) has no `timeout` command, though the host has one. A script that wraps a call in `timeout N` fails with "command not found", which reads as the call itself failing. To end a command after N seconds, run it in the guest as `perl -e 'alarm N; exec @ARGV' <cmd>`. `DUCKO_VM_TIMEOUT` only stops the host's wait (see Commands).
- The Command Line Tools cannot build Ducko: SwiftData's `@Model` fails with "plugin for module 'SwiftDataMacros' not found", which is why `provision` copies Xcode in (3.9 GB, about a minute). Build in the writable copy `sync` keeps, never on the read-only share. Without `.git` there, `package_app.sh` versions the build 0.0.0 build 1, so Sparkle offers the latest release.
- Quitting Setup Assistant, or anything else that ends the login session, leaves the VM at the login window until it reboots: `vm sh 'sudo shutdown -r now'`, then `vm start`.
- Homebrew is part of `provision`, since the test servers need it, so never uninstall it or remove `/opt/homebrew`. Run any other `brew install`, such as a cask for other work, as `HOMEBREW_NO_AUTO_UPDATE=1 HOMEBREW_NO_INSTALL_UPGRADE=1 brew install …`, so it cannot upgrade the test servers' formulae. Uninstall it again when done, as `HOMEBREW_NO_AUTOREMOVE=1 brew uninstall …`: a plain uninstall also removes every dependency nothing else needs, which can include a test-server formula that was present only as a dependency, since `provision` skips formulae already installed. Then confirm with `brew list --versions` that every formula `BREW_FORMULAE` and `OPENFIRE_JDK` in `fixture/versions.env` name is still installed, and run `vm provision` to restore any that is missing.
- `brew uninstall --zap --cask ducko-im/tap/ducko` trashes `~/Library/Preferences/im.ducko.plist`, which holds the `SUEnableAutomaticChecks` answer `provision` writes for the integration suites (see Sparkle's prompt). Run `defaults export im.ducko <file>` before it and `defaults import im.ducko <file>` after.
- A `brew install` started in a `sh` call dies when that call's SSH session ends, like any job (see Long-running processes). Run a manual one through `gui` with `nohup`. `provision` runs Homebrew inside its GUI-session command for the same reason.
- Openfire's tarball ships `bin/openfire.sh` without the executable bit, and the script needs `JAVA_HOME` and `OPENFIRE_HOME` set, so its daemon runs it as `/bin/sh openfire.sh` with both in its environment.
- Openfire names its host without a port as the stream-management `location`, which means 5222, Prosody's port. So every Openfire resume first fails at the location, and Ducko then resumes through the account's usual connection. The Openfire pass of `StreamResumptionTests` covers that fallback.
- Openfire keeps the stream-management session of a client that died without closing its stream for 10 minutes, so a killed test client's account can look online until then or until the next Openfire reset.
- The VM cannot test losing the network: cutting its network also cuts the SSH channel `vm.sh` drives it through. For route loss, have the user toggle Wi-Fi on the Mac while a debug build runs, since turning it off also cuts the agent's session. Check a dropped connection with the `/ducko-cli` skill's relay (`SIGUSR1`) or `StreamResumptionTests`.
