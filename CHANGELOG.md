# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

### Added

- Show who can't read your messages in an encrypted room, and review their new devices there (XEP-0384)
- Name the devices that couldn't read an encrypted message in `ducko send`, `ducko room send`, and `ducko interactive` (XEP-0384)
- Hold a message in `ducko interactive` until you decide about new devices, and trust them all at once with `/omemo-trust <jid>` (XEP-0384)
- Say so in `ducko interactive` when a contact switches encryption on or asks for unencrypted messages
- Turn Trust On First Use on or off for `ducko` with `/pref tofu` in `ducko interactive`
- Open `xmpp:` links in messages and from other apps, such as your browser, as a chat or with Add Contact or Join Room filled in, and send nothing until you do
- Choose which app opens `xmpp:` links in Settings ▸ General, when you have more than one that can
- Take an `xmpp:` link in place of an address in `ducko send`, `room join`, and `roster add`, and in `send`, `/join`, and `/add` in `ducko interactive`

### Changed

- Ask before a contact's new device, or another of your own, can read your messages, unless you turn on Trust On First Use in Settings ▸ Chat (XEP-0384)
- Ask once after this update, in encrypted chats, about devices that Ducko trusted on first use until now
- Encrypt in `ducko send` and `ducko room send` only to devices you trust, so trust a contact's device in the app or with `ducko omemo trust` before a script writes to them (XEP-0384)
- Require a device's fingerprint in `ducko omemo trust`, and let `/omemo-trust` in `ducko interactive` trust only a key the session has already shown, so that you trust the key you compared and no other (XEP-0384)
- Take the orange shield off a message once you trust the device it came from, in chats and in `ducko history`
- Show the fingerprints of devices you haven't exchanged messages with yet in Device Fingerprints and `ducko omemo devices`

### Fixed

- Show the note that a contact switched encryption on above the message that did it, not below it
- Put a message back into the message field when you send it before its chat has loaded, instead of losing it
- Stop telling a contact that you are typing when you only switch to a chat with an unsent message in it
- Keep Ducko quick while the message field holds a very long text
- Say so when you retract a message in a room you're not in, instead of showing it as retracted only to you
- Go offline right away when a room refuses `ducko room join`, instead of appearing online for up to 10 minutes
- Show the pointing hand over links inside message text too
- Hide the scroll bar of a chat in which nothing scrolls when the Mac always shows scroll bars
- Close the gap below the account's name after you add your first bookmark
- Draw the keyboard focus ring in the Contacts header around the whole status and account, not through their text

## [0.27.0] - 2026-12-31

### Added

- Show what's new in a version when Ducko offers to update to it
- Show how long a contact has been idle in Contacts, in the chat, in their info, and in `ducko roster list` (XEP-0319)
- Share your idle time with contacts while you are automatically Away, or turn both off in Settings ▸ Status (XEP-0319)
- Go through the photos of a grid with the arrow keys in Quick Look
- Close or move a chat tab from its right-click menu, or by touch
- Count the unread messages of chat tabs scrolled out of view on the ⌄ button, and show each chat's in its menu

### Changed

- Color the avatars of people without a photo by their address, or by their nickname in rooms
- Hide the pencil beside a room's topic while you can't change it
- Put the duck to sleep while you are idle in Away too, and pop its bubble in the Dock when you are back

### Fixed

- Turn you back from automatic Away to Available within a second of your return, instead of after up to half a minute
- Keep you automatically Away until you unlock the Mac, instead of turning you Available at the first input on the lock screen
- Keep Do Not Disturb and Extended Away while you are away from the Mac, instead of switching to Away
- Show a contact's status from the right account in their info when two of your accounts have them
- Break a long address in a notice at a dot or the @ instead of in the middle of a name
- Apply edits, retractions, and reactions that arrive right after the message they belong to
- Show messages that arrive in quick succession in the order they were sent
- Show when a message was really edited or retracted, instead of when you joined the room or came online
- Quote the corrected text when a message is edited while you write a reply to it, and don't send a reply to a retracted one
- Show the lock on a message once its text was edited encrypted, and encrypt your own next edit of it

## [0.26.0] - 2026-12-29

### Added

- Show Ducko's license, a link to its source code, and the open-source software it uses in About Ducko
- Choose whether to keep or delete a room's chat history when you destroy the room
- Join the room that replaces a destroyed one from the destroyed room's chat
- Add `/invite` to `ducko interactive`
- Drag a picture from a browser, or a file from another app, straight into a chat
- Save files that were shared as a link from a message's menu, in chats and in Chat History
- Show a file from Chat History in Finder with the message's right-click menu

### Changed

- Require `keep-history` or `delete-history` with `/destroy` in `ducko interactive`
- Refuse `/rejoin` for a destroyed room in `ducko interactive` instead of creating a new room at its address
- Fit chat tabs to their names, so that more of them fit side by side
- Shade the chat tab under the pointer, and more strongly while you press it
- Open pictures that were shared as a link in Quick Look, where you can zoom in
- Open your own file when you click one you uploaded, instead of offering to download it
- Name a shared file in notifications, quotes, and the reply bar instead of showing its link
- Show an SVG as a file instead of drawing it, since it can keep a Mac busy for minutes

### Fixed

- Keep a room and its chat history when someone else destroys the room, and show their reason
- Skip retracted and undecryptable messages when `/reply` picks the message to answer in `ducko interactive`
- Take the "New messages" line away when you react to a message below it
- Open a chat's tab also when you hold the mouse button briefly or the pointer slips a little
- Mark a chat as read up to the message you send or the call you make from another device
- Mark a one-to-one chat as read when another of your devices sends a read receipt for it (XEP-0333)
- Show what you write in a room from another device right away
- Show emoticons you send from another device as you typed them, not turned into emoji
- Stop showing "Couldn't load older messages" in a room's chat before the room is joined
- Show why a room refused a new topic, and keep what you typed
- Say so in Contacts when an invitation to a room could not be delivered
- Delete a room's chat history completely, even when a message arrives while it is being deleted
- Show the fetched messages with `ducko history --server` instead of "No messages found."
- Stop showing your undelivered messages as if your contact had written them, in older history and in `ducko interactive`
- Download a picture shared as a link only once until you quit, even when you open or save it
- Keep a picture you pasted or dragged into a chat visible after its temporary file is gone
- Keep a picture that was made to overload the Mac from freezing the app
- Save received files whose names contain unusual characters, and always directly in the Downloads folder
- Insert text and links that you drop on the message field

## [0.25.0] - 2026-12-27

### Added

