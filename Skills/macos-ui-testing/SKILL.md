---
name: macos-ui-testing
description: "Background-safe macOS app UI testing using Peekaboo CLI and osascript. This skill should be used when the user asks to \"test the app UI\", \"check the UI\", \"interact with the running app\", \"take a screenshot of the app\", \"fill in the form\", \"click the button\", \"verify the UI state\", \"automate the app\", or wants to automate interaction with a running macOS application without stealing keyboard/mouse focus from the user."
---

# macOS UI Testing (Background-Safe)

Run the `/peekaboo` skill first to load full Peekaboo CLI reference. This skill adds background-safe patterns on top.

## Background Safety Rules

Simulated keystrokes (`peekaboo type`, `peekaboo paste`, `peekaboo hotkey`) go to the **frontmost app**, not the target app. Always use background-safe alternatives.

| Action | Background-Safe | Command |
|---|---|---|
| Read UI tree | Yes | `peekaboo see --app APP --json` |
| Screenshot | Yes | `peekaboo see --window-id WID --no-elements` |
| Click element | Yes | `peekaboo click --no-auto-focus --on ELEM --app APP` |
| Set text value | Yes* | `osascript` with `set value of` |
| Read text value | Yes | `osascript` with `get value of` |
| Click button | Yes | `osascript` with `click button` |
| Type keystrokes | **NO** | Lands in frontmost app |
| Paste (Cmd+V) | **NO** | Lands in frontmost app |
| Hotkeys | **NO** | Lands in frontmost app |

*`set value` updates the accessibility layer but **does not trigger SwiftUI `@State` bindings**. Use `keystroke` inside a single osascript block when SwiftUI binding updates are needed (see Multi-Step Interaction Sequences below). An inline `TextField` with no `@FocusState` takes neither (see "Driving SwiftUI Controls" below).

Run the procedures below in the `/lume-vm` VM, so the user's Mac is not disturbed: they run there through `vm.sh gui` against a pushed app bundle, and Ducko's scripts through `vm.sh ui`. Run them on the user's Mac only when the user asks for that, and even then tell the user before a step that moves the pointer, brings a window to the front or switches the system appearance.

## Check for a Locked Screen

While the session screen is locked, window accessibility elements report the role `AXApplication`, controls inside windows can't be resolved, and window captures fail (`screencapture -l` reports "could not create image from window"). Read the lock state before starting the workflow:

```bash
ioreg -n Root -d1 -a | grep -A1 CGSSessionScreenIsLocked
```

`<true/>` on the line after the key means locked. No output means unlocked, because the key is absent then. An `ioreg` error, such as "can't open file" inside a sandbox, leaves the lock state unknown. When the screen is locked, record the GUI check as inconclusive instead of working around it.

A sleeping display breaks accessibility the same way, silently: osascript and `peekaboo see` read zero windows for every app, and restarting System Events does not help. `get name of every window` then returns nothing, and `count of UI elements of window 1` fails with `-1719` (Invalid index), for a process that `peekaboo app list` shows with windows. Check with `system_profiler SPDisplaysDataType | grep -i asleep`.

Before a long run on the Mac, start `caffeinate -u -d -t <seconds> &`, since `-d` alone keeps the display awake but does not wake one that is already asleep, and stop it by PID afterwards. While waiting for the user to wake or unlock the display, continue with work that needs no screen.

A heavily loaded machine can also return zero windows for a moment (see "An empty reading is no evidence that something closed" below).

Two other failures are easy to mistake for it, but each hits only one app: an instance whose binary was rebuilt under it reads zero windows, and an app whose windows are on another Space shows no context menus and can return an empty `kAXWindowsAttribute` (see "Never walk from the application root" below).

## A Glitch in an App's First Frames

