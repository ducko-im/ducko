# macOS Window & Toolbar Styling Reference

> Window configuration, toolbar styles, sizing, positioning, and navigation patterns specific to macOS SwiftUI apps.

## Table of Contents

- [Quick Lookup Table](#quick-lookup-table)
- [Toolbar Styles](#toolbar-styles)
- [Window Style](#window-style)
- [Window Sizing](#window-sizing)
- [MenuBarExtra Style (macOS-only)](#menubarextra-style-macos-only)
- [Navigation Layout (macOS behavior)](#navigation-layout-macos-behavior)
- [Commands & Keyboard](#commands--keyboard)
- [Best Practices](#best-practices)

---

## Quick Lookup Table

| API | Availability | macOS-Only? | Usage |
|-----|-------------|:-----------:|-------|
| `windowToolbarStyle(_:)` | macOS 11.0+ | Yes | Sets toolbar style: `.unified`, `.unifiedCompact`, `.expanded` |
| `windowStyle(_:)` | macOS 11.0+ | No | Supports `.hiddenTitleBar` for chromeless windows |
| `windowResizability(_:)` | macOS 13.0+ | No | Controls resize handle and green zoom button behavior |
| `defaultSize(width:height:)` | macOS 13.0+ | No | Initial frame size when user creates a new window |
| `defaultPosition(_:)` | macOS 13.0+ | No | Initial window position on screen |
| `windowIdealPlacement(_:)` | macOS 15.0+ | No | Placement a window takes when it zooms (initial placement is `defaultWindowPlacement(_:)`) |
| `windowDismissBehavior(_:)` | macOS 15.0+ | No | View modifier that disables or restores closing the enclosing window |
| `menuBarExtraStyle(_:)` | macOS 13.0+ | Yes | Sets MenuBarExtra to `.menu` or `.window` style |
| `NavigationSplitView` | macOS 13.0+ | No | Columns always visible side-by-side on macOS; translucent sidebar |
| `Inspector` | macOS 14.0+ | No | Trailing-edge sidebar panel; resizable by dragging |

---

## Toolbar Styles

### windowToolbarStyle (macOS-only)

Controls how the toolbar and title bar are displayed. Applied to a scene.

```swift
@main
struct MyApp: App {
    var body: some Scene {
        WindowGroup {
            ContentView()
        }
        // Title bar and toolbar in a single row
        .windowToolbarStyle(.unified)
    }
}
```

**Available styles:**

| Style | Description |
|-------|-------------|
| `.automatic` | System default |
| `.unified` | Title bar and toolbar in a single combined row |
| `.unifiedCompact` | Same as unified but with reduced vertical height |
| `.expanded` | Title bar displayed above the toolbar (more toolbar space) |

```swift
// Unified compact — minimal chrome
.windowToolbarStyle(.unifiedCompact)

// Expanded — title bar above toolbar
.windowToolbarStyle(.expanded)

// Unified with title hidden
.windowToolbarStyle(.unified(showsTitle: false))
```

### Toolbar content

```swift
struct ContentView: View {
    @State private var searchText = ""

    var body: some View {
        NavigationSplitView {
            SidebarView()
        } detail: {
            DetailView()
        }
        .toolbar {
            ToolbarItem(placement: .automatic) {
                Button(action: addItem) {
                    Label("Add", systemImage: "plus")
                }
            }
        }
        .searchable(text: $searchText, placement: .sidebar)
    }
}
```

### Buttons that must never leave the title bar

A toolbar that gets too narrow moves its items into the » menu, and several buttons in one `ToolbarItem` all get the first one's label or tooltip (observed on macOS 27). For a few controls that have to stay, add an `NSTitlebarAccessoryViewController` with `layoutAttribute = .trailing` and an `NSHostingView` instead: the title is cut short before the accessory goes. Use `TitleBarAccessory` (`Sources/DuckoUI/Shared/TitleBarAccessory.swift`), which also keeps the accessory as wide as its content.

---

## Window Style

### windowStyle

Set the visual style of a window. Use `.hiddenTitleBar` for chromeless, immersive windows.

```swift
// Standard title bar (default)
WindowGroup {
    ContentView()
}
.windowStyle(.titleBar)

// Hidden title bar — chromeless window
WindowGroup {
    ContentView()
}
.windowStyle(.hiddenTitleBar)
```

> **Use case:** `.hiddenTitleBar` is useful for media players, custom-chrome apps, or immersive experiences where the standard title bar is unwanted.

---

## Window Sizing

### windowResizability, defaultSize, defaultPosition

These modifiers work together to configure window sizing and placement:

```swift
WindowGroup {
    ContentView()
        .frame(minWidth: 600, minHeight: 400)
}
.defaultSize(width: 900, height: 600)
.defaultPosition(.center)
.windowResizability(.contentMinSize)
```

**`windowResizability` options:**

| Value | Behavior |
|-------|----------|
| `.automatic` | System decides resize behavior |
| `.contentSize` | Fixed to content size; no user resize; zoom button disabled |
| `.contentMinSize` | Resizable with minimum based on content's `minWidth`/`minHeight` |

**`defaultPosition` options:** `.center`, `.topLeading`, `.top`, `.topTrailing`, `.leading`, `.trailing`, `.bottomLeading`, `.bottom`, `.bottomTrailing`

**Guidelines:**
- Set `minWidth`/`minHeight` via `.frame()` on content, enforce with `.contentMinSize`
- Use `.defaultSize()` for initial dimensions (larger than minimums)
- `defaultSize` also accepts `CGSize`

### windowIdealPlacement (macOS 15.0+)

Sets the placement a window takes when it **zooms**; for where a window first opens, use `defaultWindowPlacement(_:)`, which takes the same closure shape:

```swift
.windowIdealPlacement { content, context in
    // Closure takes TWO params: the layout root and the placement context.
    let bounds = context.defaultDisplay.visibleRect            // visibleRect, not visibleArea
    let size = content.sizeThatFits(.init(width: nil, height: bounds.height))
    return .init(width: size.width, height: size.height)       // WindowPlacement by size
}
```

### Placing a window beside another window

- Prefer the system's own placement. Without a frame remembered from an earlier launch, a new window opens centered. A second `WindowGroup` window is offset from the first, and a `Window` closed and reopened in the same run comes back where it was. Moving a window from AppKit once it becomes key shows a visible jump on its first opening: on macOS 27, a `CGWindowList` poll caught it drawn at the centered position about 30 ms before `didBecomeKeyNotification` moved it.
- SwiftUI asks a scene's `defaultWindowPlacement(_:)` (macOS 15+) only when it creates the window, so a reopened `Window` isn't placed again. A second `WindowGroup` window isn't placed either: it is offset from the first. On macOS it also can't see the app's other windows: `WindowPlacementContext.windows` and `WindowProxy` are `@available(macOS, unavailable)` in the SDK interface.
- If a window must still sit beside another, set its `NSWindow` frame from AppKit on every opening. Put an `NSViewRepresentable` anchor in the window's content. In `viewDidMoveToWindow`, observe `NSWindow.didBecomeKeyNotification`, and `didChangeOcclusionStateNotification` for a window opened without key status, as in an inactive app. Call `setFrame` on the first of these while the window is visible, and arm it again on `willCloseNotification`, so it runs once per opening.
- Find the other window by `NSWindow.identifier`, which SwiftUI sets to a `Window` scene's id, and skip it unless `isVisible`, since a closed `Window` is kept. Clamp the frame to that window's screen `visibleFrame`, or to the placed window's own screen when the other is closed. Both frames are in AppKit's global, bottom-left-origin coordinates, so `setFrame` needs no conversion.

### Keeping a window open while it writes

- When a `Window` or `WindowGroup` runs a long write, such as an import or a publish, disable closing until it finishes: apply `.windowDismissBehavior(isWriting ? .disabled : .automatic)` (macOS 15+) to the window's root view. It is a `View` modifier, not a scene modifier. Key the flag on the write actually running, not on a broader in-progress state that also covers retry or completion steps, or the window can't be closed during those steps with nothing running.
- A window whose closing is disabled silently drops `dismissWindow` from code. SwiftUI applies the re-enabled behavior some time after the update that ends the write, so a close issued as the write ends is refused now and then, whether it runs directly, in `onChange`, or in a `Task` started from either. To close the window when the write succeeds, repeat the close every 100 ms for up to 2 s until the window is gone. Stop repeating once the user edits the window's inputs or another write starts, and tie the repetition to the write that requested it, so it can't close the window during a later write or a later opening.
- A `DismissAction` call is dropped the same way. To repeat it, clear the flag first, then set a close request and repeat `dismiss()` from `.task(id:)` keyed on that request. Check `Task.isCancelled` on each pass, since a `try?` sleep swallows the cancellation: the window closing cancels the task, and only that check ends the loop.
- Keep the fields editable while the write runs. Disabling the field that has the keyboard moves the focus, and the window then refuses the close.
- For a long write, don't let the window close and route the late result instead. A closed `Window` keeps its state, so a reopened window can start a second, overlapping write, the running write's inputs can be cleared under it, and a failure that arrives after the close has nowhere sensible to show. A short request-reply submission, such as adding a contact, may still close and route its late error, as Ducko's `SubmissionOpenings` forms do.
- A read, such as the initial load, may still finish after the close. Tie it to the opening that started it with a per-opening token, the pattern `SubmissionOpenings` applies to short submissions, so it can't fill a later opening.
- A unit test that counts calls to a fake dismiss closure passes even when the dismiss comes while the write still runs. Have the fake record, at each call, whether the flag was still set, and assert that a call came after the flag cleared. SwiftUI's delayed re-enable shows only in the running app.

### Animating a window's frame (AppKit)

- `.windowResizability(.contentSize)` applies size changes to the `NSWindow` outside any transaction, so no SwiftUI animation eases the outer frame. Switch the scene off `.contentSize` and set the frame in AppKit with `NSAnimationContext.runAnimationGroup { context in context.duration = window.animationResizeTime(newFrame); window.animator().setFrame(newFrame, display: true) }`. Keep the top edge fixed by preserving `frame.maxY` in `newFrame`.
- Ease the height and snap the width: text truncation and trailing-aligned content are discrete layout decisions that don't tween. Animate a table's row inserts and removals in the same animation context. See [Animated row changes in an NSTableView that grows with its window](macos-views.md#animated-row-changes-in-an-nstableview-that-grows-with-its-window) for the rows this misplaces.
- A SwiftUI `Window` re-adds `.resizable` and resets `contentMaxSize` on later layout passes. Only `windowWillResize(_:to:)` in a proxy delegate holds as a veto; forward every other message to SwiftUI's delegate.
- A SwiftUI `Window`'s content view spans the full frame, so add the title-bar inset (`contentView.frame.height − contentLayoutRect.height`) when sizing a frame to content.
- `NSHostingView` centers a root taller than the window's content area, so the overflow spills above the title bar. Keep the root's minimum height at or below the measured chrome, and give it `alignment: .top`.

---

## MenuBarExtra Style (macOS-only)

Choose between dropdown menu and popover panel for `MenuBarExtra`.

```swift
// Dropdown menu (default)
MenuBarExtra("Status", systemImage: "chart.bar") {
    Button("Action") { /* ... */ }
}
.menuBarExtraStyle(.menu)

// Popover panel with custom SwiftUI content
MenuBarExtra("Status", systemImage: "chart.bar") {
    DashboardView()
}
.menuBarExtraStyle(.window)
```

---

## Navigation Layout (macOS behavior)

### NavigationSplitView

On macOS, `NavigationSplitView` displays columns side-by-side (never overlaid). The sidebar gets a translucent material background. Columns support variable-width resizing by the user.

```swift
NavigationSplitView {
    List(items, selection: $selectedId) { item in
        Text(item.name)
    }
    .navigationSplitViewColumnWidth(min: 180, ideal: 220, max: 300)
} detail: {
    DetailView(id: selectedId)
}
.navigationSplitViewStyle(.balanced)
```

Use the three-column variant (`sidebar` / `content` / `detail`) for master-detail-detail layouts. Customize column widths with `.navigationSplitViewColumnWidth(min:ideal:max:)`.

### Inspector (macOS 14.0+)

A trailing-edge panel for supplementary information. On macOS, it appears as a sidebar-style panel that can be resized by dragging its edge.

```swift
struct ContentView: View {
    @State private var showInspector = false

    var body: some View {
        MainContent()
            .inspector(isPresented: $showInspector) {
                InspectorView()
                    .inspectorColumnWidth(min: 200, ideal: 250, max: 400)
            }
            .toolbar {
                ToolbarItem {
                    Button {
                        showInspector.toggle()
                    } label: {
                        Label("Inspector", systemImage: "info.circle")
                    }
                }
            }
    }
}
```

---

## Commands & Keyboard

### Commands, CommandGroup, CommandMenu

Define menu bar commands. On macOS, these populate the menu bar directly. On iOS, they create key commands.

```swift
.commands {
    CommandMenu("Tools") {
        Button("Run Analysis") { /* ... */ }
            .keyboardShortcut("r", modifiers: [.command, .shift])
    }
    CommandGroup(after: .newItem) {
        Button("New From Template...") { /* ... */ }
    }
}
```

**`CommandGroup` placement options:** `.replacing(_:)` replaces a system group, `.before(_:)` / `.after(_:)` inserts adjacent to it. Common placements: `.newItem`, `.saveItem`, `.help`, `.toolbar`, `.sidebar`.

### KeyboardShortcut

On macOS, shortcuts are displayed alongside menu items and in button tooltips on hover.

```swift
Button("Save") {
    save()
}
.keyboardShortcut("s", modifiers: .command)

Button("Delete") {
    delete()
}
.keyboardShortcut(.delete, modifiers: .command)
```

**Collisions with system items are silent.** When an earlier menu item already owns a key equivalent, SwiftUI still shows the later item but gives it no shortcut. Check a new shortcut against the system menus before assigning it, for example by dumping `NSApp.mainMenu` recursively, including items where `isAlternate` is true.
- File ▸ Close (⌘W) has a hidden Option-alternate, "Close All" (⌥⌘W), owned by `.saveItem`. `CommandGroup(replacing: .saveItem)` frees ⌥⌘W, but it also removes Close, so re-add Close (⌘W, calling the key window's `performClose`). This was observed with the macOS 27 SDK.
- AppKit's automatic window-tab items, "Show Next Tab" (⌃⇥) and "Show Previous Tab" (⌃⇧⇥), appear once the app opens a second window and claim those keys. In that state SwiftUI's own Window-menu items lost their titles or disappeared (observed with the macOS 27 SDK). Setting `NSWindow.allowsAutomaticWindowTabbing = false` in `applicationWillFinishLaunching` removes them.

A `Button` takes one `.keyboardShortcut`. A secondary binding for the same action needs its own button in the window's view hierarchy, hidden with a zero frame and `opacity(0)`. It can't go in `Commands`, because every `Button` there becomes a visible menu item.

### openWindow

Programmatically open a window. If the target window is already open, brings it to the front.

```swift
struct ToolbarActions: View {
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button("Connection Doctor") {
            openWindow(id: "connection-doctor")
        }

        Button("Show Message") {
            openWindow(value: message.id)  // Type-matched to WindowGroup
        }
    }
}
```

---

## Best Practices

- **Use `.unified` or `.unifiedCompact`** for most apps — `.expanded` only when you need many toolbar items
- **Set min frame sizes on content** and use `.windowResizability(.contentMinSize)` to enforce them
- **Always provide `defaultSize`** so new windows start at a reasonable size
- **Use `NavigationSplitView`** for sidebar navigation — not `HSplitView`
- **Use `Inspector`** for supplementary panels — it integrates with the toolbar automatically
- **Define `Commands`** for all repeatable actions — users expect keyboard shortcuts on macOS
- **Use `#if os(macOS)`** to wrap macOS-only window configuration in multiplatform projects
