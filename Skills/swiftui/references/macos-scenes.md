# macOS Scenes Reference

> SwiftUI scene types for macOS apps — `Settings`, `MenuBarExtra`, `WindowGroup`, `Window`, `UtilityWindow`, and `DocumentGroup`. Covers macOS-only scenes and cross-platform scenes with macOS-specific behavior.

## Table of Contents

- [Quick Lookup Table](#quick-lookup-table)
- [Settings (macOS-only)](#settings-macos-only)
- [MenuBarExtra (macOS-only)](#menubarextra-macos-only)
- [WindowGroup (macOS behavior)](#windowgroup-macos-behavior)
- [Window](#window)
- [Links From Other Apps](#links-from-other-apps)
- [UtilityWindow (macOS-only)](#utilitywindow-macos-only)
- [DocumentGroup](#documentgroup)
- [Platform Conditionals](#platform-conditionals)
- [Best Practices](#best-practices)

---

## Quick Lookup Table

| API | Availability | macOS-Only? | macOS-Specific Behavior |
|-----|-------------|:-----------:|------------------------|
| `WindowGroup` | macOS 11.0+ | No | Multiple window instances, tabbed interface, automatic Window menu commands |
| `Window` | macOS 13.0+ | No | App quits when sole window closes; adds itself to Windows menu |
| `UtilityWindow` | macOS 15.0+ | Yes | Floating tool palette; receives `FocusedValues` from active main window |
| `Settings` | macOS 11.0+ | Yes | Presents preferences window (Cmd+,) |
| `MenuBarExtra` | macOS 13.0+ | Yes | Persistent icon/menu in the system menu bar |
| `DocumentGroup` | macOS 11.0+ | No | Document-based menu bar commands (File > New/Open/Save); multiple document windows |

---

## Settings (macOS-only)

Presents the app's preferences window, accessible via **Cmd+,** or the app menu. SwiftUI automatically enables the Settings menu item and manages the window lifecycle.

```swift
Settings {
    TabView {
        Tab("General", systemImage: "gear") { GeneralSettingsView() }
        Tab("Advanced", systemImage: "star") { AdvancedSettingsView() }
    }
    .frame(width: 500)
}
```

Use `TabView` with `Tab` items for multi-pane preferences. Each tab's content is typically a `Form` with `@AppStorage`-backed controls. Give the `TabView` one shared width and each pane its own height, so the window resizes to the pane without shifting the toolbar buttons — see [components/macos-settings.md](components/macos-settings.md).

### SettingsLink (macOS 14.0+)

A button that opens the Settings scene. Use for in-app navigation to preferences.

```swift
struct SidebarFooter: View {
    var body: some View {
        SettingsLink {
            Label("Preferences", systemImage: "gear")
        }
    }
}
```

### openSettings environment action (macOS 14.0+)

Programmatically open (or bring to front) the Settings window.

```swift
struct OpenSettingsButton: View {
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        Button("Open Settings") {
            openSettings()
        }
    }
}
```

---

## MenuBarExtra (macOS-only)

Renders a persistent control in the system menu bar. Two styles available:
- **`.menu`** (default) — standard dropdown menu
- **`.window`** — popover panel with custom SwiftUI views

### Menu-style (dropdown)

```swift
MenuBarExtra("My Utility", systemImage: "hammer") {
    Button("Action One") { /* ... */ }
    Button("Action Two") { /* ... */ }
    Divider()
    Button("Quit") { NSApplication.shared.terminate(nil) }
}
```

### Window-style (popover panel)

```swift
MenuBarExtra("Status", systemImage: "chart.bar") {
    DashboardView()
        .frame(width: 240)
}
.menuBarExtraStyle(.window)
```

**Variations:**
- **Toggleable** — pass `isInserted:` with an `@AppStorage` binding to let users show/hide the extra: `MenuBarExtra("Status", systemImage: "chart.bar", isInserted: $showMenuBarExtra)`
- **Menu-bar-only app** — use `MenuBarExtra` as the sole scene + set `LSUIElement = true` in Info.plist to hide the Dock icon. The app auto-terminates if the user removes the extra from the menu bar.

**Closing the window-style panel** (observed on macOS 27):
- Call `cancelOperation(nil)` on the panel's window. After `close()` or `orderOut(_:)`, SwiftUI still counts the panel as open: the item stays highlighted, and the next click on it does nothing.
- Close the panel before setting `isInserted` to `false`, or it stays on screen without its item.
- The content keeps its `@State` from one opening to the next, and `onDisappear` does not run when the panel leaves the screen. To reset or stop something then, watch the window's `occlusionState` with `OnScreenObserver` (`Sources/DuckoUI/Shared/OnScreenObserver.swift`). It also reports a window that is covered whole or on another Space.

**Custom `label:` views** (observed on macOS 27):
- **Light or dark bar** — `@Environment(\.colorScheme)` follows the app, while the bar can differ, such as dark over a dark wallpaper in a light app. To pick artwork for the bar, host an `NSViewRepresentable` in the label and resolve its view's `effectiveAppearance` with `bestMatch(from: [.aqua, .darkAqua])` in `viewDidChangeEffectiveAppearance`, reporting it from a `Task` since AppKit can call it while SwiftUI updates the label, which delivers the first value and every later change. The view's `window` stays `nil`, so don't wait for a window or read its appearance.
- **Accessibility** — `.accessibilityLabel` becomes the item's accessible name and updates live. `.accessibilityValue` never reaches it, so put state into the `.accessibilityLabel` string, such as "Mail, 3 unread". The title of an icon-only `Label` does not name the item here either; add `.accessibilityLabel`.

---

## WindowGroup (macOS behavior)

On macOS, `WindowGroup` supports:
- **Multiple window instances** — users can open many windows from File > New Window
- **Tabbed interface** — users can merge windows into tabs
- **Automatic Window menu** — commands for window management appear automatically

```swift
@main
struct Mail: App {
    var body: some Scene {
        // Basic multi-window support
        WindowGroup {
            MailViewer()
        }

        // Data-presenting window opened programmatically
        WindowGroup("Message", for: Message.ID.self) { $messageID in
            MessageDetail(messageID: messageID)
        }
    }
}

// Open a specific window programmatically
struct NewMessageButton: View {
    var message: Message
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button("Open Message") {
            openWindow(value: message.id)
        }
    }
}
```

In AppKit, the `identifier` of a `Window`'s `NSWindow` is the scene's id. A window of a `WindowGroup` with an id is identified as `<id>-AppWindow-<n>`, so match the prefix `<id>-AppWindow-` (observed on macOS 27).

> **Key difference from `Window`:** `WindowGroup` keeps the app running even after all windows are closed. `Window` (as sole scene) quits the app when closed.

---

## Window

A single, unique window scene. The system ensures only one instance exists.

```swift
@main
struct Mail: App {
    var body: some Scene {
        WindowGroup {
            MailViewer()
        }

        // Supplementary singleton window
        Window("Connection Doctor", id: "connection-doctor") {
            ConnectionDoctor()
        }
    }
}

// Open programmatically — brings to front if already open
struct OpenDoctorButton: View {
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button("Connection Doctor") {
            openWindow(id: "connection-doctor")
        }
    }
}
```

### Window as sole scene

If `Window` is the only scene, the app quits when the window closes:

```swift
@main
struct VideoCall: App {
    var body: some Scene {
        Window("VideoCall", id: "main") {
            CameraView()
        }
    }
}
```

> **Recommendation:** In most cases, prefer `WindowGroup` for the primary scene. Use `Window` for supplementary singleton windows.

### Restoring a Window's content across launches

`.restorationBehavior(.disabled)` (macOS 15.0+) keeps the system from reopening the window at launch. Observed with the macOS 27 SDK, it also stops the window's frame from being remembered: the window opens at its default size and position, and a moved or resized frame is not saved. When the app restores a window's content itself, leave restoration automatic and reopen the window with `openWindow(id:)` at launch.

Observed with the macOS 27 SDK, a window's `onDisappear` fires while the app terminates. State saved from it, such as "the window is closed", is then indistinguishable at the next launch from the user closing the window. Stop saving that state once `applicationShouldTerminate` commits to quitting.

### State and observers in a closable window

An `onChange` in a view of a scene whose window the user can close (`Window`, `WindowGroup`, `Settings`) sees nothing while that window is closed. On reopening, even `onChange(of:initial: true)` reports only the current value, not the changes it missed. Don't maintain app-level shared state, such as an object injected into several scenes, from such an observer. Change it where the action happens, in every scene that can trigger it.

Closing a `Window` hides it rather than destroying it, so its views keep their `@State` and a form shows the last input again on reopening. Reset such state in `onDisappear`. Give an async submit that can outlive the window a token per opening: change it in `onDisappear`, have the Task compare it before writing, and route a result that arrives after close elsewhere, such as a notice in another window, rather than into the hidden form. Observed with the macOS 27 SDK, state written in `onDisappear` stays readable from a Task still running after a `WindowGroup` window or a sheet closed.

---

## Links From Other Apps

To decide per link which window opens, take links in the app delegate's `application(_:open:)` and put `.handlesExternalEvents(matching: [])` on every `Window` and `WindowGroup`:

```swift
@main
struct MyApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @Environment(\.openWindow) private var openWindow

    var body: some Scene {
        // Here, because the link that launches the app arrives before any window appears.
        AppDelegate.openWindow = { openWindow(id: $0) }
        return scenes
    }

    @SceneBuilder private var scenes: some Scene {
        Window("Main", id: "main") { MainView() }
            .handlesExternalEvents(matching: [])
        Window("Item", id: "item") { ItemView() }
            .handlesExternalEvents(matching: [])
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    static var openWindow: (_ id: String) -> Void = { _ in }

    func application(_ application: NSApplication, open urls: [URL]) {
        // Pass the link's content to the window here.
        Self.openWindow("item")
    }
}
```

- **Without the modifier** — SwiftUI rebuilds the first window on every link, even though the delegate takes it. `onOpenURL` on a `Window` is no way around it: it brings that window up each time (both observed in a probe app on macOS 27.0.1).
- **With the modifier** — a running app opens only the windows it opens itself, also when all were closed (observed in Ducko on macOS 27.0.1, whose `Settings` and `MenuBarExtra` scenes go without the modifier).
- **Cold launch by link** — with no saved windows to restore, SwiftUI then opens none by itself (observed in the probe app), so open one for every link, including one the app can't use. The link reaches the delegate before any window appears, too early for an `openWindow` captured in a view. One assigned while `App.body` is evaluated works, with or without saved windows being restored (observed in Ducko on macOS 27.0.1).
- **Plain `body`** — assign the closure in a `body` with an explicit `return`, and keep the scenes in a `@SceneBuilder` property. `let _ = …` inside the builder compiles too, but SwiftLint's autocorrect turns it into `_ = …`, which doesn't.

### Becoming the default app for a scheme

Call `NSWorkspace.setDefaultApplication(at:toOpenURLsWithScheme:)` from an async function or a `Task`:

```swift
try await NSWorkspace.shared.setDefaultApplication(at: Bundle.main.bundleURL, toOpenURLsWithScheme: "myscheme")
```

In the top-level code of a `swift` script, pass a completion handler and wait for it instead. The same `try await` line picks the synchronous overload there, whose completion handler defaults to `nil`, so it doesn't wait for the change or throw its error. The compiler only warns that no `async` operations occur within `await` (observed with Swift 6.4 and the macOS 27 SDK).

For the `xmpp` scheme, the change took effect at once and without a prompt on macOS 27.0.1. Apple's documentation says some schemes need the user's consent, so read the default app again with `urlForApplication(toOpen:)` instead of assuming the change was made.

---

## UtilityWindow (macOS-only)

A specialized floating window for tool palettes and inspector panels. Available since macOS 15.0.

**Key behaviors:**
- Receives `FocusedValues` from the focused main scene (like menu bar commands)
- Floats above main windows (default level: `.floating`)
- Hides when the app is no longer active
- Only becomes focused when explicitly needed (e.g., clicking the title bar)
- Dismissible with the Escape key
- Not minimizable by default
- Automatically adds a show/hide item to the View menu

```swift
@main
struct PhotoBrowser: App {
    var body: some Scene {
        WindowGroup {
            PhotoGallery()
        }

        UtilityWindow("Photo Info", id: "photo-info") {
            PhotoInfoViewer()
        }
    }
}

struct PhotoInfoViewer: View {
    // Automatically updates based on whichever main window is focused
    @FocusedValue(PhotoSelection.self) private var selectedPhotos

    var body: some View {
        if let photos = selectedPhotos {
            Text("\(photos.count) photos selected")
        } else {
            Text("No selection")
                .foregroundStyle(.secondary)
        }
    }
}
```

> **Tip:** Remove the automatic View menu item with `.commandsRemoved()` and place a `WindowVisibilityToggle` elsewhere in your commands.

---

## DocumentGroup

Document-based apps with automatic file management. On macOS, provides:
- **Document-based menu bar commands** (File > New, Open, Save, Revert)
- **Multiple document windows** simultaneously
- On iOS, shows a document browser instead

```swift
DocumentGroup(newDocument: TextFile()) { config in
    ContentView(document: config.$document)
}
```

The document type must conform to `FileDocument` (value type) or `ReferenceFileDocument` (reference type). Key requirements:

```swift
struct TextFile: FileDocument {
    static var readableContentTypes: [UTType] { [.plainText] }
    var text: String = ""
    init() {}
    init(configuration: ReadConfiguration) throws {
        text = String(data: configuration.file.regularFileContents ?? Data(), encoding: .utf8) ?? ""
    }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: Data(text.utf8))
    }
}
```

For multiple document types, add additional `DocumentGroup` scenes — use `DocumentGroup(viewing:)` for read-only formats.

---

## Platform Conditionals

Always wrap macOS-only scenes in `#if os(macOS)`:

```swift
@main
struct MyApp: App {
    var body: some Scene {
        WindowGroup {
            ContentView()
        }

        #if os(macOS)
        Settings {
            SettingsView()
        }

        MenuBarExtra("Status", systemImage: "bolt") {
            StatusMenu()
        }
        #endif
    }
}
```

---

## Best Practices

- **Use `Settings`** for preferences — prefer this over a custom preferences window
- **Use `MenuBarExtra`** for menu bar items — prefer this over managing AppKit's `NSStatusItem` directly
- **Use `WindowGroup`** as the primary scene — reserve `Window` for supplementary singletons
- **Use `UtilityWindow`** for inspectors/palettes — it handles floating, focus, and visibility automatically
- **Use `DocumentGroup`** for document-based apps — it provides the full File menu and document lifecycle
- **Gate macOS-only scenes** with `#if os(macOS)` for multiplatform projects
- **Use `openWindow(id:)`** to open windows programmatically — it brings existing windows to front