In the observed launch, the first accessibility answer came about half a second after the process started, so a layout glitch in an app's first frames is over before the first read. A screen recording is no substitute (see Step 4). Log the geometry from inside the app instead: put a logging probe into a scratch copy of the code and launch that. To check a fix, put the same probe into scratch copies of the unfixed and the fixed code and compare the logs.

## Capture the Dock

The Dock names an app by its bundle file name, such as `MyAppPreview`, not by its display name, so look its item up by that name. A host whose Dock auto-hides gives no Dock to capture; capture it in the `/lume-vm` VM, whose Dock does not auto-hide.

## Workflow

### Step 1: Launch the App

```bash
# For SwiftPM-built apps:
swift run AppName &>/dev/null &
APP_PID=$!
sleep 3

# For installed apps:
open -a "AppName"
```

From a Swift test, launch a packaged `.app` with `NSWorkspace.shared.openApplication(at:configuration:)`, and set `createsNewApplicationInstance` so a copy that is already running isn't reused. In the observed case, Foundation's `Process.run()` on the binary in `Contents/MacOS` started a process that ran but registered no window, even with the `.regular` activation policy, so every accessibility query failed. Starting such a binary from a shell did show windows.

AppKit stores window frames and saved state by bundle ID. An app's own profile or data-folder switch doesn't separate them, and a stored frame overrides `.defaultSize`. Give the copy under test its own bundle ID, or run it in the `/lume-vm` VM.

To override a frame, or any other default, for one launch, use the argument domain. Pass `"-NSWindow Frame <autosave name>"` as one argument and the value as the next, in the form `"x y width height screenX screenY screenWidth screenHeight"`. `defaults read <bundle id>` shows the stored key and value. The override holds only when the app reads the default. The window's autosave still writes the forced frame to the stored preferences, where it stays after the run and also applies to an installed copy with the same bundle ID.

### Step 2: Verify the App Is Running

```bash
peekaboo app list | grep -i AppName
```

### Step 3: Read the UI Tree

```bash
peekaboo see --app AppName --json
```

Parse the JSON output to find element IDs (`elem_N`), roles, and labels.

### Step 4: Take a Screenshot

Resolve the window ID first, then capture by ID:

```bash
peekaboo window list --app AppName
peekaboo see --window-id WID --no-elements --path /tmp/screenshot.png
```

Capture by window ID only. A screen recording, or a capture of the whole screen or a region of it, holds everything else the user has open, and shows whatever is in front, which may not be the app. `screencapture -l WID` has captured a window correctly while it was on another Space.

Peekaboo 4.5.0 cannot target a process by PID: `window list --pid <pid>` and `--app "PID:<pid>"` fail with `candidateSetTooLarge`. To capture one instance beside a same-named app, take its window number from `CGWindowListCopyWindowInfo` filtered by owner PID and run `screencapture -x -o -l <number>`. Read its tree with a small Swift AX probe on `AXUIElementCreateApplication(pid)` that walks down from its windows (see "Never walk from the application root" below).

In top-level code of a Swift script that captures with ScreenCaptureKit, annotate the result (`let image: CGImage = try await SCScreenshotManager.captureImage(...)`), or the completion-handler overload is chosen and the result is `Void`. Touch `NSApplication.shared` before the first capture, or it asserts in `CGS_REQUIRE_INIT`.

To cut a region out of a capture, read it with `CGImageSource`, crop it with `CGImage.cropping(to:)` and write it with `CGImageDestination`. The rectangle is in pixels, and one that runs past the image is clamped without an error, so check the result's size. `sips -c H W --cropOffset 0 0` crops the center rather than the top left, and sips cannot write its temporary file inside the Bash sandbox.

### Step 5: Interact with Elements

**Click an element** (accessibility API, no focus needed):

```bash
peekaboo click --no-auto-focus --on elem_4 --app AppName
```

**Set a text field value** (background-safe, but does NOT trigger SwiftUI bindings):

```bash
osascript -e 'tell application "System Events" to set value of text field 1 of group 1 of window 1 of process "AppName" to "text"'
```