- Call people from their chat or Contacts and answer their calls, also with those who use Conversations or Dino (XEP-0353)
- Turn on your camera during a call, after a preview that only you see
- Share a display or a window during a call, with a frame around what the other person sees
- Mute, switch devices, share and hang up from the menu bar while you work in other apps
- Hide your IP address in calls with people outside your contacts, unless you agree to a direct connection
- Show missed calls and how long calls lasted in the chat, in step with your other devices
- Add `/calls` and `/decline-call` to `ducko interactive`, and show calls in the CLI's history
- Remove your own photo with `ducko avatar remove`, or `/avatar remove` in `ducko interactive`

### Changed

- Show a reply's quote inside its bubble instead of above it
- Mark the current status with the system's checkmark in menus, so that VoiceOver can read it

### Fixed

- Keep a previewed link in the message's text when it is part of a sentence
- Quote only a reply's own words when someone answers it, without the message it quoted itself
- Show the reply bar and the search bar in the same color as the rest of the window in Dark Mode
- Keep the buttons beside a wide message in line with the other messages, not at the window's edge
- Keep Contacts from scrolling past its last row into empty space
- Stop a rare crash when the keyboard focus returns to a control that is gone
- Take a chat's notifications out of Notification Center once you have read it, here or on another device
- Stop counting a message as unread once it was deleted, and take its notification back
- Take a file offer's notification back once you have answered the offer or it has ended
- Say in a reply's quote that the quoted message was retracted, instead of leaving the quote empty
- Keep the buttons in a chat's header in place when you switch encryption on or off
- Say on a new Mac that older encrypted messages were not encrypted for this device, not that decryption failed
- Sign out completely at your sign-in provider when you remove an account that signs in with the browser
- Keep a room's private message out of the room's own history when it arrives during `ducko room join`
- Keep addresses that a server names in its errors out of the logs, unless you turn on debug logging
- Let Esc close an open reaction picker or list before it cancels a reply, an edit or a search

## [0.24.0] - 2026-12-26

### Added

- React to messages with an emoji and see who reacted, in chats and rooms (XEP-0444)
- Show React, Reply and a menu with everything else beside the message under the pointer
- Add `/react` to `ducko interactive`, and show reactions there and in the CLI's history

### Changed

- Name the account on the rows of a room that two of your accounts list in Contacts

### Fixed

- Show a contact's photo right away on each new message, instead of their initials for a moment
- Say that you're offline in Bookmarks and Blocked Contacts, instead of showing them as empty
- Keep a room topic in its field when it could not be sent
- Mark deleted messages as `[retracted]` in the CLI's history, instead of showing them as empty
- Take a deleted file's name out of the replies that quote it and out of the CLI's history
- Keep rows in Contacts from covering each other after a relaunch or while a section opens
- Keep a new room's settings in front of its chat, so that what you type goes into the settings
- Show the lock in a chat's header in green while encryption is on
- Delete your photo from the server completely when you remove it in My Profile
- Show your new photo in Contacts and Settings right away
- Say when the server did not save your new photo in your profile, also in `ducko avatar set`
- Keep your devices from announcing your photo to each other over and over, which could end the connection
- Keep a contact's photo when their app only briefly says that they have none
- Open sections such as Advanced and More Details with a click on their name, not only on the arrow
- Put what you choose in the macOS emoji panel into your message, where it could get lost
- Ring the bell in `ducko interactive` only when a line is printed, not for typing notices or receipts

## [0.23.0] - 2026-12-24

### Added

- Count the messages you missed while offline as unread on contacts, chat tabs and the Dock icon
- Show a "New messages" line in a chat above the first message you haven't seen
- Keep what you have read in step with your other devices, when their apps and your server support it (XEP-0490)

### Changed

- Mark edits and deletions that came from a device you haven't trusted, also in `ducko interactive`
- Name the account on the tabs of a room or private chat that is open under two accounts
- Add tooltips and VoiceOver names to the icon buttons in chats, on file cards and in Bookmarks

### Fixed

- Stay offline when another session takes over your connection, instead of reconnecting and pushing it out again
- Show the server's own reason when it ends the connection
- Stop a detailed avatar photo from ending the connection
- Stop a contact from being listed twice when it is added while both the app and the CLI are running
- Load everything you missed in your rooms, not only the last messages each room repeats when you join
- Apply edits and deletions of encrypted messages that were made while you were offline
- Stop a message from showing twice when it arrives directly and from the server's history
- Stop a first message from opening two chats when the app and the CLI receive it together
- Stop marking your own room messages as possibly unsent once the room's history shows them
- Say why a kick, a ban, a voice change, a new topic or removing a bookmark failed
- Say which of the files you picked could not be attached
- Keep the number of blocked contacts in Preferences right after a short connection loss
- Keep blank lines in a room's settings when you save them
- Open the menu beside the chat tabs with a click anywhere on its button
- Let `/pin`, `/mute` and `/pins` work as the first command in `ducko interactive`

### Security

- Harden the installation of updates against malformed update files

## [0.22.0] - 2026-12-22

### Added

- Show your status in the Dock icon, such as a straw hat for Away
- Add `/omemo-trust`, `/omemo-untrust`, `/group-add`, `/group-remove` and `/ask-to-see` to `ducko interactive`
- Mark a message in orange when the connection ended before the server confirmed it
- Show `[sent]` and `[unconfirmed]` in the CLI's history, and warn when a message may not have been sent
- Arrange chat tabs by dragging them, from the Window menu or with VoiceOver

### Changed

- Show a duck with your status's face in the menu bar instead of speech bubbles
- Draw the send button in Ducko's blue, and in gray while it can't be used
- Make the message bar shorter, with a single line of text centered between its buttons
- Title Contact Info's block button Block Contact… instead of naming the contact
- Show how far a sent message has come as one circle: dashed, outlined, checked, then filled once read
- Show the time in message bubbles in smaller text
- Show link previews at the top of the bubble, with the page's picture
- Leave a link out of the message text when its preview stands for it
- Cut long file names in the middle so the extension always shows
- Show Retry and Remove as symbols on a photo in a grid
- Scroll the chat tabs sideways when they don't fit, and always bring the chat you pick into view
- Call a chat by the same name in its tab, header, notifications and Chat History
- Show someone without a name by their full address

### Fixed

