---
name: demo-screenshots
description: "Produce screenshots of the Ducko contacts list and chat window filled with made-up contacts and messages, using a local stub server and an isolated copy of the debug app, so no real account, contact, or conversation appears. Also captures the website's reference set: every state in its manifest, in light and dark, unattended in the Lume VM. Use when the user asks for \"demo screenshots\", \"screenshots with demo content\", \"a screenshot for the README\", \"screenshots for the website\", \"screenshots for slides\", \"marketing screenshots\", \"a screenshot without my real contacts\", \"website reference captures\", or \"capture the reference states\"."
---

# Demo Screenshots

Steps 1–7 capture the Contacts window and the chat window at its default size, in light appearance, with made-up content from `content.json` served by a stub on `127.0.0.1`. [Marketing Screenshots](#marketing-screenshots) arranges windows into landscape desktop scenes for listings and store pages. [Reference Mode for the Website](#reference-mode-for-the-website) captures every state the website's manifest lists, in light and dark.

## Prerequisites

- Screen Recording and Accessibility permission for the terminal that runs these commands
- An unlocked GUI session

Run every Bash call in this workflow unsandboxed: the steps bind a local port, launch the app, read the window list, and write under `~/Library/Application Support`.

Shell variables do not carry between Bash calls, so start every snippet below with these lines:

```bash
WORK=<absolute path of this run's work folder, outside the repo, free of + * ? ^ \ $ | ( ) [ ] { }>
PROFILE=demo-screenshots
PORT=5299
APP="${WORK:?}/DuckoDemo.app"
SCRIPTS=Skills/demo-screenshots/scripts
STORE="$HOME/Library/Application Support/Ducko-Dev-${PROFILE:?}"
```

The `pgrep -fl` and `pkill` patterns are written out in full on purpose, so a snippet run without these lines can never match the installed app. Keep the `^${APP:?}` anchor in every `PID=` lookup: a launch command with the path spelled out leaves a shell that has the same path in its command line, and an unanchored lookup returns that shell's PID as well. The anchor matches only a launch by the absolute path, so never launch the copy by a relative one. With `APP` unset, the lookup stops with an error and `PID` stays empty.

Drive the demo instance only by its PID. Skip every tool that targets the app by name (System Events `process "DuckoApp"`, Peekaboo `--app`), because an installed Ducko that is running has the same process name. The scripts in `Skills/ducko-ui/scripts` drive only their own `DuckoUITest` copy, so they cannot reach the demo instance either. The installed app may keep running throughout.

## Step 1: Prepare

1. Tell the user that a second Ducko with demo content runs from Step 4 on: it adds a menu-bar icon, may ask for notification permission, may play a message sound, and its windows come to the front while capturing.
2. Confirm nothing is left from an earlier run. Each of these must print nothing or report that its target does not exist:

   ```bash
   ls -d "$STORE"; defaults read im.ducko.dev.$PROFILE; defaults read im.ducko.demo
   pgrep -fl "DuckoDemo.app/Contents/MacOS/DuckoApp"; lsof -iTCP:$PORT -sTCP:LISTEN
   ```

   Otherwise run Step 7 first, since saved window frames and saved tabs would carry into this run. When the port is held by something other than `stub.py`, pick another port.
3. Create the work folder: `mkdir -p "$WORK/avatars" "$WORK/shots"`.

## Step 2: Build the App Copy

A copy with its own bundle ID has no saved window frames, so the chat window opens at its default size and nothing is written to the `im.ducko` preferences. `NSRequiresAquaSystemAppearance` forces light appearance on a system set to Dark. The freshly built debug binary is what makes `DUCKO_PROFILE` take effect: a release binary ignores it and opens the real store, so the snippet stops at the first failing line.

When no `Ducko.app` exists at the repo root, run `SIGNING_MODE=adhoc ./Scripts/package_app.sh debug` first and remove that bundle again in Step 7. Then:

```bash
set -e
swift build
BIN=$(swift build --show-bin-path)
cp -R Ducko.app "$APP"
cp "$BIN/DuckoApp" "$APP/Contents/MacOS/DuckoApp"
install_name_tool -add_rpath "@executable_path/../Frameworks" "$APP/Contents/MacOS/DuckoApp"
cp "$BIN/DuckoCLI" "$APP/Contents/Resources/ducko"
/usr/libexec/PlistBuddy \
  -c "Set :CFBundleIdentifier im.ducko.demo" \
  -c "Add :NSRequiresAquaSystemAppearance bool true" \
  -c "Add :SUEnableAutomaticChecks bool false" \
  "$APP/Contents/Info.plist"
chmod -R u+w "$APP"; xattr -cr "$APP"
find "$APP/Contents/Frameworks" -type f -perm -111 -print0 | xargs -0 -n1 codesign --force --sign -
codesign --force --sign - "$APP/Contents/Frameworks/Sparkle.framework"
codesign --force --sign - "$APP/Contents/Resources/ducko"
codesign --force --sign - --entitlements Resources/Entitlements.plist "$APP"
codesign --verify --deep "$APP" && echo signed-ok
```

Continue once it prints `signed-ok`.

## Step 3: Start the Stub and Add the Account

1. Render the avatars: `swift $SCRIPTS/avatars.swift "$WORK/avatars"`.
2. Start the stub as a background command, without a trailing `&`:

   ```bash
   python3 $SCRIPTS/stub.py $PORT "$WORK"
   ```

   It serves the account, contacts and rooms of `content.json`. It logs every byte sent and received to `$WORK/stub.log`.
3. Add the account, then set it up in the profile's store. The stub speaks plaintext and offers only PLAIN, so Require TLS goes off and PLAIN is allowed. Connect on Launch goes on and the display name is set, since the CLI has no option for either. The JID, password and display name are `account.jid`, `account.password` and `account.name` of the content file in use. The last line must print `1`:

   ```bash
   BIN=$(swift build --show-bin-path)
   DUCKO_PROFILE=$PROFILE "$BIN/DuckoCLI" account add tobias@pond.example --password demo --host 127.0.0.1 --port $PORT --no-connect
   sqlite3 "$STORE/default.store" "UPDATE ZACCOUNTRECORD SET ZREQUIRETLS=0, ZALLOWSPLAIN=1, ZCONNECTONLAUNCH=1, ZDISPLAYNAME='Tobias'; SELECT changes();"
   ```

4. Prove the stub before any window appears:

   ```bash
   BIN=$(swift build --show-bin-path)
   DUCKO_PROFILE=$PROFILE "$BIN/DuckoCLI" roster list
   ```

   It must print `connected as tobias@pond.example/…` (the `account.jid` in use) and the contacts in their groups. On any other result, read `$WORK/stub.log` for the last exchange and fix the stub before continuing.

## Step 4: Create the Conversation

1. Launch the copy's inner binary as a background command, without a trailing `&`. The launch argument switches this instance to overlay scroll bars, so a chat that does not fit its window shows no scroll bar at rest:

   ```bash
   DUCKO_PROFILE=$PROFILE "$APP/Contents/MacOS/DuckoApp" -AppleShowScrollBars WhenScrolling
   ```

2. Wait for the Contacts window with `TITLE="Contacts"`:

   ```bash
   for attempt in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15; do
     PID=$(pgrep -f "^${APP:?}/Contents/MacOS/DuckoApp")
     [ -n "$PID" ] && swift $SCRIPTS/windows.swift "$PID" | grep "onscreen true.*title: $TITLE\$" && break
     perl -e 'select(undef,undef,undef,1)'
   done
   ```

   Continue once it prints the window's line. When it prints nothing, read `$WORK/stub.log` for the last exchange.
3. Push one incoming message through the stub. The stub holds it until the instance has its roster and presence. The chat window then opens by itself at its default size, and the conversation's transcript folder is created:

   ```bash
   echo "<message from='lena@pond.example/laptop' to='{ME}' type='chat' id='seed-1'><body>Hi</body></message>" >> "$WORK/inject.txt"
   ```

4. Wait as in item 2 with `TITLE="Lena Fischer"`. The printed line must show `w 500 h 450`, and `"$STORE/Transcripts"` must hold one folder with one `.jsonl` file.
5. Quit the instance and confirm it is gone. The background launch then reports a failed exit, which is the kill:

   ```bash
   pkill -TERM -f "DuckoDemo.app/Contents/MacOS/DuckoApp"; perl -e 'select(undef,undef,undef,3)'
   pgrep -fl "DuckoDemo.app/Contents/MacOS/DuckoApp" || echo stopped
   ```

## Step 5: Seed the Conversation

With the instance stopped, replace the conversation from Step 4 with the `lena` conversation of `content.json` and clear the unread count. The seeder writes a day file per UTC date, as the app names them, and removes the folder's other day files. The last line must print `1`:

```bash
python3 $SCRIPTS/seed_transcript.py "$(ls -d "$STORE"/Transcripts/*/)" lena
sqlite3 "$STORE/default.store" "UPDATE ZCONVERSATIONRECORD SET ZUNREADCOUNT=0; SELECT changes();"
```

Launch the instance again as in Step 4.1, then wait as in Step 4.2 with `TITLE="Lena Fischer"`. The chat window comes back with its tab.

## Step 6: Capture

Compile `scripts/drive.swift`, which drives the windows by PID, once per work folder:

```bash
mkdir -p "$WORK/bin" && swiftc -O $SCRIPTS/drive.swift -o "$WORK/bin/drive"
```

Close any error banner before capturing, so a failed request does not show in the shot. The command prints `dismissed` and the number of banners it closed:

```bash
PID=$(pgrep -f "^${APP:?}/Contents/MacOS/DuckoApp")
"$WORK/bin/drive" "$PID" dismiss-banners
```

A window that is not the key window shows gray traffic lights, so bring each one to the front before capturing it. Run this once with `SCENE=contacts`, `TITLE="Contacts"` and `OUT=ducko-contacts.png`, and once with `SCENE=chat`, `TITLE="Lena Fischer"` and `OUT=ducko-chat.png`:

```bash
PID=$(pgrep -f "^${APP:?}/Contents/MacOS/DuckoApp")
"$WORK/bin/drive" "$PID" focus "$SCENE"
perl -e 'select(undef,undef,undef,2)'
WID=$(swift $SCRIPTS/windows.swift "$PID" | grep -m1 "onscreen true.*title: $TITLE\$" | cut -d' ' -f1)
screencapture -x -o -l "${WID:?no on-screen window with that title}" "$WORK/shots/$OUT"
```

Each PNG holds the window alone, with transparent corners and no shadow, at the display's scale. On a 2x display the chat window is 1000 by 900 pixels.

Read both PNGs and check each one:

- The traffic lights are colored.
- Every row is whole: no message or contact is cut off at an edge, and no status line is truncated.
- The chat shows no scroll track and no warning banner.
- Presence dots, status messages, and avatars appear for the contacts that have them.
- The account's own status reads Available. Idle auto-away switches it after about five minutes without input, so set it back before capturing.

When a check fails, fix the cause and capture again. For changed messages, quit the instance as in Step 4.5 and repeat Step 5. For changed contacts, restart the stub and relaunch the instance.

## Step 7: Clean Up

Move the PNGs to where the user wants them. Then stop the instance and the stub, and confirm both are gone before removing files. The last line must print nothing:

```bash
pkill -TERM -f "DuckoDemo.app/Contents/MacOS/DuckoApp"
STUB=$(lsof -tiTCP:${PORT:?} -sTCP:LISTEN)
[ -n "$STUB" ] && ps -o command= -p "$STUB" | grep -q "stub.py" && kill "$STUB"
perl -e 'select(undef,undef,undef,3)'
pgrep -fl "DuckoDemo.app/Contents/MacOS/DuckoApp"; lsof -iTCP:${PORT:?} -sTCP:LISTEN
```

Remove what the run created:

```bash
/bin/rm -rf "${STORE:?}"
defaults delete im.ducko.dev.$PROFILE; /bin/rm -f "$HOME/Library/Preferences/im.ducko.dev.$PROFILE.plist"
defaults delete im.ducko.demo; /bin/rm -f "$HOME/Library/Preferences/im.ducko.demo.plist"
/bin/rm -rf "${WORK:?}"
```

When Step 2 packaged `Ducko.app` at the repo root, remove it as well. A leftover from an earlier run has its own work folder: the `pgrep -fl` line shows its path while that instance runs.

When the user may want another round with different content, leave the profile and the work folder in place and tell them so. Stop the instance and the stub either way.

## Changing the Content

The account, contacts, rooms and conversations live in `content.json`, read by `stub.py` and `seed_transcript.py`. The avatars live in `scripts/avatars.swift`, keyed by the same local parts. For other content, copy `content.json` into the work folder, edit the copy, and pass its path: as the third argument of `stub.py` and as `--content` to `seed_transcript.py`.

The same names also appear in the snippets of Steps 3–6 and R2, so change them together:

- The account JID and display name in Step 3.3 and R2.2
- The peer's JID in Step 4.3
- The conversation key, `lena`, in Step 5
- The peer's display name, which is the chat window's title in Steps 4.4, 5 and 6

Rules for the content:

- Use the reserved `.example` domain for every address.
- A contact without an avatar file shows its initials.
- Keep status messages short enough for the contact list's width.
- Four single-line messages fill the default chat window. A fifth one, or a message that wraps, makes it scroll.
- Message times are on `presentation.date` in `presentation.timeZone`, and Steps 4–6 show them in local time. A message's own `date` (`YYYY-MM-DD`) puts it on another day. Keep every date in the past.
- An incoming stanza appended to `$WORK/inject.txt` reaches the running instance. `{ME}` stands for the account's full JID.
- To show messages as missed while offline, write them to `$WORK/archive.txt` while the instance is stopped. Each line holds one message: the time it was sent, a space and the stanza, such as `2026-12-24T08:00:00Z <message from='lena@pond.example/laptop' to='{ME}' type='chat' id='missed-1'><body>Hi</body></message>`. Give each a time after the message pushed in Step 4.3, since the next sign-in fetches only what was sent since then, whatever dates Step 5 seeded. Without the file, the account has no archive. Rooms never have one.
- A room invitation shows its banner in Contacts. Append one `<message from='…' to='{ME}'>` line carrying `<x xmlns='jabber:x:conference' jid='<room address>'/>` after the last relaunch, since a pending invitation is not kept across one.
- A file offer shows its banner in the chat window. Append one `<iq type='set' from='…' to='{ME}' id='…'>` line carrying `<query xmlns='jabber:iq:oob'><url>…</url></query>` after the last relaunch, since a pending offer is not kept across one.
- Each injected stanza takes one line, so write a line break in an injected body as `&#10;`. In an injected body, `` ``` `` fences on lines of their own, before and after the code, make a code block. A seeded message shows them as plain text.
- A message takes `replyTo`, naming another message's `id`, for a reply quote, `reactions` (see [content.json](#contentjson)), and `retracted: true` for the retraction notice. For file cards it takes `attachments`, a list of objects with `id` (a UUID string), `url`, and optionally `fileName`, `fileSize` and `mimeType`. The seeder writes them into the transcript, where a line that fails to decode is dropped without an error.
- An attachment object with `"savedOrigin":"locallySaved"` and a `file:` address as its `url` is shown as a file on this Mac. When its `mimeType` starts with `image/`, other than `image/svg+xml`, and no file exists at that address, the chat shows the missing-image placeholder with the file's name.
- To show an attachment as the user's own upload, give it a web address as its `url` and `"sentFile":{"path":"<absolute path>","size":<bytes>,"modifiedAt":<change date in seconds since 2001-01-01 UTC>}`. It is shown as a file on this Mac as long as that file exists. A picture's file must also have exactly that size and change date, fractions of a second included.
- A contact's `status` may hold `\n` for a status message with line breaks.
- A second account added after Step 3.3's `UPDATE`, with that step's `DUCKO_PROFILE=$PROFILE "$BIN/DuckoCLI" account add` line and `<jid> --password demo --host 127.0.0.1 --port <unused port> --no-connect`, keeps Connect on Launch off and stays offline. The Contacts header then shows the identity switcher and a status such as `Available · 1 Offline`.
- The Contacts window fits its width to the widest contact name, between 200 points and a cap of 280. To change the cap, run `defaults write im.ducko.dev.$PROFILE contactListMaxWidth -float <points>` before launching, with a value from 150 to 400. A cap below 200 sets the width outright. A cap above the fitted width changes nothing, and the stock names fit in 200.
- The stub joins the client to the rooms of `content.json`, with their occupants and subject, and then writes `$WORK/joined/<room address>`. For a room row, add a row to `ZCONVERSATIONRECORD` in `$STORE/default.store` while the instance is stopped, after Step 5's unread update. Copy the chat's row through a temporary table (`CREATE TEMP TABLE t AS SELECT * FROM ZCONVERSATIONRECORD WHERE Z_PK = <chat's>`, then `INSERT INTO ZCONVERSATIONRECORD SELECT * FROM t`), since inserting a copy straight from the table collides on `Z_PK`. Before the insert, update `t` with `ZTYPE` set to `groupchat`, `ZJID` to the room's address, a new `Z_PK` and a `ZID` from `randomblob(16)`, along with the columns below. Then raise `Z_MAX` for that entity in `Z_PRIMARYKEY`. The client joins the room only with `ZREJOINSONCONNECT` set to 1 and the room's `nickname` in `ZROOMNICKNAME`. `ZDISPLAYNAME` names the row, `ZROOMSUBJECT` gives it a caption and `ZUNREADCOUNT` a badge. Seed the room's transcript with `python3 $SCRIPTS/seed_transcript.py "$STORE/Transcripts/<the new ZID as an uppercase hyphenated UUID>" <the room's conversation variant>`.
- A run that edits the roster, such as a Mac preview in which someone can rename, move or regroup a contact, needs a stub that keeps the change. After each `jabber:iq:roster` set, Ducko reads the whole roster back and shows that copy. `stub.py` acknowledges the set but keeps serving the roster its connection started with, so the contact snaps back. Run a copy whose `handle_iq` applies the set's item to `self.contacts` before it sends the result, and then pushes the item to the client as an `<iq type='set'>` roster push. Launch the copy with the content file as its third argument, since its default content path is relative to the script. The change lasts only while the app stays connected, because each new connection reads the content file again.

## Checking How Incoming Messages Render

To check how a change renders incoming message content, such as styling or links, inject the messages rather than seeding them, since a seeded message skips the filters that run on receipt. Work in the Lume VM under a profile, port and work folder of its own, so a kept reference work folder stays untouched:

1. Set up the copy as in R2 items 1 and 2. In both snippets, replace `/Users/lume/work` with the new work folder, `5299` with the new port, and `demo-screenshots` with the new profile, in `DUCKO_PROFILE` and in `STORE`.
2. Launch it with R2 item 3's launch line, changed the same way, and take its PID with `pgrep -f "^<work folder>/DuckoDemo.app/Contents/MacOS/DuckoApp"`.
3. Append one stanza per message to the work folder's `inject.txt`, written as the `inject.txt` bullets of [Changing the Content](#changing-the-content) describe. Give the stanzas double-quoted attributes so they fit inside `vm.sh gui '…'`. The first message opens the chat window, titled with the sender's display name.
4. When the messages do not fit the chat window, enlarge it with `drive <pid> place chat <x> <y> <w> <h>`, which reaches the window through the PID, never by the app's name. Compile `drive` in the VM first: `swiftc -O "/Volumes/My Shared Files/<checkout folder>/Skills/demo-screenshots/scripts/drive.swift" -o <work folder>/bin/drive`.
5. Capture only that window with `screencapture -x -o -l <window id>`, taking the id from the first field of `swift "/Volumes/My Shared Files/<checkout folder>/Skills/demo-screenshots/scripts/windows.swift" <pid>`. Pull the PNG to the host with `vm.sh pull` and read it.
6. Afterwards stop the copy and the stub with `pkill -f "^<work folder>/DuckoDemo.app/"` and `pkill -f "stub.py <port> "`. Then remove `~/Library/Application Support/Ducko-Dev-<profile>`, the `im.ducko.dev.<profile>` and `im.ducko.demo` defaults domains, and the work folder.

## Marketing Screenshots

Marketing shots are landscape desktop scenes: windows arranged on a wallpaper, cropped without the menu bar and the Dock. Stage them in the Lume VM under a work folder, profile, port and bundle ID of their own, so a kept reference work folder stays untouched. The snippets use `/Users/lume/mkt`, `marketing`, `5311` and `im.ducko.marketing`, and a checkout folder named `ducko`, as in [Reference Mode](#reference-mode-for-the-website).

1. Build the copy as in R2 item 1, with `Set :CFBundleIdentifier im.ducko.marketing`, and push it to `/Users/lume/mkt/DuckoDemo.app`. In a kept work folder, remove the old `DuckoDemo.app` first, since `push` merges into an existing bundle. Use this debug copy when a release build is asked for too: a release binary ignores `DUCKO_PROFILE` and opens the VM's real store. The debug UI shows no badge or version number, so tell the requester about the swap.
2. On the host, write `.build/vm-exchange/marketing-content.json` from a copy of the skill's `content.json`, with conversations that fill each shot: a one-to-one chat of about seven messages, a room with four or five people, and older chats that share a word to search Chat History for. Give older messages their own `date`. Keep one variant per peer: `stage` seeds a single variant into each peer's transcript, the tab's or else the first listed.
3. Set up the stub and the account as in R2 item 2, changed as item 1 of [Checking How Incoming Messages Render](#checking-how-incoming-messages-render) says, with `cp "/Volumes/My Shared Files/vm-exchange/marketing-content.json" content.json` in place of its `cp` line and the JID and display name of that file's `account`. Then build the baseline and stage the first scene. `stage` takes the tabs, the first one selected, and optional unread counts. It leaves the copy running and prints `pid <pid>`. Run `stage` again for another set; run `bootstrap` again after any change of `content.json`:

   ```bash
   zsh Skills/lume-vm/scripts/vm.sh gui 'M="/Volumes/My Shared Files/ducko/Skills/demo-screenshots/scripts/marketing.py"; W=/Users/lume/mkt
   python3 "$M" $W marketing im.ducko.marketing bootstrap && python3 "$M" $W marketing im.ducko.marketing stage lena,pondclub,marco "{\"jonas\": 1}"'
   ```

4. Switch the VM to one of the macOS wallpapers on its disk, as the `/lume-vm` skill lists them, and set Stone back when done, since the reference captures rely on it.
5. Arrange each scene with `/Users/lume/mkt/bin/drive`, which `stage` compiles:
   - `drive <pid> place <contacts|chat|transcripts> <x> <y> <w> <h>` moves and resizes a window, in points. Contacts keeps its fitted width, and `place` prints the frame it took.
   - A room's participant list: `drive <pid> press toggle-participant-sidebar`.
   - Chat History: `drive <pid> menu File "Chat History"`, then `drive <pid> menu Edit "Search All Conversations"` and `drive <pid> type <query> --focused`. Select a result row with `drive click <x> <y>`. macOS reopens this window at every later launch of the copy, where it shows behind the next scene. Take its scene last, and close the window afterwards with `drive <pid> focus transcripts` and `drive <pid> menu File Close`.
   - A macOS notice in the top right corner stays until it is closed: `drive hover` over it, then `drive click` the × that appears at its corner.
   - Finish with `drive <pid> focus <scene>` on the window that should show colored traffic lights, then `drive hover <x> <y>` with a point on the desktop outside the crop, such as `40 450`, so neither the pointer nor a hover effect shows. Over the Dock, the icon under the pointer would show its label. A `click` makes its own window key, so it comes before both.
6. Capture with `mkdir -p /Users/lume/mkt/shots && screencapture -x -R<x>,<y>,<w>,<h> /Users/lume/mkt/shots/<name>.png`, in points, which writes 2x pixels. Leave the menu bar (the top 30 points) and the Dock out of the rectangle, and keep it landscape, close to 16:10. Switch appearance with `zsh Skills/lume-vm/scripts/vm.sh appearance dark|light` for a dark variant. Pull each PNG with `vm.sh pull` and read it for cut-off rows, gray traffic lights, a visible pointer, windows of an earlier scene and notices. When it replaces an older picture with the same crop, also run `swift scripts/compare.swift <old> <new> <diff.png>` and check that only what changed in the app differs.
7. Compress a PNG for the web without changing a pixel. With `sharp`, use `keepIccProfile().png({ compressionLevel: 9 })` and leave out `effort`, which reduces the colors to a palette. Against the original, `compare.swift` must print `differing 0` and `max 0`.
8. Afterwards stop the copy and the stub with `pkill -f "^/Users/lume/mkt/DuckoDemo.app/"` and `pkill -f "stub.py 5311 "`, set the appearance back to light, and keep or remove the profile and the work folder as [Step 7](#step-7-clean-up) says, with `marketing` and `im.ducko.marketing` in place of `demo-screenshots` and `im.ducko.demo`.

### The Website's Listing Pictures

The website's `public/screenshots/` holds four pictures that app listings and Ducko's README link to. Retake them with these frames, on the `Sonoma.heic` wallpaper, so only the app's changes show. Values are in points, as `drive place` and `screencapture -R` take them. "Key" marks the window to `focus` last. "Behind" is a frame that the key window covers. All but the dark one are in Light.

| Picture | `stage` | Windows | Crop |
|---|---|---|---|
| `contacts-and-chats.png` | `lena,pondclub,marco` with `{"jonas": 1, "pondclub": 2}` | contacts `290 148 200 555`, chat `510 120 640 610`, key | `120,60,1200,750` |
| `contacts-and-chats-dark.png` | the same, in Dark | the same | the same |
| `group-chat.png` | `pondclub,lena,marco` | chat `270 80 900 700`, key, with the participant list, contacts behind at `320 150 200 555` | `96,40,1248,780` |
| `chat-history.png` | none, goes on from `group-chat.png` | transcripts `160 90 1040 660`, key, searched for `picnic`, first result clicked at `560 171`, chat behind at `300 200 500 450` | `100,50,1160,725` |

Their conversations are in the `content.json` of the VM's kept `/Users/lume/mkt`. Pull a copy first, since item 3's `cp` would overwrite it, as resetting the VM would. Then skip item 2, and of item 3 only start the stub, `bootstrap` and `stage`: the account carries over.

The account is Sam (`sam@pond.example`) with the duck, and Daniel has a koala. Render the avatars into `/Users/lume/mkt/avatars` from a copy of `scripts/avatars.swift` that names the duck `sam` and adds `("daniel", "🐨", 0xDFF8A4, 0xABE435)`.

## Reference Mode for the Website

The ducko.im website recreates the Contacts window, the chat window and the Dock badge, and overlays reference PNGs of the real app on them until they match. The website owns which states exist (`reference/states.json` in `ducko-im/ducko-im.github.io`). This skill owns how to reach each one and capture it, and `content.json` owns what each state shows. The website builds its fixtures from the `content.json` states, so a change of content belongs here.

`scripts/reference.py` runs the whole manifest unattended. It switches the system appearance, turns keyboard navigation off, empties the Dock while capturing it, brings windows to the front, moves the pointer and replaces the clipboard, so run it in the Lume VM (the `/lume-vm` skill), never on a Mac someone is using. Run every `vm.sh` call below outside the sandbox. The snippets assume a checkout folder named `ducko`; in another checkout, replace `ducko` in `/Volumes/My Shared Files/ducko` with that folder's name.

In a linked worktree, `reference.py` fails from the share: its `git` calls exit with 128, because the worktree's `.git` file names a folder the VM does not have. Run it from a clone instead. The clone holds only committed files, so commit the changes before building the app copy. Once R2 item 1 has pushed the app copy, push a clone of the same commit:

```bash
/bin/rm -rf "${WORK:?}/ducko-source" && git clone --no-hardlinks . "$WORK/ducko-source" &&
zsh Skills/lume-vm/scripts/vm.sh gui '/bin/rm -rf /Users/lume/work/ducko-source' &&
zsh Skills/lume-vm/scripts/vm.sh push "$WORK/ducko-source" /Users/lume/work/ducko-source
```

Then use `/Users/lume/work/ducko-source/Skills/demo-screenshots/scripts` in place of the share's `scripts` folder in R2 item 4, in R3 and in [Driving a State by Hand](#driving-a-state-by-hand). Run the snippet again after every rebuild of the app copy, before `build-info`, and after every change to the scripts. `run` compares the clone only with what `build-info` read from it, so it cannot notice a clone that differs from the app copy.

### R1: Tell the User

Tell the user that R3 needs the VM to itself for about five minutes, measured with 43 states in two appearances, plus the setup in R2.

### R2: Set Up the Work Folder

In a work folder kept from an earlier round, run `zsh Skills/lume-vm/scripts/vm.sh gui '/bin/rm -rf /Users/lume/work/DuckoDemo.app'` between item 1's `start` and `push`, since `push` merges into an existing bundle. Of item 2, only copy `content.json`, render the avatars and start the stub: the account carries over, since `bootstrap` restores the folder's first snapshot. Skip item 3, whose setting lasts until the VM is reset. Then repeat item 4.

That snapshot is the store as it was when the folder was first bootstrapped. An account setting the app gained since then takes its migration default, and a default that refuses what the stub offers (such as PLAIN sign-in) breaks the run. `bootstrap` then fails with "no conversation record for … after 30 s", `stub.log` shows the connection closing right after the stream features, and `DUCKO_PROFILE=demo-screenshots DuckoDemo.app/Contents/Resources/ducko account list`, run in the work folder, prints `PLAIN: refused`. Set the folder up again from scratch:

```bash
zsh Skills/lume-vm/scripts/vm.sh gui 'pkill -f "stub.py 5299 "; pkill -f "DuckoDemo.app/Contents/MacOS/DuckoApp"; sleep 1
mv /Users/lume/work "/Users/lume/work-$(date +%Y%m%d)"; /bin/rm -rf "$HOME/Library/Application Support/Ducko-Dev-demo-screenshots"
defaults delete im.ducko.dev.demo-screenshots; defaults delete im.ducko.demo'
```

The old folder stays beside it with its `out` captures. Then run items 1, 2 and 4.

1. On the host, build the copy as in Step 2, leaving out the `Add :NSRequiresAquaSystemAppearance bool true` line. The run sets each appearance through the system, and `reference.py` refuses a copy pinned to light. Then start the VM and push the copy:

   ```bash
   zsh Skills/lume-vm/scripts/vm.sh start &&
   zsh Skills/lume-vm/scripts/vm.sh push "$WORK/DuckoDemo.app" /Users/lume/work/DuckoDemo.app
   ```

2. In the VM, copy the content snapshot, render the avatars, start the stub detached, add the account through the copy's own CLI, and prove the stub. The last line must print `connected as …`:

   ```bash
   zsh Skills/lume-vm/scripts/vm.sh gui 'cd /Users/lume/work; S="/Volumes/My Shared Files/ducko/Skills/demo-screenshots"
   cp "$S/content.json" content.json && mkdir -p avatars && swift "$S/scripts/avatars.swift" avatars >/dev/null
   nohup python3 "$S/scripts/stub.py" 5299 /Users/lume/work /Users/lume/work/content.json >stub.out 2>&1 &
   for i in {1..60}; do lsof -tiTCP:5299 -sTCP:LISTEN >/dev/null && break; sleep 0.5; done
   STORE="$HOME/Library/Application Support/Ducko-Dev-demo-screenshots"; CLI=DuckoDemo.app/Contents/Resources/ducko
   DUCKO_PROFILE=demo-screenshots $CLI account add tobias@pond.example --password demo --host 127.0.0.1 --port 5299 --no-connect
   sqlite3 "$STORE/default.store" "UPDATE ZACCOUNTRECORD SET ZREQUIRETLS=0, ZALLOWSPLAIN=1, ZCONNECTONLAUNCH=1, ZDISPLAYNAME='"'"'Tobias'"'"';"
   DUCKO_PROFILE=demo-screenshots $CLI roster list | head -1'
   ```

   The scripts run straight from the read-only repository share, and everything they write goes to `/Users/lume/work`.
3. Allow the copy's notifications once, since macOS draws no Dock badge for an app whose notifications are off. Launch the copy by its absolute path, so `reference.py` can stop it later:

   ```bash
   zsh Skills/lume-vm/scripts/vm.sh gui 'DUCKO_PROFILE=demo-screenshots nohup /Users/lume/work/DuckoDemo.app/Contents/MacOS/DuckoApp >/dev/null 2>&1 &'
   ```

   Then turn on Allow notifications with Badge application icon in System Settings > Notifications > Ducko, with Peekaboo in the VM, and quit the copy: `zsh Skills/lume-vm/scripts/vm.sh gui 'pkill -f "DuckoDemo.app/Contents/MacOS/DuckoApp"'`. The setting lasts until the VM is reset.
4. Record what the copy was built from: `zsh Skills/lume-vm/scripts/vm.sh gui 'python3 "/Volumes/My Shared Files/ducko/Skills/demo-screenshots/scripts/reference.py" build-info /Users/lume/work'`. Repeat it after every rebuild of the copy.

### R3: Bootstrap and Run

Copy the website's `reference/states.json` into the host's `.build/vm-exchange/` (the VM's `/Volumes/My Shared Files/vm-exchange/`). When the website has no `reference/states.json`, write a manifest listing every `content.json` state with `"appearances": ["light", "dark"]` and the `window` its id's prefix names (`contacts`, `chat` or `dock`). Then:

```bash
zsh Skills/lume-vm/scripts/vm.sh gui 'cd /Users/lume/work; R="/Volumes/My Shared Files/ducko/Skills/demo-screenshots/scripts/reference.py"
python3 "$R" bootstrap /Users/lume/work && python3 "$R" run /Users/lume/work "/Volumes/My Shared Files/vm-exchange/states.json" out'
```

`bootstrap` builds `baseline/`, the store and defaults every state starts from. Run it again after any change of `/Users/lume/work/content.json`. The stub picks up the new content at its next session. A changed `account.jid` or `account.name` needs a new work folder. When `bootstrap` in a kept folder fails with "no conversation record", see the second paragraph of R2.

`run` checks the build, the baseline and the Mac's appearance before it touches `out`, and each refusal names its fix. `--ids a,b` reruns those states into an existing folder captured from the same sources, content, macOS build and settings, and replaces only their files and entries. Each state restores the baseline, seeds its content, launches the copy and performs its live steps. It then checks through Accessibility that the state holds, and captures. A state that fails any of these lands in `skipped` with the step named, and leaves no PNG. Progress goes to `/Users/lume/work/reference.log`.

To check a change to `reference.py` or to some states, run with `--ids` for those states into a new folder, which keeps `out` from the last full run. For changed states, copy the new `content.json` into `/Users/lume/work` and run `bootstrap` first, or the run uses the old states.

After a rebuild of the copy from changed sources, or a change of `content.json`, hand over a full run into a new folder, since `--ids` refuses to merge into a folder captured from other sources or content.

### R4: Check the Captures

Copy `out` to the host (`zsh Skills/lume-vm/scripts/vm.sh pull /Users/lume/work/out <host folder>`) and read every PNG. Accessibility asserts your own status, the badges and typing on tabs, in view or not, and on contact and room rows, the tab overflow control, the input text, the edited message's editor, the reply bar, the buttons beside a message, the phone in the chat header, the selected row, collapsed groups, the empty chat, the key window, the first tab's last message, the last outgoing message's delivery mark and the Dock badge. Only the PNGs show the rest:

- hover effects: the status picker's fill, the traffic lights' glyphs, the fill and close button of Marco's tab
- the accent selection in `contacts-selected-key`, `chat-text-selected-key` and `chat-text-selected-outgoing`, and the unemphasized one in `contacts-selected-inactive` and `chat-text-selected-inactive`
- the "Edited" label inside the edited bubble's corner
- in `chat-editing`, the edit bubble's accent outline and size, and the other messages dimmed around it
- in `chat-tabs`, the first tab and Pond Club's badge in full view, and the tabs fading out at the trailing edge, where the bar scrolls on
- the reactions at the bubbles' lower edge, the own ones in the accent color, and the "+N" in `chat-room-reactions`
- the quotes inside the bubbles in `chat-replies`
- in each `.menu.png`, the whole menu or popover the state names, without a focus ring: the status menu, the message's menu, the emoji picker with the own reaction marked, and the list of all seven reactions
- no hover effect in any state that names none, apart from the buttons beside the message in the menu PNGs of `chat-context-menu` and `chat-reaction-picker`, where React is highlighted too

Rerun anything in `skipped` with `--ids`.

When a PNG shows something that looks off, find out from the code whether it is an app bug or how the app really looks before reporting it. The website recreates what the captures show, so recommend fixing an app bug before the hand-over. Fix a capture problem in `reference.py`, `drive.swift` or `content.json` instead.

### R5: Hand Over and Clean Up

Move `out` into the website's `reference/captures/`. Then stop the stub (`pkill -f stub.py` in the VM) and either `zsh Skills/lume-vm/scripts/vm.sh stop` and `reset`, or keep the work folder for the next round.

### content.json

| Key | Holds |
|---|---|
| `version` | The contract version the website checks |
| `presentation` | `timeZone` and `locale` the run launches the copy with, and the `date` a message falls on unless it names its own |
| `account` | `jid`, `name`, `password` |
| `contacts` | `localpart`, `name`, `group`, `resource`, `show` (null for available, `away`, `xa`, `dnd`, `offline`), `status` |
| `rooms` | `key`, `jid`, `name`, `subject`, own `nickname`, `occupants` with `nick`, `affiliation`, `role` |
| `conversations` | Variants keyed by name: `peer` (a contact's local part or a room's key), `kind` (`chat` or `room`), `messages` with a fixed uppercase `id`, `stanzaID`, `from` (`me`, `peer` or a nickname), `time`, `body`, outgoing `status` (`sent`, which is the default, `delivered` or `read`), and optional `date`, `editedSecondsAgo`, `replyTo`, `reactions` (one entry per person: `from`, named as in a message, and all their `emojis`), `retracted` and `attachments` |
| `states` | One entry per manifest id; unset fields take their defaults |

A state's fields: `key` (the window that is key, by default the manifest's window), `tabs` (conversation variants, the first selected; default `["lena"]`), `overflow` (true when the tabs don't all fit the bar), `lastOutgoingStatus`, `closeAllTabs`, `rooms` (room keys to keep), `unread` (unread counts by conversation variant, such as `{"marco": 3}`), `collapsedGroups`, `selectedContact`, `ownStatus` (`available`, `away`, `xa`, `dnd`, `offline`), `typing` (contacts), `input` (draft text), `editing` (a message id), `replying` (the id of the message a reply is being written to), `hover` (`{"statusPicker": true}`, `{"trafficLights": true}` for the minimize button of the manifest's window, `{"tab": <variant>}` for a tab in full view, or `{"message": <id>}` for a message with the buttons beside it), `menu` (`"status"`, `{"message": <id>}` for the context menu of a plain one-line message in a one-to-one chat, `{"picker": <id>}` for the emoji to react with, or `{"reactions": <id>}` for the list behind "+N" of the only message that has one) and `select` (`{"message": <id>, "range": [start, end]}`, UTF-16 offsets with `end` exclusive into a plain message (no `/me` line, reply quote or reactions) of the first tab's one-to-one chat, within the first line of an incoming body or an outgoing body that fits on one line without wrapping, starting and ending on a non-space character, dragged with the pointer and checked by copying it). A manifest id without an entry is skipped as "no content entry".

The last outgoing message of the first tab must have neither `replyTo` nor `reactions`, since its delivery mark is read from the value of its bubble, which then starts with the quote or is missing.

Tabs past the bar's width are scrolled out of view. Their badge and typing are checked too, but no PNG shows them. A PNG shows only the sum of their unread messages, as a red count on the ⌄ button, which no check reads. For a capture that is to show a tab's badge or typing, pick a tab in full view. Contact rows show unread counts and typing too, and room rows unread counts, with or without a tab. They are checked as well unless the contact's group is collapsed.

### capture.json

`macOS` (`productVersion`, `buildVersion`), `ducko` (the copy's `version`, `commit`, `dirty` and `sourceDigest`), `displayScale`, `capturedAt`, `appearanceMethod` (`system`), `environment` (interface style and its automatic switching, accent and highlight color, wallpaper tinting, reduce transparency and increase contrast, each null when unset), `content` (`version`, `sha256` of the `content.json` beside it), `captures[]` and `skipped[]` (`id`, `appearance`, `reason`). A capture has `id`, `appearance`, `window`, `file` and `size` in points. Its `layers[]` holds an open menu or popover: `kind: "menu"`, `file`, `offset` from the window's top-left and `size`, in points. A Dock capture adds `tileSize` and `iconRect`, the 128-point icon's rect within the crop.

Window PNGs hold the window alone, with transparent corners and no shadow, at the display's scale, tagged with the display's color profile. An open menu or popover is drawn into its window's surface, so no capture holds it alone. The window PNG is taken just before it opens. The menu PNG is the window with it open, as wide and tall as both together. Where a menu overhangs its window, its glass shows the VM's plain wallpaper. The Dock PNG is the Dock item's frame rounded outward to whole points, with the Dock set to 128-point tiles and emptied of everything but running apps while capturing. The run restores the Dock's settings afterwards.

### Appearance, Caret and Reproducibility

The run sets the system appearance for each pass through System Events and confirms it from a fresh AppKit process, then sets the original back. On macOS 27.0.1, `scripts/compare.swift` compared an app-level `NSApp.appearance = .darkAqua` against the system's Dark. Two app-level runs matched pixel for pixel. App-level against system Dark differed on 72–93 % of each PNG's pixels, by up to 7 levels per channel, a tint across the window background. The Dock follows only the system appearance anyway. After a macOS update, rerun that comparison before switching to the app-level method.

The copy launches with `-NSTextInsertionPointBlinkPeriodOn 100000000 -NSTextInsertionPointBlinkPeriodOff 0`, which holds a focused field's caret on: five captures 0.3 s apart matched exactly with them, and differed by the caret without them.

The run also turns the system's keyboard navigation off and sets it back afterwards. It is on in the VM, where it draws a focus ring on a popover's first button. The app ignores `-AppleKeyboardUIMode` as a launch argument.

Run `swift scripts/compare.swift <a.png> <b.png> [diff.png]` to compare two runs. It prints the pixels differing by more than 2 in any channel and the largest difference. Given `diff.png`, it draws those pixels in red. Two runs of the same build, content and settings differ only in text anti-aliasing.

### Adding a State

Add the id to the website's manifest and an entry to `content.json`'s `states`, built from the fields above. When the state needs a mechanism the run lacks, add a `drive.swift` command for it, a live step and a check in `reference.py` (through Accessibility, or a readback such as `select`'s copy where Accessibility can't see the result), and the PNG-only signal to R4. The website's fixtures read only a message's `id`, `from`, `time`, `body`, `status`, `editedSecondsAgo`, `replyTo` and `reactions`, so a state that uses `date`, `retracted` or `attachments` also needs the website to draw them.

### Driving a State by Hand

To try something no state covers, such as a smoke test, stage a state from a Python script run in the VM and drive the app from there:

```python
import sys
sys.path.insert(0, "/Volumes/My Shared Files/ducko/Skills/demo-screenshots/scripts")
import reference as R

work = R.Work("/Users/lume/work")
run = R.Run(work, "/Volumes/My Shared Files/vm-exchange/states.json", "/Users/lume/work/manual", None)
run.preflight()
run.parking = work.drive("parking").split()
stop, launch = work.stop, work.launch
launched = []
work.stop = lambda: None if launched else stop()  # `stage` stops the app once it has captured
work.launch = lambda: launched.append(True) or launch()
spec = {**R.DEFAULTS, "key": "chat", **run.content["states"]["chat-room"]}
try:
    run.stage({"id": "chat-room", "window": "chat", "appearances": ["light"]}, "light", spec, "manual-chat-room")
except R.Skip as skip:
    print("stage stopped at %s: %s" % (run.step, skip))
pid = work.process.pid
```

Then use `work.drive(pid, …)` and capture a window by the id `work.windows(pid)` lists with `screencapture -x -o -l <id>`, and call `stop()` at the end. The app shows the VM's current appearance; the appearance argument only names the files. Keyboard navigation stays as the VM has it, so a popover's first button shows a focus ring. Overrides in `spec` change the state, and a spec its assertions no longer match raises `Skip` after launch. To change the store or defaults beyond the state's fields, do it in the `work.launch` wrapper, which runs after the state's setup: a `room@conference/nick` tab written to `chatSavedTabs` there opens a private chat within a room.