**Read a text field value**:

```bash
osascript -e 'tell application "System Events" to get value of text field 1 of group 1 of window 1 of process "AppName"'
```

**Click a button by name**:

```bash
osascript -e 'tell application "System Events" to click button "Submit" of group 1 of window 1 of process "AppName"'
```

> **AppleScript and Peekaboo coordinate clicks don't drive SwiftUI gestures.** AppleScript `click at {x,y}` and `peekaboo click --at X,Y` do **not** trigger `.onTapGesture`/`.simultaneousGesture` or `List(selection:)` selection. A tap gesture fires for a real user click or a mouse `CGEvent` posted to the HID event tap (see "Double-clicks need click state" below), and a `Button` also fires on an accessibility **`AXPress`** (`peekaboo click --on ELEM` from `see --json`). An AXPress on a list row, which a System Events `click` on it is, leaves the selection unchanged too: set `AXSelected` to true on the row's enclosing `AXRow` instead, which does select it (observed on macOS 27). UI relying on tap gestures **can't be confirmed by these clicks or by AXPress** — treat such a result as a signal, not proof. Post `CGEvent` clicks instead, or hand the app to the user when only real clicks suffice.
>
> Peekaboo targets apps by **display name** (`--app Ducko`), not the executable name (`DuckoApp`).
>
> Peekaboo 4 replaced `click --coords` with `--at X,Y`. In the background, `--at` coordinates are relative to the window of a `--snapshot` from a fresh `see --window-id WID`. `--foreground` focuses the target app instead, so use it only in the `/lume-vm` VM. A `--foreground` click also closes an open popover before it lands (observed on macOS 27.0.1), so click inside a popover with posted `CGEvent` mouse events.

### Step 6: Verify Results

Take another screenshot or read values back to confirm the interaction succeeded.

### Step 7: Stop the App

```bash
kill $APP_PID
```

## Multi-Step Interaction Sequences

Each tool call returns focus to the terminal. Multi-step flows **must** be in a single `osascript` heredoc -- splitting across tool calls loses focus between steps. `process "AppName"` picks an arbitrary instance when two processes share the name (see "System Events cannot tell same-named processes apart" below).

```bash
osascript << 'APPLESCRIPT'
tell application "System Events"
    set frontmost of process "AppName" to true
    delay 0.5
    tell process "AppName"
        click text field 1 of group 1 of window 1
        delay 0.3
        keystroke "username"
        delay 0.2
        keystroke tab
        delay 0.2
        keystroke "password"
        delay 0.3
        click button 1 of group 1 of window 1
    end tell
end tell
APPLESCRIPT
```

This pattern uses `keystroke` (triggers SwiftUI bindings) and keeps focus on the target app throughout the sequence. It types only characters the active keyboard layout can produce (see the `keystroke` gotcha below). It fails on an inline `TextField` with no `@FocusState`, where the click never installs the field editor (see "An inline `TextField` with no `@FocusState` cannot be driven" below).

**Important**: Use `osascript << 'APPLESCRIPT'` heredoc syntax (not `osascript -e`) to avoid shell escaping issues.

## osascript Element Discovery

When the UI hierarchy is unknown, explore it incrementally with osascript. See [references/osascript-patterns.md](references/osascript-patterns.md) for element addressing patterns and exploration techniques.

## Peekaboo Focus Timeout Issue

Peekaboo's `click` and `type` with `--app` try to activate the app first. For SwiftPM-built apps this often times out because `NSRunningApplication.activate()` is not acknowledged.

**Workarounds:**
- Use `--no-auto-focus` on `click` commands
- `see` works fine with `--app` or `--window-id` (read-only, skips focus)

**Caveat with `--no-auto-focus`**: Clicks use absolute screen coordinates. If another window overlaps the target, the click hits the wrong window. Prefer `osascript` click (accessibility API, position-independent) for reliable button clicks.

