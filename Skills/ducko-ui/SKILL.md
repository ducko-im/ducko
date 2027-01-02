---
name: ducko-ui
description: "End-to-end UI testing for the Ducko macOS app using pre-built helper scripts, run in the Lume VM so the user's Mac is not disturbed. This skill should be used when the user asks to \"test ducko\", \"test the app\", \"run E2E tests\", \"test the app end-to-end\", \"test the UI\", \"send a test message\", or wants to verify DuckoApp works from login through messaging."
---

# Ducko UI Test

Run the `/macos-ui-testing` skill first to load generic macOS UI automation patterns. This skill provides Ducko-specific helper scripts on top.

The scripts can be allowlisted in `settings.local.json` (see Permission Allowlisting at the end).

## Window Architecture

DuckoApp ships separate windows:

- **Contact List** (`id: "contacts"`) — singleton, main window after login (roster, status picker, search).
- **Chat** (`id: "chat"`) — singleton tabbed window holding every open conversation as a bottom tab (`chat-tab-bar`). Double-click, New Chat, or an `xmpp:` link opens or raises it. A roster contact's message or file offer also opens it behind the window the user is in, without taking focus, and adds a tab for that chat without selecting it. A muted chat is left alone. When Join Room or an accepted invitation creates a room, the chat window comes up behind that room's Room Settings window, with the room's tab selected. When an `xmpp:` link is opened while such a join runs, whether it creates the room or not, the room's chat only gets a tab. The tab is not selected unless it is the only one, and the window neither opens nor comes forward. Switching tabs preserves each conversation's draft, search, and sidebar state.
- **Contact Info** (`id: "contact-info"`, keyed by `ContactInfoRef`) — Get Info window: identity, In Your Contacts (Name, Group, who sees whose status, Notifications, with Edit…), Profile, and Block/Remove. Its In Your Contacts section follows roster pushes, requests and reconnects while open. Opened from the chat header (i) button, a contact's "Get Info" or "Rename…" context item, or Contact ▸ Get Info (⌘⇧I).
- **Add Contact** (`id: "add-contact"`) — singleton window opened by Contact ▸ Add Contact… (⌘D) from any window. A second ⌘D brings the open one forward. An `xmpp:` link can open it filled in. Its content carries `add-contact-window`.
- **Join Room** (`id: "join-room"`) — singleton window opened by File ▸ Join Room… (⌘⇧N) from any window. A search field (`channel-search-field`) sits over a list of the account's rooms (`room-directory-list`), loaded when the window opens. Picking a row fills Address. A join opens the room's chat and closes the window. When the join created the room, that room's Room Settings window opens too, in front, and has the keyboard. An `xmpp:` link can open Join Room filled in, without the search field and the list. ⌘⇧N then brings that form forward as it is, and closing the window brings the list back for the next opening. When a newer link is opened while a join runs, the chat opens as Chat above says, and a form that link filled in stays open. Room Settings of a created room still comes to the front. Its content carries `join-room-window`.
- **Bookmarks** (`id: "bookmarks"`) — singleton window opened by File ▸ Bookmarks… (⌘⇧B) from any window. It lists every enabled account's room bookmarks, and its toolbar's Add Bookmark, or the one under "No Bookmarks", opens the Add Bookmark sheet on it. Its content carries `bookmarks-window`.
- **Custom Status** (`id: "custom-status"`) — singleton window opened by the header pull-down's Custom…, and from any window by the Status menu's Custom… or Custom Away…, without opening Contacts. It starts from the status the item asked for. Set applies the status to every enabled account and closes the window. Its content carries `custom-status-window`.
- **Invite** (`id: "invite"`, keyed by `RoomInviteRef`) — one window per room, opened by a room row's Invite User… item. Choosing Invite User… again for the same room brings its window forward. Its window name is "Invite to" followed by the room's name. Its content carries `invite-window-{room-jid}|{account-jid}`, so find it by that identifier.
- **New Group** (`id: "new-group"`, keyed by `NewGroupRef`) — one window per contact and change, opened by a contact row's Move to Group ▸ New Group… or Add to Group ▸ New Group… item. Its window name is "New Group for" followed by the contact's name, else their address. Its content carries `new-group-window-{move|add}-{jid}|{account-jid}`, so find it by that identifier.
- **Room Settings** (`id: "room-settings"`, keyed by `RoomSettingsRef`) — one window per room and account, 480 points wide, opened by a room row's Room Settings… (owners only). Choosing Room Settings… again for the same room brings its window forward. A join that creates a room opens the room's window on its own, whether through Join Room, a bookmark or any other join, and whether or not Contacts is open. Its window name is the room's name followed by " Settings". It has General, Access and Members tabs. Save sends the configuration and then the role changes picked in Members, and closes the window once all went through. The window can't be closed while Save or Destroy runs, and a failed Save or a refused Destroy keeps it open with the error. Cancel, or closing the window, sends nothing, except that a room this app just created is unlocked with the server's defaults. Its content carries `room-settings-window-{room-jid}|{account-jid}`, so find it by that identifier.
- **My Profile** (`id: "profile"`, keyed by `ProfileWindowRef`) — one window per account, opened by the Contact ▸ My Profile… item. Choosing it again for the same account brings its window forward. Every one is titled "My Profile", so find it by its content's account-qualified identifier, `profile-window|{account-jid}`. Save publishes and closes it, and it cannot be closed while a save or a photo change is being published.
- **Import from Adium** (`id: "import-adium"`) — singleton window opened by the File ▸ Import from Adium… item. It shows the same import view as Welcome's Import tab, with Choose Folder… at the bottom left, and discovers the Adium data each time it opens. It cannot be closed while an import runs. Only one import runs at a time across Welcome and this window. Its content carries `import-adium-window`.
- **Chat History** (`id: "transcripts"`) — singleton history window. File ▸ Chat History (⌥⌘T) opens it with the first account selected. The header clock, a contact's "History" context item, and Contact ▸ History (⌘L) retarget it to that conversation. While it shows a conversation, its window name is the conversation's name followed by " – " and its JID, or the JID alone when that is the name. While it shows none, its window name is "Chat History". Find it by the window's own accessibility identifier, `transcripts`.
- **MenuBarExtra** — quick status, Show Contact List, Quit. Its item is a duck with the face of your status, named "Ducko, " followed by the status, such as "Ducko, Extended Away".
- **Video** (`id: "call-video"`) — singleton window with what the other side of the running call shows. It opens by itself with the first picture of their camera or screen, behind the window the user is in and without taking the keyboard or bringing Ducko to the front, and closes when they show nothing any more. While a camera preview is open, it waits for that to close. Closing it keeps the call, and it then stays closed until the user asks for it. Show Video (`call-show-video`) opens it or brings it to the front, and so does a click on the call's bubble outside its buttons. Its window name is the contact's name followed by " – " and the running time. The call's controls sit in its title bar, and the user's own picture in its corner. A shared screen shows large, with the other side's camera in the corner too. The window grows for it, to one pixel for each of the screen's where there is room, and goes back to its size after it, unless it was resized meanwhile.
- **Incoming call panel** — a borderless panel at the top right of the screen the pointer is on, above every app, while a call rings here. It never takes the keyboard or brings Ducko to the front, and carries `incoming-call`.
- **Call item** — a second menu bar item, only while this Mac is in a call or placed one. It is named "Call with {name}, " followed by the call's state or length, such as "Call with Bob, Connecting…", then by ", muted" while the user is muted, and by ", sharing your screen" or ", sharing a window" while the user shares. While something is the matter, that takes the place of the state or length, such as "No camera", or "You’re muted" while the user speaks into the muted microphone, when ", muted" is left out. It is green, blue while sharing and orange when something is the matter. It opens `call-popover`. `menu bar 2` then holds two items, so tell them apart by name. While another app is in front, an accessibility press on the item reports success and opens nothing, so open the popover with a posted mouse click.
- **Shared Screen** — a click-through window that frames the display or window the user shares, only while they do. It is on screen also while Ducko is hidden, and not while the shared window is in the Dock or on another Space. Accessibility leaves it out: find it by its name in the window list. `vm screenshot` leaves out a display's frame.

The Dock and menu bar faces follow the account and status the Contacts header shows, also while Contacts is closed. Available shows the regular duck, Away and Extended Away a straw hat, Do Not Disturb headphones and Offline closed eyes. While the user is idle, the duck sleeps with a bubble at its nose, in whatever it wears for the status. Offline looks the same either way. Automatic Away replaces only Available, so there the duck sleeps bare-headed and the item reads "Ducko, Away". When the user is back, the bubble pops in the Dock, except in the Clear and Tinted icon styles and with Reduce Motion on. The menu bar duck never moves. With `sharesIdleToggle` off, the duck does not sleep.

The Chat History window has three parts. A left list holds accounts and imported histories with their conversations, under a "Filter conversations" field that narrows its rows. A day list holds the days of what is selected there, and the message pane shows the selected day. The rows of the two lists carry no identifiers. The toolbar search field searches all conversations and lists the days with matches in the day list. ⌥⌘F (Edit ▸ Search All Conversations) puts the cursor in that field. ⌘F (Edit ▸ Find…) shows and hides a find bar above the messages, which steps through the matches of the listed days.

The Chat window's tabs survive a relaunch, in their order and with the same tab selected. The window itself reopens at launch only when it was open at quit. Otherwise it stays closed, and the tabs come back once a chat is next opened. `ducko-stop.sh` followed by `ducko-launch.sh` is such a relaunch. A test run can therefore start with tabs from an earlier run, and incoming messages can add tabs it did not open. A restored chat window opens in front of Contacts. The scripts that use a sheet on Contacts raise Contacts themselves, and fail when it does not come to the front.

`ducko-stop.sh` ends the app without the disconnect a normal quit sends, so the server keeps the old resource for a while and a contact's first messages after the relaunch can go to it and be lost. When a test exchanges messages after a relaunch, send from the relaunched instance first.

A room joined through the Join Room window, the room menu's Join, an accepted invitation or the REPL's `/join` is joined again on every connect until Leave Room, Remove from List…, `/leave` or `/remove-room`, or until the room puts you out, refuses you as banned or members-only, or is destroyed. One-shot CLI room commands (`room join`, `room members`, `room send`) are visits: they add no row, leave the app's rejoin nickname alone, and are not joined again on connect. A profile that ended a run inside a room therefore starts the next one in it. To end a run clean, run `ducko-leave-room.sh` for each joined room and `ducko-chat-tabs.sh close-all` before `ducko-stop.sh`.

The Contacts window has **no toolbar**. Its actions live in the app menu bar. File holds New Chat (⌘N), Join Room… (⌘⇧N), Bookmarks… (⌘⇧B), Import from Adium… and Close All Chats (⌥⌘W). The Contact menu holds Add Contact… (⌘D) and My Profile…. With more than one account enabled, My Profile is a submenu with one item per account. Its Call, Get Info (⌘⇧I), History (⌘L) and Send File… (⌘⇧F) act on the selected Contacts row or the active chat, while Remove Contact… (⌘⌫) acts only on the selected Contacts row. The Status menu sets presence (⌘⇧Y Available, ⌘Y toggle, Custom…). View holds sort order and Hide Offline (⌘⇧H). Window holds Show/Hide Contact List (⌘/), chat tab cycling (⌃⇥/⌃⇧⇥) and Move Tab Left/Right. `⌘F` reveals the roster search field (`contact-search-field`). Scripts drive these via keyboard shortcuts or menu-bar clicks (`menu bar item ... of menu bar 1`), not window buttons.

## Prerequisites

The scripts run in the Lume VM (the `/lume-vm` skill) by default. Start it with `zsh Skills/lume-vm/scripts/vm.sh start`, then run each script from the host as `zsh Skills/lume-vm/scripts/vm.sh ui <script> [args]`. Run `vm.sh` outside the Bash sandbox. Every call first copies the working tree into the VM, so edits made mid-session take effect, and it passes `DUCKO_PROFILE` and `DUCKO_CALL_SYNTHETIC_MEDIA` through when set. Set the second to `1` for `ducko-launch.sh` before a call, so that the app sends a tone and asks for no microphone. When `vm.sh` reports that the VM serves another checkout, another session holds it: handle it as the `/lume-vm` skill's paragraph on shares says, and never fall back to the Mac.

The scripts drive a copy of the debug app named `DuckoUITest`, which `ducko-launch.sh` builds and launches. Without a `DUCKO_PROFILE` the copy runs under the profile `uitest` (`Ducko-Dev-uitest`, `im.ducko.dev.uitest`), so it never shares a store with a debug Ducko on the default profile. Seed that profile's account with the copy's own CLI, after a first `ducko-launch.sh` has built it: `zsh Skills/lume-vm/scripts/vm.sh gui 'DUCKO_PROFILE=uitest /Users/lume/work/ducko/.build/ducko-ui/DuckoUITest.app/Contents/Resources/ducko account add …'`. When the `uitest` profile holds an account other than a fixture account, such as one on a server no longer used for testing, run under a throwaway `DUCKO_PROFILE` unique to the run, seeded with `account add … --no-connect`. That account starts Offline (see the throwaway-profile note under Notes).

### Test accounts

The VM hosts its own XMPP servers (the `/lume-vm` skill, Test servers), so runs need no real account. The examples below use these accounts. Their passwords are fixture-only values in `Skills/lume-vm/fixture/fixture.env` and `Skills/lume-vm/fixture/interop-accounts`, written below as the placeholders in the last column.

| Account | Use | Password placeholder |
|---|---|---|
| `alice@ducko.test` | Signs in to the app; on bob's and carol's rosters | `ALICE_FIXTURE_PASSWORD` (`DUCKO_TEST_ALICE_PASSWORD`) |
| `bob@ducko.test` | Chat partner and second occupant | `BOB_FIXTURE_PASSWORD` (`DUCKO_TEST_BOB_PASSWORD`) |
| `iris@interop.ducko.test`, `ivan@interop.ducko.test`, `nora@interop.ducko.test` | Contacts of each other, for other apps and for data that must survive a reset | Their lines in `interop-accounts` |

Every `vm.sh itest` and `vm.sh fixture reset`, unless given `--server openfire`, deletes the `ducko.test` accounts' data and recreates them, so their rosters, messages and rooms last only until then. Use the interop accounts, and rooms on `conference.interop.ducko.test` with "Keep room when everyone leaves" turned on, for work that needs its data to survive. Keep `USER_JID` and `CHAT_PARTNER_JID` for steps that need the user's own account, such as a Mac run the user asked for.

Run a script on the Mac only when the user asks for that, with `DUCKO_UI_HOST=1` in its environment. Without it, every script stops with an error before touching any app. On the Mac the scripts still drive only the `DuckoUITest` copy, so an installed Ducko keeps running. The copy does take the foreground, though. A Mac run needs:

- Peekaboo CLI installed (`/opt/homebrew/bin/peekaboo`), for `ducko-reveal.sh`, `ducko-save-to-downloads.sh`, `ducko-open-picture.sh`, and the transfer button scripts (`ducko-stop-transfer.sh`, `ducko-retry-transfer.sh`, and `ducko-remove-transfer.sh`)
- Accessibility permissions granted for Terminal/Claude
- An unlocked GUI session. Check with `ioreg -n Root -d1 -a | grep -A1 CGSSessionScreenIsLocked`, run unsandboxed: `<true/>` means locked and no output means unlocked (a sandboxed `ioreg` also prints nothing). While locked, window captures fail and the scripts report windows as not found, so ask the user to unlock rather than polling.

## Scripts

All scripts are in `scripts/` relative to this skill. Run from the repo root or use absolute paths.

Scripts target SwiftUI accessibility identifiers, not positional selectors.

### Accessibility Identifiers

A row whose window is "Menu bar" names a menu-bar item. Find such an item by its menu and title: menu-bar commands do not expose their identifiers to accessibility.

