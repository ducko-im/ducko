<p align="center">
  <img src="AppIcon.png" width="128" height="128" alt="Ducko app icon">
</p>

<h1 align="center">Ducko</h1>

<p align="center">
  A native, open-source XMPP client for the Mac.<br>
  <a href="https://ducko.im/">ducko.im</a>
</p>

<p align="center">
  <img src="https://img.shields.io/badge/platform-macOS_26%2B-blue" alt="macOS 26+">
  <img src="https://img.shields.io/badge/swift-6.2-orange" alt="Swift 6.2">
  <img src="https://img.shields.io/github/license/ducko-im/ducko" alt="License">
</p>

<p align="center">
  <a href="https://ducko.im/">
    <picture>
      <source media="(prefers-color-scheme: dark)" srcset="https://ducko.im/screenshots/contacts-and-chats-dark.png">
      <img src="https://ducko.im/screenshots/contacts-and-chats.png" width="840" alt="Ducko on a Mac: the Contacts window next to a chat about a picnic by the lake">
    </picture>
  </a>
</p>

## Features

- Chats and rooms with replies, reactions, corrections, and file sharing
- End-to-end encryption with OMEMO, also with Conversations and other apps that use its older format
- Audio and video calls with screen sharing, between two people
- Several accounts at once, with messages and read state in step with your other devices where the server supports it
- A `ducko` command-line tool for scripts, with an interactive mode

[`ducko.doap`](ducko.doap) lists the RFCs and XEPs Ducko implements, and what is missing from the partial ones.

## Install

Requires macOS 26 or later on a Mac with Apple Silicon.

Download the DMG from the [latest release](https://github.com/ducko-im/ducko/releases/latest), or install with [Homebrew](https://brew.sh):

```sh
brew install ducko-im/tap/ducko
```

Homebrew also links the `ducko` command-line tool. If you installed from the DMG, choose Ducko ▸ Install Command Line Tools… instead.

Ducko updates itself. To update with `brew upgrade` instead, turn off automatic update checks in Settings ▸ General.

Coming from Adium? File ▸ Import from Adium… brings over your XMPP accounts and chat logs.

## Building

Building Ducko needs Xcode 27.

```sh
./Scripts/compile_and_run.sh   # Package a debug Ducko.app and launch it
swift run DuckoCLI             # Run the CLI
swift test                     # Run the unit tests
```

`swift run DuckoApp` starts the app faster, but without an app bundle, so notifications and updates are off. Debug builds keep their data apart from an installed Ducko.

[DEVELOPMENT.md](DEVELOPMENT.md) covers code style and the integration tests. To contribute, start with [CONTRIBUTING.md](.github/CONTRIBUTING.md).

## Architecture

Eight SwiftPM modules with clear dependency boundaries:

```
DuckoXMPP  (standalone XMPP protocol implementation)
    ^
    |
DuckoCore  (domain types, services, business logic)
    ^            ^
    |            |
DuckoData    DuckoUI
    ^            ^
    |            |
    +-- DuckoApp --+  (+ Sparkle)

DuckoMedia  →  depends on DuckoCore  (+ WebRTC), linked by DuckoApp only

DuckoCLI  →  depends on DuckoCore, DuckoData, DuckoXMPP  (+ swift-argument-parser)

DuckoStatusIconHelper  (standalone)
```

| Module | Purpose |
|--------|---------|
| **DuckoXMPP** | Standalone, reusable XMPP library. Connection, stream parsing, SASL auth, stanza types, JID types, OMEMO, Jingle, and other XEP modules. |
| **DuckoCore** | Domain layer. Account/Contact/Conversation types, service objects, message filter pipeline, transcript files, import from Adium. |
| **DuckoData** | SwiftData store for accounts, contacts, conversations, and OMEMO keys, mapped to and from domain types. |
| **DuckoUI** | View layer. SwiftUI views and their state. |
| **DuckoMedia** | Media engine for calls. Google's WebRTC, and the audio devices, cameras, and shared screens it works with. |
| **DuckoApp** | GUI entry point. Dependency wiring, windows and menus, notifications, Sparkle updates. |
| **DuckoCLI** | CLI entry point. Subcommands, interactive REPL, terminal output formatting. |
| **DuckoStatusIconHelper** | Stub executable of the helper apps whose icons the Dock shows for the user's status. |

## Key Decisions

| Decision | Choice | Rationale |
|----------|--------|-----------|
| Platform | macOS 26+, Apple Silicon | Focus on one platform and its current APIs |
| Language | Swift 6.2 | Latest concurrency features, strict sendability |
| Build system | SwiftPM | No Xcode project. Clean, reproducible builds. |
| Distribution | DMG and Homebrew, updated by Sparkle | No App Store sandbox constraints |
| Persistence | SwiftData (metadata) + JSONL transcripts | Declarative metadata store; append-only message log keeps history portable |
| UI | SwiftUI, Contacts and chats in separate windows | Contacts stay in view beside the chats, which are tabs in one window |
| CLI | swift-argument-parser | Scriptable + interactive access alongside GUI |

## License

Distributed under the GNU General Public License v3.0. See the [LICENSE](LICENSE) file for details. Bundled dependency licenses are in [Resources/ThirdPartyLicenses](Resources/ThirdPartyLicenses).