- Keep the Dock's unread badge up to date while Contacts is closed
- Take a removed or disabled account's chats out of the Dock badge, Contacts and chat tabs right away
- Fix `/roster`, `/who`, `/group` and `/rename` in `ducko interactive` finding no contacts right after signing in
- Name the person rather than the room in the CLI's room corrections, retractions and relayed invitations
- Show the address as stored in `ducko bookmarks add` and `remove`
- Leave out an empty message id in the CLI's moderation lines
- Stop Contact Info from briefly showing an empty Profile section while it loads
- Leave room below the last message in Chat History
- Show a contact, account, group or room name that holds a line break on one line everywhere
- Skip punctuation such as "&" in avatar initials
- Stop windows such as Add Contact and My Profile from jumping across the screen as they open
- Stop a second My Profile, Invite, New Group or Room Settings window from covering the first
- Say why a photo chosen in My Profile can't be read, instead of ignoring it
- Show the inviter's nickname in the invitation from a room that hides addresses
- Show long sign-in and registration errors in full instead of cutting them off
- Keep an imported account's sign-in error, and the accounts you switched off, when you change tabs in Welcome
- Show the time of files sent together when the last of them failed to upload
- Round the search highlight of a photo in a grid at the grid's corners
- Stop the time from covering the last word of a message in a narrow window
- Show a link's preview even when the page's picture takes too long to load
- Load only the page a received message shows a preview of, instead of every page it links to
- Stop a reply from showing a preview of a link that is only in its quote
- Stop loading a photo sent as a reply before you ask for it
- Stop a room message you edited from appearing a second time when history is loaded from the server
- Show the account as offline right away when you choose Disconnect after a server's certificate changed
- Stop VoiceOver from reading some buttons and marks twice
- Open the private chat instead of the room when you click a room private message's notification
- Name the room in the Invite and Room Settings windows while a private chat there is open
- Follow a contact's new name in an open Chat History window
- Open the same tab when you type a contact's address in another spelling in New Chat
- Tell VoiceOver which chat tab is selected

## [0.21.0] - 2026-12-16

### Added

- Retry a failed file transfer or upload from its bubble, or remove a failed upload
- Show photos sent one after another as a grid in one bubble, each photo keeping its own menu
- Move a contact to another group by dragging it there, or add it to that group with Option
- Move or add a contact to a group from its context menu, including a new group you name
- Change a contact's groups from the CLI with `ducko roster group`
- Add `/retry` and `/affiliate` to `ducko interactive`, and list every affiliation at once with `/affiliations`

### Changed

- Show a message's time and marks inside its bubble, beside the last line when they fit
- Show a file's upload or transfer progress, with Stop, inside its bubble
- Draw files sent one after another as one bubble with one time
- Make sent bubbles a darker blue so their text reads more clearly
- Show the pointing hand over links
- Show Welcome in a smaller window, with an Import tab only when there is something to import
- Show Sign In with Browser… only for an address whose server offers sign-in through a browser
- Say plainly when the password is wrong or the server has no such account
- Edit My Profile in its own window, with the less-used fields under More Details
- Choose each device's trust from a pop-up in Device Fingerprints
- Reset sessions with a contact and your own other devices at once with Reset All Sessions…
- Import accounts as well as chat history with File ▸ Import from Adium…, which replaces Import Adium Logs…
- Say in `ducko omemo devices` when a contact's devices can't be listed, with `listed` in its JSON output
- Show Room Settings in its own window, with General, Access and Members tabs and plain labels
- Open Room Settings when joining creates a room, and unlock the room if you close it unsaved
- Change account settings in place in Settings › Accounts, with each account's status shown in the list

### Fixed

- Fix the text cursor showing over the jump to newest button
- Show the address of a contact without a name only once in Contact Info
- Keep a long Block or Unblock title on one line in Contact Info, with a full-title tooltip
- Keep the rows of Contact Info in place when editing starts or ends
- Keep a contact's name intact when it contains an ampersand or a line break
- Refuse a second change to a contact while the first is still saving, instead of losing the first
- Prevent pasted control characters from disconnecting the account
- Say "1 participant" for a room with one occupant
- Keep a room's password when saving Room Settings without changing it

## [0.20.0] - 2026-12-10

### Added

- Open web and email links in message text with a click, also with VoiceOver
- Show quotes in rich messages with a bar beside them, nested quotes included
- Pin contacts and rooms to a Pinned section at the top of the contact list, in your own order
- Offer Pin and Mute for every contact, including one you have never chatted with
- Show a slashed bell after a muted chat's name and a no-entry sign after a blocked contact's
- Paste copied files and images into the message field to attach them
- Share your status with a contact in one click from Contact Info
- Say in plain words in Contact Info who sees whose status and whether the chat is muted
- Edit a contact's name and group in Contact Info and sync them to your other devices
- Mark pinned, muted and blocked contacts in the CLI's roster lists, and add `/pin`, `/mute` and `/pins`
- Add `/share-status`, `/group` and `/rename` to `ducko interactive`

### Changed

- Scroll long lines in code blocks sideways instead of wrapping them
- Leave muted chats' unread messages out of the badges, and let Hide Offline hide those contacts
- Edit a sent message right in its bubble, leaving the message field's draft and reply as they were
- Open Add Contact, Join Room, Bookmarks, Invite to Room and Custom Status in their own windows
- Ask for confirmation before blocking a contact
- Show Sort Contacts and Hide Offline Contacts in the View menu, and open My Profile, from any window

### Removed

- Remove Send Directed Presence from the contact menu, which Share My Status in Contact Info replaces

### Fixed

- Show the link preview for a message's first web address, even after an email address
- Show a contact as blocked right away when you add an address you had already blocked
- Keep what you type while a message sends, and restore a failed message ahead of it
- Show why a room refused a new nickname instead of dropping the error
- Put keyboard focus in the first field when a form opens, such as Change Nickname

## [0.19.0] - 2026-12-06

### Added

- Step through find matches in chats and Chat History with Edit ▸ Find Next (⌘G) and Find Previous (⇧⌘G), or with Return and Shift-Return in the find bar
- Press Up Arrow in an empty message field to edit your last message, as long as no one has written since
- Show in a room's row and tab whether you are in it, and why not after a kick, ban or refusal
- Join a room you are not in from its menu, or with Rejoin in its tab
- Remove a room from the Rooms list with Remove from List…, keeping or deleting its history
- Add `/rejoin` and `/remove-room` to `ducko interactive`
- Name who kicked, banned or removed an occupant in the CLI's room events and JSON `room_occupant_left` record

### Changed

- Write `device_id` as a string in the CLI's JSON `omemo_recipients_partial` record, like every other OMEMO record, which breaks scripts that read it as a number
- Turn off a bookmark's auto-join when you leave its room, and back on when you join it again
- Keep one-shot CLI room commands from adding rooms to the app's Rooms list or changing the nickname the app rejoins a room with
- Stop sending messages in a room you are not in, keeping your draft

### Fixed

