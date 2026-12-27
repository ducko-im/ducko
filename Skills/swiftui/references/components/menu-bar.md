# Menu Bar

## Intent

Use this when adding or customizing the macOS/iPadOS menu bar with SwiftUI commands.

## Core patterns

- Add commands at the `Scene` level with `.commands { ... }`.
- Use `SidebarCommands()` when your UI includes a navigation sidebar.
- Use `CommandMenu` for app-specific menus and group related actions.
- Use `CommandGroup` to insert items before/after system groups or replace them.
- Use `FocusedValue` for context-sensitive menu items that depend on the active scene.

## Example: basic command menu

```swift
@main
struct MyApp: App {
  var body: some Scene {
    WindowGroup {
      ContentView()
    }
    .commands {
      CommandMenu("Actions") {
        Button("Run", action: run)
          .keyboardShortcut("R")
        Button("Stop", action: stop)
          .keyboardShortcut(".")
      }
    }
  }

  private func run() {}
  private func stop() {}
}
```

## Example: insert and replace groups

```swift
WindowGroup {
  ContentView()
}
.commands {
  CommandGroup(before: .systemServices) {
    Button("Check for Updates") { /* open updater */ }
  }

  CommandGroup(after: .newItem) {
    Button("New from Clipboard") { /* create item */ }
  }

  CommandGroup(replacing: .help) {
    Button("User Manual") { /* open docs */ }
  }
}
```

## Example: focused menu state

```swift
@Observable
final class DataModel {
  var items: [String] = []
}

struct ContentView: View {
  @State private var model = DataModel()

  var body: some View {
    List(model.items, id: \.self) { item in
      Text(item)
    }
    .focusedSceneValue(model)
  }
}

struct ItemCommands: Commands {
  @FocusedValue(DataModel.self) private var model: DataModel?

  var body: some Commands {
    CommandGroup(after: .newItem) {
      Button("New Item") {
        model?.items.append("Untitled")
      }
      .disabled(model == nil)
    }
  }
}
```

## What a macOS `Menu` item draws, and how to test it

Observed in June 2026, inside any SwiftUI `Menu` on macOS and in a `MenuBarExtra` with the default `.menu` style. A `.window`-style `MenuBarExtra` is a panel that draws any view.

- An item draws only `Text` and `Image`. A `Shape`, such as a `Circle()` for a status dot, disappears without a warning.
- An SF Symbol takes the menu's text color, whatever its `foregroundStyle`. For a colored dot, draw an `NSImage` with `NSImage(size:flipped:drawingHandler:)`, set `isTemplate = false` and show it with `Image(nsImage:)`.
- An item has one leading image slot, and a second image after a `Spacer()` disappears.
- To check an item that already has an image, use a `Toggle`, or a `Picker` with `.pickerStyle(.inline)` when one of several is chosen. The `NSMenuItem` then has the checked state and keeps the label's image, and `Toggle(sources:isOn:)` with differing values gives the mixed state, drawn as a dash (macOS 27, December 2026; the inline `Picker` was read from `NSHostingMenu`'s items and not checked on screen). A pick writes to every source, so let only one source's setter run the action. A checkmark symbol put into the text leaves the item's state off.
- To test an item, build `NSHostingMenu(rootView:)`, call `update()`, and read `state`, `title` and `image` from its `items`. `performActionForItem(at:)` picks one, but does nothing before `NSApplication.shared` was first used. Touch `NSApplication.shared` in the test itself, or the test passes in a full run and fails alone (macOS 27, December 2026).

## Menu bar and Settings

- Defining a `Settings` scene adds the Settings menu item on macOS automatically.
- If you need a custom entry point inside the app, use `OpenSettingsAction` or `SettingsLink`.

## Pitfalls

- Avoid registering the same keyboard shortcut in multiple command groups.
- Don’t use menu items as the only discoverable entry point for critical features.
- A `WindowGroup` — especially a `WindowGroup(for: SomeType.self)` — auto-adds a `New <Title> Window` command to the File menu; opening it creates a window with no data (empty/placeholder/spinner). Suppress it with `.commandsRemoved()` on that scene when its windows are only opened programmatically (e.g. via `openWindow(id:value:)`).
