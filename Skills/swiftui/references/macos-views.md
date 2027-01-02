# macOS Views & Components Reference

> macOS-specific SwiftUI views, file operations, drag & drop, and AppKit interop. Covers `HSplitView`, `VSplitView`, `Table`, `PasteButton`, file dialogs, cross-app drag & drop, and `NSViewRepresentable`.

## Table of Contents

- [Quick Lookup Table](#quick-lookup-table)
- [HSplitView & VSplitView (macOS-only)](#hsplitview--vsplitview-macos-only)
- [Table](#table)
- [PasteButton & CopyButton](#pastebutton--copybutton)
- [File Operations](#file-operations)
- [Drag, Drop & Pasteboard](#drag-drop--pasteboard)
- [AppKit Interop](#appkit-interop)
- [Best Practices](#best-practices)

---

## Quick Lookup Table

### Views

| API | Availability | macOS-Only? | Usage |
|-----|-------------|:-----------:|-------|
| `HSplitView` | macOS 10.15+ | Yes | Horizontal resizable split layout with user-draggable dividers |
| `VSplitView` | macOS 10.15+ | Yes | Vertical resizable split layout with user-draggable dividers |
| `Table` | macOS 12.0+ | No | Full multi-column layout with sorting; on iOS compact, columns collapse |
| `PasteButton` | macOS 10.15+ | No | System button that reads clipboard; does NOT auto-validate on macOS |
| `CopyButton` | macOS 15.0+ | Yes | System button that copies `Transferable` content to clipboard |

### File Operations

| API | Availability | macOS-Only? | Usage |
|-----|-------------|:-----------:|-------|
| `fileImporter()` | macOS 11.0+ | No | Native NSOpenPanel with column/list/gallery view, sidebar, tags, QuickLook |
| `fileExporter()` | macOS 11.0+ | No | Native NSSavePanel with format dropdown, tags field |
| `fileMover()` | macOS 11.0+ | No | Native macOS move panel with Finder-like navigation |
| `fileDialogMessage(_:)` | macOS 13.0+ | Yes | Custom message text in file dialogs |
| `fileDialogConfirmationLabel(_:)` | macOS 13.0+ | Yes | Custom confirm button text in file dialogs |
| `fileExporterFilenameLabel(_:)` | macOS 13.0+ | Yes | Custom filename field label in file exporter |

### Drag, Drop & Pasteboard

| API | Availability | macOS-Only? | Usage |
|-----|-------------|:-----------:|-------|
| `onDrag(_:)` / `draggable(_:)` | macOS 11.0+ | No | Drag image follows cursor; items draggable between apps |
| `onDrop(of:delegate:)` / `dropDestination(for:action:)` | macOS 11.0+ | No | Accepts drops from Finder and other apps, but `onDrop` could not load a picture dragged from Safari (see [Files another app promises](#files-another-app-promises)) |

### AppKit Interop

| API | Availability | macOS-Only? | Usage |
|-----|-------------|:-----------:|-------|
| `NSViewRepresentable` | macOS 10.15+ | Yes | Wrap an AppKit `NSView` in SwiftUI |
| `NSViewControllerRepresentable` | macOS 10.15+ | Yes | Wrap an AppKit `NSViewController` in SwiftUI |
| `NSHostingController` | macOS 10.15+ | Yes | Host SwiftUI inside an AppKit view controller |
| `NSHostingView` | macOS 10.15+ | Yes | Host SwiftUI inside an AppKit `NSView` hierarchy |

---

## HSplitView & VSplitView (macOS-only)

Resizable split layouts with user-draggable dividers. Use for IDE-style panes where all panels are equal peers. `VSplitView` works identically but splits vertically (use `minHeight` instead).

```swift
HSplitView {
    FileTreeView()
        .frame(minWidth: 200)
    CodeEditorView()
        .frame(minWidth: 400)
    PreviewPane()
        .frame(minWidth: 200)
}
```

> **When to use which:**
> - **`NavigationSplitView`** — sidebar-based navigation (sidebar drives content/detail)
> - **`HSplitView`/`VSplitView`** — IDE-style layouts where all panes are equal peers

---

## Table

For `Table` basics (creation, selection, sorting, adaptive compact layout), see `list-patterns.md`. This section covers macOS-specific table styling.

### Table styles

```swift
// Bordered with visible grid lines (macOS-only)
Table(people) { /* columns */ }
    .tableStyle(.bordered)

// Bordered with alternating row backgrounds
Table(people) { /* columns */ }
    .tableStyle(.bordered(alternatesRowBackgrounds: true))

// Inset (no borders)
Table(people) { /* columns */ }
    .tableStyle(.inset)

// Hide column headers
Table(people) { /* columns */ }
    .tableColumnHeaders(.hidden)
```

---

## PasteButton & CopyButton

### PasteButton

System button that reads clipboard content via `Transferable`. On macOS, it does NOT auto-validate pasteboard changes (unlike iOS).

```swift
struct ClipboardView: View {
    @State private var pastedText = ""

    var body: some View {
        HStack {
            PasteButton(payloadType: String.self) { strings in
                pastedText = strings[0]
            }
            Divider()
            Text(pastedText)
            Spacer()
        }
    }
}
```

### CopyButton (macOS 15.0+, macOS-only)

System button that copies `Transferable` content to the clipboard.

```swift
struct CopyableContent: View {
    let shareableText = "Hello, world!"

    var body: some View {
        HStack {
            Text(shareableText)
            CopyButton(item: shareableText)
        }
    }
}
```

---

## File Operations

### fileImporter

On macOS, presents a native `NSOpenPanel` with column/list/gallery view, sidebar favorites, tags, and QuickLook.

```swift
.fileImporter(
    isPresented: $showImporter,
    allowedContentTypes: [.pdf],
    allowsMultipleSelection: false
) { result in
    if case .success(let urls) = result, let url = urls.first {
        guard url.startAccessingSecurityScopedResource() else { return }
        defer { url.stopAccessingSecurityScopedResource() }
        // use url
    }
}
```

> **Important:** Always call `startAccessingSecurityScopedResource()` on returned URLs, and `stopAccessingSecurityScopedResource()` when done. These are security-scoped bookmarks — access fails without this.

Keep the access open until the file has been read. When the called code reads it later in a `Task` of its own, `defer` in the completion handler ends the access too early. Open and close the access around the read itself, in the task that does it and off the main actor. Check the file's size before reading it into `Data`, or copy a file that may be large to a temporary folder and pass the copy's URL on.

### fileExporter

On macOS, presents a native `NSSavePanel` with format dropdown and tags.

```swift
.fileExporter(
    isPresented: $showExporter,
    document: document,
    contentType: .plainText,
    defaultFilename: "MyFile.txt"
) { result in
    // handle Result<URL, Error>
}
```

### File dialog customization (macOS-only)

Customize text in file dialogs with these macOS-specific modifiers:

```swift
// Custom message and confirm button on file importer
.fileImporter(
    isPresented: $showImporter,
    allowedContentTypes: [.image]
) { result in
    // handle result
}
.fileDialogMessage("Select an image to use as your profile photo")
.fileDialogConfirmationLabel("Use This Photo")

// Custom filename label on file exporter
.fileExporter(
    isPresented: $showExporter,
    document: myDocument,
    contentType: .png
) { result in
    // handle result
}
.fileExporterFilenameLabel("Export As:")
```

---

## Drag, Drop & Pasteboard

On macOS, drag and drop works **across applications** (e.g., drag from your app to Finder, Mail, or other apps).

### Modern approach (Transferable)

```swift
// Drag source
struct DraggableCard: View {
    let item: MyItem

    var body: some View {
        Text(item.title)
            .draggable(item)  // Requires Transferable conformance
    }
}

// Drop target
struct DropZone: View {
    @State private var droppedItems: [MyItem] = []

    var body: some View {
        VStack {
            ForEach(droppedItems) { item in
                Text(item.title)
            }
        }
        .dropDestination(for: MyItem.self) { items, location in
            droppedItems.append(contentsOf: items)
            return true
        }
        .frame(width: 300, height: 200)
        .border(.secondary)
    }
}
```

### Legacy approach (NSItemProvider)

```swift
// Drag source
Image(systemName: "doc")
    .onDrag {
        NSItemProvider(object: fileURL as NSURL)
    }

// Drop target
Text("Drop files here")
    .onDrop(of: [.fileURL], isTargeted: nil) { providers in
        // handle providers
        return true
    }
```

### Files another app promises

A picture dragged out of a browser is a promised file, which the browser writes only when the receiver asks for it. `onDrop(of:)` with image types gets the drop but not the file: for a GIF dragged from Safari, `loadFileRepresentation` failed with "No loader block available for type com.compuserve.gif" (macOS 27.0.1, 2026-12-28).

Host an `NSView` through `NSViewRepresentable` instead. Register `NSFilePromiseReceiver.readableDraggedTypes` along with the file URL and image types, read `NSFilePromiseReceiver` objects from the dragging pasteboard in `performDragOperation(_:)`, and call `receivePromisedFiles(atDestination:options:operationQueue:reader:)`. Safari 27 and Chrome 159 delivered the picture under its real name with its exact bytes this way, so a GIF stayed animated.

To cover a whole view, put that `NSView` in the view's `.background`, with a `hitTest(_:)` that returns nil. An `NSTextView` in the view then gets every drag that carries one of its `acceptableDragTypes`, even one it refuses, and the drop view gets the rest. A file and a browser's picture also carry an address, so the text view has to take them itself, as described under [An `NSTextView` created in code](#an-nstextview-created-in-code). Otherwise it refuses the file or inserts the picture's address. With that in place, real drags from Safari, Chrome, and Finder worked over the text view and over the rest (macOS 27.0.1, 2026-12-28). In an `.overlay`, the drop view also takes a drag of text that carries a picture away from the text view (seen only in a window that was never shown).

Call `receivePromisedFiles` only from `prepareForDragOperation(_:)`, `performDragOperation(_:)`, or `concludeDragOperation(_:)`. Anywhere else it raises `NSInternalInconsistencyException`, so a test needs an `NSFilePromiseReceiver` subclass in place of a real one. Give all receivers of one drag the same destination folder.

### Custom-UTI clipboard: `onCopyCommand`'s provider bridge drops the bytes

SwiftUI's `onCopyCommand` → `NSPasteboard` bridge **advertises** a custom, LaunchServices-unregistered UTI but never materializes its data: `NSPasteboard.general.data(forType:)` later returns nil (or a stale 0-byte promise). Both provider forms fail — the lazy `registerDataRepresentation(forTypeIdentifier:visibility:loadHandler:)` and the eager `NSItemProvider(item: data as NSData, typeIdentifier:)`. Paste then silently no-ops while Edit ▸ Paste stays enabled (the type IS on the pasteboard).

Use `onCopyCommand` only as the Edit-menu trigger and write the pasteboard yourself, one dispatch turn later so SwiftUI's own (empty) write can't clobber it:

```swift
.onCopyCommand {
    guard let data = try? JSONEncoder().encode(payload) else { return [] }
    DispatchQueue.main.async {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setData(data, forType: NSPasteboard.PasteboardType(UTType.myRecords.identifier))
    }
    return []
}
.onPasteCommand(of: [.myRecords]) { _ in
    // Read synchronously — the provider callbacks are not main-actor friendly.
    guard let data = NSPasteboard.general.data(forType: .init(UTType.myRecords.identifier)) else { return }
    ...
}
```

`onPasteCommand(of:)` gates Edit ▸ Paste on the type correctly either way, unless a text field has focus (next section).

### `onPasteCommand` on a focused `TextField` never runs

Seen on macOS 26 and 27 with a vertical-axis `TextField` carrying `.onPasteCommand(of: [.image, .fileURL])`. While the field has focus, its field editor (an `NSTextView`) is first responder and handles Paste and its menu validation itself. A copied file pastes as its path, and an image-only pasteboard leaves Edit ▸ Paste disabled. By responder-chain order the same should hold for a single-line field and for the modifier on an ancestor, but that is untested.

Probed on macOS 27:

- A custom field editor cannot be supplied. The `TextField`'s cell returns its own field editor from `-[NSCell fieldEditorForView:]`, and `NSCell.h` documents that a non-nil return skips `windowWillReturnFieldEditor(_:to:)` delegation.
- `.pasteDestination(for:)` on the focused field never fires either.
- Host an `NSTextView` subclass through `NSViewRepresentable` (see AppKit Interop) instead of the `TextField`. ⌘V, Edit ▸ Paste and the view's own context menu all reach its `paste(_:)` override, and `validateMenuItem(_:)` can enable Paste for an image-only pasteboard. Validate from `pasteboard.types` only: the general pasteboard asks the user on programmatic access outside a user-originated paste (`NSPasteboard.h`).

### `DragGesture` cancellation never calls `.onEnded`

On macOS a `DragGesture` can be cancelled (system interruption, view churn mid-drag) with **no callback at all** — there is no `onCancelled`, and `.onEnded` is skipped. Any per-gesture state that only `.onEnded` clears goes stale, and the next press silently continues the dead session.

Keep the whole drag state in a `@GestureState`, written in `.updating`. SwiftUI resets it however the drag ends, so there is nothing to clean up. On macOS 27.0.1 it reset after a release, after the dragged view was removed and after the app was hidden mid-drag. Declare it in the container, so that it outlives the dragged item:

```swift
struct Drag: Equatable {
    let id: Item.ID
    let grabOffset: CGFloat
    var pointerX: CGFloat
}

@GestureState private var drag: Drag?

private func dragGesture(for item: Item) -> some Gesture {
    DragGesture(minimumDistance: 3, coordinateSpace: .named("strip"))
        .updating($drag) { value, drag, _ in
            if drag == nil {
                let grabOffset = value.startLocation.x - leadingX(of: item)
                drag = Drag(id: item.id, grabOffset: grabOffset, pointerX: value.location.x)
            }
            drag?.pointerX = value.location.x
        }
}
```

Store only what the grab and the pointer say, and derive the rest from the current model, so that an undo or a menu command mid-drag cannot leave the drag state stale.

For state that must live elsewhere, set a `@GestureState` flag in `.updating` and clean up when it goes back to `false`. This one path covers release and cancellation, provided that the flag and its `onChange` sit on the container: on the dragged item, they would go away with it. Also clear that state when an external change invalidates what it recorded.

```swift
@GestureState private var isDragging = false

var body: some View {
    ZStack(alignment: .leading) {
        ForEach(items) { item in
            ItemView(item: item)
                .gesture(DragGesture().updating($isDragging) { _, isDragging, _ in isDragging = true })
        }
    }
    .onChange(of: isDragging) {
        if !isDragging { endSession() }
    }
}
```

### Reordering by drag

Write the reorder by hand only where `reorderable()` is unavailable or does not fit (see [Reordering and swipe actions](views.md#reordering-and-swipe-actions)). The behavior described here was observed on macOS 27.0.1 with a horizontal strip.

- Hold the drag as described in the previous section.
- Make an item that is also clicked a `Button`, and attach the drag with `.simultaneousGesture` in place of the `.gesture` in the previous section. `.onTapGesture` ignores a press held for two seconds and one that slips by two points. On a `Button`, `.gesture` never started the drag in the app, and in a probe `.highPriorityGesture` showed the pressed state only at the release.
- In the button's action, do nothing while the gesture state holds a drag. A drag released over its item also triggers that action, before the `@GestureState` resets. In a test, let a posted drag take at least 40 ms: at 10 ms or less the state was sometimes not set yet, and the action ran.
- Test the drag in the app itself, with several lengths, released inside and outside the item. A single 40-point drag in a probe did start with `.gesture` on a `Button`, which hid that it fails in the app.
- Place the items in a `ZStack(alignment: .leading)`, each by an `.offset` computed from the order and the widths, and give the stack a frame of the total width, since offsets add nothing to its size. The dragged item's offset follows the pointer without animation while the others glide. In an `HStack`, the dragged item's own layout move would animate against the pointer.
- Put `.geometryGroup()` before the `.offset`, and `.transition(.identity)` on content that is swapped inside the item, such as a close button shown on hover. Otherwise a view that appears during the glide is drawn at the item's destination and fades in there, away from the item.
- When a slot's content comes and goes, put the slot's `.frame` on a `ZStack`, not on a `Group`. An empty `Group` takes no room even with a frame, so the rest of the item moves.
- Raise the dragged item with `.zIndex`, and keep it raised until the next drag starts. Keep its ID in `@State`, set in `onChange` of the dragged item's ID when a drag starts, because the gesture state is gone on release. The item still covers its neighbors then, so a `zIndex` that ends with the drag lets their content draw over it during the glide.
- In a strip that scrolls, turn the glide off when an item is added or removed: `.transaction(value: items.count) { $0.animation = nil }` between the `.offset` and the `.animation`. Removing an item from a strip scrolled to its end corrects the scroll offset at once, and gliding items flicker behind it.
- Add no special handling for menu shortcuts pressed during a drag, but still derive from the current model as in the previous section, since items can change in other ways mid-drag. While a SwiftUI `DragGesture` was held, posted key events reached no menu item, either then or after the release. They do reach one while a plain `NSView` tracks the mouse. This was seen with synthetic events only.
- Keep the order in its owner alone. A second order in the view would need its own cleanup after a cancelled drag.
- Derive the index the item belongs at from the drag state and the scroll offset, and move the item in `onChange` of that index. The gesture's callbacks don't run while the strip scrolls under a resting pointer.
- Let the item pass a neighbor at the neighbor's middle, measured with the dragged item left out of the row. Measured against the current places, items of unequal width can swap back and forth.
- When limiting the dragged item to the visible area, let it stick out as far as it did when grabbed. Otherwise a partly visible item jumps on the first movement.
- Put a second button, such as a close button, in an `.overlay` on the item's `Button`, not in its label, and ignore a drag that starts on it. Such a drag freezes the item on screen while the gesture's callbacks still run, so the order would change under a frozen item. Decide this once, on the first callback, and keep the answer in the gesture state, such as `enum Press { case ignored, dragging(Drag) }` in place of `Drag`. A state left `nil` is judged again on the next callback, and the drag starts after all when the items have shifted under the held pointer.
- When the strip scrolls, measure the pointer in the `ScrollView`'s coordinate space and add the scroll offset, so that the item stays under a resting pointer. For scrolling at the edges, see [Horizontal Strips](scroll-patterns.md#horizontal-strips-macos).

---

## AppKit Interop

### NSViewRepresentable (macOS-only)

Wraps an AppKit `NSView` for use in SwiftUI. Implement `makeNSView(context:)` and `updateNSView(_:context:)`.

```swift
struct WebView: NSViewRepresentable {
    let url: URL
    func makeNSView(context: Context) -> WKWebView { WKWebView() }
    func updateNSView(_ nsView: WKWebView, context: Context) {
        nsView.load(URLRequest(url: url))
    }
}
```

### NSViewRepresentable with Coordinator

Use a Coordinator to forward delegate/target-action callbacks to SwiftUI.

```swift
struct SearchField: NSViewRepresentable {
    @Binding var text: String

    func makeNSView(context: Context) -> NSSearchField {
        let field = NSSearchField()
        field.delegate = context.coordinator
        return field
    }
    func updateNSView(_ nsView: NSSearchField, context: Context) {
        nsView.stringValue = text
    }
    func makeCoordinator() -> Coordinator { Coordinator(text: $text) }

    class Coordinator: NSObject, NSSearchFieldDelegate {
        var text: Binding<String>
        init(text: Binding<String>) { self.text = text }
        func controlTextDidChange(_ obj: Notification) {
            if let field = obj.object as? NSSearchField {
                text.wrappedValue = field.stringValue
            }
        }
    }
}
```

> **Warning:** Never set `frame`/`bounds` directly on the managed `NSView` — SwiftUI owns the layout.

### An `NSTextView` created in code

- Set `allowsUndo = true`; it is off by default. When two editors share a window, return a separate `UndoManager` for each from the delegate's `undoManager(for:)`, or ⌘Z in one undoes the other's typing.
- On macOS 27 it accepts `NSFilenamesPboardType`, `public.url`, image, PDF, and file-promise drags by default, even with `isRichText = false`, and inserts a dropped file's path. Taking those types out of `acceptableDragTypes` does not hand such drags to a drop target behind it: a file from Finder and a browser's picture also carry an address, so a view that still takes text or links gets them, and refuses the file. Decide in `draggingEntered(_:)` whether the drag is yours and remember the answer. For such a drag, answer `draggingUpdated(_:)`, `prepareForDragOperation(_:)`, `performDragOperation(_:)`, and `concludeDragOperation(_:)` without calling `super`, and pass every other drag on to `super`, as `ComposerTextView` does (real drags, macOS 27.0.1, 2026-12-28). Overriding `dragOperation(for:type:)`, which `NSTextView.h` recommends, is not enough: the view matches a drag by the older type names alone, so with `.fileURL` in the list it never calls that method for a file (test program, macOS 27.3, 2026-12-29).
- In an `acceptableDragTypes` override, list `NSPasteboard.PasteboardType("NSStringPboardType")` for text. With `.string` the view refuses a drag of plain text. With the older name and `.URL`, it inserts dropped text and links at the drop point (real drags from TextEdit and Chrome, macOS 27.0.1, 2026-12-28).
- Its delegate's `textView(_:doCommandBy:)` receives Return and keypad Enter as `insertNewline:`, Shift+Return also as `insertNewline:`, Option+Return as `insertNewlineIgnoringFieldEditor:`, ↑ as `moveUp:` and Esc as `cancelOperation:`. Tell Return from Shift+Return by the modifiers of the event `keyDown(with:)` receives.
- To size a field that fills its width to its text, up to a line limit, enumerate the layout fragments from the start with `[.ensuresLayout, .ensuresExtraLineFragment]` and return `false` at the limit, as `ComposerTextView.fittingSize` does. With `ensureLayout(for:)` over the whole document, pasting 10,000 lines kept the main thread busy for 44 s (macOS 27, 2027-01-01). A paragraph is still laid out whole.
- Measure at the width the view is shown at when `sizeThatFits` proposes a zero or missing width. SwiftUI proposes those on every change, and measuring at another width throws away the layout the view draws with. To test that only the needed part is laid out, call `invalidateLayout(for:)`, measure at the shown width, then enumerate without `.ensuresLayout` and count the fragments whose `state` is `.layoutAvailable`.

### An `NSTextView` bound to a SwiftUI binding

SwiftUI passes a changed binding to `updateNSView` only on its next update pass, and the view may defer applying it further. A key already queued can therefore arrive while the view still holds the old text, for example right after a draft was cleared on send or a failed send was put back. The edit then lands in the stale text, and the delegate that writes edits back copies the result over the binding. Before every key, shortcut, paste or drop, apply any deferred change, then compare the view's text with the binding's current value and install it when they differ. Replacing the text also takes clearing the undo stack, whose entries index the old text. Set the flag the write-back delegate checks for the whole replacement.

- Catch up in `keyDown(with:)`, `paste(_:)`, `performDragOperation(_:)`, and in `performKeyEquivalent(with:)` while the view is first responder. ⌘Z and ⇧⌘Z reach the key window's views through `performKeyEquivalent(with:)` before the Edit menu, so catching up there covers undo and redo. Without the first-responder check, every shortcut in the window would run the catch-up of every bound text view.
- Don't catch up from `Notification.Name.NSUndoManagerWillUndoChange`: clearing the undo stack there raises `NSInternalInconsistencyException`.
- Catch up even while an input method holds marked text. When the catch-up replaces the text, set the write-back flag before ending the composition with `unmarkText()` followed by `inputContext?.discardMarkedText()`. `unmarkText()` makes two character edits, which would otherwise write the composition back over the new text.
- A Return or Esc whose composition the catch-up just ended has nothing left to do, so swallow it rather than sending or cancelling. In `keyDown(with:)`, read `hasMarkedText()` before the catch-up and again after it to tell.

### The macOS emoji panel

`NSApp.orderFrontCharacterPalette(_:)` opens a panel that types into the first responder of the active app's key window. That has to be a text view in the window's own content. One inside a popover receives nothing, because choosing an emoji closes the popover first. So close the popover, make a text view in the window first responder, and open the panel. Call `inputContext?.activate()` on that view right before opening it: the input context of a view that has just taken the keyboard is not active yet, and without the call the panel often did not show (macOS 27.0.1). Apple's documentation leaves `activate()` to the system, so make this call for the panel only.

- A choice reaches the app as its window becomes key again, before the system has activated the text view's input context, and is then lost without a trace (seen in a VM, macOS 27.0.1). Activate the first responder's `inputContext` on `NSWindow.didBecomeKeyNotification`, as `ChatKeyboardKeeper` does.
- Nothing tells the app that the panel was closed without a choice. Esc only makes the window key again, as a choice does. So a text view that waits for one choice has to stop waiting when something can open the panel for other text: the main menu beginning to track, or fn pressed while the window is key. Check for the key window because the app also gets `flagsChanged` while the panel is open, when its window is not key.
- After many choices in a test run, the system's `CharacterPalette` process can keep typing into a dead session, so every later choice is lost in the app. Restart that process before blaming the app.

### NSViewControllerRepresentable (macOS-only)

Wraps an AppKit `NSViewController` for use in SwiftUI.

```swift
struct MapViewWrapper: NSViewControllerRepresentable {
    func makeNSViewController(context: Context) -> MapViewController {
        MapViewController()
    }

    func updateNSViewController(_ nsViewController: MapViewController, context: Context) {
        // Update the controller when SwiftUI state changes
    }
}
```

### NSHostingController & NSHostingView (macOS-only)

Host SwiftUI content inside AppKit (reverse direction — AppKit app embedding SwiftUI views).

```swift
// Host SwiftUI as a view controller
let hostingController = NSHostingController(rootView: MySwiftUIView())
window.contentViewController = hostingController

// Host SwiftUI directly as an NSView
let hostingView = NSHostingView(rootView: MySwiftUIView())
someNSView.addSubview(hostingView)
```

- An `NSViewRepresentable` text view in a hosted table cell keeps first responder and its selection when the cell's `rootView` is replaced with a view of the same `.id`. An offscreen `NSHostingController` measures that row at the same height as the live cell.
- When a reused cell's `rootView` is replaced with another row, the outgoing content updates once more with the new environment before it goes, also when the row carries an `.id`. Have state that must outlive that update, such as what a panel shows, ignore values the new environment merely lacks.
- Modifiers on a `Group` with an `if` inside, such as `.background` or `.task`, belong to the branch: when the branch changes, their state is lost and their `NSView`s are made anew. Put the condition in a `ZStack` when they have to survive it.

### Context menus on NSHostingView rows in an NSTableView

- `NSTableView` draws the rounded right-click highlight only when the table owns an `NSMenu`. A SwiftUI `.contextMenu` inside a hosted cell takes the right-click and defeats it. Give the table an `NSMenu` with an `NSMenuDelegate`, fill it in `menuNeedsUpdate(_:)` for `clickedRow`, and drop `.contextMenu` from the rows.
- A table-owned menu does not answer VoiceOver's or AX's show-menu on the hosted row, because the SwiftUI element shadows the cell (an `accessibilityPerformShowMenu()` override on the cell is never reached). Add `.accessibilityAction(.showMenu)` to the row; it installs no pointer handler, so the native highlight stays. Pop the menu up deferred (`DispatchQueue.main.async { menu.popUp(…) }`), because `popUp` runs a modal loop that would block the accessibility call until the menu closes.
- A cell `hitTest` that sends secondary clicks to the hosting view unless the hit view has selected text (`Sources/DuckoUI/Shared/HostingTableCellView.swift`) leaves an editable text view holding only a caret without its context menu. Let an editable text view keep the click.
- Where a view keeps a SwiftUI `.contextMenu`, in a table or not, attach it after `.accessibilityElement(…)`. Inside the element, assistive tech and UI scripts can't open it. `.accessibilityAction` and `.accessibilityActions` can come after the menu.

### Hover controls and popovers on NSHostingView rows in an NSTableView

- `onHover` can miss that a row scrolled away from a resting pointer. In a chat list resting at its end, hover bars stayed on 15 of 16 new messages. Use `onPointerInRow` (`Sources/DuckoUI/Shared/PointerTracker.swift`), which checks where the pointer is each time the row moves.
- `visibleRect` of a view that does not clip its subviews can be larger than the view. Intersect it with `bounds` before a hit test.
- A hidden copy of a row that is only measured runs `onAppear` and `onDisappear` like the row on screen. Keep it from writing shared state: have the view read the `isMeasuredRow` environment value, as `AllReactionsPopover` (`Sources/DuckoUI/Chat/Reactions/ReactionChips.swift`) does. Otherwise measuring the next row undoes what the visible row set, such as closing its popover.
- A popover closes when the view it is attached to goes away or gets a new identity, such as by `.id(…)` further out. Attach it to a container that stays while the content inside is rebuilt.
- When a popover closes, AppKit gives the keyboard back to the view that had it before. When that view is gone by then, the window's first button gets it. Move the keyboard to a view that stays before opening the popover. `viewWillMove(toWindow:)` of the view that goes is too late, since the popover has the keyboard by then.

### Esc with a popover and a text field in one window

A text field or text view that has the keyboard takes Esc, and an open popover of its window stays open. Passing `cancelOperation(_:)` on closes the popover only after the field's own cancel, such as the end of a search or an edit. Put `closesPopoversOnEsc()` (`Sources/DuckoUI/Shared/View+PopoversOnEsc.swift`) on the content of every window that has both.

To find a window's open popover from AppKit, collect popovers weakly on `NSPopover.willShowNotification`, since `didShowNotification` comes only after the opening animation. A popover has no window yet when `willShowNotification` arrives, so wait for the key, then take the one that `isShown` and whose `contentViewController?.view.window?.parent` is the window.

### Popovers that turn something on (camera, microphone, playback)

Observed on macOS 27:

- A popover closes as soon as another window becomes key, a permission question from macOS included. Ask for the permission before presenting it, and open no window of your own while it is up.
- Its content can stay the same view when the item of `popover(item:)` changes, as after a second click on its button. Cleanup that uses the item's id then runs under the new id, and what the old one turned on stays on. Give the part that turns things on and off `.id(item.id)`, and ignore a request while one is presented. Check that after the permission's answer, not at the click, since both clicks of a double click come before it.
- Test the button with a double click and with an accessibility press while the popover is open, then check that closing it turned everything off.
- The popover's glass lets a moving picture below show through, on which text is hard to read. Give the content `.presentationBackground(.windowBackground)`.

### The Quick Look panel (`QLPreviewPanel`)

Measured on macOS 27.3. `Sources/DuckoUI/Chat/QuickLookPreview.swift` applies all of it.

- The panel reads `previewItemURL` on background threads, so a main-actor item crashes although it compiles. Make the item a nonisolated `Sendable` class and guard its address with a lock.
- It asks for the items on both sides of the shown one ahead of time, so being asked is no sign that the user came to a file. Get a file ready, such as decrypting it, in a KVO observation of `currentPreviewItemIndex`, then call `refreshCurrentPreviewItem()`.
- Arrow keys and wrapping around are built in. The panel asks for the number of items again on every arrow key, so answer from a list taken at each `reloadData()`. Answered from live views, it jumps to another item while those views go one by one.
- `reloadData()` posts the index observation also when the index stays the same, and goes to index 0 when the old one is past the new end. Remove the observation before a reload, set the index afterwards if it differs, then observe again and get the shown file ready yourself, since the new observation doesn't report it.
- `refreshCurrentPreviewItem()` is enough for an item that had no address yet. Once the panel drew an item object, it goes on showing that, even when the address changes. Give a replaced file a new item object and reload.
- `endPreviewPanelControl(_:)` can arrive after another view took over. Clean up only while `panel.dataSource === self`.
- The panel holds `dataSource` and `delegate` unowned. Close the panel and clear both before the view goes, also when a table keeps the view outside the window for reuse: in `viewDidMoveToWindow`, check in a `Task` that `window` is still nil, since a view can be put right back.
- When the user clicks another view's file while the panel is open, make that view its window's first responder, call `updateController()`, which searches the responder chain, then `makeKey()` on the panel, or the arrow keys go to the window that was clicked.
- A test can drive a panel that is never on screen by calling `beginPreviewPanelControl(_:)` on the view. Keep all such tests in one `.serialized` suite, since the process has one panel, and let go of the panel at the end of each.

### Touch

- Touches from a touch display reach gesture recognizers only, never an `NSEvent` monitor. To notice them without handling them, put an `NSClickGestureRecognizer` with `allowedTouchTypes = .direct` on the window's content, and return false from both of its delegate's methods: `gestureRecognizer(_:shouldReceive:)`, where you note the touch, and `gestureRecognizer(_:shouldAttemptToRecognizeWith:)`. Without the second, it also takes part in mouse clicks and can delay them. `Sources/DuckoUI/Shared/TouchTracker.swift` does this.
- AppKit also turns a tap into a click for views that don't handle touch, so a click doesn't tell a finger from a pointer. Pointer movement does.
- Tell touch and pointer apart in a SwiftUI gesture with `GestureInputKinds` (macOS 27).
- Trying it takes a Mac with a touch display, or an iPad over Sidecar. No simulator stands in for one.

### Drag destination overrides on an NSTableView subclass

- `NSTableView` implements the entered, updated, exited and conclude callbacks of `NSDraggingDestination` (`draggingEntered(_:)`, `draggingUpdated(_:)`, `draggingExited(_:)`, `concludeDragOperation(_:)`), but not `draggingEnded(_:)`. An override that calls `super.draggingEnded(_:)` crashes with "unrecognized selector" when a drag ends. Before calling `super` from an override of an optional `NSDraggingDestination` method, confirm the superclass implements it with `NSTableView.instancesRespond(to:)`.
- To clean up after a drag the table started, reset the drag state and any drop highlight in the data source's `tableView(_:draggingSession:endedAt:operation:)`, which runs however the session ends. Remove the highlight in a `draggingExited(_:)` override too, since the drag can leave the table without ending.

### Animated row changes in an NSTableView that grows with its window

Observed with the macOS 27 SDK, in a view-based table that gets its row heights from `tableView(_:heightOfRow:)` and whose window frame animates in the same `NSAnimationContext` group. `Sources/DuckoUI/ContactList/ContactListTableView.swift` applies all of this.

- The table places the rows of an animated insert, removal or move by its `visibleRect`, which the window clips. A row pushed out of view is sent only as far as the visible bottom edge. In a list about to grow, that is the old edge, where the row covers others until a later layout pass corrects it. When the insert runs before the window's first display, that pass never comes and the rows stay there, while `rect(ofRow:)` is right.
- Override `visibleRect` in an `NSTableView` subclass to report the final height where that is larger than the current one. Set it before the row changes and clear it after the `noteHeightOfRows(withIndexesChanged:)` call below, before the frame animation starts. Left on for the whole animation, it makes `accessibilityVisibleRows()` count rows that are still clipped.
- Call `noteHeightOfRows(withIndexesChanged:)` for all rows after the row changes, in the same group. The table asks only for the heights of rows that arrive, so a row that stays keeps its old one. Asking only for the rows whose height changed sometimes left rows of long lists misplaced when a second change arrived mid-animation.
- Call `tile()` in the completion handler of the latest resize, or the table can end up taller than its rows, with empty space to scroll into. The row changes size it to its rows at once, and the layout of each animation frame then adds the clip view's growth to its height. Setting `autoresizingMask` does not prevent this, because the table keeps its width and height sizable while it is in a clip view. Whether it overshoots depends on timing. Let the list in a test of this grow twice, and run the test several times without the `tile()` call to see it fail.
- `tile()` corrects only the table's own size, not misplaced row views. `reloadData()` repairs those, without animation.
- Don't give the scroll view its final height through a constraint instead of overriding `visibleRect`. SwiftUI's container then grows upward before the window does, and the table takes its top rows for scrolled away.
- Starting an animated resize during another one runs the first one's completion handler early. Number the resizes, and let only the latest one's completion clean up.

### An NSTableView squeezed to no height

When the views around a table leave its scroll view 0 points high, the table loses its scroll position. AppKit moves the clip view before it reports the new size, and drops the bottom content inset while there is no room for it. Two attempts to restore the position in the message list's coordinator failed. Put `.frame(minHeight:)` on the SwiftUI view that holds the table instead, small enough that the views around it still fit the smallest window, as `Sources/DuckoUI/Chat/ChatView.swift` does for the message list.

### Testing and probing animated AppKit layout

- Pass Reduce Motion into the view as an input from `@Environment(\.accessibilityReduceMotion)`, and set it to false in the test. GitHub's macOS runner images turn Reduce Motion on, so a view that reads the setting itself, from `NSWorkspace` or from the read-only environment value, takes its unanimated path there: a test of the animation fails, or passes without testing anything.
- Window animations never complete while the display is asleep, although `NSScreen.main` still exists, nor in a command sandbox that blocks the window server, where it is `nil`. Enable a test that waits for one only with `NSScreen.main != nil && CGDisplayIsAsleep(CGMainDisplayID()) == 0`.
- A window whose `contentView` is an `NSHostingView` shrinks to its content once the run loop turns. Whatever the content draws beside or beyond itself is then cut off, and a layout test passes with its fix undone. Give the content a fixed frame larger than itself, such as `.frame(width: 400, height: 400)`.
- A size derived from `NSScreen` differs per machine. Keep the fixture well below the smallest one.
- SwiftUI skips `updateNSView` when no input changed. To force a second pass, change an input.
- Check where the row views are sent right after the change. Their positions after the animation can be right without the fix in a window that is never on screen.
- To reproduce a bug that shows only on screen without disturbing the user, order a window front with `alphaValue = 0` and `ignoresMouseEvents = true`, and sample `layer?.presentation()`.

### Testing links and sheets

- A window that is never on screen presents no sheet: `attachedSheet` stays `nil`. Host the sheet's content in a view that reads the same state.
- Synthetic mouse events do nothing in such a window, not even to a plain `Button`. Press the element through accessibility, or leave the click to a UI test with real events.
- Read in-process, a standalone `Link` is an accessibility element with its address as `accessibilityURL`, and a test can press it. A link inside a `Text` is only a rotor entry there, and pressing it raises "unrecognized selector".
- In a UI test, which reads the app from another process, a link inside a `Text` is an `AXLink` element, but in a selectable `Text` those elements are gone once the text was clicked. Aim at such a link through `AXBoundsForRange` of the text instead. Raise the window before clicking, because the first click in a window that isn't key only brings it forward (macOS 27, 2026-12-31).

### The pointer over selectable text

With `.textSelection(.enabled)`, a system view (`AppKitTextInteractionView`) lies over the text and sets the text cursor everywhere, over links too. Measured on macOS 27:

- `.pointerStyle(_:)` on the text has no effect.
- `.pointerStyle(.link)` on an overlay that can be hit shows the hand, but the overlay swallows the click on the link.
- An `NSTrackingArea` for each link works at rest. After a scroll without a pointer move, the text cursor stayed in 2 of 24 steps.
- What works is an `NSView` over the text that adds cursor rects in `resetCursorRects()` and returns itself from `hitTest(_:)` only while the current event is a pointer move (`.mouseMoved`, `.mouseEntered`, `.mouseExited`, `.cursorUpdate`) over a link. Clicks, drags, and menus reach the text. Intersect each cursor rect with `visibleRect`, since a scroll view does not clip them.

`Sources/DuckoUI/Chat/LinkPointer.swift` does this for message text. To find where the links are, see "Finding a Run's Place in a Text" in [text-formatting.md](text-formatting.md).

### A button that changes between bordered and prominent

Measured on macOS 27.3 by comparing accessibility elements in a window that is never on screen, not with VoiceOver or Voice Control running.

- Choosing between `.bordered` and `.borderedProminent` with a condition replaces the button's accessibility element, also when a `PrimitiveButtonStyle` holds the condition. VoiceOver can then lose its place on the button just pressed. Keep `.borderedProminent` and vary its tint: `.tint(isProminent ? nil : Color(nsColor: .tertiarySystemFill))`, with the label in `Color(nsColor: .labelColor)` while the button is not prominent. Don't make `.bordered` the one style: a tint leaves its bezel nearly invisible.
- A symbol that appears in the label, such as a checkmark, replaces the element as well. Put `.accessibilityHidden(true)` on the label and `.accessibilityLabel(_:)` on the button, starting with the visible title. VoiceOver no longer reads the symbol then, so add `.accessibilityAddTraits(.isSelected)` while the button is the chosen one. For Voice Control, add `.accessibilityInputLabels(_:)` with the visible title first.
- In a window that is not active, macOS draws the accent fill gray. Mark the chosen button with a symbol too.

`Sources/DuckoUI/Chat/DeviceDecisionRow.swift` applies all of this.

### Color and width of a borderless Menu

- A borderless `Menu` draws its label and arrow in the tint, or in the text color when none is set, and ignores the label's `foregroundStyle`. Color it with `.tint(_:)` on the menu, inside any `.sheet` or tooltip modifier so those don't inherit it.
- Write `.menuStyle(.button).buttonStyle(.borderless)`, since `.menuStyle(.borderlessButton)` is soft-deprecated (the compiler does not warn). With `.buttonStyle(.plain)` the label keeps its own color, but the arrow is gone.
- When the label of a borderless `Menu` is a symbol, the menu draws the bare symbol and drops an overlay or a hidden symbol that reserves width there. When the symbol changes and one is wider, reserve the width outside, with `.fixedSize().frame(minWidth:alignment:)` on the menu, where `minWidth` is the whole menu's width with the wider symbol, arrow included.

---

## Best Practices

- **Use `NavigationSplitView`** for sidebar-driven navigation — reserve `HSplitView`/`VSplitView` for IDE-style equal peer panes
- **Make `Table` adaptive** — handle compact size classes by showing combined info in the first column
- **Always call `startAccessingSecurityScopedResource()`** on URLs from `fileImporter` — they are security-scoped
- **Use `Transferable`** for drag & drop (modern) — fall back to `NSItemProvider` only for legacy compatibility
- **Use `NSViewRepresentable` with Coordinator** when you need delegate callbacks from AppKit views
- **Never set `frame`/`bounds`** directly on views managed by `NSViewRepresentable` — SwiftUI owns the layout
- **Prefer native SwiftUI** over AppKit interop when possible — only use `NSViewRepresentable` for features SwiftUI doesn't provide