| Identifier | Element | Window |
|---|---|---|
| `contact-list` | Contact list view. Its accessibility value reads "connected" while any account is connected, "connecting" while none is and one is connecting, and "offline" otherwise. Gate on it rather than on a contact row, which renders from the cached roster before the account connects | Contacts |
| `contact-list-pinned-header` | Header of the Pinned section, above every group. It shows only while a contact or listed room is pinned, and collapses and expands its section like a group header, remembering that state across relaunches | Contacts |
| `contact-list-group-header-{name}` | Header of a group's section, named verbatim. The Ungrouped section's header is `contact-list-group-header-Ungrouped`. Pressing it collapses or expands the section, and its accessibility value reads "Expanded" or "Collapsed", as `contact-list-pinned-header`'s does. A contact row dropped on it, or on a row under it, changes the contact's groups (see Contact Row below) | Contacts |
| `contact-row-{jid}` | Individual contact row (account-qualified as `contact-row-{jid}\|{account-jid}` when the JID is on more than one account). Its leading slot shows an unread count (capped at 9+), else a typing bubble while the contact types, else the presence dot. A muted chat shows no count. After the name, a no-entry sign marks a blocked contact and a slashed bell a muted chat. Its accessibility value reads "Blocked", "Muted", then "N unread message(s)" or "Typing", joined by ", ", and is empty otherwise. A muted chat's value leaves out the unread part. Its label, in the description attribute (the title is unsupported), contains its name and caption, so read it title-then-description, as `AppAccessor.label(identifier:)` does, not from the value. With Hide Offline Contacts on, an offline contact with unread messages keeps its row, unless the chat is muted. A pinned contact shows once, in the Pinned section, and keeps its row while offline, even with Hide Offline Contacts on. The identifier is account-qualified but not section-qualified: a contact in several groups has one row per group, all with the same identifier, and an AX lookup by it resolves the first. To act on one group's row, take the contact's first row after that group's `contact-list-group-header-{name}` and before the next header, as `AppAccessor.rightClickContactRow(jid:inGroup:)` and `ducko-move-to-group.sh --from` do. | Contacts |
| `status-picker` | Presence status pull-down in the "me" header, listing status rows with colored dots, saved statuses, and Custom…. With 2+ enabled accounts, the status and saved-status rows sit under an "All Accounts" heading, followed by one submenu per account under "Each Account". SwiftUI exposes no identifiers on those submenus or their rows, so address both by title (the account's display name, else its JID). Its value is the header account's message, or its status when no message is set, followed by counts of the accounts showing another status (e.g. `Available · 1 Offline`) | Contacts |
| `custom-status-window` | Content of the Custom Status window (status pull-down or Status menu "Custom…" / "Custom Away…") | Custom Status |
| `custom-status-picker` | Status pop-up of the available statuses | Custom Status |
| `custom-status-message-field` | Message field, which has the keyboard when the window opens | Custom Status |
| `custom-status-set-button` | Set button (Return): applies the status to every enabled account and closes the window | Custom Status |
| `identity-switcher` | Identity (account) switcher menu on the "me" header name, shown with 2+ enabled accounts | Contacts |
| `my-avatar` | Self avatar in the "me" header | Contacts |
| `status-preferences` | Content of the Status pane: `sharesIdleToggle`, then the saved-status management list in Preferences ▸ Status | Preferences |
| `saved-status-message-field` | Message field in the Preferences ▸ Status add sheet | Preferences |
| `contact-search-field` | Roster search field, revealed by ⌘F | Contacts |
| `message-field` | Message input text view. Return sends, Shift+Return or Option+Return breaks the line, and Tab moves the keyboard on. Up Arrow in it while empty starts editing the newest message, inside its bubble, when that is the user's own and its message menu offers Edit. Esc in it closes an open reply and keeps the draft. While a popover is open in the chat window, such as the reaction picker, Esc closes that first, whichever field has the keyboard. Cmd+V, Edit ▸ Paste and its right-click Paste queue a copied file, or a copied image with no text, as an attachment; text pastes as plain text. A file or a picture dropped on it, also one dragged from a browser, is queued too, while dropped text and plain links are inserted at the drop point | Chat |
| `message-edit-field` | Text view in the bubble of the sent message being edited, which takes the keyboard when the edit starts. Return saves the edit, Shift+Return or Option+Return breaks the line, and Esc closes it unchanged. The composer's draft and reply stay as they were. The other messages dim while it shows | Chat |
| `message-edit-save` | Save button (✓) under the edited bubble, disabled while the text is blank, a correction of this message is under way or you are not in the room | Chat |
| `message-edit-cancel` | Cancel button (✕) under the edited bubble | Chat |
| `message-edit-error` | One-line reason under the edited bubble, beside its buttons, after a save failed. The edit stays open with its text | Chat |
| `send-button` | Send message button | Chat |
| `new-chat-jid-field` | Address field in the New Chat sheet, which has the keyboard when the sheet opens | Chat |
| `new-chat-account-picker` | Account picker in New Chat sheet (shown only when more than one account is enabled) | Chat |
| `new-chat-error` | Error in the New Chat sheet, such as an invalid JID | Chat |
| `start-chat-button` | Start Chat button in sheet | Chat |
| `add-contact-window` | Content of the Add Contact window | Add Contact |
| `add-contact-jid-field` | Address field, which has the keyboard when the window opens | Add Contact |
| `add-contact-account-picker` | Account picker (shown only when more than one account is enabled) | Add Contact |
| `add-contact-name-field` | Optional Name field, the name stored in the server's roster | Add Contact |
| `add-contact-group-picker` | Group pop-up: None, the account's groups, then New Group…. The group an `xmpp:` link names is preselected, and listed also when the account has no such group | Add Contact |
| `add-contact-new-group-field` | Group Name field, shown while the Group pop-up is on New Group… | Add Contact |
| `add-contact-error` | Rejected contact-change or invalid-JID error, kept in the window. An unconfirmed change closes the window and shows `roster-notice` on Contacts instead, opening Contacts when it was closed. An error that arrives after the window closed goes to `roster-notice` too, and opens Contacts | Add Contact |
| `add-contact-button` | Add Contact button (Return). It shows a spinner while the request runs, and stays an `AXButton` labeled Add Contact then, disabled, with the value "In progress" | Add Contact |
| `new-group-window-{move\|add}-{jid}` | Content of the New Group window that a contact row's Move to Group or Add to Group ▸ New Group… opens, account-qualified as `new-group-window-{move\|add}-{jid}\|{account-jid}`. Two Move windows for one contact, opened from different groups, share it, so scope a lookup to one window and refuse when several match | New Group |
| `new-group-field` | Group Name field, which has the keyboard when the window opens | New Group |
| `new-group-button` | Move or Add button (Return), disabled while the name is blank. It shows a spinner while the change runs, like `add-contact-button` | New Group |
| `new-group-error` | Error kept in the window: a name that is already one of the contact's groups, or a refused or failed change. A change that only partly completes closes the window and shows `roster-notice` on Contacts. One that fails after the window closed shows there too | New Group |
| `jid-field` | Address field of the Login tab, the first row of its form. Editing it clears the last sign-in error | Account Setup |
| `password-field` | Password field of the Login tab, the row under Address | Account Setup |
| `connect-button` | Connect button (Return) at the bottom right of the Login tab. While it signs in it keeps its title, and reads as a disabled button with the value "In progress", not as an `AXBusyIndicator`. Register and Import do the same | Account Setup |
| `reply-compose-bar` | Reply compose bar above input. It shows the message as it stands now, and closes once that message is retracted. Its cancel button has no identifier, and System Events finds no button inside the bar. It is labeled "Close", and `vm ax press DuckoUITest Close` presses the first "Close" in any DuckoUITest window, which can be the Contacts search field's clear button. Use it while that one doesn't show, then confirm that `reply-compose-bar` is gone | Chat |
| `message-search-bar` | Cmd+F find bar above the messages. With matches it shows Previous Match and Next Match buttons and a match count. The count reads `2/7`, the current match's number and the total, or the total alone while no match is current. The chat window's search starts at the newest match and its next match is the next older one, so there the upward button is Next Match. Escape closes it, once no popover is open in its window | Chat, Chat History |
| `message-search-field` | Search field of the find bar. It takes the keyboard when Cmd+F opens the bar. Return goes to the next match and Shift+Return to the previous one. The chat window does not search while the text is typed, so after a change either key runs the search instead of stepping | Chat, Chat History |
| `message-search-count` | Match count of the find bar, shown only while there are matches | Chat, Chat History |
| `message-search-progress` | Spinner of the find bar while a search runs. Chat History adds matches one day at a time while it shows, so read the count once it is gone | Chat, Chat History |
| `edit-menu-find-next` | Edit ▸ Find Next (⌘G): what Return does in the focused chat or Chat History window's find bar. Enabled only while that bar has matches or, in the chat window, holds text not yet searched, which Find Next then searches | Menu bar |
| `edit-menu-find-previous` | Edit ▸ Find Previous (⇧⌘G): what Shift+Return does in the find bar, enabled like Find Next | Menu bar |
| `edit-menu-search-all-conversations` | Edit ▸ Search All Conversations (⌥⌘F): puts the cursor in the Chat History window's toolbar search field. Enabled only while that window is focused | Menu bar |
| `sort-mode-menu` | "Sort Contacts" picker, in the View menu bar, shown from any window | Menu bar |
| `hide-offline-menu` | "Hide Offline Contacts" toggle (⌘⇧H), in the View menu bar, shown from any window | Menu bar |
| `status-menu-{status}` | Status menu row (`available` ⌘⇧Y, `away`, `xa`, `dnd`, `offline`), applied to every enabled account. It carries a checkmark when every enabled account shows that status and a dash when only some do. With 2+ enabled accounts, the rows sit under "All Accounts", followed by the per-account submenus under "Each Account" (addressed by title) | Menu bar |
| `status-menu-toggle` | Status menu ⌘Y item: "Custom Away…" when the header account is Available (opens the Custom Status window), "Available" for every enabled account otherwise | Menu bar |
| `status-menu-custom` | Status menu "Custom…" item, opening the Custom Status window | Menu bar |
| `contacts-window-menu` | Window ▸ Hide Contact List / Show Contact List (⌘/): closes the Contacts window when focused, otherwise opens and raises it | Menu bar |
| `next-tab-menu` | Window ▸ Select Next Tab (⌃⇥), wrapping. ⌘⇧] does the same inside the chat window | Menu bar |
| `previous-tab-menu` | Window ▸ Select Previous Tab (⌃⇧⇥), wrapping. ⌘⇧[ does the same inside the chat window | Menu bar |
| `move-tab-left-menu` | Window ▸ Move Tab Left (no shortcut): moves the selected tab one place left. Dimmed while the chat window is not focused, while its New Chat sheet or file picker is open, and for the first tab | Menu bar |
| `move-tab-right-menu` | Window ▸ Move Tab Right: the same to the right, dimmed for the last tab | Menu bar |
| `close-all-chats-menu` | File ▸ Close All Chats (⌥⌘W): closes every tab and the chat window | Menu bar |
| `contact-menu-get-info` | Contact ▸ Get Info (⌘⇧I) for the selected Contacts row or the active chat (1:1 contacts only) | Menu bar |
| `contact-menu-call` | Contact ▸ Call: calls the selected Contacts row or the active chat. Dimmed while the contact can't be called, or while another call rings or runs | Menu bar |
| `contact-menu-history` | Contact ▸ History (⌘L) for the selected Contacts row or the active chat | Menu bar |
| `contact-menu-send-file` | Contact ▸ Send File… (⌘⇧F): opens the chat's file picker (from Contacts, opens the chat first) | Menu bar |
| `contact-menu-remove` | Contact ▸ Remove Contact… (⌘⌫) for the selected contact, with confirmation | Menu bar |
| `room-row-{jid}` | Room row in the Rooms section, or in the Pinned section while pinned. Its leading slot shows the unread count (capped at 9+), else a green dot when joined or a gray ring when not. While the account is connected and you are not in the room, its caption names the state in place of the subject: "Joining…", "Not joined", "Removed", "Banned" or "Removed from the members" (each followed by " by {nick}" and ": {reason}" when the room named them), "Destroyed" (followed by ": {reason}" when the owner gave one), or "Refused: {reason}". After the title, a slashed bell marks a muted room, which shows no unread count. Its accessibility value reads that state, then "Muted", then "N unread message(s)", and is empty otherwise. A compact row has no caption, so its state shows only in this value. Its label contains its name, the account when another account lists the room too, and, when shown, its caption, read the same way as a contact row's. A room that several accounts list has one row per account, all with this identifier, so tell them apart by the account in the label. While the account is offline, the caption shows the subject or participant count and no state. | Contacts |
| `room-invite-banner` | Pending room invitation banner | Contacts |
| `room-invite-accept` | Accept button of an invitation in that banner | Contacts |
| `join-room-window` | Content of the Join Room window | Join Room |
| `room-jid-field` | Address field of the Join Room form, filled by picking a row of `room-directory-list`. Disabled in the Rejoin… or Join… sheet, which fixes the room | Join Room, Chat (Rejoin… or Join… sheet) |
| `room-join-account-picker` | Account picker of the Join Room form (shown only when more than one account is enabled, and disabled in the Rejoin… or Join… sheet). Switching accounts reloads the room list and refills a nickname the form filled in | Join Room, Chat (Rejoin… or Join… sheet) |
| `room-nickname-field` | Nickname field of the Join Room form, which has the keyboard when the Rejoin… or Join… sheet, or a window filled in by an `xmpp:` link, opens | Join Room, Chat (Rejoin… or Join… sheet) |
| `room-password-field` | Password field of the Join Room form, for a room that has one | Join Room, Chat (Rejoin… or Join… sheet) |
| `join-room-button` | Join button (Return) of the Join Room form. It shows a spinner while the join runs, and stays an `AXButton` labeled Join then, disabled, with the value "In progress" | Join Room, Chat (Rejoin… or Join… sheet) |
| `join-room-error` | Error of a join that failed, kept in the window or sheet. An error that arrives after the Join Room window closed goes to `roster-notice` instead, and opens Contacts. One that arrives after the Rejoin… sheet closed shows in the chat's send-error banner, which has no identifier. A late refusal from the room shows in `room-membership-banner` instead. For a replacement room (`room-join-replacement-button`), any error or refusal that arrives after the sheet closed goes to `roster-notice` and opens Contacts | Join Room, Chat (Rejoin… or Join… sheet) |
| `join-room-account-unavailable` | "This account is no longer enabled." in the Rejoin… or Join… sheet of a room whose account was turned off | Chat (Rejoin… or Join… sheet) |
| `invite-window-{room-jid}\|{account-jid}` | Content of a room's Invite window, always account-qualified | Invite |
| `invite-user-jid-field` | Address field, which has the keyboard when the window opens | Invite |
| `invite-user-reason-field` | Optional Message field, sent as the invitation's reason | Invite |
| `invite-user-button` | Invite button (Return). It shows a spinner while the invite is sent, and stays an `AXButton` labeled Invite then, disabled, with the value "In progress" | Invite |
| `invite-user-error` | Error kept in the window, such as an invalid JID or a lost connection. An error that arrives after the window closed goes to `roster-notice` instead, and opens Contacts. The window closes once the invitation is sent, so one that comes back always shows there, as `<account>: <invitee> could not be invited to <room>: <reason>`. Prosody sends one back for an unknown address | Invite |
| `room-subject-view` | Room topic banner | Chat |
| `room-topic-text` | Topic text of the banner, "No topic set" when the room has none | Chat |
| `room-topic-edit-button` | Pencil button that switches the banner to editing. Absent while the user can't change the topic: offline, not in the room, as a visitor, or as a participant of a room that lets only moderators change it. The app asks the room for that setting at each join, so a later change of it shows only after the next join | Chat |
| `room-topic-field` | Topic field while editing. A value set through accessibility does not reach Save, so click it and type | Chat |
| `room-topic-save-button` | Save button while editing. The app trims the topic before sending it, and closes the field once the room accepts it, or gives no answer within 5 seconds. Save is disabled until then, and while the user can't change the topic, such as while offline. A topic that the room refuses, or that could not be sent, stays in the field, and the chat's send-error banner shows the reason. The field keeps its text while another tab is selected | Chat |
| `room-topic-cancel-button` | Cancel button while editing, which drops the typed topic | Chat |
| `participant-sidebar` | Participant sidebar list | Chat |
| `participant-row-{nickname}` | Participant row in the participant sidebar. Its nickname text is a separate element inside it. Right-clicking the row opens the participant's context menu. A Kick, Ban, Grant Voice or Revoke Voice that fails shows the reason in the chat's send-error banner, which has no identifier. | Chat (sidebar) |
| `toggle-participant-sidebar` | Sidebar toggle button (person.2 icon) | Chat |
| `send-pm-menu-item` | "Send Private Message" context menu item on a MUC participant | Chat (sidebar) |
| `attachment-button` | Paperclip file picker button | Chat |
| `pending-attachments` | Pending attachment bar above input | Chat |
| `attachment-send-method` | Pop-up at the end of the pending attachment bar of a 1:1 chat, choosing Upload or Send Directly. Send Directly is greyed out unless the contact is online with a device that takes direct transfers. | Chat |
| `attachment-encryption-note` | "Not end-to-end encrypted" at the end of the pending attachment bar, beneath the pop-up where there is one, while files are queued in a chat with encryption on. Its accessibility label reads "Files are not end-to-end encrypted". | Chat |
| `direct-transfer-status` | Status in the one-line slot inside a file's bubble, below the file: waiting to upload, uploading, waiting for the contact to accept, sending, receiving, or the reason it failed. A reason too long for the line reads in full in its tooltip and accessibility label. The slot keeps one height in every state. Once the transfer has settled, and for a file without one, the slot shows the message's time and marks instead, and this element is gone. In a run of files drawn as one bubble, the last file that has not failed shows the time for all, once it has settled. On an image's tile in a grid, the same status and buttons sit stacked on a dark shade over the tile while the transfer is under way or failed | Chat |
| `stop-direct-transfer-button` | Stop button in a file's slot, labelled "Stop uploading", "Stop sending" or "Stop receiving". It shows while an upload waits or runs until its message starts sending, and while a direct transfer waits for acceptance, sends or receives. A stopped upload's bubble reads "You stopped the upload"; a stopped direct send reads "You canceled the transfer", and a file being received gives way to a `timeline-note` saying it did not arrive. Absent in the History window, and on the `receiving-file-row` of a file a contact sent as a link, whose download has nothing to stop | Chat |
| `retry-transfer-button` | Retry in the slot of a failed upload or a failed direct send. It uploads or sends the same file again in the same bubble. It is an underlined word, or on an image's tile in a grid a symbol with a tooltip, and is labelled "Retry" either way. Absent in the History window | Chat |
| `remove-transfer-button` | Remove in the slot of a failed upload. It takes the upload's bubble out of the chat. It is drawn as `retry-transfer-button` is, and labelled "Remove". Absent in the History window | Chat |
| `sending-file-row` | Bubble at the end of the message list for a file being uploaded, with its progress in its slot. Every queued file gets its bubble as soon as the files are sent, in the order they were queued, and they upload one after another. The stored message takes its place once the upload finishes. A failed upload's bubble stays until it is retried or removed, and is gone after a relaunch | Chat |
| `receiving-file-row` | Row at the end of the message list for a file the chat's contact is sending right now, shown like one of their messages with "Receiving…" in its slot. The saved file's message replaces it, or a `timeline-note` saying the file did not arrive | Chat |
| `file-drop-overlay` | "Drop files to send", shown over the chat while a file, a file another app promises, or a picture is dragged over it. Absent while the drag is over the message field, and for a drag of text or a link, which only the message field takes | Chat |
| `attachment-view` | Attachment in message bubble. A file name too wide for it is cut in the middle, keeping the extension, while its accessibility label and tooltip hold the full name. A file card narrower than 180 points leaves out its file symbol | Chat |
| `attachment-preview-button` | File attachment card that opens the system Quick Look panel. It shows for a file on this Mac: one received or sent directly, or the user's own upload while the file is still where it was sent from. The card of any other file has `attachment-open-button`, or `encrypted-file-open-button` for an encrypted one | Chat, Chat History |
| `attachment-reveal-button` | Button labeled "Reveal in Finder", shown on hover on an attachment whose file is on this Mac. For a file card that is as for `attachment-preview-button`. A picture the user uploaded counts only while its file is unchanged. A picture outside a grid that is drawn less than 60 points wide or high has no such button. The message's right-click menu offers Reveal in Finder at any size | Chat, Chat History |
| `attachment-open-button` | Button on a file attachment shared as a web link, labeled "Open", which opens the link in the browser. The user's own upload shows it only once its file is gone | Chat, Chat History |
| `encrypted-file-open-button` | Open button on the card of a file other than an image, or of an SVG, shared in an encrypted message as an `aesgcm://` link. It decrypts the file, saves it to Downloads and opens it in Quick Look. The card's caption reads "Encrypted file", or "Opening…" while it works. After a failure it says why, such as "Could not decrypt the file", and nothing is saved. The same link sent in the clear shows the card without the button. Press it with `ducko-open-encrypted-file.sh` | Chat, Chat History |
| `attachment-load-image` | Picture shared as a link that waits for the reader's click, showing the file name, with the value "Not loaded". Absent where the picture loads on sight: your own messages, and a roster contact's messages in a 1:1 chat. A click loads the picture without opening it, and the element becomes an `attachment-picture`. Click it with `ducko-transfer-button.sh attachment-load-image "Loaded" [TEXT]` | Chat, Chat History |
| `attachment-picture` | Any other picture in a message, a button labeled with its file name. An SVG shows as a file card instead. The value is empty once the picture shows. Until then it reads "Loading", "Couldn't be loaded", or "Too large to show". A picture whose link can't be fetched, such as an `aesgcm://` one sent in the clear, is no button and has an empty value too. A click opens the picture in Quick Look, or loads one that failed again. While a picture loads, a click does nothing, unless it was sent or received directly. The user's own upload shows and opens the original file while that is unchanged. From a picture of a photo grid, the arrow keys in Quick Look go through the grid's loaded pictures and wrap around at the ends. Click one with `ducko-open-picture.sh` | Chat, Chat History |
| `link-preview` | Link preview at the top of a message's bubble, reaching its edges: a button labelled "{title}, {host}", or "{host}" for a page without a title, that opens the link. Once the preview has a title, the bubble's text leaves out the link when it is the whole message. It also leaves out one that has the text's first or last line to itself, if it is written out with `http://` or `https://`. The link stays in a message a search found, a `/me` line, and a body with a code block or a quote. A message with nothing else shows its time beside the host. The message menu's Copy always gives the full text | Chat |
| `code-block` | Text of a code block in a message bubble: code that fills whole lines, drawn in its own box. Its "Copy Code" accessibility action copies the code without hovering. | Chat |
| `code-block-copy-button` | Copy button of a code block, present only while the pointer is over the block | Chat |
| `room-settings-menu-item` | "Room Settings…" context menu item | Contacts |
| `room-leave-menu-item` | "Leave Room" context menu item, offered while you are in the room | Contacts |
| `room-join-menu-item` | "Join" context menu item, offered in place of Leave Room while you are not in the room, unless it was destroyed | Contacts |
| `room-remove-menu-item` | "Remove from List…" context menu item. Opens a dialog with Keep History, Delete History and Cancel | Contacts |
| `room-settings-window-{room-jid}\|{account-jid}` | Content of a room's Room Settings window, always account-qualified | Room Settings |
| `room-settings-content` | Content of the selected tab, present once the room's configuration and member lists have loaded, also when either failed. Wait on this rather than the window, which opens while the requests are in flight | Room Settings |
| `room-settings-save` | Save (Return), disabled while a required field is empty, including one under More Options. SwiftUI may drop the identifier on this default button, so fall back to its title, which System Events reads below macOS 27, then to Return in the window, as `ducko-room-config-save.sh` does | Room Settings |
| `room-settings-cancel` | Cancel (Escape) | Room Settings |
| `room-settings-destroy` | Destroy Room… on the left of the bottom row. Its dialog, "Destroy Room?", offers "Destroy Room Only", which takes the room off the list and leaves its messages in History, "Destroy Room and Delete Chat History", and Cancel. None of them has an identifier, so find them by label inside the dialog, as `ducko-destroy-room.sh` does. The window closes once the room is destroyed. A refusal shows in `room-settings-error` and keeps the window open. A bookmark or history that could not be updated afterwards shows in `roster-notice`, with Contacts opened, as `<account>: <room>: The room was destroyed. <what failed>`. When both failed, the second stands on a line of its own | Room Settings |
| `room-settings-error` | Failure of the last Save or Destroy, above the bottom row, with the window left open. A role change that went through before the failure shows as the row's new role, and Save then sends only the rest. Also the configuration's load error, in place of the General and Access content | Room Settings |
| `room-settings-more-options` | Header of the More Options section on Access, an `AXHeading` whose press opens and closes it. Its value reads "Expanded" or "Collapsed", and it is collapsed at first. It holds every option the server sends that has no row of its own, under the server's label | Room Settings |
| `room-settings-who-can-join` | Who can join pop-up on Access: Anyone or Members only | Room Settings |
| `room-settings-password` | Password secure field on Access. Its placeholder reads Unchanged while the room has a password the server did not send back, and None otherwise. A password left untouched is not sent. Typing a password turns the room's password requirement on, and clearing the field turns it off | Room Settings |
| `room-settings-remove-password` | Remove Password beside the Password field, shown while the room has a password the server did not send back and the form does not require one. Pressing it makes the placeholder read None and hides the button at once. Save sends the removal, and Cancel discards it | Room Settings |
| `room-settings-history` | The "New arrivals see" row on Access: a pop-up of the server's choices, or a number field with "messages" after it. It edits `muc#maxhistoryfetch`, else Prosody's `muc#roomconfig_defaulthistorymessages`. When the server sends both, `muc#roomconfig_defaulthistorymessages` is in More Options | Room Settings |
| `room-settings-language` | Language pop-up on General, listing None, the room's current tag when the list lacks it, and language names | Room Settings |
| `affiliation-row-{jid}` | Row of one person with a role on Members, by bare JID, showing their name and address. A removed person is struck through until Save, and an added address is appended | Room Settings |
| `affiliation-role-{jid}` | Role pop-up of that row: Owner, Admin, Member, Banned, Remove. A pick waits for Save, and Cancel discards it | Room Settings |
| `affiliation-jid-field` | Address field on Members. Add lists the address as Member | Room Settings |
| `affiliation-add-button` | Add beside it, disabled while the field is empty. An address already listed only selects its row | Room Settings |
| `affiliation-error` | An invalid typed address under the Address field, or the member lists' load error in place of the list | Room Settings |
| `change-nickname-menu-item` | "Change Nickname…" on self in sidebar | Chat (sidebar) |
| `change-nickname-field` | Nickname field of the Change Nickname sheet, a sheet of the chat window. It has the keyboard when the sheet opens | Chat (Change Nickname sheet) |
| `change-nickname-button` | Change button (Return). It shows a spinner while the sheet waits for the room's answer, for up to 5 seconds. The sheet closes once the room confirms the rename, or when the wait ends without an answer, so a closed sheet does not prove the rename | Chat (Change Nickname sheet) |
| `change-nickname-error` | Error kept in the sheet: an invalid nickname, a lost connection, or the room's refusal, such as a nickname another occupant holds. An error that arrives after the sheet closed shows in the chat's send-error banner, which has no identifier | Chat (Change Nickname sheet) |
| `profile-window\|{account-jid}` | Content of the account's My Profile window, always account-qualified | My Profile |
| `profile-account-label` | Account the window edits, shown only when more than one account is enabled | My Profile |
| `profile-fullname-field` | Full Name text field. It and the other fields stay disabled until the profile has loaded | My Profile |
| `profile-nickname-field` | Nickname text field | My Profile |
| `profile-email-field-{index}` | Email text field (0-indexed). The first sits in the main card, the others under More Details | My Profile |
| `profile-phone-field-{index}` | Phone text field (0-indexed). The first sits in the main card, the others under More Details | My Profile |
| `profile-more-details` | More Details disclosure group, closed whenever the window opens. It holds the rest of the vCard, every email and phone with its type, Add Email and Add Phone, and the addresses. Its fields are in the tree only while it is expanded. Its first child is an `AXDisclosureTriangle` described "More Details", with the value `0` or `1`. AXPress on the triangle, or a click anywhere in its row, opens and closes the group, and `ducko-profile-details.swift` presses it for `ducko-edit-profile.sh`. System Events reads no title or description on the group's Add Email, Add Phone, Add Address and Remove buttons. Swift AX finds them by description | My Profile |
| `profile-given-name-field` | Given Name text field, under More Details | My Profile |
| `profile-family-name-field` | Family Name text field, under More Details | My Profile |
| `profile-org-field` | Organization text field, under More Details | My Profile |
| `profile-title-field` | Title text field, under More Details | My Profile |
| `profile-avatar-preview` | Avatar preview image/initials | My Profile |
| `profile-change-photo-button` | Change Photo… button. It publishes the photo at once, and is disabled until the profile has loaded and while a publication runs | My Profile |
| `profile-remove-photo-button` | Remove button (red), shown only while the profile has a photo. It publishes the removal at once | My Profile |
| `profile-save-button` | Save button (Return). Disabled until the profile has loaded and while a publication runs. It publishes the profile, leaving out blank emails and phones, then closes the window | My Profile |
| `profile-cancel-button` | Cancel button (Escape). Closes the window without publishing | My Profile |
| `profile-retry-button` | Try Again at the bottom left, under `profile-error`, shown after the profile could not be loaded, such as while the account is offline. It loads it again | My Profile |
| `profile-error` | Error over the bottom row: why the profile could not be loaded, or why a save was refused | My Profile |
| `bookmarks-window` | Content of the Bookmarks window. Its list has the keyboard when it opens, with its first row selected while it has the keyboard, or `bookmarks-empty-add-button` when it shows "No Bookmarks". While the list shows, an offline account has an "Offline" row under its name. Under "No Bookmarks", the text names the offline accounts instead | Bookmarks |
| `bookmarks-offline` | "You're Offline", shown in place of the list while no enabled account is connected and none keeps a bookmark in view | Bookmarks |
| `bookmarks-empty-add-button` | Add Bookmark button under "No Bookmarks", shown while there are none and `bookmarks-offline` does not take its place. Unlike the toolbar button, it can take the keyboard | Bookmarks |
| `bookmark-row-{jid}` | Individual bookmark row (account-qualified as `bookmark-row-{jid}\|{account-jid}` when the room is bookmarked on more than one account). With more than one account enabled, rows are grouped under a section per account | Bookmarks |
| `add-bookmark-button` | Add Bookmark toolbar button | Bookmarks |
| `bookmark-jid-field` | Address field in Add Bookmark sheet, which has the keyboard when the sheet opens | Bookmarks |
| `bookmark-account-picker` | Account picker in Add Bookmark sheet (shown only when more than one account is enabled) | Bookmarks |
| `bookmark-nickname-field` | Nickname field in Add Bookmark sheet | Bookmarks |
| `bookmark-autojoin-toggle` | Auto-join toggle in Add Bookmark sheet | Bookmarks |
| `add-bookmark-confirm-button` | Add button in Add Bookmark sheet | Bookmarks |
| `add-bookmark-error` | Error in the Add Bookmark sheet | Bookmarks |
| `remove-bookmark-button` | Remove bookmark button (per row) | Bookmarks |
| `remove-bookmark-error` | The room and the reason under the list after a removal failed, such as when the connection was lost or the server did not answer. It clears when the next removal starts, when the bookmark is gone after all, when the account is back online, or when the window closes | Bookmarks |
| `preferences-window` | Preferences TabView container | Preferences |
| `showInMenuBarToggle` | Show Ducko in menu bar toggle | Preferences (General) |
| `default-xmpp-app-picker` | Default XMPP app, a pop-up of the apps that can open `xmpp:` links, showing the one macOS opens them with. Choosing one changes that at once. The row shows only while an app other than Ducko can open the links too, and reads the apps again when Settings becomes active. A build whose `Info.plist` doesn't declare the scheme, such as any debug bundle but the VM's `DuckoUITest` copy, never shows it. `ducko-link-handler.sh` | Preferences (General) |
| `automaticallyCheckForUpdatesToggle` | Automatically check for updates toggle. Disabled when Ducko runs without an app bundle. Sparkle saves the choice under the bundle ID, not the profile, so it outlasts `DUCKO_PROFILE`; undo it with `vm sh 'defaults delete im.ducko.uitest SUEnableAutomaticChecks'` | Preferences (General) |
| `automaticallyDownloadUpdatesToggle` | Automatically download and install updates toggle. Disabled while automatic checks are off | Preferences (General) |
| `chatStatesToggle` | Chat states (typing indicators) toggle | Preferences (Chat) |
| `displayedMarkersToggle` | Displayed markers (read receipts) toggle | Preferences (Chat) |
| `sharesIdleToggle` | Let contacts see when I’m idle toggle: automatic Away, the idle time sent with it (XEP-0319), and the sleeping duck. On by default. Turning it off while idle wakes the duck, and ends automatic Away, at once | Preferences (Status) |
| `contacts-compact-toggle` | Compact rows toggle (contact-list rows without avatars and captions) | Preferences (Appearance) |
| `requireTLSToggle` | Require encryption toggle under the account detail's Advanced. It saves when clicked | Account Detail |
| `allowPlainToggle` | Allow sending the password toggle under Advanced, shown only for an account that signs in with a password. It saves when clicked, and a verified SCRAM sign-in turns it off | Account Detail |
| `sso-switch-button` | Switch to Browser Sign-In… in the Sign-in row under Advanced of a password account. Its confirmation's Switch to Browser Sign-In button starts the browser sign-in, which deletes the stored password once the account has connected with its grant. `ducko-browser-sign-in.sh switch` | Account Detail |
| `tlsVersion` | TLS Version label | Connection Info |
| `cipherSuite` | Cipher Suite label | Connection Info |
| `certSubject` | Certificate Subject label | Connection Info |
| `certIssuer` | Certificate Issuer label | Connection Info |
| `certExpiry` | Certificate Expiry label | Connection Info |
| `connection-info-view` | TLS details sheet container | Connection Info |
| `connection-info-done-button` | Done button; Return or Escape also dismisses | Connection Info |
| `certFingerprint` | Certificate SHA-256 fingerprint | Connection Info |
| `server-info-view` | Server contact-info sheet container; Done, Return or Escape dismisses | Server Info |
| `server-info-content` | Settled (non-loading) content; wait on this rather than the sheet container, which mounts while the server request is still in flight | Server Info |
| `message-list` | Message list container: a group holding a scroll area with a table, whose rows hold the message bubbles. Every loaded message has its bubble in the tree, on screen or not. A list that holds more than fits has a scroll bar, whose value runs from 0 (oldest loaded) to 1 (newest). One without a scroll bar shows everything it holds. | Chat |
| `new-messages-line` | Line reading "New messages" above the chat's first unread message. It appears when the chat comes into view. It also appears when messages go unread while the chat's tab is selected in an open window, such as one behind another window or scrolled up. When that message also starts a day, the date and a dot come before the text, such as "Dec 23, 2026 · New messages". It goes when you send something or place a call, here or on another device. It also goes when you react to a message below it, switch tabs, close the tab or the chat window, or read the messages on another device. After a reaction, messages that arrive while earlier ones are still unread get no line until the earlier ones are read or the chat is left. It also goes when every message still unread is retracted while the chat is out of view. Messages missed while offline show together with the line, once the chat's archive was read after connecting. When the new messages don't all fit, the chat opens at the line and stays unread until its newest message is reached | Chat |
| `jump-to-newest` | Round button at the bottom center of the message list, labelled "Jump to Newest Message", present only while the list is scrolled away from the newest message. | Chat |
| `message-bubble-{id}` | Individual message bubble (id is ChatMessage.id). Consecutive file-only messages from one sender, each sent within two minutes of the one before, are drawn as one bubble. Two or more consecutive images in such a run form a grid of square tiles, two to a line, the first spanning its line when the count is odd. Each tile is still the `message-bubble-{id}` of its own message, with its own context menu. A tile of an upload is a `sending-file-row`. A file other than an image ends the run once it has reactions | Chat |
| `message-hover-react`, `message-hover-reply`, `message-hover-more` | Buttons of the bar at a message: React, Reply and "…", which lists the message's other actions. The bar is in the tree only while the pointer is on the message's row, or while its picker or its menu is open. It doesn't tell whether the macOS emoji panel is open. It stands beside the bubble, or in the top leading corner of an image's tile in a grid. Beside a failed or unconfirmed message, and on a narrow tile, it holds only "…". React is absent where reactions can't be sent, such as in a room that doesn't let its occupants be told apart. Without the pointer, use the bubble's named actions React and Reply, or its right-click menu's React… and Reply | Chat |
| `reaction-pick-{emoji}` | One of the six emoji in the picker React opens, ranked by the user's own use and limited to what the room allows. `AXSelected` is true on one the user has on the message, and absent on the others. A press adds or removes it and closes the picker | Chat |
| `reaction-more-emoji` | More Emoji button of the picker, which opens the macOS emoji panel. Absent where the room allows only the emoji shown | Chat |
| `reaction-encryption-line` | Line under the picker's emoji in an encrypted chat or at an encrypted message. It is absent when the check had ended before the picker opened, without finding that reactions go out in the clear. It reads "Reactions here aren't encrypted" once it is known that they do, also while that is checked again. Until then it reads "Checking encryption…", and it turns empty when the check doesn't find that. A reaction picked before the line says that it isn't encrypted is not sent when it would go out in the clear, and the chat shows that over the composer | Chat |
| `message-reaction-{emoji}` | Chip of one reaction on a message, spelled as it draws in color (`❤️`). In the chat window it is inside the message's `message-bubble-{id}`. Its label, in the description attribute, reads the emoji, the count from two people up, and the names, such as "👍, 2, You and bob". `AXSelected` is true while the user is among them. A press adds or removes the user's own reaction. In an encrypted chat or on an encrypted message, a change that would go out in the clear is held back when the chip's tooltip did not say "Reactions here aren't encrypted" yet. The chat says so over the composer, and a second press, at least a second later, sends it. It is a text, not a button, in Chat History, while the user is not in the room, and for an emoji that the user neither has there nor can add | Chat, Chat History |
| `message-reactions-more` | "+N" after the first five chips, or after the first two on an image in a run of files. A narrow bubble or tile shows fewer, and a narrow tile can show "+1" for its only one. It opens a popover with all of the message's reactions, which stays open until it is closed, the message is edited or retracted, or its row leaves the view. An emoji whose last reaction goes meanwhile stays in it, with "removed" in its label | Chat, Chat History |
| `retracted-message` | Retracted message tombstone | Chat |
| `undecryptable-message` | Stand-in bubble for an encrypted message that could not be decrypted. Its text says why, in the words the `/ducko-cli` skill's Plain output lists | Chat |
| `setup-mode-picker` | Login/Register segmented control, which opens on Login. When Welcome finds Adium data (an XMPP account in Adium's account list, or an account's folder in its Logs folder), it reads Import/Login/Register and opens on Import | Account Setup |
| `import-adium-window` | Content of the Import from Adium window, which holds the same import view as Welcome's Import tab, with the identifiers below | Import from Adium |
| `import-button` | Import button at the bottom right of the import view. Disabled while a ticked account has no password, while nothing is ticked and the chat-history switch is off, and while the other window's import runs ("Another import is running." under the list). After some accounts connected, it stays enabled to finish. While its import runs it keeps its title, and reads as a disabled button with the value "In progress" | Account Setup, Import from Adium |
| `import-done-button` | Done button after import completes. The Import from Adium window closes. Welcome moves on to Contacts when an account exists, and otherwise stays on the completion step | Account Setup, Import from Adium |
| `import-result-title` | Headline of the completion step: "Import Complete", or "No Accounts Connected" when every account it tried failed | Account Setup, Import from Adium |
| `import-result-accounts` | "Accounts connected: N/M" on the completion step, shown only when the import included accounts | Account Setup, Import from Adium |
| `import-account-failure-{jid}` | Failure line of an account that could not connect, on the completion step | Account Setup, Import from Adium |
| `choose-adium-folder-button` | Choose Folder… at the bottom left of the Import from Adium window, disabled while an import runs and on the completion step. Choosing a folder drops everything the previous folder supplied. When nothing is found, the window shows "No Adium data found." above it. Welcome has no Choose Folder… | Import from Adium |
| `account-toggle-{id}` | Switch of each discovered Adium account, titled with its address. An account already in Ducko shows "Added" under it, off and disabled, and one this import connected stays disabled too | Account Setup, Import from Adium |
| `import-history-toggle` | "Chat history (N conversations)" switch under the accounts, shown when discovery found log files. Off, the import adds the accounts and skips the logs, and the completion step says "Chat history skipped" | Account Setup, Import from Adium |
| `account-password-{id}` | Password field of a ticked account whose keychain entry is missing or empty | Account Setup, Import from Adium |
| `account-error-{id}` | Error under an account the server rejected, such as "The password is wrong for {jid}.". The import then returns to the account list and clears the password | Account Setup, Import from Adium |
| `import-allow-plain-{id}` | Allow Sending Password checkbox, shown under an account whose import sign-in was refused because its server offers only PLAIN. Once it is checked, the next Import sends that account's password. No script stages it: the import signs in with TLS required, and the plaintext stub cannot get that far | Account Setup, Import from Adium |
| `plain-refusal-allow` | "Allow Sending Password and Sign In" under the error of the Login form or Preferences ▸ Add Account, after a first sign-in was refused because the server offers only PLAIN. It adds the account again with PLAIN allowed. No script, for the same reason as `import-allow-plain-{id}` | Account Setup, Add Account |
| `sso-sign-in-button` | Sign In with Browser… at the bottom left of the Login tab, and beside Add in Preferences ▸ Add Account. On the Login tab it shows only once a check of the address finds that its server offers browser sign-in. The check runs when the address field loses focus or Return is pressed in it, so a script moves the focus on after typing the address. Editing the address hides it until the edited address is committed and its check finds the offer. It also hides while `sso-sign-in-offer` shows. Add Account shows it whenever the address is valid. It opens the web authentication prompt for the provider's login. `ducko-browser-sign-in.sh login` / `add` | Account Setup, Add Account |
| `sso-sign-in-offer` | Sign In with Browser… under the error of the Login form or Add Account. It shows after a password sign-in failed because the server offers sign-in through a browser but no password mechanism the account may use. Same action as `sso-sign-in-button`. No script: the test server also offers SCRAM, so the offer does not show there | Account Setup, Add Account |
| `sso-client-id-field` | Client ID field. It shows after a browser sign-in needed a client ID from the server's administrator, and then it names the redirect addresses to allow. It also shows as an optional override after a sign-in was cancelled, timed out or denied. No script: the test server allows registration | Account Setup, Add Account, Account Detail |
| `register-server-field` | Server domain field (Register mode) | Account Setup |
| `register-username-field` | Username field (Register mode) | Account Setup |
| `register-password-field` | Password field (Register mode) | Account Setup |
| `register-email-field` | Email field (Register mode) | Account Setup |
| `register-button` | Register button (Register mode). It fetches the server's registration form, and registers right away when the form asks for nothing beyond what was typed | Account Setup |
| `register-server-form` | The server's registration form, in a sheet on the Welcome window. It shows when the server asks for more than username, password and email, or for an email that wasn't typed. It also shows when the server names a web page to register at, or refuses the registration Register sent right away. Its fields come filled in with what was typed, and use the `registration-*` and `data-form-field-*` identifiers below | Account Setup |
| `register-server-form-submit` | Register in the server form's sheet, disabled until each of its legacy fields and required data-form fields has a value and its CAPTCHA is answered | Account Setup |
| `register-server-form-error` | Error in the server form's sheet: the server's refusal, shown over a fresh form that keeps what was typed | Account Setup |
| `register-cancel-button` | Cancel in the server form's sheet. It closes the sheet and the connection and returns to the four Register fields | Account Setup |
| `setup-error` | Error under the Login or Register fields, such as "The password is wrong for {jid}." or "There's no account {jid} on this server.". When the server form's sheet fails for any reason other than the server's refusal, the sheet closes and the error shows here | Account Setup |
| `channel-search-field` | Search field over the room list, which has the keyboard when the window opens. A window filled in by an `xmpp:` link has neither the field nor the list. Typing filters the loaded rooms by name or address. Return searches the room directory (whether Join's Return shortcut wins it while Address is filled is unverified). Editing the query after a search ends it and returns to filtering | Join Room |
| `channel-search-status` | State of the submitted directory search under the list: "Searching…", "N rooms" (or "1 room"), "No rooms found", or the search's error. Absent while the list filters the loaded rooms, so typing a query takes it away until Return starts the next search | Join Room |
| `channel-search-wait` | "The server is limiting channel searches, try again in N s", counting down after the service rate-limited a search, in place of `channel-search-status`. Searching and paging stay off until it goes | Join Room |
| `room-directory-list` | List of the account's rooms, or of the directory search's results. Selecting a row fills `room-jid-field` | Join Room |
| `channel-result-{jid}` | Row of one room in `room-directory-list`, a loaded room or one the directory search found. Rows below the list's fold are not in the accessibility tree | Join Room |
| `new-password-field` | New Password field, which has the keyboard when the sheet opens | Change Password |
| `confirm-password-field` | Confirm password field | Change Password |
| `change-password-error` | Error in the Change Password sheet after the server refused the change | Change Password |
| `change-password-button` | Change Password button, enabled once both fields match | Change Password |
| `message-error-indicator` | Red mark outside a sent message's bubble, on its leading side, for a failure no transfer slot shows (a text the server bounced, or an uploaded file's message it bounced). Its label and tooltip read the reason | Chat |
| `message-unconfirmed-indicator` | Orange mark in the place of `message-error-indicator`, for a sent message whose session ended without the server confirming it. A grid of images has one mark beside it for all its tiles. Its label and tooltip read "This message may not have been sent". It goes once a receipt, a room's echo or the archive shows that the message arrived | Chat, Chat History |
| `encrypted-indicator` | Lock icon on encrypted messages. It and the indicators below sit with the time inside the bubble's bottom trailing corner, beside the last line of text when they fit. Over an image without a bubble, or over the tile of a grid that shows its run's time, they sit on a dark strip in its corner. In a file's bubble, they sit in its slot | Chat |
| `undecryptable-indicator` | Warning lock on an encrypted message that could not be decrypted, shown instead of `encrypted-indicator` | Chat |
| `untrusted-encrypted-indicator` | Orange warning shield on a message sent, edited or retracted from a device that is not trusted, shown instead of `encrypted-indicator`. Its label and tooltip read "Sent or changed from a device you haven't trusted". Once the device is trusted, `encrypted-indicator` takes its place, at once on the newest messages of an open chat and otherwise when a message loads again | Chat, Chat History |
| `sending-indicator` | Dashed circle on a sent message the server has not confirmed yet, labelled "Sending". It and the three below share one place and one size, so a bubble keeps its size as one gives way to the next. While `message-unconfirmed-indicator` shows, that place stays empty and none of the four is in the tree. The same holds when nothing is known, as on a server without stream management, such as the `/demo-screenshots` stub | Chat, Chat History |
| `sent-indicator` | Outlined circle on a message the server has, labelled "Sent". In a room it follows the server's acknowledgement or the room's echo, whichever comes first | Chat, Chat History |
| `delivered-indicator` | Circle with a check on a message that reached the contact, labelled "Delivered" | Chat, Chat History |
| `read-indicator` | Filled circle with a check on a message the contact has read, labelled "Read" | Chat, Chat History |
| `timeline-note` | Note between messages, such as encryption having been switched on by a contact's encrypted message, a contact asking for unencrypted messages or resuming encryption, or what a session reset did with each device, or a file a contact was sending directly that did not arrive. The notes that a contact's message switched encryption on, or came encrypted again, stand above that message. Every other note follows what it reports | Chat, Chat History |
| `encryption-menu` | Encryption menu button in chat header, whose accessibility value reads "On" or "Off". A room's private chat has one only while its encryption is on, offering just Disable Encryption | Chat |
| `device-approval-bar` | Bar above the message field while something waits for decisions about devices. In a one-to-one chat with encryption on, it holds a message or an uploaded file while the contact, or the account, has an undecided device that could receive it. In a room, it holds one only when no other member has a trusted device. An edit, a reaction, or a retraction waits only when nobody who should get it has a trusted device. The bar lists each device with its fingerprint. In a room, the devices stand under their owner's name. In a one-to-one chat, they have a heading only when both the contact and the account have some. The text stays in the field. After the last decision, the app sends or does what waited, and the bar goes. While offline, or after a reconnect while the room isn't joined again yet, that fails as it would without the bar, and the text stays. Leaving the room, or being put out of it, takes the bar away and sends nothing. Once everything is decided and every device of the contact is refused, a one-to-one chat shows `review-devices-button` instead of the rows. A room keeps its rows. "Dismiss notice" drops what waited and keeps the text. With Trust On First Use on, a new device holds nothing back | Chat |
| `trust-device-{jid}-{deviceID}`, `refuse-device-{jid}-{deviceID}` | Trust and Don't Trust in a device's row, in `device-approval-bar` and in the review of `left-out-members-bar`. The button whose decision sends the message reads "Trust and Send" or "Don't Trust, Send". The chosen one shows a checkmark and has `AXSelected` true. The decision can be changed while the row shows. `ducko-device-approval.sh trust\|refuse` | Chat |
| `trust-all-devices-button` | "Trust All" in `device-approval-bar` with two rows or more, "Trust Rest" once one of them is decided, each with " and Send" when that sends the message. `ducko-device-approval.sh trust-all` | Chat |
| `review-devices-button` | "Review…" in `device-approval-bar` of a one-to-one chat once every device of the contact is refused. It opens Device Fingerprints | Chat |
| `device-owner-address-{jid}` | The address under a room member's name, above their devices in `device-approval-bar` and in the review of `left-out-members-bar`, where a member could otherwise pass for someone else by nickname. Absent where the name already is the address | Chat |
| `device-problem-{jid}-{deviceID}` | Orange line under a device's row saying why the last decision could not be stored | Chat |
| `left-out-members-bar` | Notice above the message field of an encrypted room, naming who could not read the last message sent: members with an undecided device or none, and the account's own undecided devices, as in "Carol can't read your messages here." Someone whose undecided devices are all decided is no longer named. "Dismiss notice" hides it until someone else is left out. `device-approval-bar` takes its place while something waits | Chat |
| `review-left-out-devices-button` | "Review Devices…" in `left-out-members-bar`, shown while someone the bar names has an undecided device without a row. A press reads the devices' keys, with the value "Loading" meanwhile, and then lists the devices by member, in rows like those of `device-approval-bar` | Chat |
| `no-usable-keys-{jid}` | "No usable keys" in the review, for someone whose remaining devices publish none, so there is nothing to decide | Chat |
| `left-out-review-problem` | "Devices can't be listed right now." in `left-out-members-bar` after a review that could not read a device list or key | Chat |
| `send-unencrypted-button` | "Send Unencrypted" in the banner above the message field, shown while a contact's request for unencrypted messages blocks the last text send. It switches encryption off and sends the blocked message. Blocked files show the banner without it, and a blocked edit shows its reason in `message-edit-error` instead | Chat |
| `omemo-setup-banner` | Banner under the chat header, or under a room's subject, shown in a chat with encryption on while this Mac's encryption setup for the account is incomplete or refused, unless dismissed in that chat since the last failed attempt. Its text says which, and its "Dismiss notice" button hides it | Chat |
| `omemo-setup-retry-button` | "Try Again" in `omemo-setup-banner`. It reads "Trying…" with a spinner while the retry runs, and is disabled then and while the account is not connected | Chat |
| `device-fingerprints-sheet` | Device Fingerprints sheet, opened by the encryption menu's Device Fingerprints…. In a one-to-one chat its header reads "Encryption with {name}", with the name the chat header shows, and in a room "Encryption in {room}". Its sections are This Mac, then "{name}'s Devices" (left out in a room and in a chat with your own address), then Your Other Devices (shown only when the account has other devices). Device numbers show without grouping separators | Chat |
| `device-row-{deviceID}` | Individual device row, in any section. The row is an accessibility container, so its pop-up is found by its own identifier. The This Mac row has no pop-up | Device Fingerprints |
| `trust-popup-{deviceID}` | Trust pop-up of a device other than This Mac, labelled "Trust for Device {deviceID}". Its value is Verified, Trusted, or Not Trusted. For an undecided device it is Not Decided, or Trusted on First Use while that setting is on. Its menu lists the first three, a divider, and Reset Session, with an undecided device's value on top, where it can't be chosen. Choosing a trust stores it. Verified and Trusted cannot be chosen while the device has no fingerprint, as when it publishes no usable key. Reset Session resets that device alone and leaves the value as it was. A device set to Not Trusted only has its session discarded, while an undecided one gets a new session. Resetting one of the account's other devices adds no `timeline-note`. Every pop-up is disabled while a trust change or reset runs, and until the reload after it is done. `ducko-device-trust.sh` and `ducko-omemo-reset.sh device` pick from it | Device Fingerprints |
| `device-status-{deviceID}` | Caption saying what a device's last Reset Session did, or why its last trust change or Reset Session failed. It is orange for a failure, or when the reset device needs attention. It sits under the device's row, or above the buttons when the device is no longer listed. Cleared by the next action in the sheet | Device Fingerprints |
| `reset-all-sessions-button` | Reset All Sessions… at the bottom left, absent in a room. Disabled while offline, while an action runs, and when no device besides This Mac is listed. It asks first in a confirmation whose destructive button is "Reset Sessions", then resets the sessions with the contact's devices and with your other devices, or only your other devices in a chat with your own address. While it runs it keeps its title, with the value "In progress". `ducko-omemo-reset.sh all` | Device Fingerprints |
| `reset-all-sessions-error` | Red lines over the bottom row after Reset All Sessions…: an error for each half that failed, and a line for each device whose reset failed, whose key changed, or that offered another key, which Ducko refused. A device that is marked untrusted or still needs trusting gets no line here | Device Fingerprints |
| `device-fingerprints-done-button` | Done (Return) at the bottom right, closing the sheet. It reads "Send Message" once the decisions let a waiting message or file go out. Closing the sheet then sends it, also with Escape. Disabled, and the sheet held open, while an action runs | Device Fingerprints |
| `encryptByDefaultToggle` | Encrypt by default preference toggle | Preferences (Chat) |
| `tofuToggle` | Trust On First Use preference toggle, off by default. While it is on, undecided devices count as trusted and messages go to them without asking | Preferences (Chat) |
| `file-transfer-banner` | Incoming file offer banner, one row per offer | Chat |
| `accept-file-transfer-button` | Accept button on an incoming file offer | Chat |
| `decline-file-transfer-button` | Decline button on an incoming file offer | Chat |
| `account-row-{jid}` | Account row in Preferences ▸ Accounts, showing the avatar, the display name else the JID, and the connection status (Connected, Connecting…, Offline, or the error). The row is one combined element carrying the identifier. The rows follow the account order, which a drag or the row's context menu (Move Up, Move Down) changes | Preferences (Accounts) |
| `account-add-button` | The + under the account list, opening the Add Account sheet. AppleScript reads no title or description on it, so find it by this identifier | Preferences (Accounts) |
| `account-remove-button` | The − beside it, disabled without a selected account. It asks whether to remove the account only or also delete its chat history | Preferences (Accounts) |
| `account-display-name-field` | Display Name in the account detail. It saves on Return or when the focus leaves it, also when another account is selected | Account Detail |
| `account-enabled-toggle` | Enabled. It saves when clicked, and turning it off disconnects the account | Account Detail |
| `account-connect-on-launch-toggle` | Connect when Ducko opens. It saves when clicked | Account Detail |
| `account-settings-error` | The account's last failed save, with the control showing the stored value again. It stays after another account is selected, until the account's next successful save | Account Detail |
| `account-connection-details-button` | Details… in the Connection row, shown while the account is connected over TLS, when the row reads "Encrypted ·" and the TLS version, such as "Encrypted · TLS 1.3". It opens Connection Info. Otherwise the row reads Not encrypted, Connecting… or Not connected | Account Detail |
| `account-blocked-manage-button` | Manage… in the Blocked contacts row, which shows the count while connected and Not connected otherwise. Enabled only while connected, it opens Blocked Contacts | Account Detail |
| `account-server-details-button` | Details… in the Server contact row, which shows only while connected. The row shows the server's first contact address, None listed, or Unavailable. A web or mail address, or an `xmpp:` address of a person or room, is a link, and any other address plain text. An `xmpp:` one opens in Ducko, with the shown account unless another enabled account fits the address better, such as one that has it as a contact. Details… shows when the server lists more than one address, and opens Server Info | Account Detail |
| `account-advanced-section` | Header of the Advanced section, an `AXHeading` whose press opens and closes it. Its value reads "Expanded" or "Collapsed", and it is collapsed at first. It holds Server, Port, Resource, Require encryption, Allow sending the password and the Sign-in row. While the account is connected it says "Changes apply the next time this account signs in." | Account Detail |
| `account-host-field`, `account-port-field` | Server and Port under Advanced, both with an Automatic placeholder. They save together on Return or when the focus leaves both, and a server without a port saves port 5222. A port that can't be saved shows `account-port-error` and is not saved. Clearing a saved server clears the port too and saves Automatic | Account Detail |
| `account-port-error` | The inline error under Port, for a port outside 1 to 65535 or a port without a server while the account has no saved server. Its value is the error text | Account Detail |
| `account-resource-field` | Resource under Advanced. It saves on Return or when the focus leaves it | Account Detail |
| `account-unregister-button` | Unregister Account… on the left of the bottom row, enabled only while connected. Never press it in a test run (see below the table) | Account Detail |
| `account-change-password-button` | Change Password… on the right of the bottom row of an account that signs in with a password, enabled only while connected | Account Detail |
| `sso-detail-sign-in-button` | Sign In with Browser… on the right of the bottom row of an account that signs in through a browser, in place of Change Password…. It works whatever the connection state, replacing the grant once the new one connects. `ducko-browser-sign-in.sh detail` | Account Detail |
| `blocked-contacts-view` | Blocked Contacts sheet, titled "Blocked Contacts", opened by Manage… in the account's Blocked contacts row; Done or Escape closes it | Blocked Contacts |
| `blocked-contacts-content` | Settled (non-loading) content, on each row of the list card: an entry, the empty note, the offline note or the load error. Wait on this rather than the sheet container, which mounts while the block list request is still in flight. The list loads again once the account is back online, and this is absent meanwhile | Blocked Contacts |
| `blocked-contact-{jid}` | Address text of one block-list entry, a bare JID or a full JID that blocks one device. The roster shows a contact as blocked only through its bare-JID entry | Blocked Contacts |
| `unblock-button-{jid}` | Unblock button of that entry. The row leaves once the server confirms | Blocked Contacts |
| `block-address-field` | Address field for a new entry; Return in it presses Block | Blocked Contacts |
| `block-address-button` | Block button beside the field, disabled while the field is empty. The sheet has no default button: Done answers Escape only. The row appears once the server confirms | Blocked Contacts |
| `blocked-contacts-error` | Refused block or unblock, such as an invalid address or a server without blocking | Blocked Contacts |
| `registration-{name}-field` | Field of a legacy registration form, named by the element the server asked for: `username`, `password`, `email`, `nick`, `name`, `first`, `last` and the like | Account Setup |
| `registration-instructions` | The server's instructions in a legacy registration form. A data form shows its own instructions instead, without this identifier | Account Setup |
| `registration-redirect-link` | Link to the web page the server names for registering, labelled with its address. An address that is not http or https shows as plain text without this identifier | Account Setup |
| `registration-captcha-image` | A CAPTCHA image sent with the registration form, directly above its challenge's `data-form-field-{var}` row. Its accessibility description is "CAPTCHA image". On macOS 27 Swift AX reads it, but System Events reports none | Account Setup |
| `registration-captcha-image-link` | "Open the CAPTCHA image" link above a challenge's field, for an image on the web, which Ducko never fetches | Account Setup |
| `registration-captcha-fallback-link` | Link to the server's CAPTCHA web page, below the last challenge's field. Its text is the server's fallback sentence, else the server's name for the page, else "CAPTCHA web page", and its tooltip holds the address. An address that is not http or https shows as plain text without this identifier | Account Setup |
| `registration-captcha-unanswerable` | Note that Ducko can't answer the server's CAPTCHA. It sits below the last challenge's field, or in a section of its own when the form has no challenge field. Register stays disabled | Account Setup |
| `data-form-field-{var}` | Field of a data form, named by its var, in a registration form or the Room Settings window. In Room Settings, a standard option carries it under its plain label unless its row has a `room-settings-*` identifier. Every other option carries it under the server's label in More Options. A field the server sends hidden gets no row | Account Setup, Room Settings |
| `contact-info-button` | Profile-info (i) button in chat header | Chat |
| `history-button` | History (clock) button in chat header | Chat |
| `call-button` | Phone in a 1:1 chat's header, absent while the account is offline, or while none of a contact's devices takes calls. Someone outside the contacts always has it while the account is online, since Ducko cannot ask their devices. Its label is "Call", "Calling…" while Ducko finds out how to reach the contact, "Accept Call" while the contact's call rings here, disabled while Ducko reconnects, or "Call Controls" during the call with them, when it opens `call-popover`. It reads "Call" and is disabled while another call rings, runs or is being placed | Chat |
| `call-popover` | Controls of the running call, with the contact's name, opened by `call-button` or by the call's item in the menu bar. It also shows the user's own picture while their camera is on and the Video window is closed. The camera's preview opens inside it, in place of the controls | Chat, menu bar |
| `call-status` | State of a call placed or running here, in its `message-bubble-{id}`: "Calling…", "Ringing…", "Connecting…", the running time in words, such as "1 minute, 5 seconds", "Reconnecting…" or "Audio isn’t working". Once the other app has not taken the camera or screen for two seconds, " · Waiting for the other app" follows the running time. Any other call's bubble is one element, whose value holds "Calling you…" or "Calling from another device…" while it is open, and how it went and its time once it is over | Chat |
| `call-mute` | Microphone button of a call placed or running here, labelled "Mute" or "Unmute". It and the five controls below sit in the call's bubble, in `call-popover` and in the title bar of the Video window, where `call-video-controls` holds them | Chat, menu bar, Video |
| `call-audio-devices` | Microphone and Speaker menu beside `call-mute`, disabled until the devices are known. With `DUCKO_CALL_SYNTHETIC_MEDIA=1` it lists only System Default | Chat, menu bar, Video |
| `call-camera` | Camera button. Labelled "Turn Camera On", it opens the camera's preview, and labelled "Turn Camera Off", it turns the camera off at once. Disabled until the call runs, and when no camera can be added, which its tooltip and accessibility hint then explain. `ducko-call-camera.sh` | Chat, menu bar, Video |
| `call-camera-devices` | Beside `call-camera`, labelled "Camera": a menu that switches the camera while it is on, and a button that opens the preview while it is off | Chat, menu bar, Video |
| `call-share` | Share button. Labelled "Share Screen", it has macOS ask what to share, with the value "In progress" meanwhile, or shares a drawn display at once with `DUCKO_CALL_SYNTHETIC_MEDIA=1`. Labelled "Stop Sharing", it stops at once, and presses within a second after that do nothing. Disabled until the call runs, and when nothing can be shared, which its tooltip and accessibility hint then explain. `ducko-call-share.sh` | Chat, menu bar, Video |
| `call-hang-up` | Hang Up button, the last of the call's controls, which also cancels a call not answered yet. `vm ax press DuckoUITest "Hang Up"` presses it | Chat, menu bar, Video |
| `camera-preview` | The user's own picture before anyone else sees it, in a popover of the camera button, or inside `call-popover`. The camera is on only while this is on screen, so it goes off when the popover closes, also because another app comes to the front. Without access to the camera it says so in place of the picture | Chat, menu bar, Video |
| `camera-preview-devices` | Camera pop-up in the preview: System Default, then the cameras | Chat, menu bar, Video |
| `camera-preview-confirm`, `camera-preview-cancel` | "Turn On Camera" (Return), disabled until the picture of the chosen camera runs, and "Not Now" (Escape) | Chat, menu bar, Video |
| `camera-preview-settings` | "Open System Settings", in place of Turn On Camera while macOS keeps Ducko from the camera | Chat, menu bar, Video |
| `call-share-question` | "Your screen replaces your camera", asked before macOS asks what to share, when the user's camera is on and the other app shows one video at a time. In a popover of the share button, or inside `call-popover` | Chat, menu bar, Video |
| `call-share-confirm`, `call-share-cancel` | "Share Screen" (Return) and "Cancel" (Escape) in `call-share-question` | Chat, menu bar, Video |
| `call-share-waiting` | "Waiting for the other app…" in `call-popover`, once the other app has not taken the screen for two seconds. `call-status` says the same after the running time | Chat, menu bar |
| `call-own-picture` | The user's own picture, mirrored, in the preview, in `call-popover` and in the corner of the Video window. Its value reads "Starting", "On", "Waiting for the other app", or why it shows nothing | Chat, menu bar, Video |
| `call-show-video` | "Show Video" in the call's bubble and in `call-popover`, only while the other side shows a picture. The bubble leaves it out while `call-status` reads "Reconnecting…" or "Audio isn’t working", or says that Ducko waits for the other app. It opens the Video window or brings it to the front, as a click on the bubble itself does | Chat, menu bar |
| `call-camera-notice`, `call-camera-notice-dismiss` | Why the camera went off by itself, such as "The other app did not take your video", and the button that puts that away. They sit in the corner of the Video window while that is open, else in the call's bubble, and in `call-popover`, whose closing puts the notice away too. A camera that does not respond has a notice without a button, in the bubble alone and only while the Video window is closed, since `call-own-picture` says so elsewhere. The call's item in the menu bar reads "No camera" meanwhile | Chat, menu bar, Video |
| `call-screen-notice`, `call-screen-notice-dismiss` | Why sharing ended or did not begin, such as "Sharing ended because the window or display is gone", in the places of `call-camera-notice`. The call's item in the menu bar reads "Not sharing" meanwhile | Chat, menu bar, Video |
| `call-peer-picture` | What the other side's camera shows: large, or in the corner while they share a screen | Video |
| `call-peer-screen` | The screen the other side shares | Video |
| `call-video-warning` | Beside the controls in the title bar: "You’re muted" while the user speaks into the muted microphone, "Reconnecting…" or "No audio" | Video |
| `call-audio-trouble` | Text of `call-popover` while the audio doesn't work | Chat, menu bar |
| `call-direct-connection-confirm` | "Call Anyway" in the chat window's alert "Show {address} your IP address?", which asks before calling someone outside the contacts when the server offers no relay. Find it by its label, as `ducko-call.sh --direct` does: the identifier is set on an alert button | Chat |
| `call-microphone-settings` | "Open System Settings" in the chat window's alert "Ducko can’t use the microphone". Find it by its label | Chat |
| `incoming-call` | Content of the incoming call panel. When System Events doesn't list the panel among the app's windows, press its buttons with `vm ax press DuckoUITest Accept` or `Decline`, while no subscription request, room invitation or file offer shows, since those have buttons with the same labels | Incoming call panel |
| `incoming-call-detail` | Line under the caller's name: "Audio call" or "Video call", "Ducko is reconnecting…" while the call can't be accepted, or why accepting did not work | Incoming call panel |
| `incoming-call-accept` | Accept, disabled while Ducko reconnects. `ducko-call-answer.sh accept` | Incoming call panel |
| `incoming-call-decline` | Decline. `ducko-call-answer.sh decline` | Incoming call panel |
| `incoming-call-direct-connection-confirm`, `incoming-call-direct-connection-cancel` | Accept Anyway and Cancel, in place of Accept and Decline while the panel asks whether a caller outside the contacts may learn the IP address. The call rings on after Cancel | Incoming call panel |
| `incoming-call-microphone-settings`, `incoming-call-microphone-dismiss` | Open System Settings and OK, after a call was accepted without access to the microphone, which ends it | Incoming call panel |
| `disconnected-strip` | "You're offline" strip under the chat header | Chat |
| `room-membership-state` | A room header's state line in place of the participant count, while the account is connected and you are not in the room: the same text as the room row's caption | Chat |
| `room-membership-banner` | Banner under a room's subject while the account is connected and you are not in the room, saying why. When only a room admin can let you back in (banned, removed from the members, or refused as members-only), it says so and has no button. A destroyed room reads "Destroyed", followed by ": {reason}" when the owner gave one, and has no Rejoin. When the owner named a replacement, the text ends in "Replaced by {address}." and `room-join-replacement-button` shows. A join in flight shows only in the header. Sending is blocked while you are not in the room, a join in flight included: the Send button is disabled, Return sends nothing, and the draft stays | Chat |
| `room-rejoin-button` | "Rejoin" in `room-membership-banner` joins under the stored nickname. After the room refused the nickname or asked for a password, it reads "Rejoin…" and opens the Join Room form as a sheet on the chat window, fixed to the room and account, with the attempted nickname filled in and no search field or room list. Disabled until the account's bookmarks have loaded | Chat |
| `room-join-replacement-button` | "Join…" in the `room-membership-banner` of a destroyed room whose owner named a replacement. It opens the same sheet as "Rejoin…", fixed to the replacement, with the nickname of the destroyed room filled in. Joining opens the replacement's chat, and a bookmark that could not be updated then shows in `roster-notice`. Disabled until the account's bookmarks have loaded | Chat |
| `chat-tab-bar` | Bottom conversation tab bar. It scrolls sideways when the tabs don't fit. Every tab chip is a direct child of it, in order, those scrolled out of view included. Such a chip still reports its frame, which can lie outside the bar's or even the window's, so compare it with the bar's frame before posting a click or drag. An accessibility hit test on a chip answers with a group of the window's content, not the chip | Chat |
| `chat-tab-{jid}` | Individual conversation tab chip (account-qualified as `chat-tab-{jid}\|{account-jid}` when the same JID is open under more than one account). The label of such a tab, and of a contact on several accounts' rosters, reads the name, " — " and the account. The account shows as its display name, else its username. It shows as its address instead when another of those accounts would show the same text or has it as its address. Its leading slot shows an unread count (capped at 9+), else a phone during a call with the contact, else a typing bubble while the contact types, else the presence dot or the room or private-chat icon. A muted chat shows no unread count. Its accessibility value reads "N unread message(s)", "On a call" or "Typing", and is empty otherwise. Its named actions are Close Tab, Move Tab Left and Move Tab Right, the last two only where the tab can move that way. Its context menu has the same three (`ducko-tab-menu.sh`). Dragging it moves it, except from its leading slot. Under the pointer, a close button takes the place of the leading slot. Accessibility does not reach it: use the Close Tab action, or click 12 points into the hovered chip | Chat |
| `chat-header-title` | The chat header's name, followed by a no-entry sign for a blocked contact and a slashed bell for a muted chat. Its accessibility value reads "Blocked", "Muted", both joined by ", ", or nothing | Chat |
| `chat-tab-overflow` | The ⌄ menu beside the bar, present only while the bar scrolls. It lists the tabs not fully in view, each with its unread count as the item's badge. Picking one selects it and scrolls it into view. A red count on the button, capped at 9+, sums the unread messages of the tabs whose own count is out of view. The button's accessibility value reads the full sum as "N unread message(s)", and is empty when there is none. A muted chat has no badge in the menu and does not count in the sum | Chat |
| `chat-empty-state` | Placeholder (with New Chat button) shown when no tab is open | Chat |
| `contact-context-call` | "Call" context menu item on a contact, absent while the contact can't be called or another call rings or runs. A menu opened before the contact's devices told whether they take calls lacks it, and the next one has it | Contacts |
| `contact-context-get-info` | "Get Info" context menu item on a contact | Contacts |
| `contact-context-history` | "History" context menu item on a contact | Contacts |
| `contact-info-window` | Contact Info (Get Info) window container. The Profile section is fetched when the window opens, so a window opened while disconnected shows `Not connected to the server` there until it is closed and reopened after connecting, since Get Info only raises the existing window. To reach that state in a running session, open the contact's chat while online, run `ducko-status-menu.sh offline`, then `ducko-chat-header.sh info` | Contact Info |
| `contact-info-window-{jid}\|{account-jid}` | The same window's form, always account-qualified, so two windows for one JID on two accounts can be told apart | Contact Info |
| `contact-info-edit` | "Edit…" in the In Your Contacts header, shown for a contact in the roster. While editing it reads "Done" (Return), which saves the name and group to the server's roster and clears the private alias once the roster matches. Escape cancels wherever the focus is. While a save awaits the server, the name field and the Group pop-up are disabled and Escape does nothing. A save that fails or only partly confirms stays in edit mode with the reason in `contact-info-roster-notice`, and the next Done retries it. Removing the contact while editing ends the edit at once, and the notice says the contact was removed in the meantime. Done refuses in four more cases, sending nothing, staying in edit mode and saying why in the notice. When the roster lists a different contact at the address than the one the edit began with, the notice reads "The contact was removed or replaced in the meantime. Start the change again". Every further Done refuses the same way until Escape and Edit… start over from the current contact. When another device changed the name or groups to something other than what was typed, the notice reads "The contact changed in the meantime. Check it and try again". A field you did not change then shows the other device's value, a field you changed keeps yours, and the next Done saves. While the contact list is still syncing, the notice asks you to try again in a moment, and when it could not be synchronized, it says to reconnect. While another change to the contact, such as a Move to Group from the contact list, is still saving, the notice reads "A change to this contact is still saving. Try again in a moment" | Contact Info |
| `contact-info-name` | Value of the read-only Name row: the private alias, else the roster name, on one line. Empty for an unnamed contact, which may leave no element | Contact Info |
| `contact-info-name-field` | Name field while editing, holding the private alias, else the roster name. Left empty, the contact is saved without a name | Contact Info |
| `contact-info-group` | Value of the read-only Group row: "None" for a contact in no group, else its groups joined with ", " | Contact Info |
| `contact-info-group-picker` | Group pop-up while editing: None, the account's groups, then New Group…. A contact in several groups starts at Multiple Groups, which keeps them | Contact Info |
| `contact-info-new-group-field` | Group Name field, shown while the Group pop-up is on New Group… | Contact Info |
| `contact-info-status` | Value of the Status row: "Shared both ways", "Only you see theirs", "Only {name} sees yours" or "Not shared". Present only for a contact in your contacts | Contact Info |
| `contact-info-status-lines` | The lines under the Status row, one text with a line each, absent when none applies. They say whether your request is waiting, whether the server shares your status as soon as the contact asks (only while they don't already see it), and, on a server that cannot do that, that you can accept their request | Contact Info |
| `contact-info-share-status` | "Share My Status": approves the contact's pending request, or, on a server that supports it, shares your status before they ask. Shown only while it would do one of those, so never while the account is offline | Contact Info |
| `contact-info-ask-to-see` | "Ask to See Their Status": sends a subscription request. Shown while you do not see their status and no request of yours is waiting | Contact Info |
| `contact-info-notifications` | Value of the Notifications row: "Muted" while the contact's chat is muted, "On" otherwise | Contact Info |
| `contact-info-block` | "Block Contact…" at the bottom left, shown for a roster contact that is not blocked. It asks first. System Events reads neither a title nor a description on it, so tell it from `contact-info-unblock` by the identifier | Contact Info |
| `contact-info-unblock` | "Unblock Contact" in the same place, shown for a blocked roster contact. It acts at once | Contact Info |
| `contact-info-block-confirm` | "Block" in the block confirmation. Find it by its label inside the dialog, as `ducko-contact-info.sh block` does: the identifier is set on an alert button | Contact Info |
| `contact-info-remove` | "Remove from Contacts…" (red) at the bottom right, shown with `contact-info-block` or `contact-info-unblock`. Its confirmation's button is "Remove Contact" | Contact Info |
| `roster-notice` | Persistent notice of a contact change that failed or only partly confirmed, or of a Join Room, Add Contact, or Invite request that failed after its window closed. An invitation that comes back shows here too, as does a bookmark or history that could not be updated after a room was destroyed. It has a “Dismiss notice” button and Escape shortcut | Contacts |
| `sign-in-security-dont-allow` | "Don't Allow" in the Sign-In Refused alert, shown when a server offers only PLAIN to an account that does not allow it. Hides the alert until the next refused sign-in. Find it by its label, as `ducko-sign-in-security.sh` does: the identifier is set on an alert button | Contacts |
| `sign-in-security-allow` | "Allow Sending Password…" in the same alert, opening its confirmation. Find it by its label | Contacts |
| `sign-in-security-allow-confirm` | "Allow and Sign In" in that confirmation: allows the account to send its password and signs in. Find it by its label | Contacts |
| `browser-sign-in-later` | "Later" in the Sign In Again alert, shown when the sign-in provider no longer accepts a browser account's grant. Hides the alert until the next connect finds the grant rejected. Find it by its label, as `ducko-browser-sign-in.sh later` does | Contacts |
| `browser-sign-in-start` | "Sign In with Browser…" in the same alert, opening the web authentication prompt. Find it by its label | Contacts |
| `contact-info-roster-notice` | Persistent notice of a Contact Info action that failed or only partly confirmed (Share My Status, Ask to See Their Status, Done, Block, Unblock, Remove), with a “Dismiss notice” button and Escape shortcut. While editing, Escape cancels the edit and leaves the notice | Contact Info |
| `contact-context-remove` | "Remove Contact…" context-menu item (asks for confirmation) | Contacts |
| `contact-context-pin`, `room-context-pin` | "Pin" or "Unpin" context-menu item | Contacts |
| `contact-context-mute`, `room-context-mute` | "Mute" or "Unmute" context-menu item | Contacts |
| `contact-context-move-up`, `room-context-move-up` | "Move Up" context-menu item of a pinned row, absent from the first one | Contacts |
| `contact-context-move-down`, `room-context-move-down` | "Move Down" context-menu item of a pinned row, absent from the last one | Contacts |
| `contact-context-block` | "Block…" context-menu item on a contact that is not blocked (asks for confirmation) | Contacts |
| `contact-context-unblock` | "Unblock" context-menu item on a blocked contact. It acts at once | Contacts |
| `contact-context-move-to-group` | "Move to Group" context-menu item of a contact row, after Rename…. Its submenu lists the account's groups by name, with the contact's groups checked and disabled, then No Group and New Group… | Contacts |
| `contact-context-add-to-group` | "Add to Group", Move to Group's Option alternate: it takes Move to Group's place while Option is held. Its submenu lists the account's groups the contact isn't in, then New Group… | Contacts |
| `contact-context-no-group` | "No Group" in Move to Group's submenu, absent for a contact in no group. Takes the contact out of every group | Contacts |
| `contact-context-new-group`, `contact-context-add-new-group` | "New Group…" in Move to Group's and Add to Group's submenus. Opens the New Group window | Contacts |
| `contact-context-block-confirm` | "Block" in that confirmation. Find it by its label inside the dialog, as `ducko-block-contact.sh` does: the identifier is set on an alert button. A block or unblock that fails shows in `roster-notice` | Contacts |

Never press Unregister Account… (`account-unregister-button`) in a test run, because accepting its confirmation unregisters the account from the server. No script presses it, and `ducko-account-detail.sh` only reports whether it is enabled. A script presses another control of the account detail with the generated `ducko_as_click_account_control '"<identifier>"' <account> "<what>"` snippet, which selects the account row first and stops on a greyed-out control. Controls under Advanced need the section expanded first, with `ducko_as_expand_section '"account-advanced-section"' prefsWin Advanced '"account-host-field"'`.

## Context Menu Features

### Contact Row

Right-click a contact row in the contact list:

- **Start Chat** — open a chat tab with the contact
- **Call** — open the chat and call the contact, offered only when they can be called now
- **Get Info** — open the Contact Info window (identity, In Your Contacts, Profile, Block/Remove)
- **History** — open the Chat History window on this contact
- **Pin / Unpin** — move the contact into the Pinned section at its bottom, or back to its groups. Offered for every contact; pinning or muting one never chatted with creates the chat
- **Mute / Unmute** — silence the chat: no notification, Dock bounce or unread badge, and the slashed bell after the name
- **Move Up / Move Down** — on a pinned row, swap it with its neighbor in the Pinned section; hidden on the first and last row
- **Rename…** — open the contact's Contact Info with Edit active, to change its name and group
- **Move to Group ▸** — move the contact out of the group of the row the menu opened on and into the chosen one, keeping their other groups. From a pinned row, or the Ungrouped row of a contact without groups, the chosen group becomes their only one. No Group takes them out of every group, and New Group… opens the New Group window to name one (`ducko-move-to-group.sh`)
- **Add to Group ▸** — shown in Move to Group's place while Option is held: add the contact to a group they aren't in, keeping all their groups
- **Block… / Unblock** — block the contact's bare address after a confirmation, or unblock it at once (`ducko-block-contact.sh`); entries for one of its devices stay, and the Blocked Contacts sheet manages those
- **Remove Contact…** — remove from roster after a confirmation

Drag a contact row from a group's section onto another group's section, its header or any row under it, to move the contact from the row's group into that group, keeping their other groups. With Option held, the cursor shows copy and the drop adds the group instead. A drop on the Ungrouped section takes them out of every group. A real server group named Ungrouped shares that section, so a drop there clears every group. Reach that group with Move to Group.

While a drop is allowed, the section's header fills with the selection color. A 2 pt frame in the same color runs down both sides and along the bottom of the contacts under it. A collapsed section shows only the filled header. The frame is only drawn and is not an accessibility element, so an AX-driven test cannot see it.

A drop is refused, with no highlight, on the row's own section, on a group the contact already has, on the Pinned or Rooms section, and with Option on Ungrouped. A pinned row, or anything dragged from another table or app, can't be dropped on a group. A change the app refuses to send, or one that fails or is not fully confirmed, shows its reason in `roster-notice`.

### Room Row

Right-click a room row in the Rooms or Pinned section:

- **Open Chat** — open the room chat window
- **Pin / Unpin** — move the room into the Pinned section at its bottom, or back to Rooms
- **Mute / Unmute** — silence the room: no notification, Dock bounce or unread badge, and the slashed bell after the name
- **Move Up / Move Down** — on a pinned row, as for a contact
- **Invite User…** — open the room's Invite window to invite a JID. A destroyed room has no such item
- **Room Settings…** — open the room's Room Settings window, or bring it forward (owner only)
- **Leave Room** — leave the room, stop it rejoining on connect, and turn its bookmark's auto-join off. The row stays and reads "Not joined"
- **Join** — in place of Leave Room while you are not in the room. Joins under the stored nickname and turns its bookmark's auto-join back on. A destroyed room has no such item
- **Remove from List…** — leave the room as Leave Room does and hide its row. The dialog asks Keep History (the transcript viewer still opens it) or Delete History

Leave Room, Join and Remove from List… are hidden while the account is offline, while the room is being joined, and until the account's bookmarks have loaded.

A room that another owner destroys, or that you destroy from another client, stays in the list with its history and reads "Destroyed" until Remove from List…. Joining its address again, as through the Join Room window, clears the mark.

The Pinned section keeps the user's order under every sort mode. Drag a pinned row within it to reorder; a drop outside it is refused. Its order survives a relaunch. A pinned room left but kept listed stays in Pinned; one removed from the list has no row and returns to its place when listed again.

### Participant Sidebar

Right-click a participant in the chat window sidebar:

- **Kick** — kick participant (moderator required)
- **Ban** — ban participant (admin/owner required)
- **Grant Voice** — grant voice to visitor (moderator required)
- **Revoke Voice** — revoke voice from participant (moderator required)
- **Change Nickname** — change own nickname (self only)

### Account Row

Right-click an account row in Preferences ▸ Accounts:

- **Move Up** — greyed out on the first account
- **Move Down** — greyed out on the last account

### Script Reference

| Script | Purpose | Arguments |
|---|---|---|
| `ducko-launch.sh` | Stop an earlier copy, package the debug app as `.build/ducko-ui/DuckoUITest.app` (executable `DuckoUITest`, bundle ID `im.ducko.uitest`, automatic update checks off), launch it under `DUCKO_PROFILE`, or under the profile `uitest` without one, output window ID. In the VM, the copy also declares the `xmpp` scheme and is registered for it, as a release build is | none |
| `ducko-open-link.sh` | Open an `xmpp:` link in the copy as another app would. It launches a copy that isn't running and waits for a window, and otherwise hands the link to the running one, which keeps its profile. Needs the copy `ducko-launch.sh` built. A plain `open LINK` would start the copy without a profile. `--restore-windows` launches it with the windows macOS saved from its last run, and fails while the copy runs. The script doesn't check what the link opened | `[--restore-windows] LINK` (`LINK` in single quotes) |
| `ducko-import.sh` | Click Import in Welcome's Import tab, switching to it first, or with `--window menu` in the Import from Adium window, and wait for the outcome. Succeeds with "Import Complete", followed by `Accounts connected: N/M` when the import included accounts. Fails with the failure lines for "No Accounts Connected", with the account's error for a rejected password, when an account's server offers only PLAIN, and while Import is disabled | `[--window welcome\|menu]` |
| `ducko-import-account.sh` | Stage the import in the VM. `seed` writes the account data discovery reads for each ACCOUNT (`UID` or `UID,SERVER,PORT`) with one chat log per account, holding the message "Seeded chat history for {UID}" with `seed-contact@ducko.test`, and prints the ID each got. It needs a fresh `DUCKO_PROFILE` other than `uitest`. It refuses when the profile's folder or the `Adium 2.0` folder already exists, or when the profile's defaults hold values. In the running Welcome window, or with `--window menu` the Import from Adium window: `fill` types an account's password, ticking the account first when it is unticked, `untick` turns an account off, `history` sets the chat-history switch, and `list` prints each account's ID, whether it is ticked and whether its switch can be changed (not for an account already in Ducko, or one this import connected), then the chat-history switch. `clean` stops the copy, removes the seeded folder and the profile folder, and empties the profile's defaults. After the app has run under that profile, `defaults read` shows the emptied domain as `{}`. Runs only in the VM, even with `DUCKO_UI_HOST=1`. `ducko-import-seed.swift` does the writing and refuses outside the VM on its own | `seed ACCOUNT...`, `clean`, or `[--window welcome\|menu]` followed by `fill ID PASSWORD`, `untick ID`, `history on\|off` or `list` |
| `ducko-import-from-menu.sh` | Open the Import from Adium window from File ▸ Import from Adium… and wait for it. Its discovery reads the Adium folder and keychain, so the script runs only in the VM, even with `DUCKO_UI_HOST=1` | none |
| `ducko-select-mode.sh` | Select a setup mode segment on the Welcome screen. Import is listed only when Welcome found Adium data | `<Import\|Login\|Register>` |
| `ducko-login.sh` | Fill JID + password on the Login tab, click Connect. Succeeds once the Welcome window has closed, and fails with the window's error | `JID PASSWORD` |
| `ducko-new-chat.sh` | Open the New Chat sheet (⌘N, on the chat window), fill JID, optionally pick the sending account, start chat. Succeeds once the sheet has closed and the chat window has a tab for the JID, and fails with the sheet's error when it shows one. The tab carries the address in the lowercase form the app stores and is matched exactly, so give the JID in that form | `JID [ACCOUNT]` |
| `ducko-add-contact.sh` | Open the Add Contact window with ⌘D from whichever window is in front, fill JID, optionally pick the account and the group, submit. `--group` picks an existing group by its exact name, and `--new-group` types a new one after choosing New Group…. `--group None` and `--group "New Group…"` always stop the script, since those names match a built-in item of the Group pop-up. Succeeds once the window has closed, and fails with the window's error when it shows one. A change the server left unconfirmed also closes the window, with a `roster-notice` on Contacts, so success does not mean the server confirmed the contact | `[--group NAME \| --new-group NAME] JID [ACCOUNT]` |
| `ducko-send.sh` | Raise the chat window, type a message into its active tab and send it. The script trims the message first, as the app does, and refuses a blank one. Succeeds only once the message list shows one more message holding the text, so it fails while offline, where the app refuses the send. In an encrypted chat, it fails with "the message waits for decisions about devices" when `device-approval-bar` holds the message. Decide with `ducko-device-approval.sh` instead of sending again, or when every device is refused and the bar has no rows, trust one with `ducko-encrypt.sh fingerprints` and `ducko-device-trust.sh`. It can also report a failure for a message it did send, when the text is only a link whose preview the app already has, since the bubble then leaves the link out. Also fails when the chat window cannot be brought to the front | `MESSAGE` |
| `ducko-screenshot.sh` | Capture the frontmost `DuckoUITest` window by its window ID. Through `vm.sh ui`, a relative name lands in the host's `.build/vm-exchange/ducko-ui/` | `[FILENAME]` (optional, absolute path or relative to `$DUCKO_UI_OUTPUT_DIR`, else `/private/tmp/claude/`) |
| `ducko-search.sh` | Toggle the Cmd+F find bar of the front window, which must be the chat window or Chat History. With a query, keep a bar that is already open, search, and print `Matches: N` once the search has finished | `[QUERY]` (optional) |
| `ducko-find-step.sh` | Press Find Next (⌘G) or Find Previous (⇧⌘G) in the front window's find bar, which must have matches already (`ducko-search.sh QUERY`), and print `Match: CURRENT/TOTAL`. In the chat window the next match is the next older one. Fails when the count does not move, unless there is a single match | `next\|previous` |
| `ducko-history-search.sh` | Raise the open Chat History window, press ⌥⌘F and type a query into its toolbar field, which searches all conversations. Succeeds once the field holds the query | `QUERY` |
| `ducko-contact-search.sh` | Reveal the contact-list search (⌘F), optionally filter the roster. With a query, print `Matches: N` and the `contact-row-*` identifier of each row left | `[QUERY]` (optional) |
| `ducko-edit-last.sh` | Raise the chat window and press Up Arrow in its empty composer. When the newest message is the user's own and can be edited, that opens its bubble for editing, and the script prints `Editing: TEXT` with the text in `message-edit-field`. Fails when the composer holds a draft, or when the newest message is someone else's or cannot be edited | none |
| `ducko-edit-save.sh` | Replace the text in `message-edit-field` and save it with Return, or with `message-edit-save` given `button`. Succeeds once the edit has closed and the edited message's bubble shows the text. As with `ducko-send.sh`, a text that is only an already previewed link can fail that check although the edit was saved. A failed save prints the reason from `message-edit-error`. It also fails while the edit waits in `device-approval-bar` | `TEXT [return\|button]` |
| `ducko-edit-cancel.sh` | Close the open edit with Esc in its bubble, or with `message-edit-cancel` given `button`. Succeeds once the edit has closed | `[escape\|button]` |
| `ducko-paste.sh` | Put files, or an image's data alone, on the VM's clipboard through `ducko-pasteboard.swift`, then press Cmd+V in the composer. Succeeds once `pending-attachments` shows. Refuses while files are queued already | `file PATH...` or `image PATH` |
| `ducko-reply.sh` | Right-click a message and select Reply. A room message offers Reply only once the room has echoed it, and only in a room whose disco#info lists `urn:xmpp:sid:0` | `[TEXT]` (optional, matches message containing TEXT; default: last message) |
| `ducko-react.sh` | Right-click a message, select React… and pick an emoji, which adds the user's reaction, or removes it when they have it there. Succeeds once the message shows the change, and prints `Added EMOJI` or `Removed EMOJI`. When the emoji is not among the chips shown, it looks in the list behind "+N" and closes it again. Fails with the emoji the picker offers when `EMOJI` is not among them. Where a trusted device reads only legacy OMEMO, in an encrypted chat or on an encrypted message, it fails when the reaction was picked before the picker said that it goes out unencrypted. The app then shows why over the composer, and a second run sends it. It also fails while the reaction waits in `device-approval-bar` | `EMOJI [TEXT]` (`EMOJI` spelled as it draws in color, such as `❤️`; `TEXT` optional, matches message containing TEXT; default: last message) |
| `ducko-hover-action.sh` | Move the pointer onto a message and click a button of its bar with posted mouse events, through `ducko-hover-action.swift`. Succeeds once the reaction picker, the reply compose bar or the "…" menu is open, prints the menu's items, and leaves it open. Close it with Escape before the next script. Fails when the message is scrolled out of view, when the bar has no such button, and while a picker or menu is open at any message. With `reply`, it also fails while the reply compose bar is open. It doesn't notice an open macOS emoji panel, so close that with Escape first | `react\|reply\|more [TEXT]` (`TEXT` optional, matches message showing TEXT, a file's name included; default: last message) |
| `ducko-sort.sh` | Raise Contacts and open the View menu (Sort Contacts / Hide Offline), optionally select sort/filter (`hideOffline` is also ⌘⇧H with Contacts focused) | `[alphabetical\|byStatus\|recentConversation\|hideOffline]` (optional) |
| `ducko-join-room.sh` | Raise Contacts, whose rows it reads, open the Join Room window with ⌘⇧N, paste the room JID, fill the nickname, join. The paste replaces the clipboard. Stops before joining when the address field does not hold the room. Succeeds once the window has closed and the room's row (`room-row-{jid}`, matched exactly) has appeared, and fails with the window's error. A room new to the server then has its Room Settings window open, in front of the chat. A name without `@` joins a room at the server's room service, lowercased with spaces turned into hyphens, and the script looks for the row of that lowercased name. For a name the script prints the JID of the row that appeared, or of the one listed row of that name when the room was joined already. With several such rows and none new, it asks for the full JID. ACCOUNT picks the joining account in the window's account picker | `ROOM_JID [NICKNAME] [ACCOUNT]` |
| `ducko-toggle-sidebar.sh` | Raise the chat window and toggle the participant sidebar of the room in its selected tab | none |
| `ducko-focus-contacts.sh` | Raise the Contacts window to the front, and fail unless it ends up there | none |
| `ducko-room-settings.sh` | Open the room's Room Settings window through its row's Room Settings…, or bring forward the one open, with its pending edits. Succeeds once the window (`room-settings-window-{room-jid}\|{account-jid}`) shows `room-settings-content`. A window it opens fails with `room-settings-error`, such as a configuration the server would not send. A window already open is brought forward whatever error it shows, since that comes from an earlier action, so Save can be retried or the window cancelled after a failed Save. Stops before opening the menu when the room is listed for more than one account, and when the room has a Room Settings window open on several accounts | `ROOM_JID` |
| `ducko-connect.sh` | Reconnect by restarting the app | none |
| `ducko-profile.sh` | Open the account's My Profile window from the Contact menu, or bring it forward when it is open, and wait until `profile-window\|{ACCOUNT_JID}` is the front window. Menu-bar items expose no identifier (each reads `menuAction:`), so it presses the one item with one account enabled, and the submenu item titled ACCOUNT_JID with more, which fails for an account shown by its display name. `retry` then presses Try Again (`profile-retry-button`), which shows after the profile could not be loaded | `ACCOUNT_JID [retry]` |
| `ducko-avatar.sh` | Upload an avatar image through the account's My Profile window, once the profile has loaded. Fills the Open panel like `ducko-attach.sh` and fails when it stays open. Its success line means only that the panel closed: the publish runs afterwards, and a refused or failed one shows as red text under the avatar in the photo section | `ACCOUNT_JID IMAGE_PATH` |
| `ducko-avatar-remove.sh` | Remove the current avatar through the account's My Profile window, once the profile has loaded. Fails when the profile has no photo. Its success line does not check the outcome: a failed removal shows the same red text under the avatar | `ACCOUNT_JID` |
| `ducko-preferences.sh` | Open Preferences (Settings) window via Cmd+, and raise it, failing unless it ends up in front | none |
| `ducko-preferences-tab.sh` | Switch to a specific tab in the Preferences window | `<General\|Accounts\|Chat\|Status\|Appearance\|Advanced>` |
| `ducko-status.sh` | Set presence status and optional status message from the header's status pull-down, typing the message into the Custom Status window its Custom… opens. The message step types with keystrokes, so the instance has to stay frontmost. Succeeds once the Custom Status window has closed and the pull-down shows the message, trimmed as the app trims it, or the status when no message is left. `offline` always shows Offline | `STATUS [MESSAGE]` (`STATUS`: available\|away\|xa\|dnd\|offline) |
| `ducko-status-menu.sh` | Set presence from the Status menu bar menu, or run its ⌘Y toggle / Custom… items. Custom… and Custom Away… open the Custom Status window | `<available\|away\|xa\|dnd\|offline\|toggle\|custom>` |
| `ducko-account-status.sh` | Set one account's status from its submenu in the menu-bar extra, leaving the other accounts alone (needs 2+ enabled accounts and Show Ducko in menu bar). Not covered by the integration suite. Read the result from `status-picker`'s value, such as `Available · 1 Away`. To confirm the presence went out, run the copy's CLI under the same profile as `roster list --account <uuid> --output json` for the other account, taking its UUID from `account list`. The fixture's alice and bob are subscribed to each other | `ACCOUNT <available\|away\|xa\|dnd\|offline>` (`ACCOUNT`: the account's label in the menu, its display name or else its JID. Only account submenus match, never a status row such as Away. Picks the submenu with that exact label, else the one containing it) |
| `ducko-bookmarks.sh` | Open the Bookmarks window from the File menu (⌘⇧B), from whichever window is in front, unless it is open already, and raise it. Succeeds once the window shows its Add Bookmark button | none |
| `ducko-add-bookmark.sh` | Add a bookmark via the Bookmarks window, opening it first. Pastes the room JID, which replaces the clipboard, and stops before adding when the address field does not hold it. Succeeds once the Add Bookmark sheet has closed and the bookmark's row has appeared, plain or account-qualified (see `bookmark-row-{jid}`), and fails with the sheet's error when it shows one. ACCOUNT picks the account in the sheet's account picker. The script turns `bookmark-autojoin-toggle` off unless `--autojoin` is given, since an auto-join bookmark joins the room on every connect and creates it when it does not exist. The app does not auto-join a room marked destroyed | `[--autojoin] ROOM_JID [NICKNAME] [ACCOUNT]` |
| `ducko-remove-bookmark.sh` | Remove a bookmark from the Bookmarks window, opening it first. Succeeds once the bookmark's row is gone, which happens after the server confirms the removal, and fails with the window's error when the removal failed, or when the window closes first. A room bookmarked on several accounts needs ACCOUNT_JID to pick the row, and for any other room passing it fails | `ROOM_JID [ACCOUNT_JID]` |
| `ducko-leave-room.sh` | Leave a room via context menu | `ROOM_JID` |
| `ducko-rejoin-room.sh` | Join a listed room you are not in via its context menu's Join, which a destroyed room lacks | `ROOM_JID` |
| `ducko-row-menu.sh` | Open a contact or room row's context menu and pick Pin/Unpin, Mute/Unmute, Move Up or Move Down. `ID` is the row's JID, or `{jid}\|{account-jid}` for a contact on more than one account. A contact shown in two groups uses its first row; a room listed for more than one account stops without opening a menu | `contact\|room ID pin\|unpin\|mute\|unmute\|move-up\|move-down` |
| `ducko-move-to-group.sh` | Change a contact's groups from their row's context menu: Move to Group ▸ GROUP, Add to Group ▸ GROUP with `--add` (holding Option), No Group with `--none`, or New Group… with `--new NAME`, typing NAME into the New Group window. A move leaves the group of the row it starts on: `--from GROUP` starts on the row under that group's header, expanding a collapsed section. Without it, the contact's first row in any section is used, expanding sections in turn, and a move or `--new` of a contact in several groups is refused as ambiguous. A group is picked by its exact title among the submenu's group items, so a group named like No Group is told apart from it. Refuses a pinned contact and a group the contact already has. Succeeds once the row's menu checks exactly the groups the change leaves them in, and fails with the text of `roster-notice` or `new-group-error` | `JID <GROUP\|--none\|--new NAME> [--from GROUP] [--add] [--account ACCOUNT_JID]` |
| `ducko-remove-room.sh` | Remove a room from the list via its context menu, keeping or deleting its history in the dialog. Stops before confirming when the room is listed for more than one account | `ROOM_JID keep\|delete` |
| `ducko-room-banner-rejoin.sh` | Press Rejoin in the active room tab's `room-membership-banner`. Prints whether the Join Room sheet opened (for a refused nickname or a needed password), with the room and nickname it filled in, whether the room field is fixed, and whether it shows a room list, which only the Join Room window has | none |
| `ducko-room-banner-join.sh` | Press Join… (`room-join-replacement-button`) in the banner of the active tab's destroyed room, and print the Join Room sheet it opens as `ducko-room-banner-rejoin.sh` does. Fails when no sheet opens. It leaves the sheet open, and `join-room-button` joins. A destroyed room has a replacement only when the destroy request named one. Neither the app nor the REPL's `/destroy` names one, so stage it with `room:destroy('NEW_ROOM_JID', 'REASON')` in a Lua chunk inside Prosody (the `/lume-vm` skill, Test servers) | none |
| `ducko-retract.sh` | Retract a message via context menu. A room message offers Retract only once the room has echoed it, and only in a room whose disco#info lists `urn:xmpp:sid:0`. Succeeds once the message shows as retracted. Fails while the retraction waits in `device-approval-bar`, and after 15 seconds otherwise, with the texts that appeared beside the message list since, such as the send error | `[TEXT]` (optional, matches message containing TEXT; default: last message) |
| `ducko-moderate.sh` | Moderate (remove) a message via context menu | `[TEXT]` (optional, matches message containing TEXT; default: last message) |
| `ducko-reveal.sh` | Choose Reveal in Finder in a message's context menu. The item is there only when a file of the message is on this Mac | `[TEXT]` (optional, matches message containing TEXT; default: last message) |
| `ducko-save-to-downloads.sh` | Choose Save to Downloads in a message's context menu, which saves every file of the message that was shared as a link. The item is absent when all its files are on this Mac. The success line means only that the item was chosen. Wait for the file in `~/Downloads`, where a taken name gets a number, or read the chat's send-error banner, which has no identifier | `[TEXT]` (optional, as for `ducko-reveal.sh`) |
| `ducko-file-menu.sh` | Shared by the two scripts above: right-click the message and choose the given menu item | `<menu item> <done-label> [TEXT]` |
| `ducko-open-picture.sh` | Click a picture (`attachment-picture`) and wait until Quick Look shows it. Close the panel with Escape before the next script. Fails for a picture that still waits for the reader's click (`attachment-load-image`) | `[TEXT]` (optional, matches the picture of the first message showing TEXT, e.g. the file name; default: the bottom-most picture) |
| `ducko-copy-code-block.sh` | Copy a code block through its "Copy Code" accessibility action and print what the clipboard then holds. Fails when the clipboard does not change. Targets `DUCKO_PID` when set, else the running `DuckoUITest` | `[TEXT]` (optional, matches the first code block whose code contains TEXT; default: last code block) |
| `ducko-encrypt.sh` | Open encryption menu, optionally toggle or open fingerprints. Without an argument the menu stays open. It also does when the script fails because the item is not there, such as `on` with encryption already on. Close it with Escape before typing or running the next script, since a Return can otherwise choose Disable Encryption | `[on\|off\|fingerprints]` (optional) |
| `ducko-device-approval.sh` | Trust or refuse a device from its row above the message field, in `device-approval-bar` or in the review of `left-out-members-bar`. It opens that review when the device has no row yet. `trust-all` trusts every undecided device of `device-approval-bar`, and fails when the bar lists only one device. Succeeds once the row shows the decision or is gone, and fails with the row's `device-problem-{JID}-{DEVICE_ID}` text. After the last decision, the app sends what waited by itself, so check the chat for it. Read the JID and the device IDs from the identifiers, a screenshot, or `ducko omemo devices` | `<trust\|refuse> JID DEVICE_ID`, or `trust-all` |
| `ducko-device-trust.sh` | Choose a device's trust from its pop-up (`trust-popup-{DEVICE_ID}`) in the open Device Fingerprints sheet, through `ducko_as_pick_popup_item`. Succeeds once the pop-up shows that trust, and fails with the device's `device-status-{DEVICE_ID}` caption, such as for a Verified whose fingerprint no longer matches the key | `DEVICE_ID TRUST` (`TRUST`: Verified\|Trusted\|"Not Trusted") |
| `ducko-omemo-reset.sh` | Reset OMEMO sessions. `all` opens Device Fingerprints… through `ducko-encrypt.sh`, so the sheet must be closed, presses Reset All Sessions…, confirms Reset Sessions, waits for the reset and closes the sheet with Done. It fails while the button is disabled (offline, or no device besides This Mac) or absent (a room). When `reset-all-sessions-error` shows, it fails with that text and leaves the sheet open. `device` chooses Reset Session in the device's pop-up in the open sheet, in any section, and prints the device's status caption. A reset with the contact's devices adds a `timeline-note` saying what it did, and a reset of one of the account's other devices adds none | `<all\|device> [DEVICE_ID]` (`DEVICE_ID` only, and required, for `device`) |
| `ducko-send-unencrypted.sh` | Press Send Unencrypted (`send-unencrypted-button`) in the active chat. Ducko never sends a request for unencrypted messages, and reads one only from a decrypted OMEMO 2 message, which no client available to the VM fixture sends, so leave scenarios that need the button to unit tests | none |
| `ducko-omemo-setup-retry.sh` | Press Try Again (`omemo-setup-retry-button`) in the active chat's encryption setup banner. Fails while the button is disabled (offline, or a retry already runs). Its success line means only that the press landed: the banner goes away once the attempt completes setup. When it fails again, the banner stays and "Trying…" turns back into Try Again. Staging the banner takes a chat with encryption on and a server that leaves the account's PubSub publishes unanswered or refuses them, such as a copy of the `/demo-screenshots` stub changed as the ducko-cli skill's [Stage a Session-Setup Failure](../ducko-cli/references/stub-server-smoke-testing.md) describes | none |
| `ducko-attach.sh` | Attach a file via the attachment button in chat. `ducko-file-panel.swift` fills the Open panel by posting key events to the panel's service process. A panel still open after the wait is cancelled, and the script fails. It succeeds once the file shows in `pending-attachments`, and fails with the error the app shows when it refuses the file. | `FILE_PATH` |
| `ducko-send-method.sh` | Print or choose how the queued files are sent | `[upload\|direct]` (optional) |
| `ducko-open-encrypted-file.sh` | Press the open button (`encrypted-file-open-button`) on an encrypted file's card in the active chat, the first one the window lists. Quick Look then shows the file. With a file name, wait up to 30 seconds for that file in `~/Downloads` and print its path. A taken name gets a number, so move an earlier copy away first. Staging the card takes a stored encrypted row whose attachment is an `aesgcm://` link to a reachable HTTPS server holding the encrypted file, such as one from a legacy OMEMO contact | `[FILE_NAME]` |
| `ducko-stop-transfer.sh` | Press the stop button (`stop-direct-transfer-button`) on an upload or a direct transfer in the active chat | `[TEXT]` (optional, matches the transfer whose bubble shows TEXT, e.g. the file name; default: the bottom-most transfer under way) |
| `ducko-retry-transfer.sh` | Press Retry (`retry-transfer-button`) on a failed upload or direct send in the active chat | `[TEXT]` (optional, as for `ducko-stop-transfer.sh`; default: the bottom-most failed transfer) |
| `ducko-remove-transfer.sh` | Press Remove (`remove-transfer-button`) on a failed upload in the active chat | `[TEXT]` (optional, as for `ducko-stop-transfer.sh`; default: the bottom-most failed upload) |
| `ducko-transfer-button.sh` | Shared by the three scripts above and `ducko-open-picture.sh`: press the button with the given identifier, and print `<done-label>` once it is pressed | `<identifier> <done-label> [TEXT]` |
| `ducko-change-nickname.sh` | Change MUC nickname via participant sidebar context menu, in the Change Nickname sheet. Succeeds once the sidebar lists the new nickname in place of the old one, and fails with the sheet's error, such as the room's refusal | `NICKNAME` |
| `ducko-private-message.sh` | Send a MUC private message via the participant sidebar context menu | `NICKNAME` |
| `ducko-room-topic.sh` | View or set the room topic. Setting succeeds once the banner shows the topic, trimmed as the app trims it, or "No topic set" for an empty one, which clears the topic. Where the user can't change the topic, the script fails with "room-topic-edit-button not found". When the topic could not be sent, or the room refused it, the script cancels the editing and fails. It refuses a topic with a line break | `[TEXT]` (optional; no args prints current topic) |
| `ducko-call.sh` | Press Call in the active chat's header. Succeeds once the call is placed, when its bubble shows `call-hang-up`, which does not mean that the contact answered. Fails when the header offers no call, while another call is under way, and when the contact's call rings. One of theirs that waits without ringing is answered. When Ducko asks whether someone outside the contacts may learn the IP address, `--direct` presses Call Anyway, and without it the script cancels the question and fails. Needs microphone access, or the app started with `DUCKO_CALL_SYNTHETIC_MEDIA=1` | `[--direct]` |
| `ducko-call-answer.sh` | Accept or decline the call that rings in the incoming call panel, waiting up to 5 seconds for it, without bringing Ducko to the front. `accept` succeeds once the call's item in the menu bar shows that it connected, and fails with the reason the panel gives, or when the call ends first. When the panel asks whether the caller may learn the IP address, `--direct` agrees. Without it the script fails and leaves the question open, for a second run with `--direct` or `decline`. `decline` succeeds once the panel is gone | `accept [--direct]\|decline` |
| `ducko-call-camera.sh` | Work the camera from the running call's bubble in the active chat. `on` opens the preview, picks CAMERA in it when given, and presses Turn On Camera once the picture runs. It succeeds once the button offers to turn the camera off, which does not mean that the other app takes the picture. `off` turns it off, `choose` switches the camera that is on, and `show` presses Show Video and waits for the Video window. CAMERA is an item's title, such as "System Default". Start the app with `DUCKO_CALL_SYNTHETIC_MEDIA=1` for cameras in the VM | `on [CAMERA]\|off\|choose CAMERA\|show` |
| `ducko-call-share.sh` | Share the screen from the running call's bubble in the active chat, or stop sharing. `on` succeeds once the call's item in the menu bar says that something is shared, which does not mean that the other app shows it. An app started with `DUCKO_CALL_SYNTHETIC_MEDIA=1` shares a drawn display at once. With `except-screen`, macOS asks what to share, and the choice has to be clicked within 20 seconds. When Ducko asks whether the screen may replace the camera, `--replace-camera` agrees. Without it the script cancels the question and fails | `on [--replace-camera]\|off` |
| `ducko-channel-search.sh` | Search the room directory from the Join Room window, opening or raising it with ⌘⇧N: type the query into `channel-search-field` and press Return. Prints the JID of each room found, or `0 results`, once `channel-search-status` has settled. Fails with the rate-limit notice or the search's error, and when Return started no search | `QUERY` |
| `ducko-connection-info.sh` | Open Connection Info with Details… in an account's Connection row in Preferences > Accounts (needs the account connected over TLS) and wait for the sheet, or close it with the shared PID-targeted Swift AX helper | `[open [ACCOUNT_JID]\|close]` (`ACCOUNT_JID` defaults to the first account); close targets `DUCKO_PID` when set, else the running `DuckoUITest` |
| `ducko-sign-in-security.sh` | Answer the Sign-In Refused alert on Contacts: `dont-allow` presses Don't Allow, `allow` presses Allow Sending Password… and then Allow and Sign In. Succeeds once Contacts shows no dialog. An allowance that fails to save leaves the Could Not Allow Sending the Password alert open, with the reason and an OK button. The script then reports that a dialog is still shown. To stage the alert, add the `/ducko-cli` stub server's account as that skill's stub reference shows, but leave PLAIN off with `ducko account set <jid> --no-require-tls --no-allow-plain` | `<dont-allow\|allow>` |
| `ducko-browser-sign-in.sh` | Press a sign-in-through-the-browser control and wait for the system's "Wants to Use … to Sign In" alert, which `UserNotificationCenter` shows. The script leaves the alert open, so answer it with `vm ax press UserNotificationCenter Cancel`. `login JID` enters the address on the Login tab, which `ducko-select-mode.sh Login` must select first when Welcome opened on Import. It then waits up to 15 seconds for the button, which shows only once the app's check finds that the server offers browser sign-in, and fails with "server does not offer browser sign-in" when it never shows. `add JID` enters it in Add Account, which shows the button whether or not the server offers browser sign-in. `detail [JID]` uses the bottom row of a browser account's detail, and `switch [JID]` expands Advanced in a password account's detail and uses its Sign-in row and confirmation. `start` and `later` answer the Sign In Again alert on Contacts, and `later` succeeds once Contacts shows no dialog. The provider's login is not scripted. To stage the alert, revoke the account's grant at the provider. Then set `expires_at` in the account's `secret:sso-grant:<jid>` entry (base64-encoded JSON) in the profile's `credentials.json` to the past, and reconnect | `<login\|add\|detail\|switch\|later\|start> [JID]` |
| `ducko-register.sh` | Register a new account via in-band registration and wait for the outcome: registered and signed in, the server's own form shown, because it asks for more or refused the registration (it then names `ducko-register-fields.sh`), or the window's error | `SERVER USERNAME PASSWORD [EMAIL]` |
| `ducko-register-fields.sh` | Use after `ducko-register.sh` reported the server's form. `fill` types each value into the field of that name (`registration-{name}-field`, else `data-form-field-{name}`), presses the sheet's Register and waits for the account, the server's refusal over a fresh form, or the window's error. `redirect` prints the address of the page the server sends the user to. `captcha` prints whether each CAPTCHA element is shown, with its vertical position. The elements are `registration-captcha-image`, `registration-captcha-image-link`, `registration-captcha-fallback-link`, `registration-captcha-unanswerable` and the `data-form-field-{VAR}` row (default `ocr`). It then prints the image's role, description and title (System Events reports the description as none on macOS 27) | `fill [NAME VALUE]...`, `redirect` or `captcha [VAR]` |
| `ducko-blocked-contacts.sh` | `open` opens the Blocked Contacts sheet with Manage… in an account's Blocked contacts row in Preferences > Accounts and waits for its list (needs a connected account). On the open sheet, `list` prints its entries, `add` blocks an address and waits for its row, and `remove` presses the entry's Unblock and waits for the row to go. A failed change reports the sheet's error | `<open [ACCOUNT_JID]\|list\|add JID\|remove JID>` (`ACCOUNT_JID` defaults to the first account) |
| `ducko-change-password.sh` | Change an account's password with Change Password… in its detail in Preferences > Accounts (needs a connected account that signs in with a password). Succeeds once the sheet has closed, and fails with the sheet's error | `NEW_PASSWORD [ACCOUNT_JID]` (`ACCOUNT_JID` defaults to the first account) |
| `ducko-account-setting.sh` | Change one setting in an account's detail in Preferences > Accounts, where it saves in place, expanding Advanced for `endpoint`, `resource`, `require-tls` and `allow-plain`. A text field is typed and committed with Return, and a toggle is clicked unless it already shows the value. Checks 1.5 seconds after the change, and succeeds when the detail shows no `account-settings-error` and a toggle still shows the value, since a failed save turns it back. Fails with the text of `account-port-error`. With a saved server, `:PORT` clears both and saves Automatic, since clearing Server clears the port too | `ACCOUNT_JID <display-name\|endpoint\|resource\|enabled\|connect-on-launch\|require-tls\|allow-plain> VALUE` (`ACCOUNT_JID` "" for the first account; `endpoint` takes `SERVER`, `SERVER:PORT`, `:PORT` or ""; the toggles take `on\|off`) |
| `ducko-account-detail.sh` | Print the Connection, Blocked contacts and Server contact texts of an account's detail, and whether Unregister Account…, Change Password… and Manage… are enabled (Change Password… reads `absent` for a browser account, and Server contact `not shown` while not connected). Waits for the Server contact row to load. Presses nothing | `[ACCOUNT_JID]` (default: the first account) |
| `ducko-server-info.sh` | `show` prints an account's Server contact row and whether its Details… shows, `details` presses Details… and waits for `server-info-content`, and `close` closes Server Info with the shared PID-targeted Swift AX helper. Needs a connected account | `<show\|details\|close> [ACCOUNT_JID]` (`ACCOUNT_JID` not for `close`; default: the first account) |
| `ducko-move-account.sh` | Move an account one place up or down in Preferences ▸ Accounts through its row's context menu. Succeeds once the list shows the account at its new place, and prints the accounts in their new order. Fails when the item is greyed out, as Move Up is on the first account and Move Down on the last | `ACCOUNT_JID <up\|down>` |
| `ducko-toggle-preference.sh` | Toggle any preference checkbox by identifier. For `requireTLSToggle` and `allowPlainToggle`, which sit under the account detail's collapsed Advanced, use `ducko-account-setting.sh require-tls\|allow-plain`, which expands Advanced first | `IDENTIFIER` (e.g., chatStatesToggle, encryptByDefaultToggle, tofuToggle, contacts-compact-toggle) |
| `ducko-menu-bar.sh` | Toggle menu bar icon visibility in General preferences | none |
| `ducko-link-handler.sh` | Read or change the Default XMPP app pop-up in General preferences. `show` prints the app it shows, or `no row`. `use` chooses the `DuckoUITest` copy, waits up to 10 seconds until the pop-up shows it, and prints the same. It fails when macOS refuses the change and the pop-up goes back. `stage-other` builds a stand-in app, `DuckoLinkStandIn`, through `ducko-link-handler.swift` and makes it the default for `xmpp:` links, since the row shows only while another app can open them too. The stand-in stays open once a link reached it, so `vm sh 'pgrep -fl DuckoLinkStandIn.app'` tells whether one did. To send a link to whichever app is the default, run `vm gui 'open "LINK"'`, with the copy already running when that is the copy. `clean` quits and removes it. The setting is the user's, not the profile's, so the script runs only in the VM, even with `DUCKO_UI_HOST=1` | `[show\|use\|stage-other\|clean]` (default: `show`) |
| `ducko-edit-profile.sh` | Open the account's My Profile window with `ducko-profile.sh`, wait for the profile to load, edit fields, and optionally save. An empty value clears its field. `--email` and `--phone` set the first entry, in the main card. `--given`, `--family`, `--org`, `--title` and `--add-email` need More Details, which the script expands first through `ducko-profile-details.swift`. `--add-email` presses Add Email there and leaves the new entry blank, which Save leaves out. With no email stored, that blank entry is the main card's Email, so a blank second entry needs `--email` first. Fails with the window's error when the profile could not be loaded. With `--save`, succeeds once the window has closed, and fails with the window's error | `ACCOUNT_JID [--fullname NAME] [--nickname NICK] [--email EMAIL] [--phone PHONE] [--given NAME] [--family NAME] [--org ORG] [--title TITLE] [--add-email] [--save]` |
| `ducko-dismiss-roster-notice.sh` | Dismiss a persistent roster outcome notice using the Swift AX helper; targets `DUCKO_PID` when set, else the running `DuckoUITest` | `[contacts\|info]` |
| `ducko-remove-contact.sh` | Remove a contact via context menu and confirm | `JID` |
| `ducko-block-contact.sh` | Block or unblock a contact through its row's context menu. `block` picks Block… (`contact-context-block`) and confirms Block in the dialog, and `unblock` picks Unblock (`contact-context-unblock`), which acts at once. Succeeds once the row's value starts with "Blocked", or no longer does, which happens after the server confirms. Fails with the text of `roster-notice` when one appears. Refuses while the Contacts window already shows a `roster-notice` or a dialog. `ID` is the row's JID, or `{jid}\|{account-jid}` for a contact on more than one account, matched exactly. A contact shown in two groups uses its first row | `block\|unblock ID` |
| `ducko-contact-menu.sh` | Select a contact row, then run a Contact menu-bar command on it (`remove` confirms) | `JID <get-info\|history\|send-file\|remove>` |
| `ducko-toggle-contacts.sh` | Toggle the Contacts window via Window ▸ Hide/Show Contact List (⌘/) | none |
| `ducko-contact-info.sh` | Open the Contact Info window from the contact's row via its context menu, wait for the window (`contact-info-window-{jid}\|{account-jid}`), then optionally act in it. `--account` picks the row and the window for a JID in the contacts of several accounts, and fails for any other JID. The JID and the account are matched exactly, and a lookup that matches more than one stops the script before it acts. Each action succeeds once the window shows its outcome. For `block`, `remove` and `edit`, that happens after the server confirms. `block` confirms a Block, or presses Unblock, and waits for the button to read the other way. `remove` confirms and waits until neither `contact-info-status` nor Remove from Contacts… shows. `share-status` waits for `contact-info-status` to say they see your status, or for `contact-info-status-lines` to say they can see it as soon as they ask. `ask-to-see` waits for `contact-info-status` to say you see theirs, or for the lines to say your request is waiting. `edit` presses Edit…, types NAME, picks GROUP when given (an existing group, or None for no group), presses Done, and waits until editing ends with `contact-info-name` showing NAME on one line, each run of whitespace as one space, and, when GROUP was given, `contact-info-group` showing GROUP. A NAME that is empty once trimmed saves no name. A NAME that holds a line break or other whitespace the row shows differently is pasted, which replaces the clipboard. For a line break use U+2028 (`$'Bob\xe2\x80\xa8Builder'`): Prosody returns a line feed as a space, and the app then reports that the contact list differs from the request. A group named New Group… stops `edit`, and a group named None cannot be picked. The actions refuse while `contact-info-roster-notice` shows, and fail with its text when one appears. A window that closes fails the action | `[--account ACCOUNT_JID] JID [block\|remove\|share-status\|ask-to-see\|edit NAME [GROUP]]` |
| `ducko-chat-tabs.sh` | List, select, close, cycle, or move bottom chat tabs, or close all chats. `list` prints every tab in order, those scrolled out of view included. `select`, `next` and `previous` raise the chat window first. `move-left` and `move-right` move a tab one place, wait until the order has changed and print it. With a JID they perform the tab's named action, also for a tab out of view. Without one they raise the chat window and click the Window menu item for the selected tab. They fail for a tab already at that end. A JID is a tab identity as `list` prints it, and one without the account picks the first tab for that JID | `<list\|select\|close\|next\|previous\|move-left\|move-right\|close-all> [JID]` |
| `ducko-tab-menu.sh` | Pick an item of a chat tab's context menu: Close Tab, Move Tab Left, or Move Tab Right. Fails for a move the menu leaves out, as for a tab already at that end. Its success line does not check that the tab moved or closed. JID as for `ducko-chat-tabs.sh` | `JID ITEM` |
| `ducko-drag-tab.sh` | Drag a tab with posted mouse events, which move the pointer, and print the order after the release. `before` and `after` drop it directly beside the tab for TARGET_JID, and fail when either tab is not fully in view. `hold-start` and `hold-end` hold it at the start or end of the bar, which scrolls the bar while tabs are hidden there. Without SECONDS they release it once it is the first or last tab, and fail when that takes more than 30 seconds. With SECONDS they hold it for exactly that long, wherever it then is. They fail when the tab is not fully in view. All four fail when the tab is already there. JIDs as for `ducko-chat-tabs.sh`. `ducko-drag-tab.swift` posts the events | `JID before\|after TARGET_JID` or `JID hold-start\|hold-end [SECONDS]` |
| `ducko-chat-header.sh` | Click a chat-header toolbar button (Profile info / History) | `<info\|history>` |
| `ducko-message-list.sh` | Press the jump button (`jump-to-newest`) in the active chat's message list. Fails while the list is at the newest message, where the button is absent | `jump` |
| `ducko-invite-user.sh` | Invite a user to a room through its row's Invite User…, in the room's Invite window (`invite-window-{room-jid}\|{account-jid}`). Succeeds once that window has closed, which says that the invitation was sent, not that it arrived. One that comes back shows in `roster-notice`, and one the server drops shows nowhere. Fails with the window's error. Stops before opening the menu when the room is listed for more than one account, and when the room has an Invite window open on several accounts | `ROOM_JID INVITEE_JID` |
| `ducko-destroy-room.sh` | Destroy a room from its Room Settings window, opening it first: Destroy Room…, then "Destroy Room Only" (`keep`) or "Destroy Room and Delete Chat History" (`delete`) in the dialog. Succeeds once the window has closed, and fails with `room-settings-error`, which keeps the window open. It does not read `roster-notice`, where a bookmark or history that could not be updated shows. Refuses while more than one `DuckoUITest` runs or the window already shows a dialog. Use a throwaway room | `ROOM_JID keep\|delete` |
| `ducko-room-config-save.sh` | Save the room's Room Settings window, or close it with `--cancel`, opening it first or bringing forward the one open with its pending edits. Save is pressed by `room-settings-save`, else by its title, else with Return in the raised window. Succeeds once the window has closed, and fails with `room-settings-error`, or when Save is disabled. Cancel on a room the app just created unlocks it with the server's defaults | `ROOM_JID [--cancel]` |
| `ducko-room-settings-tab.sh` | Switch to a tab in the room's Room Settings window, opening it first or bringing forward the one open with its pending edits, through `ducko-room-settings.sh`. `--more-options` also expands Access's More Options. A section without a disclosure triangle toggles from its header, so pass `--more-options` once per window | `ROOM_JID <General\|Access\|Members> [--more-options]` (`--more-options` only with Access) |
| `ducko-room-setting.sh` | Set one row of the room's Room Settings window, opening the window and switching to the row's tab first, through `ducko-room-settings-tab.sh`. The change waits for Save (`ducko-room-config-save.sh`). Succeeds once the row shows the value; a password is typed into a secure field, which cannot be read back | `ROOM_JID <who-can-join\|password\|language> VALUE` (`who-can-join`: `anyone\|members-only`; `password`: the password or "" for none, which presses `room-settings-remove-password` while the row offers it; `language`: the pop-up item's title, such as `English` or `None`) |
| `ducko-set-affiliation.sh` | Pick a role in the Members tab of the room's Room Settings window, opening it and the tab first. A JID without a row is added with Address and Add first, as Member. `remove` (or `none`) on an address added since the window loaded drops its row, and succeeds once the row has gone. `--save` then saves the window and `--cancel` closes it unsaved, through `ducko-room-config-save.sh`; without either the change stays pending. Fails with `affiliation-error`, such as an invalid address or the member lists' load error | `ROOM_JID JID <owner\|admin\|member\|banned\|remove\|none> [--save\|--cancel]` |
| `ducko-stop.sh` | End the `DuckoUITest` copy this checkout launched with a signal, forcing it after 10 seconds, and fail when it survives. Leaves every other Ducko running, including a `/preview` instance and the integration suites' bundle | none |
| `ducko-window-id.sh` | Print the window ID of the frontmost `DuckoUITest` window, read from the window list by PID (`DUCKO_PID` when set). Used by other scripts | none |

## When the app hangs

When accessibility calls hang but the app is idle, check first for a leftover panel or open context menu (see Notes). When the app spins at 100% CPU, run `vm sh 'sample DuckoUITest 5'` and read the main thread's stack before reasoning from the code.

A main thread stuck in `NSAccessibilityPostNotificationForObservedElementWithUserInfo` → `NSHostingView.accessibilityNodes` → `AG::Graph::print_cycle` means a control posted an accessibility notification from inside a SwiftUI update. Treat it as an app bug even when a full accessibility walk (`peekaboo see`, a dump of a window's entire contents) set it off: VoiceOver or any other accessibility client watching the window sets it off the same way. Look for a control whose value changes during that update, such as a determinate `ProgressView`, and draw the value with `ProgressBar` (`Sources/DuckoUI/Shared/ProgressBar.swift`) instead.

When reproducing a hang, use a profile whose chat holds realistic history, with many rows. An empty chat and a throwaway app hosting the same view can both run clean while the real chat hangs.

## Workflow

Each workflow runs its scripts in the VM through `vm ui`. Define `vm` in every Bash call that uses it, since shell functions do not carry between calls. Where the session refuses a function definition, call `zsh Skills/lume-vm/scripts/vm.sh` directly, one command per call, and carry over what a block holds for all of its commands, such as an exported `DUCKO_PROFILE` and a stop when a step fails. Screenshots named without a path land in the host's `.build/vm-exchange/ducko-ui/`, where the Read tool opens them. When several steps must run in one guest command, such as within a Prosody pause that must stay under 30 seconds (the `/lume-vm` skill's Test servers), run `vm sync` first, then call the build folder's scripts (`/Users/lume/work/ducko/Skills/ducko-ui/scripts/`) through `vm gui` by path or with `bash`, never `zsh`: their helpers are bash. Export `DUCKO_UI_OUTPUT_DIR="/Volumes/My Shared Files/vm-exchange/ducko-ui"`, and `DUCKO_PROFILE` when the run uses one, as `vm ui` does. Such a command neither copies the tree nor holds the guest run lock.

### Fresh install E2E test

For first-time setup when no account exists:

**Complete the Welcome screen first.** On a fresh profile the first-run Welcome onboarding window holds key/first-responder status. Contact-list actions like Remove Contact… are gated behind a focus check (Contacts must be the key window), and synthetic automation can't force that focus while Welcome is up — so contact/chat steps silently fail until Welcome is gone. Welcome can't simply be dismissed; you must *complete* it by logging in through it, or keep it from appearing by seeding the profile's account from the CLI (see Notes). The Welcome screen opens on **Login**, which `ducko-login.sh` assumes. It opens on **Import** instead, with an Import segment, whenever the VM holds Adium data, such as a seed `ducko-import-account.sh seed` left behind. Then select Login with `ducko-select-mode.sh Login` first.

The Welcome scripts (`ducko-login.sh`, `ducko-register.sh`, `ducko-register-fields.sh`, `ducko-import.sh`) walk the Welcome window via the recursive `findByAttr` handler (like `ducko-select-mode.sh`) and wait for the outcome, so a missing field or a refused sign-in reports an error instead of false success. `UILoginTests` covers the login screen's identifiers, that it opens on Login, and the wrong-password error, through the test harness's Swift AX helpers rather than these scripts. The register and import segments and the Import from Adium window have no integration test, so nothing but the scripts' own construction checks their traversal and outcome waits.

```bash
vm() { zsh Skills/lume-vm/scripts/vm.sh "$@"; }

# 1. Launch
vm ui ducko-launch.sh

# 2. Log in through Welcome (fresh install only). With Adium data in the VM, select Login first (see above).
vm ui ducko-login.sh "alice@ducko.test" "ALICE_FIXTURE_PASSWORD"

# 3. Screenshot to verify contact list
vm ui ducko-screenshot.sh "after-login.png"

# 4. Start a conversation (opens a chat window)
vm ui ducko-new-chat.sh "bob@ducko.test"

# 5. Send messages in the chat window
vm ui ducko-send.sh "Hello from Ducko!"
vm ui ducko-send.sh "Testing 1-2-3"

# 6. Screenshot to verify
vm ui ducko-screenshot.sh "after-messages.png"

# 7. Cleanup
vm ui ducko-stop.sh
```

### Relaunch E2E test (existing account)

When an account already exists with Connect on Launch on, as after a GUI login, the app auto-connects on launch using its stored credentials. No login step needed:

```bash
vm() { zsh Skills/lume-vm/scripts/vm.sh "$@"; }

# 1. Launch (auto-connects, shows the contact list, plus the chat window if it was open at quit)
vm ui ducko-launch.sh

# 2. Screenshot to verify the contact list. Raise it first, since a restored chat window can be in front.
vm ui ducko-focus-contacts.sh
vm ui ducko-screenshot.sh "after-relaunch.png"

# 3. Start a chat and send a message
vm ui ducko-new-chat.sh "bob@ducko.test"
vm ui ducko-send.sh "Relaunch test message"

# 4. Cleanup
vm ui ducko-stop.sh
```

### Quick message test (chat window already open)

```bash
vm() { zsh Skills/lume-vm/scripts/vm.sh "$@"; }
vm ui ducko-send.sh "Quick test message"
vm ui ducko-screenshot.sh
```

### Chat UI polish test (message grouping, search, reply)

Tests message grouping, find bar, reply compose bar, and context menu:

```bash
vm() { zsh Skills/lume-vm/scripts/vm.sh "$@"; }

# 1. Launch and open a chat
vm ui ducko-launch.sh
vm ui ducko-new-chat.sh "bob@ducko.test"

# 2. Send grouped messages (within the 2-min window: tighter spacing, each bubble keeps its own time)
vm ui ducko-send.sh "Message one"
vm ui ducko-send.sh "Message two"
vm ui ducko-send.sh "Message three"
vm ui ducko-screenshot.sh "grouped-messages.png"

# 3. Test Cmd+F search
vm ui ducko-search.sh "Message two"
vm ui ducko-screenshot.sh "search-results.png"
vm ui ducko-search.sh  # toggle search off

# 4. Test reply compose bar
vm ui ducko-reply.sh "Message one"
vm ui ducko-screenshot.sh "reply-bar.png"

# 5. Cleanup
vm ui ducko-stop.sh
```

### Contact list sort/filter test

Tests sort modes and hide-offline toggle:

```bash
vm() { zsh Skills/lume-vm/scripts/vm.sh "$@"; }

# 1. Launch
vm ui ducko-launch.sh

# 2. Open sort menu (visual verification)
vm ui ducko-sort.sh
vm ui ducko-screenshot.sh "sort-menu.png"

# 3. Select a sort mode
vm ui ducko-sort.sh byStatus
vm ui ducko-screenshot.sh "sorted-by-status.png"

# 4. Toggle hide offline
vm ui ducko-sort.sh hideOffline
vm ui ducko-screenshot.sh "hide-offline.png"

# 5. Cleanup
vm ui ducko-stop.sh
```

### MUC (Group Chat) test

Tests MUC features — join room, send group message, toggle participant sidebar:

```bash
vm() { zsh Skills/lume-vm/scripts/vm.sh "$@"; }

# 1. Launch
vm ui ducko-launch.sh

# 2. Join a room (opens the Join Room window, fills fields, joins)
# The room appears in the "Rooms" section of the contact list
# and a chat window opens automatically. A room new to the server also
# opens its Room Settings window, which keeps the room locked to others
# until it is saved or closed (ducko-room-config-save.sh, with --cancel for
# the server's defaults). Unless "Keep room when everyone leaves" was turned on,
# the room is temporary: it is gone once everyone has left or the server restarts,
# and after a relaunch its row can read "Refused: The requested item was not
# found". For a room that outlasts a relaunch, use the seeded
# lobby@conference.ducko.test, unless the test needs to own the room.
vm ui ducko-join-room.sh "room@conference.ducko.test" "mynick"
# A new room's settings are in front of its chat, so save them first. Leave this out for a room that existed.
vm ui ducko-room-config-save.sh "room@conference.ducko.test"

# 3. Screenshot the room chat
# Shows: room subject banner, sender nicknames (color-coded),
# participant sidebar toggle button (person.2 icon) in header
vm ui ducko-screenshot.sh "muc-joined.png"

# 4. Send a group message
vm ui ducko-send.sh "Hello room!"
vm ui ducko-screenshot.sh "muc-chat.png"

# 5. Toggle participant sidebar
# Shows occupants grouped by affiliation (Owner, Admin, Member, etc.)
vm ui ducko-toggle-sidebar.sh
vm ui ducko-screenshot.sh "muc-sidebar.png"

# 6. Verify Rooms section in contact list
vm ui ducko-focus-contacts.sh
vm ui ducko-screenshot.sh "muc-rooms-section.png"

# 7. Cleanup
vm ui ducko-stop.sh
```

### Room settings test

Tests the Room Settings window — tabs, More Options, a setting, a role change, Save:

```bash
vm() { zsh Skills/lume-vm/scripts/vm.sh "$@"; }
ROOM="room@conference.ducko.test"

# 1. Launch and join a room you own. A join that creates the room leaves its Room Settings window in front.
#    ducko-room-settings.sh waits until that window has loaded, or opens it for a room that existed
vm ui ducko-launch.sh
vm ui ducko-join-room.sh "$ROOM" "mynick"
vm ui ducko-room-settings.sh "$ROOM"

# 2. Screenshot the General tab, then Access with More Options expanded
vm ui ducko-screenshot.sh "room-settings-general.png"
vm ui ducko-room-settings-tab.sh "$ROOM" Access --more-options
vm ui ducko-screenshot.sh "room-settings-access.png"

# 3. Make the room members-only and add a member; both wait for Save
vm ui ducko-room-setting.sh "$ROOM" who-can-join members-only
vm ui ducko-set-affiliation.sh "$ROOM" "CHAT_PARTNER_JID" member
vm ui ducko-screenshot.sh "room-settings-members.png"

# 4. Save, which sends the configuration, then the role change, and closes the window
vm ui ducko-room-config-save.sh "$ROOM"

# 5. Cleanup
vm ui ducko-stop.sh
```

### Preferences window test

Tests the Preferences window — open via Cmd+,, navigate tabs, verify account management:

```bash
vm() { zsh Skills/lume-vm/scripts/vm.sh "$@"; }

# 1. Launch
vm ui ducko-launch.sh

# 2. Open Preferences (Cmd+,)
vm ui ducko-preferences.sh

# 3. Screenshot to verify preferences window (opens on the last-viewed pane)
vm ui ducko-screenshot.sh "preferences-initial.png"

# 4. Navigate to Accounts tab
vm ui ducko-preferences-tab.sh Accounts
vm ui ducko-screenshot.sh "preferences-accounts.png"

# 5. Navigate to Chat tab (chat states toggle)
vm ui ducko-preferences-tab.sh Chat
vm ui ducko-screenshot.sh "preferences-chat.png"

# 6. Navigate to Appearance tab (contact-list compact rows and sizing)
vm ui ducko-preferences-tab.sh Appearance
vm ui ducko-screenshot.sh "preferences-appearance.png"

# 7. Navigate to Advanced tab
vm ui ducko-preferences-tab.sh Advanced
vm ui ducko-screenshot.sh "preferences-advanced.png"

# 8. Cleanup
vm ui ducko-stop.sh
```

### Profile editing test

Tests the vCard profile editing flow — open the My Profile window, edit, save, reopen:

```bash
vm() { zsh Skills/lume-vm/scripts/vm.sh "$@"; }

# 1. Launch (account must exist)
vm ui ducko-launch.sh

# 2. Open the account's My Profile window from the Contact menu. More Details starts closed.
vm ui ducko-profile.sh "alice@ducko.test"
vm ui ducko-screenshot.sh "profile-edit.png"

# 3. Edit main-card fields and one under More Details, add a blank second email, and save. Save closes the window.
#    The fixture's alice has no email, so --email gives the blank entry a first one to follow.
vm ui ducko-edit-profile.sh "alice@ducko.test" --fullname "Alice Example" --email "alice@example.org" --org "Ducko" --add-email --save

# 4. Reopen to check the saved values. The blank email was left out.
vm ui ducko-profile.sh "alice@ducko.test"
vm ui ducko-screenshot.sh "profile-saved.png"

# 5. Cleanup
vm ui ducko-stop.sh
```

With the account offline, the window shows why the profile could not be loaded in `profile-error`, Save stays disabled, and `ducko-edit-profile.sh` fails with that error. After reconnecting, `ducko-profile.sh "alice@ducko.test" retry` presses Try Again.

### Avatar upload/remove test

Tests avatar upload and removal via the My Profile window:

```bash
vm() { zsh Skills/lume-vm/scripts/vm.sh "$@"; }

# 1. Launch
vm ui ducko-launch.sh

# 2. Upload avatar. Once the progress indicator in Change Photo… is gone, check that the preview shows the picture
#    and no error shows under the buttons.
vm ui ducko-avatar.sh "alice@ducko.test" "/path/to/test-image.png"
vm ui ducko-screenshot.sh "avatar-uploaded.png"

# 3. Remove avatar, then check the photo section the same way: the placeholder again and no error.
vm ui ducko-avatar-remove.sh "alice@ducko.test"
vm ui ducko-screenshot.sh "avatar-removed.png"

# 4. Cleanup
vm ui ducko-stop.sh
```

### Device trust management test

Tests OMEMO encryption UI — encryption menu, device fingerprints sheet, and trust actions:

```bash
vm() { zsh Skills/lume-vm/scripts/vm.sh "$@"; }

# 1. Launch and open a chat
vm ui ducko-launch.sh
vm ui ducko-new-chat.sh "bob@ducko.test"

# 2. Screenshot to verify encryption menu button in chat header
vm ui ducko-screenshot.sh "encryption-menu.png"

# 3. Open the device fingerprints sheet via the encryption menu
vm ui ducko-encrypt.sh fingerprints
vm ui ducko-screenshot.sh "device-fingerprints.png"

# 4. Each device row other than This Mac has a trust-popup-{deviceID}, which shows Not Decided until a trust is chosen
vm ui ducko-screenshot.sh "device-trust-status.png"

# 5. Test encryption preference toggles
vm ui ducko-preferences.sh
vm ui ducko-preferences-tab.sh Chat
vm ui ducko-screenshot.sh "encryption-preferences.png"

# 6. Cleanup
vm ui ducko-stop.sh
```

### Presence/status test

Tests setting presence status and status message:

```bash
vm() { zsh Skills/lume-vm/scripts/vm.sh "$@"; }

# 1. Launch
vm ui ducko-launch.sh

# 2. Set status to Away
vm ui ducko-status-menu.sh away
vm ui ducko-screenshot.sh "status-away.png"

# 3. Set status with a message
vm ui ducko-status.sh dnd "In a meeting"
vm ui ducko-screenshot.sh "status-dnd-message.png"

# 4. Back to Available
vm ui ducko-status-menu.sh available
vm ui ducko-screenshot.sh "status-available.png"

# 5. Cleanup
vm ui ducko-stop.sh
```

### Bookmarks management test

Tests bookmark lifecycle — open bookmarks, add, verify, remove:

```bash
vm() { zsh Skills/lume-vm/scripts/vm.sh "$@"; }

# 1. Launch
vm ui ducko-launch.sh

# 2. Open bookmarks
vm ui ducko-bookmarks.sh
vm ui ducko-screenshot.sh "bookmarks-list.png"

# 3. Add a bookmark
vm ui ducko-add-bookmark.sh "room@conference.ducko.test" "mynick"
vm ui ducko-screenshot.sh "bookmark-added.png"

# 4. Remove the bookmark
vm ui ducko-remove-bookmark.sh "room@conference.ducko.test"

# 5. Cleanup
vm ui ducko-stop.sh
```

### Message retraction test

Tests sending and retracting a message:

```bash
vm() { zsh Skills/lume-vm/scripts/vm.sh "$@"; }

# 1. Launch and open a chat
vm ui ducko-launch.sh
vm ui ducko-new-chat.sh "bob@ducko.test"

# 2. Send a message
vm ui ducko-send.sh "This message will be retracted"
vm ui ducko-screenshot.sh "before-retract.png"

# 3. Retract the message
vm ui ducko-retract.sh "This message will be retracted"
vm ui ducko-screenshot.sh "after-retract.png"

# 4. Cleanup
vm ui ducko-stop.sh
```

### OMEMO encryption test

Tests encryption toggle, device fingerprints sheet, and device trust:

```bash
vm() { zsh Skills/lume-vm/scripts/vm.sh "$@"; }

# 1. Launch and open a chat
vm ui ducko-launch.sh
vm ui ducko-new-chat.sh "bob@ducko.test"

# 2. Enable encryption. A new chat starts unencrypted unless `encryptByDefaultToggle` was turned on (it is off by
#    default), so turn it on before sending anything meant to be encrypted, or the message goes out as plaintext. A
#    reopened chat, or one a contact's encrypted message switched on, is already encrypted, and `on` then finds no
#    Enable Encryption item and leaves the menu open, so close it with Escape before step 3.
vm ui ducko-encrypt.sh on
vm ui ducko-screenshot.sh "encryption-enabled.png"

# 3. Open device fingerprints sheet
vm ui ducko-encrypt.sh fingerprints
vm ui ducko-screenshot.sh "device-fingerprints.png"

# 4. Set a device's trust (replace DEVICE_ID with actual ID from screenshot). A new device shows as Not Decided, and
#    its fingerprint shows without a session with it. `ducko omemo devices` in the CLI calls it undecided.
# vm ui ducko-device-trust.sh 12345 "Not Trusted"
# vm ui ducko-device-trust.sh 12345 Trusted
# vm ui ducko-device-trust.sh 12345 Verified
# vm ui ducko-screenshot.sh "device-verified.png"

# 5. Close the fingerprints sheet (Done, or Escape), then reset the sessions with the contact's devices and the
#    account's other devices (needs the account connected): the script opens the sheet again, presses Reset All
#    Sessions…, confirms and closes the sheet. The chat then shows a timeline note with what the reset did. To reset
#    one device instead, run `ducko-omemo-reset.sh device DEVICE_ID` while the fingerprints sheet is still open.
vm gui 'osascript -e "tell application \"System Events\" to tell process \"DuckoUITest\" to key code 53"'
vm ui ducko-omemo-reset.sh all
vm ui ducko-screenshot.sh "sessions-reset.png"

# 6. Send. While a device of bob's, or another one of alice's, is undecided, ducko-send.sh fails because the message
#    waits in device-approval-bar. The last decision sends it. bob has devices only once he signed in with Ducko after
#    the last `vm.sh fixture reset`, and without any, the send is refused.
vm ui ducko-send.sh "Encrypted message test"
vm ui ducko-screenshot.sh "device-approval-bar.png"
# vm ui ducko-device-approval.sh refuse bob@ducko.test 12345
vm ui ducko-device-approval.sh trust-all   # with a single device: ducko-device-approval.sh trust bob@ducko.test DEVICE_ID
vm ui ducko-screenshot.sh "encrypted-message-sent.png"

# 7. Cleanup
vm ui ducko-stop.sh
```

To see the untrusted-device marker, send the account an encrypted message from a device of the contact that this profile has not decided about, such as bob's DuckoCLI profile in the VM. That profile has to trust the account's device first. In the REPL, it also has to decide about bob's other devices, as the `/ducko-cli` skill's Encryption Smoke Testing section describes. The message shows `untrusted-encrypted-indicator`, both as it arrives and after archive catch-up. Choose Trusted for the sending device in Device Fingerprints, and the shield goes from the open chat at once. Choosing Not Trusted afterwards brings it back on the messages that had it.

### Room management test

Tests full room lifecycle — join, topic, nickname, file attachment, leave:

```bash
vm() { zsh Skills/lume-vm/scripts/vm.sh "$@"; }

# 1. Launch and join a room
vm ui ducko-launch.sh
vm ui ducko-join-room.sh "room@conference.ducko.test" "mynick"

# 2. View current topic
vm ui ducko-room-topic.sh
vm ui ducko-screenshot.sh "room-topic-view.png"

# 3. Set a new topic
vm ui ducko-room-topic.sh "Welcome to the test room!"
vm ui ducko-screenshot.sh "room-topic-set.png"

# 4. Toggle sidebar and change nickname
vm ui ducko-toggle-sidebar.sh
vm ui ducko-change-nickname.sh "newnick"
vm ui ducko-screenshot.sh "nickname-changed.png"

# 5. Leave the room
vm ui ducko-leave-room.sh "room@conference.ducko.test"
vm ui ducko-screenshot.sh "room-left.png"

# 6. Cleanup
vm ui ducko-stop.sh
```

### Live-update (cross-driver) test

Verifies that an **open** chat/room window reflects server-pushed changes (subject, participant list, presence) **live, without reopening the tab** — by driving a second occupant from `DuckoCLI` while the GUI stays joined. This exercises the live-read path that backs the chat header, window title, and participant sidebar.

```bash
vm() { zsh Skills/lume-vm/scripts/vm.sh "$@"; }

# 1. GUI joins the room as account A and stays on the tab. The launch also builds the VM's DuckoCLI.
vm ui ducko-launch.sh
vm ui ducko-join-room.sh "room@conference.ducko.test" "observer"
# Save a new room's settings, since account B can't join while the room is locked. Leave this out for a room that existed.
vm ui ducko-room-config-save.sh "room@conference.ducko.test"
vm ui ducko-screenshot.sh "live-before.png"   # header shows e.g. "1 participant"

# 2. One-time: configure account B (bob) in its OWN profile in the VM (a fresh DUCKO_PROFILE has no account,
#    and `interactive` needs one). See the ducko-cli skill for `account add` flags.
vm gui 'DUCKO_PROFILE=clibot /Users/lume/work/ducko/.build/debug/DuckoCLI account add bob@ducko.test --password BOB_FIXTURE_PASSWORD'

# 3. Account B (a DISTINCT account, its own DUCKO_PROFILE) joins from the CLI as a second occupant. Its REPL runs
#    detached and reads commands from /tmp/clibot.in, so it stays in the room until step 5 sends quit (see the
#    ducko-cli skill, Live Smoke Testing). The REPL supports /join <room-jid> [nick], /topic <subject>, /nick <newnick>.
vm gui ": >/tmp/clibot.in; nohup sh -c 'tail -f /tmp/clibot.in | DUCKO_PROFILE=clibot /Users/lume/work/ducko/.build/debug/DuckoCLI interactive --output plain' >/tmp/clibot.log 2>&1 &"
vm sh 'echo "/join room@conference.ducko.test clibot" >>/tmp/clibot.in'
vm sh 'for i in {1..60}; do grep -q "^Joined room@conference.ducko.test as clibot" /tmp/clibot.log && break; sleep 1; done; cat /tmp/clibot.log'

# 4. Bring the copy frontmost WITHOUT relaunching (activating it sends CSI active, which flushes queued pushes), then screenshot.
#    Do NOT use ducko-launch.sh here. It kills and relaunches the app. The tab comes back and the room is
#    joined again on a new connection, so the screenshot would show a fresh join instead of a live update.
vm gui 'osascript -e "tell application \"System Events\" to set frontmost of process \"DuckoUITest\" to true"'
vm ui ducko-screenshot.sh "live-after.png"
# Assert: header participant count 1 -> 2 and the sidebar lists clibot — live, no tab reopen.

# 5. Cleanup: end account B's REPL, which leaves the room, then stop the copy.
vm sh 'echo quit >>/tmp/clibot.in; sleep 2; pkill -f "tail -f /tmp/clibot.in"; rm -f /tmp/clibot.in'
vm ui ducko-stop.sh
```

- **A DuckoApp window must be on screen while observing.** DuckoApp sends XEP-0352 `CSI inactive` while it is not the frontmost app and none of its windows is visible (hidden, minimized, fully covered, or on another Space). The server then **queues** MUC presence and subject pushes and flushes them only on `CSI active`. An observation made with no window visible sees a stale header or subject and wrongly concludes the live read is broken. Activate the app (`set frontmost`) before screenshotting, and do not relaunch.
- **Subject-change variant.** Ad-hoc MUC rooms restrict `/topic` to moderators, so the first occupant to join a fresh room owns it. To test a live subject update, have account B join the empty room **first** (becoming owner) and keep its REPL session open while the GUI joins as a guest, then issue `/topic <subject>` and assert `room-subject-view` updates live. Participant-count and presence updates (above) need no ownership and work from any second occupant.
- Use a **separate `DUCKO_PROFILE`** for the CLI account so its credentials and SwiftData don't collide with the GUI profile.

### File attachment test (full)

Tests attaching and sending a file:

```bash
vm() { zsh Skills/lume-vm/scripts/vm.sh "$@"; }

# 1. Launch and open a chat
vm ui ducko-launch.sh
vm ui ducko-new-chat.sh "bob@ducko.test"

# 2. Attach a file, by its path inside the VM
vm ui ducko-attach.sh "/Users/lume/work/test-file.png"
vm ui ducko-screenshot.sh "file-attached.png"

# 3. Send (the attached file appears in pending-attachments bar, send delivers it).
#    Upload is preselected. To send the file straight to the contact's device instead, run the line below first.
#    It fails unless the contact is online with a device that takes direct transfers.
# vm ui ducko-send-method.sh direct
vm ui ducko-send.sh "Here's a file"
vm ui ducko-screenshot.sh "file-sent.png"

# 4. Cleanup
vm ui ducko-stop.sh
```

For image-rendering checks, confirm a generated image fixture decodes: `sips -g pixelWidth <file>` returns a number, while `file` only reads the header. Confirm a rendering verdict against a screenshot, not against stored metadata such as the MIME type.

### Connection info test

Tests viewing TLS connection details:

```bash
vm() { zsh Skills/lume-vm/scripts/vm.sh "$@"; }

# 1. Launch (must be connected)
vm ui ducko-launch.sh

# 2. Open connection info
vm ui ducko-connection-info.sh
vm ui ducko-screenshot.sh "connection-info.png"

# 3. Cleanup
vm ui ducko-stop.sh
```

### Sparkle update check test

Sparkle's updater starts only inside an app bundle. The `DuckoUITest` copy is one, so test updates against it in the VM. Its automatic checks are off, which leaves the manual "Check for Updates…" working.

```bash
vm() { zsh Skills/lume-vm/scripts/vm.sh "$@"; }

# 1. Launch the copy under a throwaway profile
DUCKO_PROFILE=update-check vm ui ducko-launch.sh

# 2. Confirm the updater started: the app menu item is enabled
vm gui 'osascript -e "tell application \"System Events\" to tell process \"DuckoUITest\" to get enabled of menu item \"Check for Updates…\" of menu 1 of menu bar item 2 of menu bar 1"'

# 3. Run the check against the real appcast
vm gui 'osascript -e "tell application \"System Events\" to tell process \"DuckoUITest\" to click menu item \"Check for Updates…\" of menu 1 of menu bar item 2 of menu bar 1"'

# 4. Capture the result window: pick WINDOW_ID from the copy's window list
vm gui 'swift /Users/lume/work/ducko/Skills/demo-screenshots/scripts/windows.swift $(pgrep -x DuckoUITest)'
vm gui 'screencapture -x -o -l WINDOW_ID "/Volumes/My Shared Files/vm-exchange/ducko-ui/update-check.png"'

# 5. Cleanup: quit the copy, remove the throwaway profile
vm ui ducko-stop.sh
vm gui '/bin/rm -rf "$HOME/Library/Application Support/Ducko-Dev-update-check"'
```

- The check first shows a "Software Update" progress window, then the result in a separate untitled window. The VM's build folder has no `.git`, so the copy is version 0.0.0 build 1, and the check offers the latest release. The fresh profile's Welcome window is listed too.

To see how an `appcast.xml` looks in the update window before it is pushed, let a published release read it. This needs no build, and shows what users of that version get:

```bash
vm() { zsh Skills/lume-vm/scripts/vm.sh "$@"; }

# 1. On the Mac: a copy of a release older than the feed's newest one (WORK is a scratch folder)
gh release download X.Y.Z -p 'Ducko-X.Y.Z.zip' -D "$WORK" && ditto -xk "$WORK/Ducko-X.Y.Z.zip" "$WORK"
/usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier im.ducko.feedcheck" \
  -c "Set :SUFeedURL http://127.0.0.1:8765/appcast.xml" -c "Add :SUEnableAutomaticChecks bool false" \
  -c "Add :NSAppTransportSecurity dict" -c "Add :NSAppTransportSecurity:NSAllowsArbitraryLoads bool true" \
  "$WORK/Ducko.app/Contents/Info.plist"
codesign --force -s - --entitlements Resources/Entitlements.plist "$WORK/Ducko.app"

# 2. In the VM: serve the feed and launch the copy. Stop when the first command fails: the copy uses
#    that folder, and the cleanup deletes it
vm sh '[ ! -e "$HOME/Library/Application Support/Ducko" ]'
vm sync && mkdir -p .build/vm-exchange/ducko-ui
vm sh 'mkdir -p /Users/lume/work/feedcheck/feed'
vm push "$WORK/Ducko.app" /Users/lume/work/feedcheck/Ducko.app
vm push appcast.xml /Users/lume/work/feedcheck/feed/appcast.xml
vm gui 'cd /Users/lume/work/feedcheck && { nohup python3 -m http.server 8765 --bind 127.0.0.1 -d feed >http.log 2>&1 & echo $! >http.pid; nohup Ducko.app/Contents/MacOS/DuckoApp >app.log 2>&1 & echo $! >app.pid; }'

# 3. Check for updates and capture the window as in steps 3 and 4 of the block above, with "DuckoApp"
#    in place of "DuckoUITest"

# 4. Cleanup
vm sh 'cd /Users/lume/work/feedcheck && kill $(cat app.pid) $(cat http.pid)'
vm sh '/bin/rm -rf /Users/lume/work/feedcheck "$HOME/Library/Application Support/Ducko"; defaults delete im.ducko.feedcheck; /bin/rm -f ~/Library/Preferences/im.ducko.feedcheck.plist'
```

- A release build ignores `DUCKO_PROFILE` and always uses `~/Library/Application Support/Ducko`.
- To scroll the release notes, post scroll wheel `CGEvent`s over them from a small Swift tool. System Events does not find their scroll bar as `scroll bar 1 of scroll area 1` of the window.
- Up to 0.2.1, the menu item is "Check for Updates..." with three dots.

### Reconnect (app disconnected)

The app retries a lost or failed connection by itself with growing backoff, and holds the retries while there is no network route. To connect at once instead of waiting out the backoff, restart it to trigger auto-connect:

```bash
vm() { zsh Skills/lume-vm/scripts/vm.sh "$@"; }
vm ui ducko-connect.sh
```

## Permission Allowlisting

To allow these scripts in `settings.local.json` without prompts:

```json
{
  "permissions": {
    "allow": [
      "Bash(zsh Skills/lume-vm/scripts/vm.sh ui *)"
    ]
  }
}
```

## Notes

- A picture shared as a link is downloaded once per run, into the folder `ducko-files-<pid>-<uuid>` in the user's temporary directory (`getconf DARWIN_USER_TEMP_DIR`). An encrypted one lies there encrypted, and a readable copy is written there only when it is opened. A normal quit removes the folder. After `ducko-stop.sh` it stays until the next launch.
- Typed text goes through macOS period substitution (`NSAutomaticPeriodSubstitutionEnabled`, on by default, as in the VM), which turns two spaces after a word into ". ". Keep runs of spaces out of values a script types, such as a room topic, or the app receives a different text than the script expects. When a script types user-supplied text that the app trims, have it type the trimmed text and expect the value the app saves: the app drops leading and trailing spaces anyway, so trimming first changes nothing it saves.
- Scripts use `keystroke` (not `set value`) to trigger SwiftUI bindings. Keystrokes land in whatever app is frontmost, which is one reason the scripts run in the VM: on a Mac run, a typing script such as `ducko-send.sh` can type into the user's app. Post key events to the instance's PID instead (see the `AppAccessor.postKey` note below).
- `ducko-launch.sh` starts the copy with `-ApplePersistenceIgnoreState YES`, and a copy started by hand needs the same argument. `ducko-stop.sh` ends the copy with a signal, after which macOS would restore the last run's windows at the next launch instead of opening Contacts. The app does its launch work from the Contacts window: it loads accounts there and opens Welcome or the chat window. A run that ended on Welcome would therefore start with no window at all. The chat window still reopens when it was open at quit, because the app restores it itself.
- An `xmpp:` link in a message, in Chat History, or among a server's contact addresses opens in Ducko, whichever app is the Mac's default for such links. A link opens a chat, or it opens New Chat, Add Contact, or Join Room filled in. It sends no message or contact request and joins no room until the user does. Ducko knows a room service only from a room or bookmark on it. In a new profile, a link to a room without `?join` therefore opens a one-to-one chat at the room's address, and later links open that chat again. Join another room of that service before opening such a link. The text of a `?message;body=…` link goes into an empty `message-field` unsent, and a draft there stays. A link from another app (`ducko-open-link.sh`) without the address of a person or room, such as `xmpp:example.org`, shows the alert "Ducko can’t open this link". Any other link opened while every account is disabled shows "No account is enabled". While there is no account at all, the newest link waits and opens once Welcome has set one up.
- Verifying any **live** update (subject, participant count, presence) needs a DuckoApp window on screen first. Otherwise CSI holds the pushes back (see "A DuckoApp window must be on screen while observing" above).
- Check what happens at launch both with the app in front, as when a person opens it, and with it behind another window. Messages that arrive in the chat in view are read at once, while elsewhere they count as unread. First leave the chat window open with that chat's tab selected, or no chat is in view in either launch. Build the copy with `ducko-launch.sh` and stop it with `ducko-stop.sh` before each launch. Then open it in front with `vm gui 'open -n --env DUCKO_PROFILE=uitest /Users/lume/work/ducko/.build/ducko-ui/DuckoUITest.app --args -ApplePersistenceIgnoreState YES'`, naming the run's own profile. To start it behind, run its executable (`Contents/MacOS/DuckoUITest`) directly instead, detached with `nohup` and with the same profile and argument, and confirm which app is frontmost. Also send messages one by one while the app runs in the background, not only as a batch while it is closed.
- To see, read or click a notification banner, first allow notifications for the test copy in the guest, where they start switched off. Open the copy's own page with `vm gui 'open "x-apple.systempreferences:com.apple.Notifications-Settings.extension?id=im.ducko.uitest"'` once the copy has run. Note its settings, turn on its `allow-notifications` checkbox and set the alert style to Persistent, so the banner stays. Then have a message arrive while another app is in front. The banner is an `AXNotificationCenterAlert` element in the windows of `com.apple.notificationcenterui`, and its description reads "Ducko, <title>, <body>". Several at once are one `AXNotificationCenterAlertStack`, which names only the newest. Click a banner with a posted mouse event, then check that the chat window is in front with that chat's tab selected. The tab alone proves nothing, since a roster contact's message adds it without a click. A first click can go unnoticed; then click again. Restore both settings afterwards.
- While a message has to stay unread, read the counts and the message list with PID-targeted AX. Every `ducko-chat-tabs.sh` command, `list` included, brings the copy to the front, so the chat in the selected tab can count as read, and its notifications then go.
- A message that catch-up reads from the archive at launch posts no notification. Pair a check that nothing notifies after a launch with a control that does.
- Multi-step interactions are bundled in single osascript blocks to avoid focus loss.
- When a paste does nothing, read whether Edit ▸ Paste is enabled while the target field has focus: `vm gui 'osascript -e "tell application \"System Events\" to tell process \"DuckoUITest\" to get enabled of menu item \"Paste\" of menu 1 of menu bar item \"Edit\" of menu bar 1"'`. A disabled item means the app's paste handler never runs, as opposed to a handler that runs and fails. To put files or an image on the VM's pasteboard, run `ducko-pasteboard.swift` as `ducko-paste.sh` does.
- The app's Edit menu has no Paste and Match Style. Reach it through the message field's own context menu: `AXShowMenu` on `message-field`.
- The message field merges typing into one undo step, across pauses, arrow keys, clicks and pastes, and switching chat tabs clears its undo history. To leave text that ⌘Z must not take back, type it, switch to another tab and back (⌃⇥, then ⌃⇧⇥), then type what ⌘Z should undo.
- Element targeting uses recursive UI-element-tree walks (`findByAttr` and siblings) because `entire contents` silently collapses on deeply nested SwiftUI / NSTableView accessibility trees on macOS 26. Scripts that need these handlers source `ducko-helpers.sh` and emit `$(ducko_as_handlers)` in an unquoted heredoc. `entire contents` does reach the controls of shallow sheets such as Add Bookmark, and some scripts use it there. It does not reach the chat tab chips on macOS 27. SwiftUI `Picker` segments and Room Settings tabs expose their label through `AXDescription`, so scripts match that attribute. Confirmation-dialog buttons do too, so `ducko_as_click_button_by_label` falls back to it when a button has no title.
- AppleScript compares text by its collation, which ignores case and equates "ß" with "ss", so an identifier that carries a JID can match another contact's. `considering case, diacriticals, hyphens, punctuation, white space` does not help: it still equates hiragana with katakana, fullwidth with ASCII letters, and a precomposed letter with its decomposed form. So the helpers compare identifiers, JIDs, nicknames and group and account names code point by code point, through the `isExactly` and `startsExactly` handlers, which compare the `id of` lists of the texts. A value that is not text, such as missing value, matches nothing, and every text starts with an empty prefix. Check a fixed list of labels with `countOf` rather than `is in`, so the check agrees with an exact lookup that follows.
- Pass script arguments in the form the app stores them: JIDs, room JIDs included, lowercase and precomposed (NFC), and nicknames and room names precomposed. A decomposed or fullwidth argument finds no row, and the script fails rather than acting on another target. A room name without `@` may be in any case, since `ducko-join-room.sh` lowercases it as the app does, through `ducko_as_lowercase_handler`.
- On macOS 27, other SwiftUI buttons in a sheet or window, such as Room Settings' Save, expose neither a title nor `AXDescription` to System Events, although Swift AX reads their description. Drive those by identifier or through Swift AX.
- The loop variable of `repeat with w in windows` names a window by its position, so raising a window re-points such a variable to another one. The scene-window helpers keep `contents of` the variable instead, which names the window by its title. Raise a window with `ducko_as_raise_scene_window`, which finds it again by its scene id after `AXRaise`. It stops the script unless the window then is the main window of the frontmost app. `ducko_as_fill_element` likewise stops it unless the field takes the keyboard focus within 2 seconds. Together they keep a script built on them from typing into another window.
- An element that a script keeps in a variable is looked up by its position each time, so the variable can name another element once the form gains or loses one, such as the account picker. After other steps in the form, find a field by its identifier again before checking what it holds.
- A window's scene id (`contacts`, `chat`, `transcripts`, `welcome`, `add-contact`, `join-room`, `bookmarks`, `custom-status`, `import-adium`, `call-video`, and `com_apple_SwiftUI_Settings_window` for Settings, held in `$DUCKO_SETTINGS_SCENE`) is its own `AXIdentifier`, so `ducko_as_find_scene_window` finds it with one Apple event per window. Prefer it inside a polling loop. To check a sheet inside such a loop, the `findInSheets` handler searches only the window's sheets. To wait for an element or a window to appear, use `ducko_as_await_element` or `ducko_as_await_scene_window` rather than a loop of the script's own. A window held by its title is lost once the title changes. The chat window is titled after its selected tab, and that title changes again once a new chat's conversation has loaded. Chat History is titled after the conversation it shows, and Settings after its selected tab. The Video window's title changes every second with the running time. For a wait in such a window, give `ducko_as_await_element` the scene id, so it finds the window again on each pass. A window held by its title can also turn out to be another one with the same title. Contact Info of the chat's contact has the chat window's title, and so does Chat History for a contact without a name. A script then fails to find the tab bar or a header button, so close the other window first.
- Contact Info, a room's Invite window, the New Group window and a room's Room Settings window are `WindowGroup`s keyed by a value (`ContactInfoRef`, `RoomInviteRef`, `NewGroupRef`, `RoomSettingsRef`), so they have no scene id of their own. `ducko_as_find_content_window` finds one by the account-qualified identifier on its content (`contact-info-window-{jid}|{account-jid}`, `invite-window-{room-jid}|{account-jid}`, `new-group-window-{move|add}-{jid}|{account-jid}`, `room-settings-window-{room-jid}|{account-jid}`), given that identifier's prefix and its account, or `""` for any. It walks each window's contents four levels deep, so a pass costs more than a scene-id lookup. `ducko_as_await_content_window` waits for such a window and stops when several match, and `ducko_as_await_window_closed` given `content` waits for one to close. The room scripts find their window with `ducko_as_raise_room_settings`. Its first lookup takes the room's window on any account. Every later lookup compares the whole identifier and finds the window again on each pass, since its title changes once the room has loaded.
- My Profile is a `WindowGroup` keyed by `ProfileWindowRef` too, with its content at `profile-window|{account-jid}`, but every one of its windows is titled "My Profile". A window that `ducko_as_find_content_window` finds is held by its title, which can name another account's window. So `ducko-profile.sh` raises the window by its position while it walks the window list, then takes `window 1` and checks its identifier. `ducko-edit-profile.sh`, `ducko-avatar.sh` and `ducko-avatar-remove.sh` run it first and then work in `window 1`.
- Scripts that confirm a removal or a block refuse while more than one `DuckoUITest` runs, for example copies from two checkouts, because System Events could press the confirmation in the wrong process. They also refuse while a dialog is already open in the target window, so a leftover dialog is never the one they act on. `ducko-block-contact.sh` and `ducko-contact-info.sh` press the confirmation with `ducko_as_confirm_in_dialog`, which looks only inside the dialog. They end their outcome wait with `ducko_as_return_notice`, which returns the text of a roster notice. `ducko-contact-menu.sh` applies the open-dialog check to every action.
- When a failure can take a row away and show an error at once, as a lost connection does in Bookmarks and Blocked Contacts, look for the row first and for the error after it. Report success only when the row is gone and no error shows. With the error looked up first, a failure between the two lookups leaves the script seeing neither, so it reports success.
- To verify a destructive confirm step without confirming, open the dialog and resolve its confirm button inside the dialog sheet with `findButtonByLabel(<sheetVar>, "<label>", 0, 30)` (from `$(ducko_as_handlers)`) without clicking it. Scope the lookup to the sheet, because a window can hold a same-named button outside the dialog. Then dismiss the dialog with the generated `ducko_as_click_button_by_label "Cancel" <sheetVar>` snippet, which exercises the same lookup and click path end to end.
- Keep apostrophes out of osascript heredoc bodies. `/bin/bash` 3.2, which the scripts' shebang selects, rejects a `$(… << EOF …)` body with an odd apostrophe count, while Homebrew bash 5 accepts it, so check with `/bin/bash -n` rather than a bare `bash -n`. This holds for a quoted delimiter (`<< 'APPLESCRIPT'`) as much as for a bare one. Apostrophes inside a double-quoted bash argument are safe, and so are those in a `ducko-helpers.sh` generator's heredoc, which sits in a function rather than inside `$( … )`. That is where AppleScriptObjC calls, which need `'s`, belong, as in `ducko_as_lowercase_handler`. Reproduce a failure by running the script through its shebang (`./script.sh`), since `bash script.sh` picks up Homebrew bash 5 from PATH. Reasoning from modern bash calls these bodies safe.
- Don't name an AppleScript variable `before` or `after`, which are reserved words: osacompile fails with "Expected expression but found …". Inside a `tell application "System Events"` block, `start` compiles but fails when the script runs (error -10006), because it is a System Events term. Avoid `result` too. It compiles, but every statement overwrites it. DuckoScriptTests catches a compile failure only for scripts a `ScriptRunner.capture` test drives as far as their osascript call, as its handler cases do.
- Limit `ducko-helpers.sh` and the wrapper scripts to bash builtins and the commands DuckoScriptTests stubs. Its capture fixture runs them with a PATH holding only stubs plus `cat` and `dirname`, and rejects absolute command paths.
- Idle auto-away switches the status from Available to Away after about five minutes without mouse movement or key presses, so an unattended run can observe Away unexpectedly. AX actions and clicks without movement don't count as input. Set the status explicitly (e.g. `ducko-status-menu.sh available`) right before asserting on it. While the Mac stays idle, Available lasts only until the next idle check, at most 30 seconds later, and any other status stays. Turn off `sharesIdleToggle` to keep an unattended run Available.
- To check idle auto-away itself, leave the VM without mouse movement and key presses for five minutes. Boot and build time count, but a script that types or moves the pointer, such as `ducko-login.sh`, or `ducko-preferences.sh` when it opens the window, starts the five minutes again. `ducko-toggle-preference.sh` does not. Then pick each status with `ducko-status-menu.sh` and wait 36 seconds, longer than one idle check, before you read it. A posted mouse move ends the idle time, and Available returns within about a second, unless the screen is locked. The fixture's stanza log (the `/lume-vm` skill, Test servers) shows the statuses Ducko sends.
- For several rounds of falling idle and coming back, check the real five minutes once. Then launch a build in the VM that turns idle after 20 seconds:

  ```sh
  vm sync
  vm gui "zsh /Users/lume/work/ducko/Skills/lume-vm/scripts/vm-locked.sh ui $PWD -- zsh -c \"cd /Users/lume/work/ducko && sed -i '' 's/autoAwayTimeout: TimeInterval = 300/autoAwayTimeout: TimeInterval = 20/; s/: .seconds(30)/: .seconds(5)/' Sources/DuckoCore/Services/PresenceService.swift && DUCKO_PROFILE=<own profile> bash Skills/ducko-ui/scripts/ducko-launch.sh\""
  ```

  Other scripts can still run through `vm ui`, although it copies the unchanged file back in, since the running app keeps its times. For a `/preview`, make the same edit in a copy of the checkout, and tell the user that only the preview has the shorter time.
- Select a table row, such as a SwiftUI `List(selection:)` row in Preferences ▸ Accounts or a contact-list row, with `ducko_as_select_table_row`, which sets `AXSelected` on the enclosing `AXRow`. A synthetic click does not change the selection.
- The contact list and chat windows are both singletons (`Window`). The chat window holds all open conversations as bottom tabs (`chat-tab-bar`).
- Pass runtime values as arguments to `osascript -` and read them with `on run argv`. Keep them out of the generated AppleScript source.
- Credentials are arguments, never hardcoded.
- When the user drives the GUI on a profile, run CLI or integration tests meanwhile on other `DUCKO_PROFILE`s and accounts, so their offers and messages stay out of the user's window. Hand the GUI over with `DUCKO_PROFILE=<name> Scripts/compile_and_run.sh`, which first kills every Ducko instance started from this checkout, whatever its profile, then builds and packages a debug bundle and opens it with the profile. A bare `.build/debug/DuckoApp` started from a shell shows windows but its menu bar may not take clicks, so don't hand that to a person.
- PID-targeted AX (`AXUIElementCreateApplication(pid)`, as `ducko-dismiss.swift` does) reaches one instance whatever its name. AX actions need no focus: `AXShowMenu` on a `contact-row-*` followed by pressing its "Start Chat" menu item opens a chat, and `AXPress` works on `status-picker` and on picker radios. Prefer these to synthesized mouse clicks, which land on whatever window is frontmost. A context menu still needs its window to be key: opened with `AXShowMenu` in a window that is not key, its items may be missing from an AX lookup, and a System Events Escape (`key code 53`) meant to close it goes to the key window instead. Raise the window first, as `ducko-change-nickname.sh` does with `ducko_as_raise_scene_window`.
- System Events cannot read a banner's "Dismiss notice" button, such as the one on `omemo-setup-banner`. Press it with the Swift AX helper: `vm gui 'swift /Users/lume/work/ducko/Skills/ducko-ui/scripts/ducko-dismiss.swift $(pgrep -x DuckoUITest) omemo-setup-banner "Dismiss notice"'`. It prints `Dismissed <banner-id>`, and fails with `Container <banner-id> not found` when no banner shows. For the roster notices, use `ducko-dismiss-roster-notice.sh`.
- Every control of the account detail carries an identifier, but the Connection, Blocked contacts and Server contact rows have none on their texts. Read a row's text with the `rowValue` handler, the text that follows the row's label in tree order, as `ducko-account-detail.sh` does. On macOS 27 System Events reads a SwiftUI `Link` as its role name, `link`, so a row showing a link, such as Server contact, needs `ducko-row-value.swift PID IDENTIFIER LABEL`, the same read through PID-targeted AX. `ducko_server_contact_text` runs it for Server contact once `ducko_as_read_server_contact` has waited for the row to load.
- The Advanced section and Room Settings' More Options start collapsed, and their controls are found only once expanded. `ducko_as_expand_section` expands one through its disclosure triangle, leaving an expanded one alone, or through its header when it shows no triangle.
- System Events' label handlers (`findButtonByLabel`) do not find the subscription request banner's Accept and Decline buttons on Contacts. Press them with `vm ax press DuckoUITest Decline` (or `Accept`). That presses the first match in any DuckoUITest window, so use it only while one request is pending and no room invitation or file offer shows, since both have buttons with the same labels.
- Open a menu with whichever action the element advertises — `AXShowMenu` returns success without opening the menu on a control that does not advertise it, such as a `Menu` inside a grouped `Form`, which advertises only `AXPress`. `AppAccessor.pressMenuItem` and `ducko_as_click_context_menu_item` both branch on the advertised action list.
- A contact row's menu holds the Move to Group and Add to Group submenus, whose items are named after the account's groups. The scripts that open a contact row's menu therefore match an item among the menu's own items only. `ducko-row-menu.sh`, `ducko-block-contact.sh`, `ducko-remove-contact.sh` and `ducko-contact-info.sh` pass `direct` to `ducko_as_click_context_menu_item`, and `ducko-move-to-group.sh` does the same with its own handlers. A command missing from the menu, such as Unpin on an unpinned contact, then fails instead of picking a group named like it. The integration harness picks Remove Contact…, New Group… and, in some tests, Get Info by identifier (`AppAccessor.contextMenuItem(identifier:)`). It walks a submenu by exact titles (`contextMenuItem(path:)`). Its other contact-row picks go by title (`contextMenuItem(title:)`), including Get Info in `UIContactInfoTests`' "contact context Get Info opens the Contact Info window" and in `UIRosterOutcomeTests`' info cases. That lookup searches submenus too, so these picks rely on the fixture having no group named like a command.
- On a SwiftUI `List` row whose identifier sits on an element inside the `AXRow`, such as the combined `account-row-{jid}` element, send `AXShowMenu` to that element to open the row's `.contextMenu`; on the enclosing `AXRow` it opens nothing. Wait for the menu rather than trusting the return code. The row's `.accessibilityActions` appear in that element's action list. System Events names a SwiftUI named action `Name:<title>` followed by target and selector lines, so match it with `starts with "Name:<title>"`.
- On a row whose identifier sits on the group enclosing its content (`.containerAccessibilityIdentifier`), such as `participant-row-{nickname}`, `AXShowMenu` on that group opens its `.contextMenu`, as `AppAccessor.rightClick(identifier:)` does.
- A throwaway `DUCKO_PROFILE` gets a persisted account from the CLI (`DuckoCLI account add --no-connect`), after which the GUI opens on Contacts with no Welcome screen. That account has Connect on Launch off, so it starts Offline: `AXPress` `status-picker`, then press its Available item. Once a session has been online, a relaunch starts Offline again but lists the contacts stored from that session. With Hide Offline Contacts on, it lists only those with unread messages. `AXShowMenu` on a row and its "Start Chat" item open the chat there without connecting.
- For a run that needs contacts with presence, avatars and a chat but no live account, point the `DuckoUITest` copy at the `/demo-screenshots` skill's stub, so these scripts can drive it. Give the run a `DUCKO_PROFILE`, a port and a VM work folder of its own: the `uitest` profile may hold a live account, and that skill's reference mode uses port 5299 and `/Users/lume/work`.
  1. Build the copy with `DUCKO_PROFILE=<profile> vm.sh ui ducko-launch.sh`, then stop it with `ducko-stop.sh`.
  2. In the work folder, copy `content.json`, render the avatars and start `stub.py` detached, as that skill's R2.2 does.
  3. Add the stub's account with the copy's own CLI, `DUCKO_PROFILE=<profile> /Users/lume/work/ducko/.build/ducko-ui/DuckoUITest.app/Contents/Resources/ducko account add … --host 127.0.0.1 --port <port> --no-connect`, and run R2.2's store `UPDATE`, in its quoting for `vm.sh gui`, on `Ducko-Dev-<profile>/default.store`. That `UPDATE` also allows PLAIN, which the stub's sign-in needs.
  4. Launch again with `DUCKO_PROFILE=<profile> vm.sh ui ducko-launch.sh`. A chat opens once a message is pushed through the stub, as that skill's Step 4.3 does.

  Two connected accounts take two copies of the stub. Give each its own free port, its own work folder and its own `content.json` copy whose `account.jid` differs, passed as the stub's third argument. Add each account under its copy's `account.jid`, with `--host 127.0.0.1 --port <its stub's port> --no-connect`. Run R2.2's store `UPDATE` once both accounts exist: it has no `WHERE`, so it covers both, but it gives both the same display name, so then set each with `UPDATE ZACCOUNTRECORD SET ZDISPLAYNAME='<name>' WHERE ZJID='<jid>'`. Clean up both stubs and both work folders.

  The "Changing the Content" section of that skill covers a room row, a room invitation (`room-invite-banner`), a file offer, a code block, reply quotes and file cards. Afterwards stop the copy, kill the stub by the PID listening on its port, and remove `Ducko-Dev-<profile>`, the `im.ducko.dev.<profile>` defaults and the work folder.
- Stage the import only in the VM, with `ducko-import-account.sh`: Welcome's Import tab, and the Import from Adium window that `ducko-import-from-menu.sh` opens. Their discovery reads `~/Library/Application Support/Adium 2.0/Users/Default` whatever the profile, so on the Mac it would list the user's real accounts. Welcome shows only for a profile with no account, which is why `seed` needs a fresh one. Seed before the launch, because Welcome keeps the result of its first discovery. The Import from Adium window discovers again each time it opens. Set the profile once for every step, so `clean` removes what `seed` wrote. The block stops before `clean` when `seed` refuses, so a refusal never deletes the folder that caused it:

  ```bash
  vm() { zsh Skills/lume-vm/scripts/vm.sh "$@"; }
  (
    export DUCKO_PROFILE=import-smoke
    vm ui ducko-import-account.sh seed alice@ducko.test other@example.com,127.0.0.1,1 || exit 1
    vm ui ducko-launch.sh
    vm ui ducko-import-account.sh fill 1 ALICE_FIXTURE_PASSWORD
    vm ui ducko-import-account.sh fill 2 PASSWORD
    vm ui ducko-import.sh || echo "import reported a failure (see above)"
    vm ui ducko-import-account.sh clean
  )
  ```

  For the menu window, sign in first so Welcome is gone, then run `ducko-import-from-menu.sh`, and pass `--window menu` to `ducko-import-account.sh` and `ducko-import.sh`. `ducko-import-account.sh --window menu list` shows an account already in Ducko as `cannot be changed`. Done closes the window.

  - Every discovered account starts ticked, except one already in Ducko. An account whose keychain entry is missing, as in the VM, or empty shows its password field. Import stays disabled until a password is typed there or the account is unticked.
  - To reach the completion step with a failed account, seed it with a `127.0.0.1` server and a closed port, like `other@example.com` (ID 2) above. A rejected password returns to the account list instead, with "The password is wrong for {jid}." in `account-error-{id}`.
  - `seed` writes one chat log per account, with `seed-contact@ducko.test`, holding the message "Seeded chat history for {UID}", so the Import list shows the chat-history switch. After an import with the switch on, Chat History lists that conversation under the account. With `ducko-import-account.sh history off` before Import, the account is added and the message stays out. Discovery counts the `.xml`, `.html` and `.adiumhtmllog` files under each contact folder, including folders for accounts the list doesn't show. `clean` removes them with the rest of the seeded folder.
  - A seeded `Adium 2.0` folder makes Welcome open on Import, since it lists an XMPP account and holds that account's logs. Run `clean` before a run that checks that Welcome opens on Login.
  - An account that imports successfully needs a TLS server, such as the VM's `ducko.test` (`alice@ducko.test`, ID 1, above): the import always requires TLS, and the `/demo-screenshots` stub offers only a plaintext stream.
- A throwaway profile folder (`~/Library/Application Support/Ducko-Dev-<profile>/`) holds file-based credentials and OMEMO keys. `rm` may be aliased to `trash` in the shell profile, so remove the folder with `/bin/rm -rf` to keep it out of the Trash.
- A packaged bundle's app menu is "Ducko" (Ducko ▸ Quit Ducko); a bare debug binary's is "DuckoApp" (DuckoApp ▸ Quit DuckoApp). A script that quits or opens app-menu items by title must use the title matching how the instance was launched.
- A leftover Open or Save panel, or a context menu left open, blocks the instance: AX walks and AppleScript calls then hang. Check for a leftover panel in the window list, which needs no AX: `Skills/demo-screenshots/scripts/windows.swift <pid>` lists every window of the instance. Cancel any panel it shows. Close a context menu as soon as its items are read, with `AXCancel` on the menu or Escape posted to the PID. Run probes and scripts under a timeout (for example `perl -e 'alarm 30; exec @ARGV' <command>`) so a stuck step fails fast.
- Don't poll by reopening a row's context menu with `AXShowMenu` in a loop, and don't rerun `ducko-rejoin-room.sh` or `ducko-leave-room.sh` until its item appears, which does the same. Each open stalls the app's main thread, adding up to 8-16 s over a loop, which delays network work such as a join presence and lets the app's own timeouts fire. Read a room's state from its `room-row-{jid}` caption instead. Time app events by the app log's timestamps, not the driver's clock.
- To get an outgoing bubble without typing into the GUI, send from a second session of the same account while the GUI is connected, such as the CLI under another profile. It arrives as a carbon and reads the chat up to itself. A message that the CLI sends under the GUI's own profile leaves the unread count as it was: the two share their transcripts, so the GUI takes the carbon for a copy.
- A `message-bubble-{id}` is one combined accessibility element whose value reads the message's text, then its time, then its delivery label (for example `"Absolutely!, 4:03 PM, Read"`). A sent message's value ends in Sending, Sent, Delivered or Read, or in the time when nothing is known. An edited message's "Edited", followed by how long ago it was edited, comes before the time. The exception is a call placed or running here, or a message with attachments, a link preview, a code block, a web, email, or `xmpp:` link in its text, reactions, a failed send, or a send that may be lost. Its bubble is a container that reports no value, and its `attachment-view`, `link-preview`, `code-block`, `message-reaction-{emoji}`, `message-error-indicator` and `message-unconfirmed-indicator` children and its text's links are separate elements.
- A bubble with a titled `link-preview` leaves out a link that is its whole text or has its first or last line to itself, so a script that finds a message by TEXT does not find it by that link. Give `ducko-reply.sh`, `ducko-react.sh`, `ducko-hover-action.sh`, `ducko-retract.sh` or `ducko-moderate.sh` another part of the text. A message that is only a link has no such text: leave TEXT out when it is the last message, since these scripts take no identifier.
- `ducko-reveal.sh`, `ducko-save-to-downloads.sh`, `ducko-open-picture.sh`, and the transfer button scripts read the app's frontmost window before they raise the chat window. With another window in front, such as Chat History or Contacts, they fail with an error that doesn't name the cause, such as "no matching message found". Bring the chat to the front first with `ducko-chat-tabs.sh select JID`. The other scripts that act on a message raise the chat window themselves.
- In a chat of a few dozen messages or more, a script that finds a message through System Events, such as `ducko-react.sh` or `ducko-save-to-downloads.sh`, can run for minutes and keeps the app busy meanwhile. For a reaction there, open the picker with `ducko-hover-action.sh react TEXT`, which needs the message scrolled into view, and press `reaction-pick-{emoji}` with `AXPress` from a small PID-targeted Swift AX tool. Then check that the bubble shows `message-reaction-{emoji}`, or no longer does when the user had it there. When the length of the chat doesn't matter to the test, use a short one.
- To type into the dev instance alone, activate it by PID (`NSRunningApplication(processIdentifier:)`, not `set frontmost of process`) and post Unicode key events to that PID, as `AppAccessor.postKey` does. When `activate()` called from a background process leaves the instance behind, set the `AXFrontmost` attribute of its application element (`AXUIElementCreateApplication(pid)`) instead. This fills `new-chat-jid-field` after File ▸ New Chat; pressing `start-chat-button` then opens a chat with a JID that has no contact row.
- Neither the `-AppleInterfaceStyle Dark` launch argument nor `defaults write DuckoApp AppleInterfaceStyle Dark` switches the debug binary to dark appearance, so a dark-appearance check needs the system setting. Ask the user to switch it, or run the check in the `/lume-vm` VM and switch it there with `vm.sh appearance dark`.
- To pin how one instance looks, run a re-signed copy of the packaged debug bundle. `NSRequiresAquaSystemAppearance` as `true` in its `Info.plist` forces light appearance on a system set to Dark. A `CFBundleIdentifier` of its own that no earlier run used leaves it with no saved window frames, so the chat window opens at its default size. Step 2 of the `/demo-screenshots` skill holds the commands for the copy, and its Step 7 removes the preferences the copy leaves behind. The launch argument pair `-AppleShowScrollBars WhenScrolling` switches one instance to overlay scroll bars.
- Read a status row's mark from its menu item's `AXMenuItemMarkChar`: `✓` when every enabled account shows the status, `-` when only some do, and no value otherwise. A saved-status row counts only accounts that show its message too. In a per-account submenu, `✓` marks that account's own status. The title is the status or saved message alone.
- Quit a PID-targeted instance with `NSRunningApplication(processIdentifier:).terminate()`, which takes the app's own quit path. Pressing Quit through accessibility in the app menu or the menu-bar extra works only for the frontmost instance: on a background instance the press returns success and does nothing. Tabs and the chat window's open state are saved on every change, so they survive a kill as well. Use the real quit when the quit path itself is under test, since the windows close on the way out and that must not count as the user closing the chat window.
- Allow about ten seconds for a quit, since the app disconnects first, and confirm the process has exited before launching the next instance on the same profile. An instance can ignore the quit request, and a launch then runs beside it. Stop a stuck one by PID.
- To let the user try relaunch behavior, run the debug binary in a loop that starts it again whenever it exits, such as `while [ ! -f "$STOP_FILE" ]; do DUCKO_PROFILE=<name> .build/debug/DuckoApp; sleep 1; done`, so ⌘Q shows the relaunch without a terminal. To end it, create the stop file, then quit the instance by PID.
- The chat window's saved tabs are the `chatSavedTabs` key in the profile's debug defaults domain: `im.ducko.dev.uitest` for the copy launched without a `DUCKO_PROFILE`, `im.ducko.dev.<profile>` under one, and `im.ducko.dev` only for a debug Ducko run outside these scripts. To return a profile to no saved tabs, delete the key while no instance of that profile runs, since a running one writes it again on its next tab change.
- When a script finds no child by its identifier and an AX dump shows the parent's identifier on the children instead, give the parent its identifier with `containerAccessibilityIdentifier(_:)` (`Sources/DuckoUI/Shared/ContainerAccessibilityIdentifier.swift`) rather than a bare `accessibilityIdentifier`. Not every container passes its identifier down: `participant-sidebar` sits on the participant list, whose rows keep their own.
- A script that fails on invalid input, such as `ducko-add-bookmark.sh "not a jid"`, leaves its sheet open, and the next script that needs the window underneath fails on it. When chaining scripts in a run, dismiss that sheet with Escape (`vm gui 'osascript -e "tell application \"System Events\" to tell process \"DuckoUITest\" to key code 53"'`) and confirm it is gone before continuing. A sheet left open over Contacts also makes row reads stale.
- The window helpers (`ducko_as_find_scene_window`, `ducko_as_find_content_window`, `ducko_as_raise_scene_window`, `ducko_as_require_front_window`, `ducko_as_await_scene_window`, `ducko_as_await_content_window`, `ducko_as_await_sheet_closed`, `ducko_as_await_window_closed`, `ducko_as_raise_room_settings`, and `ducko_as_await_element` given a scene) emit bare `windows` and `frontmost`, so emit them inside `tell process "DuckoUITest"`. DuckoScriptTests' osacompile check passes with the wrong target, and the script then fails only live, with "window not found".
- A sheet that fetches on appear needs an identifier on its settled (non-loading) content, not only on the sheet container: the container mounts while the request is in flight, so a wait on it passes before the fetch resolves and cannot fail when the fetch breaks. `server-info-content` and `blocked-contacts-content` follow this, as does the Room Settings window's `room-settings-content`; give new loading sheets and windows the same pair.
- An AX `set size` on the Contacts window (System Events `set size of <window> to {w, h}`) goes through `windowWillResize(_:to:)` like a user drag, so the automatic sizing's axis lock can be checked without a pointer. Before launching, set one of `contactListAutoSizeVertical` and `contactListAutoSizeHorizontal` to true and the other to false in the profile's defaults domain. Both default to true, and with both axes locked the window drops `.resizable`. Change both axes and read the size right after setting it, before the automatic sizing animates its own correction, which would restore the locked axis even past a broken gate. The locked axis keeps its size. Pair it with a launch with both set to false, where both axes change, which shows the resize reached the window.
- To seed history into a profile while its instance is stopped:
  - Add a message as one JSON line in `Transcripts/<conversation id>/<UTC day>.jsonl`, modelled on an existing `{"type":"msg",…}` line with a fresh `id` and `stanzaID`. The `/demo-screenshots` skill's `seed_transcript.py` does not add a message: it deletes every day file in the conversation's folder and writes its demo conversation in their place.
  - A code block needs an `htmlBody` of `<pre><code>…</code></pre>`. Backtick fences in `body` stay plain text.
  - For an imported section in Chat History, run `DUCKO_PROFILE=<name> DuckoCLI import adium --path <dir>` on a made-up log at `<dir>/Jabber.<account>/<contact>/<contact> (<timestamp>).chatlog/<same name>.xml`, where `<account>` is the profile's account JID, since the import attaches the history to the account whose JID matches the folder name. Root it at `<chat xmlns="http://purl.org/net/ulf/ns/0.4-02" account="<account>" service="Jabber">` with `<message sender="…" time="…"><div>…</div></message>` lines. The imported messages show in the contact's chat window too.
  - To check how message HTML renders, prefer these real producers to a hand-written `htmlBody`. A styled message sent from the CLI (`` DUCKO_PROFILE=<name> DuckoCLI send <jid> 'Styled: *bold* _italic_ `code` plain' ``) gets `<strong>`, `<em>` and `<code>` from the styling filter. Unlike the other seeds here, the send needs the account connected to a server, such as the VM fixture's. An imported log keeps each `<span style="…">`, with its font, size and colors, and the log's own tags such as `<b>` in `htmlBody`, so it shows whether imported fonts and colors are stripped.
  - To have a copy reopen its source's chat tabs, copy the defaults domain: `defaults export im.ducko.dev.<source> <file> && defaults import im.ducko.dev.<copy> <file>`.
  - In a seeded reply, `replyToID` names the other line's `stanzaID` in a 1:1 chat and its `serverID` in a room, so give a seeded room line a fresh `serverID` too.
- For a run with stored contacts and chats that never signs in, stop the source's instance and copy its profile without the credentials, under a name no profile has yet: `vm gui 'rsync -a --exclude credentials.json "$HOME/Library/Application Support/Ducko-Dev-<source>/" "$HOME/Library/Application Support/Ducko-Dev-<copy>/"'`. Launch with `DUCKO_PROFILE=<copy>`. The copy holds no password or browser sign-in, so its account stays offline. Opening a chat can still fetch link previews and images over HTTP.
- A profile that stored an older certificate of its server shows the changed-certificate alert at sign-in, as a sheet on Contacts. That is the app's own check, not a fault of the change under test. Use a fresh throwaway profile when it gets in the way.
- Looking at a chat clears its unread count and sends its read marker only while the chat window is focused, with that chat's tab selected and scrolled to its newest message. Bring the window to the front before checking read state.