- Fail a room join at once with the room's reason when it refuses you, instead of after a timeout
- Join an auto-join bookmark's room when the bookmark arrives during a connection drop
- Keep text from contacts, rooms and servers on one line in the CLI's plain and colored output, so it can't pass for a line of its own
- List a bookmark added with capital letters in its address once, and remove it with `ducko bookmarks remove` however its address is typed
- Stop showing "Couldn't load older messages" in a chat opened while its account is offline or still connecting, and load its older history once the account connects
- Keep contacts that share a name on different accounts in the same order instead of letting them swap places
- Show why trusting, untrusting or verifying a device failed in Device Fingerprints
- Say "1 file" rather than "1 file(s)" when importing Adium logs, exporting logs and reporting skipped OMEMO devices
- Stop showing a copy of an encrypted message you already read, such as a room's history replayed on rejoin, as undecryptable
- Report the most telling reason, such as a certificate problem, when none of a domain's server addresses can be reached
- Reconnect through the account's usual server address when resuming at the address the server prefers fails, as with Openfire
- Report the server's refusal when `ducko account register` runs without a terminal, instead of prompting again
- Make `/edit` correct your last text message rather than the link of a file you shared after it

## [0.18.0] - 2026-12-05

### Added

- Choose the account in Add Contact, Join Room and Add Bookmark when several accounts are enabled, and pick which account's profile to edit from Contact ▸ My Profile
- Reorder accounts by dragging them in Settings ▸ Accounts or with `ducko account move`, making the first one the default

### Fixed

- Accept or decline a subscription request on the account it arrived on, which the request now names, instead of always on the first account
- Remove a bookmark from the account it belongs to: the Bookmarks list now groups bookmarks by account
- Stop `ducko interactive` from printing "joined" again when someone already in a room changes their status, or when your own presence in a room changes
- Show a room as destroyed, not as left, when its owner destroys it on some servers (XEP-0045)
- Let `ducko account register` finish without a terminal when the server's form also asks for optional details

## [0.17.0] - 2026-12-03

### Added