## Driving SwiftUI Controls (gotchas)

SwiftUI controls bridge to accessibility in ways that defeat naive synthetic automation:

- **Auto-focusing fields need confirmed focus and targeted input.** Activate the intended app and, for an identifiable field, confirm that its application’s `kAXFocusedUIElementAttribute` resolves to that field before typing. Ducko’s integration harness posts Unicode CGEvents to the owned PID with `postToPid`. System Events keystrokes and global event taps depend on the frontmost app, so avoid them when multiple instances are open. If a field does not expose its typed text through `kAXValue`, assert the resulting behavior, such as filtered rows.
- **A SwiftUI `Menu` (`.menuStyle(.button)`) exposes its opened menu in one of two places**: as a `kAXMenuRole` descendant of the button, or as a top-level `AXMenu` among the application's children, a sibling of the windows. Both have been observed, and `kAXShownMenuUIElementAttribute` on the button returned neither. Search the button's descendants first, then the app's top children excluding the menu bar. To open it, use an `AXPress` (`kAXPressAction`), not a coordinate click (see the Step 5 note). The Menu's label text isn't in `kAXValue` — add `.accessibilityValue(...)` in the app so the current selection is readable (also a VoiceOver win).
- **A menu opened only to read its items stays open on screen.** Pressing an item closes a menu; `AXCancel` (`kAXCancelAction`) on it leaves it up. While it is up, another `AXShowMenu` opens nothing, so a lookup of the open menu returns the earlier one and every reading after the first is stale. Close a menu that was only read by activating the app and posting Escape to that process alone (`CGEvent.postToPid`, virtual key 53). Confirm it closed from the process's on-screen windows: in `CGWindowListCopyWindowInfo` filtered by owner PID, an open menu is a window at the pop-up-menu level (layer 101).
- **osascript `entire contents` silently truncates on deep SwiftUI AX trees** — it misses deeply-nested identifiers that `peekaboo see --json` and a Swift `AXUIElement` walk find reliably; `... of window 1` (e.g. `UI element of window 1`) only checks **direct** children, not descendants. Don't rely on osascript element-finding for deeply-nested SwiftUI elements — use peekaboo or a Swift AX walk. Menu-bar navigation (`click menu item "X" of menu 1 of menu bar item "Y" of menu bar 1`) stays reliable and is the robust way to drive menu commands from osascript.
- **A closed submenu's items are already in the open menu's AX tree.** An `NSMenuItem` with a `submenu` has a child `AXMenu` holding the submenu's items, even while the submenu is closed. A depth-first lookup by title can therefore reach a submenu item before a later top-level item with the same title, such as a group named "Remove Contact…" in a "Move to Group" submenu. Match a top-level command among the menu's direct children, or by identifier.
- **A context menu that an AppKit table row shows (`NSTableView.menu`) can hang off the window, not off the application.** On macOS 27, `AXShowMenu` on a row's static text opened a menu that appeared as an `AXMenu` under the `AXTable`, not among the application's top children and not under the text, so System Events' `menus of process` does not list it either. When the application's top children hold no menu, search the window's descendants for an `AXMenu` whose parent is not an `AXMenuItem`, which leaves out the menus of closed submenus.
- **A `Button` at `.opacity(0)` was not found in the accessibility tree by identifier**, and a control inserted only while hovering (`if isHovering { … }`) exists only while the pointer is over it. To reach such a control's effect without a pointer, give an always-present element a named action (`.accessibilityAction(named:)`). It shows up in that element's action names (`AXUIElementCopyActionNames`) as a multi-line string that starts with `Name:<title>` (observed: `Name:Copy Code\nTarget:0x0\nSelector:(null)`); pass that exact string to `AXUIElementPerformAction`. From AppleScript, `actions of <element>` lists it under that same multi-line name, so `perform` the action whose name starts with `Name:<title>`.
- **Key presses with modifiers can be posted to one process.** Set `flags` on the `CGEvent` (`.maskShift`, `.maskAlternate`) before `postToPid`; SwiftUI `.onKeyPress` handlers receive the modifiers. Virtual key 36 is Return, and 76 is the keypad's Enter (posted with `.maskNumericPad`). In the observed run the app had been activated with `NSRunningApplication.activate()`, yet `NSApp.keyWindow` was nil while keys were posted this way, and `NSApp.sendAction(_:to:from:)` with a nil target returned false. Confirm a key window before relying on a responder-chain action. A menu command's shortcut can get lost when its event carries only flags: ⌘⇧N did nothing in several tries, but worked every time with separate Command (55) and Shift (56) key-down events before it and key-up events after it. Post those modifier events too.
- **A polling script reads stale activation state.** `NSRunningApplication.isActive` changes only when the run loop turns (per Apple's `NSRunningApplication` documentation), and `NSWorkspace.frontmostApplication` presumably the same way, so a Swift script that polls with `usleep` keeps seeing the state from before an activation. Read `kAXFrontmostAttribute` of `AXUIElementCreateApplication(pid)` instead, or turn the run loop between reads.
- **An Open or Save panel's contents live in another process.** An `NSOpenPanel` or SwiftUI `.fileImporter` panel shows up as an `AXSheet` in the app's tree, but `com.apple.appkit.xpc.openAndSavePanelService` serves its contents, also for an unsandboxed app, so key events posted to the app's PID never reach it. `AXUIElementGetPid` on a descendant of the sheet returns the service's PID. Activate the app by PID, then post to the service's PID virtual key 5 with `.maskCommand` and `.maskShift` (⌘⇧G), the path as Unicode key events, Return (36) to confirm Go to Folder, and after about a second Return again to confirm the panel; while the app is in the background, the panel ignores them. Confirm the panel closed by reading the AX tree again.
- **System Events cannot tell same-named processes apart.** `first application process whose unix id is <pid>` resolved to the other process of the same name (observed twice). Give the instance under test an executable name of its own: a re-signed copy with the binary in `Contents/MacOS` and `CFBundleExecutable` renamed to match, and its own bundle ID, so `process "<name>"` reaches only it. System Events keystrokes still go to the frontmost app, so the copy must also be frontmost while a script types. Peekaboo's `--app` still matches the display name, which the rename leaves alone.
- **`AXScrollToVisible` scrolled an element of a `LazyVStack` into view** when performed on an element already in the tree. Confirm with a window screenshot.
- **A tooltip appears only under a resting pointer, in a window of its own.** To verify one, record the pointer position, activate the app by PID, post `mouseMoved` events to the HID event tap at a few points ending on the target, and wait about 2.5 seconds. The tooltip is then a new on-screen window owned by that PID in `CGWindowListCopyWindowInfo` (observed at layer 103 on macOS 27). Capture that window by its ID (see Step 4). Then put the pointer back at the recorded position with `CGWarpMouseCursorPosition`. This moves the user's real pointer, so tell them first, and retry once when no tooltip appears. SwiftUI `.help` text also reads back as `kAXHelpAttribute` unless the view clears its accessibility hint, so a missing attribute does not mean a missing tooltip. Choose every point the pointer is moved to, including a spot a script parks it at between steps, away from the screen corners: a corner fires the hot corner set there (`defaults read com.apple.dock wvous-<tl|tr|bl|br>-corner`), which can put the display to sleep or open Mission Control mid-run. The recorded position the pointer returns to is the user's own and stays as it was.
- **A test that triggers a copy overwrites the user's clipboard.** Save every pasteboard item's types and data first (`NSPasteboard.general.pasteboardItems`) and read the result. Then call `clearContents()` and `writeObjects` with new `NSPasteboardItem`s built from the saved data.
- **Commit a `Picker(.menu)` choice with `kAXPickAction`.** `kAXPressAction` on its menu item only highlights it and leaves the binding unchanged. Open the popup with `kAXShowMenuAction` and read it through `kAXShownMenuUIElementAttribute`; when that returns nothing, fall back as for `Menu` above, to a `kAXMenuRole` descendant and then a top-level `AXMenu`. Menu-bar and context-menu items still commit on press. A segmented Picker's segments are radio buttons whose label is in `kAXDescriptionAttribute`, with `kAXValue` `0`/`1`.
- **Never set `kAXFocusedWindowAttribute` to a sheet's parent window.** That dismisses the sheet. A modal sheet is key once its app is active, so press its buttons with `kAXPressAction` and no window manipulation.
- **An inline `TextField` with no `@FocusState` cannot be driven.** A synthetic click draws the focus ring without installing the field editor: keystrokes beep, and setting `kAXValue` returns success without updating the binding. Fix it in the app by giving the field `@FocusState` and setting it one main-actor turn after the field appears (`.onAppear { Task { isFocused = true } }`): set directly in `.onAppear`, the request can fire before the field is in the window and silently miss. Then poll its `kAXValue` before pressing the button that commits.
- **A text field in an `.alert` is hard to drive.** In the observed run, with Keyboard navigation on, the alert opened with its Cancel button focused, so typed text went nowhere, and the field's identifier did not reach accessibility. Where the app can change, use a sheet with identified controls.
- **An empty reading is no evidence that something closed.** On a heavily loaded machine an accessibility read can return no windows and empty values, which looks as if the popover or field under test had gone. Accept a reading only when it lists the window that holds the element, and otherwise repeat it up to a time limit. When that window is what should close, require another window of the app in the same reading. A window that never appears leaves the check inconclusive, so look at the causes under "Check for a Locked Screen". Between test cases, close what the earlier one left open, then wait until a valid reading shows the start state.
- **A key posted right after a dialog closes can be dropped.** An Escape sent a few milliseconds later was lost in about 1 of 10 runs, although the next window was already key and frontmost. Wait for the key's effect, and press once more when it doesn't come.
- **The search field of `.searchable` can't be given an identifier.** One on the view that carries the modifier doesn't reach the field, and with `.searchable(placement: .toolbar)` it replaced the identifiers of that view's descendants. Leave that view without one, and find the field as an `AXTextField` whose `kAXPlaceholderValueAttribute` is the prompt: under the `AXToolbar` for a toolbar placement, in the sidebar for `.sidebar`.
- **A `DisclosureGroup(isExpanded:)` row can't be opened through `kAXDisclosingAttribute`.** In the observed run the attribute read 0 and setting it failed with -25200, while it worked on a row whose expansion wasn't bound to state. Press the group's `AXDisclosureTriangle` with `kAXPressAction` instead, and confirm that its `kAXValue` turned `1`, since the press can do nothing on a group with a plain `Text` label.
- **Check the `Bool` that `AXValueGetValue` returns.** It is false when the value holds another type than the one asked for, and the point or size stays zero, which sends a click to the screen's origin. Comparing `CFGetTypeID` with `AXValueGetTypeID()` doesn't catch that.
- **`.onHover` needs real mouse-moved events.** `CGWarpMouseCursorPosition`, and tools built on it, move the pointer without firing it. Post `mouseMoved` events to the HID event tap, with the same precautions as for a tooltip (see "A tooltip appears only under a resting pointer" above), or in the `/lume-vm` VM use `peekaboo move --at X,Y --smooth --foreground`.
- **Set the messaging timeout on `AXUIElementCreateSystemWide()`.** A timeout set on an `AXUIElementCreateApplication(pid)` element does not carry over to the next element created for that PID, so reads against a hung app can block indefinitely.
- **Never walk from the application root to find an identifier.** Each node is an XPC round trip, and the menu-bar and status-item subtrees alone have thousands of nodes, so such a walk can take many minutes. Search `kAXFocusedWindowAttribute`, then `kAXWindowsAttribute`. Add `kAXMainWindowAttribute` too, because `kAXWindowsAttribute` comes back empty while the user is on another Space or in a full-screen app.
- **A lone combined child folds into an identified parent.** When a container with an identifier holds a single child that is itself one element (`.accessibilityElement(children: .combine)`), the child's identifier and actions vanish into the parent. A `.combine` ancestor hides all its children; use `.contain` where children must be reachable. An identifier present in source can therefore be missing at runtime, so probe the live tree. A `.combine` over texts becomes one static text whose `kAXValue` holds the joined text (such as "name, status"), while `kAXTitleAttribute` and `kAXDescriptionAttribute` read back empty, so read the value.
- **Double-clicks need click state.** Two `kAXPressAction`s don't fire `.onTapGesture(count: 2)`. Post two mouse-down/up pairs at the element's center, setting `.mouseEventClickState` to 1 on the first pair and 2 on the second. One such pair also selects an `NSTableView` row. Post them to the HID event tap (`.cghidEventTap`), which moves the user's real pointer, so run this in the `/lume-vm` VM or tell the user first.
- **Confirm where a posted event lands before posting it.** Posted clicks and scroll-wheel events go to the topmost window at the point. Raise the target's window, make the app frontmost, and move the pointer to the point for a wheel event. Then, right before posting, check that `AXUIElementCopyElementAtPosition` at the exact point resolves into the target's own window: a check after the post can pass because the click closed whatever covered the point. To see what covers the point, list the windows there with `CGWindowListCopyWindowInfo` and read the whole list, which runs front to back, so a `tail` hides the windows that take the event. A shared VM can hold alerts and crash dialogs other runs left. Close them before the run, or count a hit in another process's window as a failed check. When the target sits in a scroll area, keep the point inside the area's visible part, since a row scrolled partly out of view still reports its full frame. At the same point, post a control event with a visible default effect, such as a vertical wheel scroll that moves the list, and confirm that effect, so an event nothing received cannot pass for the behavior under test.
- **`kAXErrorCannotComplete` means the outcome is unknown, not that the action failed.** Menu tracking (`kAXShowMenuAction`, `kAXPickAction`) often returns it after taking effect, so poll for the expected effect instead of retrying or switching input method. Poll for the effect of a speculative action for about 500 ms (a menu shows within a few hundred ms or not at all), and keep long timeouts for confirming actions that definitely ran.
- **AppleScript text comparison follows collation.** `is`, `starts with` and `is in` ignore case and equate "ß" with "ss". Even inside `considering case, diacriticals, hyphens, punctuation, white space`, they equate hiragana with katakana, fullwidth with ASCII letters, and a precomposed letter with its decomposed form. For an exact match, compare `id of` the two texts, their code points.
- **System Events `keystroke` types a character the active keyboard layout cannot produce as "a"** (observed with Greek letters on a Latin layout). For arbitrary text, post Unicode key events to the app's PID instead (see "Auto-focusing fields" above); setting `AXValue` works only where no SwiftUI binding has to update. Read the field back before submitting.

## Try Out Notification Center

To see how `UNUserNotificationCenter` behaves, use a small app with a bundle ID of its own. Request `[.alert, .provisional]`, which macOS grants without a prompt and which delivers straight to Notification Center, without a banner. On macOS 27.0.1, the first run of a new bundle failed with `UNErrorDomain` code 1, "Notifications are not allowed for this application", and the second worked, so run it again before looking for a cause. A later process of the same bundle ID could list and remove the notifications an earlier one had posted.

## Additional Resources

- Full Peekaboo CLI reference: `peekaboo --help` or `peekaboo <subcommand> --help`
- osascript UI scripting patterns: [references/osascript-patterns.md](references/osascript-patterns.md)