- Install Ducko with Homebrew: `brew install ducko-im/tap/ducko` ([#7](https://github.com/ducko-im/ducko/issues/7))
- Turn automatic update checks and installs on or off in Settings ▸ General ([#8](https://github.com/ducko-im/ducko/issues/8))

## [0.16.0] - 2026-11-28

### Added

- Exchange encrypted messages with contacts on Conversations and other apps that use the older OMEMO format (XEP-0384)
- Open encrypted files that contacts share in encrypted chats (XEP-0454)
- Show which OMEMO versions each of a contact's devices uses in `ducko omemo devices` and the new `/omemo-devices`

### Changed

- Say why a connection failed, such as an address that can't be found or a refused connection ([#6](https://github.com/ducko-im/ducko/issues/6))

### Fixed

- Fix the first-run import counting its log folders as accounts

## [0.15.0] - 2026-11-26

### Added

- Sign in through the browser on servers that offer it (XEP-0493) ([#6](https://github.com/ducko-im/ducko/issues/6))
- Sign in through the browser from the CLI with `ducko account add --sso` and `ducko account browser-sign-in` ([#6](https://github.com/ducko-im/ducko/issues/6))

### Fixed

- Fix a crash when connecting an account whose port is outside 1–65535
- Fix the same address ending up as two accounts when added twice at once

## [0.14.1] - 2026-11-24

### Changed

- Keep an account's contacts listed as offline while the account is offline or signing in ([#5](https://github.com/ducko-im/ducko/issues/5))

### Fixed

- Fix an account disconnecting when this Mac's encryption setup fails or the server is slow ([#5](https://github.com/ducko-im/ducko/issues/5))
- Fix the onboarding import leaving accounts without a saved password unticked ([#5](https://github.com/ducko-im/ducko/issues/5))

## [0.14.0] - 2026-11-24

### Added

- Mark a contact's OMEMO device verified from the CLI with `ducko omemo verify` or `/omemo-verify`
- Change an account's password from the CLI with `ducko account change-password` or `/change-password`

### Changed

- Style messages as XEP-0393 defines it, including nested quotes and code blocks that name a language
- Check a directly received file with the strongest checksum the sender lists, including SHA-512 (XEP-0300)
- Stop connecting to a domain whose DNS says it offers no XMPP service (XEP-0368)
- Rename the CLI's JSON keys and values to snake_case, which breaks scripts that read the old names
- Print only JSON records on the CLI's standard output under `--output json`

### Fixed

- Fix log lines going missing or cut short when the app and the CLI share a profile
- Fix the HTTP upload size limit being taken from an unrelated form the upload service lists (XEP-0363)
- Fix a sign-in refusal being misread as an unknown error when the server adds its own detail
- Stop presenting Ducko to other clients as a file upload, pubsub or block list service
- Fix a chat's offline notice promising that messages will send when you reconnect
- Fix the Join Room sheet keeping an earlier error after a new channel search starts

## [0.13.0] - 2026-11-18

### Added

- Let a server upgrade a stored SCRAM-SHA-1 password to a stronger hash during sign-in (XEP-0480) ([#3](https://github.com/ducko-im/ducko/issues/3))
- Show a server's registration CAPTCHA in the app and the CLI (XEP-0158, XEP-0221, XEP-0231)
- Show a fresh form after a refused registration, keeping its error and what you typed
- Stop a direct file transfer from its row or with `/cancel` in `ducko interactive`
- Show a direct file transfer's speed and time left, in the app and the CLI
- Type anywhere in a chat window to write a message, and keep keyboard focus where you left it

### Changed

- Show the server's registration form in a sheet over the Welcome window
- End `ducko presence --for` and `--keep-alive` cleanly when the terminal closes
- Explain why a server refused a sign-in partway through
- Tell the contact when you go offline or quit during a direct file transfer
- End a direct file transfer you are receiving when the contact goes offline or data stops arriving
- Mark a direct send delivered only once the contact confirms it arrived (XEP-0234)
- Send in-band direct transfers about four times as fast, without holding large files in memory

### Fixed

- Fix direct file transfers through a server's file transfer proxy stalling just before the end (XEP-0065)
- Fix the app freezing when VoiceOver reads a chat while a file transfer shows its progress

### Security

- Refuse a sign-in when the server asks for excessive password hashing, so it can't stall Ducko
- Never send a password over an unencrypted connection when changing it or registering while signed in (XEP-0077)

## [0.12.0] - 2026-11-15

### Added

- Sign in with SCRAM-SHA-512 and SCRAM-SHA3-512 when the server offers them ([#1](https://github.com/ducko-im/ducko/issues/1))
- Add `ducko account set` and `--allow-plain` to choose how an account may sign in
- Reset the encryption sessions with a contact or device when their messages can't be decrypted (XEP-0384)
- Mark messages decrypted from a device you haven't trusted, in the app and the CLI (XEP-0384)
- Honour a contact's request to receive unencrypted messages (XEP-0384)
- Read encrypted messages that arrived while you were offline once the archive is caught up (XEP-0384)

### Changed

- Distribute Ducko under the GNU GPL v3 alone, without the BoringSSL linking exception
- Never send an account's password to a server offering only plain sign-in, unless you allow it
- Report that refusal in the CLI's JSON `sign_in_refused` record as `plain_not_allowed`
- Wait up to two seconds for a group chat to describe itself before joining it
- Catch up on a group chat's archive once you have rejoined it (XEP-0313)
- Read message archives only from servers and group chats that announce one (XEP-0313)
- Explain in plain words why a sign-in failed instead of showing internal names
- Show encryption fingerprints in the standard OMEMO form, keeping the trust you already gave (XEP-0384)
- Encrypt only to the devices on each recipient's current device list (XEP-0384)
- Encrypt to your own other devices only when they are trusted, as for contacts (XEP-0384)
- Send encrypted group messages only in group chats that reveal their members' addresses (XEP-0384)
- Replace your encryption device's signed key every week (XEP-0384)
- Keep bookmarks working when another app set up the server's bookmark storage differently (XEP-0402)

### Fixed

- Stop duplicate messages appearing when the same archive range is read twice (XEP-0313)
- Skip archive pages the server reports as still changing and load them on a later try (XEP-0313)
- Restore your encryption device when another app removes it, and never reuse another device's id (XEP-0384)
- Fetch a contact's device list again when a message comes from a device not on it (XEP-0384)

### Removed

- Remove `ducko account reset-security`, which `ducko account set --allow-plain` replaces

### Security

- Stop someone who takes a group chat member's nickname from editing or retracting their messages (XEP-0308, XEP-0424, XEP-0421)
- Show a group chat message someone else posted under your nickname as theirs (XEP-0421)
- Trust a message's server-assigned id only from a server or group chat that announces such ids (XEP-0359)
- Stop a sign-in whose options or encryption version were tampered with on the way (XEP-0474, XEP-0515) ([#2](https://github.com/ducko-im/ducko/issues/2), [#4](https://github.com/ducko-im/ducko/issues/4))
- Tie sign-ins to the encrypted connection on servers that support only the TLS 1.3 form (XEP-0440)
- Refuse a sign-in instead of dropping protection the server offers but Ducko can't use (XEP-0440)
- Ignore a request for unencrypted messages from a device you haven't trusted (XEP-0384)
- Drop elements meant for the server, such as delivery hints, found inside an encrypted message (XEP-0420)

## [0.11.0] - 2026-10-23

### Added

- Add a `nickname` field to the CLI's JSON typing and room subject records
- Add `kind` and `condition` to the CLI's JSON `authentication_failed` record, and a `setup_failed` disconnect reason

### Changed

- Offer Verify in Device Fingerprints only once a device's fingerprint is known

### Fixed

- Keep reconnecting after a lost connection until the server is reachable again
- Keep retrying an account that can't connect at launch, and wait while there is no network
- Notice a lost network or a server that stopped answering within seconds instead of minutes
- Say why a server's certificate is not trusted, and stop retrying a rejected certificate
- Ask for an imported account's password again only when the server rejects it
- Show a warning instead of "Import Complete" when no imported account could connect
- Start a fresh session when setup fails after connecting, instead of staying half connected
- Retry a sign-in the server stops answering after a minute, instead of waiting indefinitely
- Keep a server's wait between channel searches when the app and the CLI search at once (XEP-0433)
- Keep other apps' data in a bookmark when Ducko saves the bookmark again (XEP-0402)
- Stop assuming a contact still supports what its earlier client advertised (XEP-0115, XEP-0390)
- Accept incoming file transfers from clients that need the receiver to name the sender (XEP-0166)
- Name the occupant in the REPL's room typing and topic lines
- Report a room topic set from the REPL only once the room accepts it
- Find a contact's OMEMO devices in the CLI whatever case the address is typed in

### Security

- Refuse an encrypted message that starts a new session from an untrusted device or unknown key (XEP-0384)
- Refuse a message from a session whose identity key doesn't match the device's fingerprint (XEP-0384)
- Keep refusing a used one-time pre-key, so a recorded message can't be replayed (XEP-0384)
- Refuse to trust a device whose stored fingerprints disagree

## [0.10.0] - 2026-10-21

### Added

- Add a `self` field to the CLI's JSON output for your own room departures and nickname changes
- Add Blocked Contacts to each account's Actions menu in Preferences ▸ Accounts (XEP-0191)
- Add `ducko blocklist list`, `add` and `remove`, and the REPL commands `/block`, `/unblock` and `/blocklist`
- Send replies that other XMPP apps show with their context, including in rooms (XEP-0461)
- Allow correcting, retracting and replying to messages in a private chat within a room (XEP-0308, XEP-0424, XEP-0461)
- Create accounts on servers that ask for more than a username and password (XEP-0077)
- Show a form's title, instructions, descriptions and required fields in registration and room settings (XEP-0004)
- Count down in Join Room until a server that limits channel searches allows the next one (XEP-0433)
- Follow avatar changes made on your account's other devices (XEP-0153)
- Show why an encrypted message can't be read instead of dropping it (XEP-0380)
- Add a `message_type` field to the CLI's JSON correction and retraction records

### Changed

- Send your Mac's name to the server when signing in with the newer sign-in method (XEP-0388)
- Encrypt with the current OMEMO format, which earlier versions of Ducko can't read (XEP-0384)
- Stop adding a plain-text hint to encrypted messages (XEP-0420)
- Publish avatars as PNG pictures of at most 512 pixels, accepting pictures of up to 50 MB (XEP-0084)
- Change the CLI's JSON `registration_form` record to list fields as objects and nest data forms

### Removed

- Remove the service outage warning, which never appeared (XEP-0455)

### Fixed

- Fix an encrypted message gaining an undecryptable twin after the next archive sync
- Keep contacts able to start encrypted chats with you by replacing used one-time keys (XEP-0384)
- Ignore a repeated key exchange instead of showing an old encrypted message again (XEP-0384)
- Keep your encryption device when its stored keys can't be read at sign-in
- Save encryption sessions and fingerprints learned from messages replayed after a resumed connection
- Show a conversation's newest message as its preview, even when an older one arrives later
- Stop counting your own messages sent from another device as unread
- Keep unblocking everyone, background-state updates and roster pre-approval working after a resumed connection
- Use the nickname a room assigns you when you join it (XEP-0045)
- Change your nickname when joining a room you're already in under another one, instead of timing out (XEP-0045)
- Stop an occupant who takes your earlier nickname from being treated as you (XEP-0045)
- Show your role controls in an open room window right after you rejoin under another nickname
- Color room nicknames the way other XMPP clients do (XEP-0392)
- Find channel search services that follow the published standard (XEP-0433)
- Show a room message that also carries a topic as a message instead of a topic change (XEP-0045)
- Tell the contact when a file link they offered can't be downloaded (XEP-0066)
- Keep your block list when another client unblocks an address that names a device (XEP-0191)
- Resume your session after a lost connection on servers that use the newer sign-in method (XEP-0198)
- Show messages from your other devices even when the server can't enable their copies at sign-in (XEP-0280, XEP-0386)
- Show private messages within a room from your other devices in the right private chat (XEP-0280)
- Apply corrections and retractions made on other devices instead of ignoring them (XEP-0308, XEP-0424, XEP-0280)
- Apply corrections and retractions fetched from the server's archive instead of showing them as messages (XEP-0308, XEP-0424, XEP-0313)
- Fix other apps ignoring your retraction of a room message (XEP-0424)
- Keep the reply, attachment and receipt request of a message when you correct it (XEP-0308)
- Stop a correction, retraction or reply from reaching another message that shares its id (XEP-0308, XEP-0424, XEP-0461)
- Show messages delivered while you were offline, and a room's earlier messages, at the time they were sent (XEP-0203)
- Fetch every archived message since you were last online when you reconnect (XEP-0313)
- Send typing notifications only when your typing changes and only to contacts who use them (XEP-0085)
- Send your app's capabilities with every presence, including in rooms (XEP-0115, XEP-0390)
- Keep other apps' bookmark data when saving, and sync bookmark removal and auto-join across devices (XEP-0402)
- Make direct file transfers work with more apps (XEP-0166, XEP-0260, XEP-0261)
- Decrypt encrypted messages you send or receive on another device instead of dropping them (XEP-0280, XEP-0384)
- Decrypt encrypted room messages and private messages within a room (XEP-0384)
- Sign in to an account `ducko account register` created through the `--host` and `--port` it was given
- Hide what you type into a form's password fields, and keep every value of a multi-value field (XEP-0004)
- Accept passwords longer than 128 characters at the CLI's password prompt
- Remove your avatar on servers that can't share avatars (XEP-0153)
- Stop announcing a new avatar to contacts when it couldn't be saved to your profile (XEP-0153)
- Save your first avatar on servers that report a never-saved profile as missing (XEP-0153)
- Name the file `ducko avatar get` saves after the picture's actual format

### Security

- Refuse to save bookmarks on a server that can't keep them private (XEP-0223)
- Send only the headers an upload server is allowed to ask for, with line breaks removed (XEP-0363)
- Ignore bookmarks, avatars and device lists published by a single device instead of the account (XEP-0163)
- Tie sign-in to the encrypted connection when the server supports it (XEP-0440)
- Never use the newer sign-in method over an unencrypted connection (XEP-0388)
- Refuse a sign-in that would send the password once an account has signed in without sending it
- Show an encrypted message as untrusted when its sealed sender, recipient or time don't match (XEP-0420)
- Keep corrections and retractions of an encrypted message encrypted, even after turning encryption off
- Stop offering encryption in a private chat within a room, which Ducko can't encrypt
- Show only the encrypted content of an encrypted message, ignoring unencrypted parts sent alongside it (XEP-0420)

## [0.9.0] - 2026-10-18

### Added

- Show unread messages and typing on contacts in the Contacts window

### Changed

- Show a room's unread count in the Contacts window where its status dot sits
- Keep a contact with unread messages listed while Hide Offline Contacts is on

### Fixed

- Fix a contact's typing indicator staying on after they go offline
- Fix interactive mode and `ducko room join` printing room messages and the "Joined" line twice
- Fix a room that refused your join counting as joined
- Fix Ducko rejoining a room you had just left
- Fix your own `/me` messages reading "* You waves" instead of naming you
- Fix chats and the Contacts window losing names and photos when you go offline
- Fix room nicknames all showing in gray
- Fix Chat History naming contacts by their address instead of their contact list name
- Fix a reply to a contact's message showing their address instead of their name
- Fix room invitations and file offers naming the sender by their address
- Fix Chat History listing a message that arrived late out of time order
- Fix a private chat within a room showing "Couldn't load older messages: Invalid JID" at its start
- Fix messages from your other devices going missing when the server omits their sender address (XEP-0280)
- Fix archived encrypted messages showing the sender's OMEMO fallback text as if they wrote it
- Fix one-off CLI commands such as `ducko send` joining your bookmarked and remembered rooms
- Fix `ducko history --search` accepting `--before` and `--server` and then ignoring them
- Stop asking the server's archive about private chats within a room when you sign in (XEP-0313)
- Fix the name and size of a file you sent being hard to read on your message
- Fix the chat you were looking at counting as read after opening another chat in a new tab
- Fix encrypted messages failing to decrypt after a resumed connection or right after sign-in
- Fix a message that failed to send vanishing without an error
- Fix My Profile and `ducko avatar set` publishing files that aren't readable pictures
- Fix `ducko interactive` printing nothing for an incoming encrypted message
- Fix a delivery mark in a room sometimes landing on an older message of yours

### Security

- Ignore copies of your messages that claim to come from another of your devices instead of your server (XEP-0280)
- Keep addresses and nicknames out of the log file at the default log level

## [0.8.0] - 2026-10-08

### Added

- Add a search over all conversations to the Chat History window
- Add a find bar to the Chat History window (⌘F) that steps through matches across days
- Highlight the searched word inside matching messages, in Chat History and in a chat's find
- Allow selecting and copying part of a message's text, in chats and in Chat History
- Search every conversation of an account with `ducko history --search` or `/searchall`

### Changed

- Rename the Chat Transcripts window to Chat History
- Show every day of an account or an imported history when you select it in Chat History
- Show contact photos next to conversations and days in Chat History
- Open Chat History on your first account from the File menu
- Search a conversation's whole history with `ducko history --search`
- Find messages by attached file name in a chat's find, and never find retracted messages

### Removed

- Remove the conversation type filter from the Chat History toolbar
- Remove message counts and last-message dates from Chat History

### Fixed

- Fix the arrow keys not moving the selection after clicking a row in Chat History or Settings

### Security

- Prevent a message that stacks thousands of accents on one letter from freezing search

## [0.7.0] - 2026-10-06

### Added

- Add a Compact rows option in Settings ▸ Appearance that shows each contact and room on one line
- Add tooltips that show the full text of a cut-off name, status message, room topic or file name

### Changed

- Show the date above the first message of each day in a chat
- Show a multi-line status message, room topic or reply preview in full on one line

### Removed

- Remove themes, so Ducko always uses the former Default theme's look

### Fixed

- Fix a long status pushing your status and avatar against the Contacts window's edges
- Fix a long file name overflowing the placeholder for a missing image
- Fix the chat window briefly showing its header and tabs cut off while a chat opens
- Fix rooms no longer showing new messages or participants after a brief connection drop
- Fix room bookmarks staying empty after your connection briefly drops
- Fix rooms not being joined when your connection drops while Ducko is signing in
- Fix still appearing in a room to others after leaving it while your connection was down
- Fix a room staying disconnected without notice after an unexpected error from its server (XEP-0410)

## [0.6.0] - 2026-10-04

### Added

- Bring back the chat window and its tabs after relaunching Ducko
- Rejoin the rooms you are in whenever Ducko connects, until you leave them
- Add a button that jumps to the newest message while you are scrolled up
- Keep each chat's reading position when switching tabs

### Changed

- Mark a failed direct transfer with `error:` in `ducko interactive` and `/transfers`
- Use clearer wording in file transfer and encryption errors, Device Fingerprints and menu items
- Keep what you are reading in place when messages load or arrive, or the window resizes
- Count messages that arrive while you are scrolled up in a chat as unread
- Show that a contact is typing on the chat's tab only
- Leave a little space between the newest message and the message field
- Open chats, show incoming messages and resize the chat window faster in chats with a long history

### Fixed

- Fix link preview cards missing after relaunching Ducko or loading older messages
- Fix a contact's subscription request disappearing when your connection briefly drops
- Fix a folder being accepted for sending and failing only once the transfer started
- Fix messages changing height, and the chat shifting, when images, delivery marks or transfer updates arrive
- Fix scrolling back in a chat skipping or repeating messages, or loading the wrong part of history
- Fix a read receipt being sent for a chat you had already switched away from

### Security

- Prevent someone else from slipping messages into a chat's history while Ducko loads it from the server (XEP-0313)

## [0.5.0] - 2026-10-03

### Added

- Send a file straight to one of a contact's devices with Send Directly or `/senddirect`
- Switch a chat's encryption on when the contact sends an encrypted message
- Open a contact's chat in the background when they write or offer a file
- Show delivered and read as separate checkmarks on your messages, in the app and the CLI (XEP-0184, XEP-0333)
- Show a typing bubble in a chat's tab while the contact types

### Changed

- Show a photo sent as a file as the photo itself instead of its link
- Load photos from contacts right away in one-to-one chats, and anyone else's only when clicked
- Trust a contact's new devices on first use by default
- Show an undecryptable encrypted message as a muted notice instead of text from the sender
- Offer Copy Link for a shared file in the message context menu, and no longer offer Edit for it
- Show code blocks in their own box with a copy button, and inline code in a monospaced font
- Insert a line break with Shift or Option plus Return, and send with the keypad's Enter key
- Show the typing indicator and a file being received as rows at the end of the chat
- Show a chat's unread count at the start of its tab, in place of the status dot
- Count a chat as read only while its window is focused
- Keep typing and presence updates coming while any Ducko window is on screen (XEP-0352)
- Title notifications with the contact's name from your contact list
- Upload a file with `ducko send --file` by default, and send directly with `--method jingle`

### Fixed

- Fix your profile picture disappearing for your contacts after you sign in or reconnect (XEP-0153)
- Fix line breaks being lost in messages that use styling or mention you
- Fix the status dot in a chat tab sitting further from the tab's edge than the name does
- Fix link previews being unreadable inside your own message bubbles
- Fix contacts showing as offline while online after one of their devices disconnects or you reconnect
- Fix "Last seen" jumping to the moment you connect for contacts who were already offline
- Fix unreadable text in history for imported messages that carry their own background color
- Fix encrypted messages that carry no text showing up as undecryptable (XEP-0384)
- Fix a failed file upload going unreported
- Fix uploaded files losing their original name
- Fix messages sent within the same second showing in the wrong order
- Fix a delivery checkmark or send error landing on the wrong message (XEP-0184)
- Fix a destroyed room reappearing when one of its messages arrives late

## [0.4.0] - 2026-09-24

### Added

- Take a single account offline or back online from its own submenu in the status menus

### Changed

- Group the status menus into All Accounts and Each Account sections when you have several accounts
- Show the header account's own status in the Contacts header, with a count of accounts showing another
- Connect every enabled account when you pick an online status for all accounts
- Keep the account you picked in the Contacts header while it is offline
- Turn on Connect on Launch for imported accounts unless their original settings turned it off

### Fixed

- Show "Not connected to the server" instead of an internal account ID while an account is offline

## [0.3.0] - 2026-09-23

### Added

- Add Get Info (⇧⌘I), History (⌘L) and Send File… (⇧⌘F) to the Contact menu, and ⌘⌫ for Remove Contact…
- Add a Status menu to the menu bar with Available (⇧⌘Y), a ⌘Y away toggle, and Custom…
- Add Close All Chats (⌥⌘W) to the File menu
- Add Select Next Tab (⌃⇥ or ⇧⌘]) and Select Previous Tab (⌃⇧⇥ or ⇧⌘[) to cycle through chat tabs
- Add Show/Hide Contact List (⌘/) to the Window menu
- Add a ⇧⌘H shortcut for Hide Offline Contacts

### Changed

- Fit the Settings window to the pane you are viewing
- Gather the account actions in Settings ▸ Accounts into an Actions menu
- Show the account and saved-status lists as bordered lists with add and remove buttons beneath them
- Ask for confirmation before removing a contact from the Contacts window
- Show the same account's status in the menu bar icon as in the Contacts header

### Removed

- Remove the Notifications settings pane, whose switches had no effect

### Fixed

- Close the Server Info sheet with Escape, as the other account sheets already do
- Keep accounts you took offline disconnected when the Contacts window is closed and reopened

## [0.2.1] - 2026-09-22

### Changed

- Exit the CLI's `omemo trust` with an error when the device is unknown

### Fixed

- Keep CLI JSON output parseable for empty lists, OMEMO commands, and an invalid JID in `/avatar`
- Show usage for an unknown affiliation in the CLI's `/affiliations` instead of listing members
- Prevent the CLI from crashing when in-band registration asks for a password without a terminal
- Save avatars from `avatar get` with the file extension matching their image type
- Show the certificate issuer in Connection Info as readable names instead of raw certificate data
- Let VoiceOver reach the buttons on file attachments, link previews, and incoming file offers individually
- Remove incoming file offers once their account disconnects
- Fail a direct file transfer after two minutes when the recipient accepts but never connects
- Fail a direct file transfer that stalls for 30 seconds, instead of leaving it stuck

### Security

- Accept block list updates only from your own server (XEP-0191)

## [0.2.0] - 2026-09-21

### Added

- Add a General setting to show or hide Ducko's menu bar icon

### Changed

- Require Apple Silicon for the app and bundled CLI
- Report confirmed contact changes separately from incomplete local synchronization or subscription requests
- Show an unavailable cipher suite explicitly in connection details

### Removed

- Remove the nonfunctional "Show Ducko in Dock" setting

### Fixed

- Allow closing Connection Info with Done, Return, or Escape
- Prevent a failed message-history write from crashing Ducko
- Preserve account and conversation settings when first saving them
- Preserve reply context in synced and archived messages (XEP-0461)
- Keep conversation history aligned with the latest conversation, date and search selection
- Keep contact changes and the saved roster version consistent across disconnects, reconnections, and local save failures
- Prevent a connection attempt from restoring an account after it has been disconnected
- Keep delayed room-join updates from restoring participants after leaving
- Close pending direct file-transfer connections when cancelling or going offline
- Finish signing out without a half-second wait when the connection has already dropped
- Prevent a failed OMEMO device list read from removing your other devices from encryption (XEP-0384)

### Security

- Accept replies to requests only from the address they were sent to or your own server

## [0.1.0] - 2026-09-16

### Added

- Save files you accept to the Downloads folder and show them in the sender's conversation
- List file offers sent as links next to direct transfers in the offer banner and the CLI

### Changed

- Ask before loading an image a contact links to
- Accept or decline a file offer in the CLI by the id printed with it
- Show whether you have joined a room in the contact list

### Removed

- Remove requesting a file from a contact and changing files in a running transfer, which never worked (XEP-0234)

### Fixed

- Show a readable reason when signing in fails instead of internal error details
- Show readable error messages for connection, registration, file transfer, upload and encryption failures
- Fix Ducko quitting unexpectedly when the server connection or a file transfer drops while sending
- Fix Ducko crashing when the server closes an encrypted connection while messages are still being sent
- Fix connecting hanging indefinitely when a server stops responding during the encrypted handshake
- Fix connections staying open in the background after the server ends them
- Fix direct file transfers hanging when the contact or a proxy refuses or stops responding
- Fix completed direct file transfers later showing as failed, and a second Accept click stalling one
- Fix a rare crash in the update checker
- Fix direct file transfers reporting success when the file arrived incomplete or corrupted
- Fix accepting a link offer reporting the transfer complete without downloading anything
- Fix direct file transfers to clients such as Conversations stalling once they connect
- Fix your status in the Contacts header, account menu and menu bar not reflecting an account's own status

### Security

- Prevent a peer from freezing or crashing a direct file transfer with an invalid block size (XEP-0047)
- Prevent an attacker from slipping unencrypted messages into a connection while it switches to encryption
- Prevent anyone but the person you are transferring with from interfering with a direct file transfer
- Prevent a contact from disguising a file's name or saving it outside the Downloads folder
- Prevent a contact from opening a file on your own computer by sending a link to a local path
- Prevent accepting one file offer from acting on another offer that reuses its id

## [0.0.2] - 2026-09-14

### Added

- Show the first import errors in the Adium import summary, not just their count

### Fixed

- Fix signing in to servers that offer SASL2 authentication (XEP-0388)
- Import Adium chat history for Facebook, MSN, and ICQ contacts whose IDs contain `@` or spaces
- Show readable connection and server error messages instead of internal error codes

## [0.0.1] - 2026-09-14

Initial release.

[Unreleased]: https://github.com/ducko-im/ducko/compare/0.27.0...HEAD
[0.27.0]: https://github.com/ducko-im/ducko/compare/0.26.0...0.27.0
[0.26.0]: https://github.com/ducko-im/ducko/compare/0.25.0...0.26.0
[0.25.0]: https://github.com/ducko-im/ducko/compare/0.24.0...0.25.0
[0.24.0]: https://github.com/ducko-im/ducko/compare/0.23.0...0.24.0
[0.23.0]: https://github.com/ducko-im/ducko/compare/0.22.0...0.23.0
[0.22.0]: https://github.com/ducko-im/ducko/compare/0.21.0...0.22.0
[0.21.0]: https://github.com/ducko-im/ducko/compare/0.20.0...0.21.0
[0.20.0]: https://github.com/ducko-im/ducko/compare/0.19.0...0.20.0
[0.19.0]: https://github.com/ducko-im/ducko/compare/0.18.0...0.19.0
[0.18.0]: https://github.com/ducko-im/ducko/compare/0.17.0...0.18.0
[0.17.0]: https://github.com/ducko-im/ducko/compare/0.16.0...0.17.0
[0.16.0]: https://github.com/ducko-im/ducko/compare/0.15.0...0.16.0
[0.15.0]: https://github.com/ducko-im/ducko/compare/0.14.1...0.15.0
[0.14.1]: https://github.com/ducko-im/ducko/compare/0.14.0...0.14.1
[0.14.0]: https://github.com/ducko-im/ducko/compare/0.13.0...0.14.0
[0.13.0]: https://github.com/ducko-im/ducko/compare/0.12.0...0.13.0
[0.12.0]: https://github.com/ducko-im/ducko/compare/0.11.0...0.12.0
[0.11.0]: https://github.com/ducko-im/ducko/compare/0.10.0...0.11.0
[0.10.0]: https://github.com/ducko-im/ducko/compare/0.9.0...0.10.0
[0.9.0]: https://github.com/ducko-im/ducko/compare/0.8.0...0.9.0
[0.8.0]: https://github.com/ducko-im/ducko/compare/0.7.0...0.8.0
[0.7.0]: https://github.com/ducko-im/ducko/compare/0.6.0...0.7.0
[0.6.0]: https://github.com/ducko-im/ducko/compare/0.5.0...0.6.0
[0.5.0]: https://github.com/ducko-im/ducko/compare/0.4.0...0.5.0
[0.4.0]: https://github.com/ducko-im/ducko/compare/0.3.0...0.4.0
[0.3.0]: https://github.com/ducko-im/ducko/compare/0.2.1...0.3.0
[0.2.1]: https://github.com/ducko-im/ducko/compare/0.2.0...0.2.1
[0.2.0]: https://github.com/ducko-im/ducko/compare/0.1.0...0.2.0
[0.1.0]: https://github.com/ducko-im/ducko/compare/0.0.2...0.1.0
[0.0.2]: https://github.com/ducko-im/ducko/compare/0.0.1...0.0.2
[0.0.1]: https://github.com/ducko-im/ducko/releases/tag/0.0.1
