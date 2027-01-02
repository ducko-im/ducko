---
name: ducko-cli
description: "Operate the Ducko XMPP CLI tool. Use when asked to send XMPP messages, start an interactive XMPP session, list accounts, check roster, view history, manage presence, or test the CLI, including scripted REPL sessions against a live account and smoke-testing stream-level behavior (STARTTLS, stream features) against a local stub server. Covers running commands, authentication, output formats, and all subcommands."
---

# Ducko CLI

## Quick Start

```
ducko <subcommand> [options]
ducko --help
```

Default subcommand is `interactive` (REPL mode).

## Authentication

Password lookup order: the credential store first, then prompt on `/dev/tty` if stdin is a TTY. A release build's store is the macOS Keychain service `im.ducko.credentials.Ducko`. A debug build's is a file under `Ducko-Dev[-<profile>]/` unless `DUCKO_USE_KEYCHAIN=1`, which switches it to the Keychain service `im.ducko.credentials.Ducko-Dev[-<profile>]`. To confirm a Keychain item exists without a prompt, run `security find-generic-password -s <service> -a <jid>` without `-w` or `-g`; it exits 44 when there is none. Accounts can be created with `ducko account add <jid>` or in DuckoApp — a CLI and an app of the same build configuration and profile share the same SwiftData database and credential store. An account that signs in through the browser (XEP-0493, `account add --sso`) is never asked for a password: it connects with its stored grant.

When a connecting command's sign-in fails, stderr adds a hint naming the command that fixes it, before the final `Error: …` line, in every output mode:

- a password sign-in that fails because the server offers sign-in through the browser but no password mechanism the account may use (OAUTHBEARER without SCRAM or PLAIN, or only PLAIN to an account that refuses it) prints `Run 'ducko account browser-sign-in <jid> --replace-password' to switch this account to browser sign-in.`
- a browser account whose grant the provider no longer accepts prints `Run 'ducko account browser-sign-in <jid>' to sign in again.` After the session has connected, `interactive`, `room join` and a presence hold (`--for`/`--keep-alive`) also print it if the provider later rejects the grant.
- a server that offers only PLAIN prints the `account set` hint (see `account set`).

## Global Options

| Option | Description |
|---|---|
| `--output plain\|ansi\|json` | Output format. Defaults to ANSI in terminal, plain when piped. |
| `--account <uuid>` | Select account by UUID. Uses the first account `account list` shows if omitted (see `account move`). |

Each subcommand declares these options itself. Some reject them with "Unknown option", including `account add` and `account delete`. Pass them after the full subcommand path (e.g. `roster list --output json`).

## Subcommands

Unless noted otherwise, each subcommand connects, waits for the first attempt to set up this device's OMEMO encryption, performs its action, and disconnects. The wait keeps a command from running before this device can encrypt, or exiting while its new keys are stored or this device is being published for legacy OMEMO. `interactive`, `room join`, and a `presence` that holds a status do not wait.

`send`, `room join`, and `roster add` take an `xmpp:` link in place of the address, and so do `send`, `/join`, and `/add` in `interactive`. On the shell, put the link in single quotes, since `;` and `?` mean something to it. In `interactive` it needs no quotes. A link without the address of a person or room is refused as an invalid address, and the error leaves out everything from the `?` on.

`send` ignores a text in the link, so give the text or `--file` as usual. A link's resource is dropped too, so `--method jingle` needs a typed full JID to reach one session. A join uses the link's password. An added contact gets the link's name and group, unless the command gives its own.

Give every other command an address, never a link. Most, such as `room members` and `room send`, refuse a link and print it whole, a password in it included. Some act anyway: `/topic` sends it to the current room as part of the topic, and `omemo untrust` reports success without changing anything.

```
ducko send 'xmpp:alice@example.com?message' "Hello"
ducko room join 'xmpp:chat@conference.example.com?join;password=secret'
ducko roster add 'xmpp:alice@example.com?roster;name=Alice;group=Friends'
```

### `send [--file <path>] [--method auto|http|jingle] <jid> [body]`

Send a message or file, then disconnect. At least one of `--file` or `body` is required. When both are provided, the file is uploaded first, then the body is sent as a separate caption message.

`--method auto` (the default) and `http` upload the file over XEP-0363. `jingle` sends it peer-to-peer over XEP-0234 and returns only once the contact has accepted and received it, or the transfer has failed. With a full JID, `jingle` sends to that session. With a bare JID it picks one of the contact's online sessions that takes direct transfers. That needs the contact's presence to have arrived, so in this connect-send-disconnect command a full JID is the reliable form. A direct send appears in the chat's history as a sent file. It is marked `[delivered]` once the contact confirms it arrived, or `[error: <reason>]` when it fails. The contact has 30 seconds to confirm after the last bytes go out. For an in-band transfer, the 30 seconds start once the contact answers the stream's close, or once the close fails. A send left unconfirmed fails as `[error: The contact did not confirm the transfer]`.

In an encrypted chat, a message or an uploaded file goes to the devices trusted for encryption. Stderr names the undecided devices it left out, the account's own included, but no refused ones: `OMEMO: can't read this message: bob@example.com (devices 8, 9). To see and trust devices, run: ducko omemo devices <jid>, then ducko omemo trust <jid> <device-id> <fingerprint>`. The command still exits 0. When no device of the contact is trusted, nothing is sent and the command exits non-zero. Before the error, stderr then lists the devices as `omemo devices` does. When one of them has a key, `To trust a device, run: ducko omemo trust <jid> <device-id> <fingerprint>` follows the list. `room send` does the same for the room's members, and names a member without any device as `carol@example.com (no OMEMO devices)`.

```
ducko send alice@example.com "Hello"
ducko send --file photo.jpg alice@example.com
ducko send --file photo.jpg alice@example.com "Check this out"
ducko send --file photo.jpg --method jingle alice@example.com/resource
```

### `interactive` (default)

REPL mode. Connects once, then accepts commands on stdin:

- `send <jid> <message>` — send a message. It goes to a room only once the account is in it in this session, by `/join` or `/rejoin`, or by a rejoin or autojoin on connect. Otherwise it is sent as a 1:1 message, with a stderr hint when the JID's domain hosts a room the account is in
- In an encrypted chat with a contact, `send`, `/reply`, and `/sendfile` are held while the contact, or the account, has an undecided device that could receive them. In a room, they are held only while no other member has a trusted device. `/edit`, `/retract`, and `/react` are held only while nobody who should get them has one. The command prints an error, each device to decide about as `omemo devices` prints it, and `Held until you decide about each device. /omemo-trust <jid> trusts them all, and /omemo-untrust <jid> <device-id> refuses one.`
  - After the last decision, what was held goes out by itself and prints its result, for a message `[<time>] -> <jid>: <text>`. When nobody it is for has a trusted device by then, it is dropped, and the command prints an error and the devices instead.
  - A chat holds one thing at a time: a further send there prints `error: Cannot send: an earlier send to <jid> is still held, and this one was not kept. Decide about the devices first.` and the devices.
  - `/encrypt <jid> off` prints `Dropped what was held for <jid>, since encryption is off now.` The same line comes after the last decision when encryption was switched off elsewhere meanwhile, such as in the app. A change of an encrypted message is the exception: it still goes out encrypted. A retraction or a reaction that happened elsewhere meanwhile is dropped with `since it is already done.` A held edit is never dropped that way.
  - A held reaction that would go out in the clear by then is not sent, and asks for another `/react`.
  - In a room, a message that goes out prints who was left out, as `send` does. In a chat with a contact, that line names only devices that could not be asked about, such as one without usable keys, and leaves the hint out.
- `/roster` — show contacts grouped with presence indicators and the `[pinned]`, `[muted]` and `[blocked]` markers `roster list` prints
- `/status [status] [message]` — get or set presence status
- `/who` — show online contacts only
- `/history <jid> [limit]` — show message history (default 20 messages)
- `/join <room> [nickname]` — join a MUC room (sets as current room). As the app's Join does, the room is listed in the app, joined again on every connect, and an existing bookmark of it gets auto-join on. The command takes no password of its own. It uses the one in a link, as in `/join xmpp:chat@conference.example.com?join;password=secret`, else the one in the room's bookmark. A join the room refuses prints the refusal as `error: <room>: Refused: …`
- `/leave [room]` — leave a MUC room (uses current room if omitted). As the app's Leave Room does, it also stops the room rejoining on connect and turns auto-join off in its bookmark. A bookmark that could not be updated prints as its own error line, and the leave still counts
- `/rejoin [room]` — join a room you left, under its stored nickname, with the same effects as `/join`. Without an argument it takes the current room, else the room the last `/leave` or `/destroy keep-history` left, unless `/remove-room` took it off the list since. A destroyed room is not joined while its history is kept, whoever destroyed it. The command then prints `error: <room>: Destroyed: <reason> (use /join to create a new room there)`, without `: <reason>` when none was given
- `/remove-room <room> keep-history|delete-history` — leave the room as `/leave` does and remove it from the app's list, keeping its history or deleting it. Without the choice it prints usage and changes nothing
- `/members [room]` — show room occupants
- `/pm <nickname> <message>` — send private message to a room occupant (current room)
- `/topic [[room] text]` — set the topic of a room (current room if omitted). Without arguments it prints the current room, not its topic, and a room address alone is taken as the text. The command waits until the room answers, at most 5 seconds. A topic the room refuses prints the room's reason as an error. An accepted one prints only the room's subject line, and one without an answer prints nothing
- `/nick <nickname>` — change nickname in current room
- `/destroy keep-history|delete-history [reason]` — destroy the current room for everyone (owner only), keeping its history on this Mac or deleting it. The room leaves the app's list and is no longer the current one. Without the choice it prints usage and sends nothing. Prints `Room <room> destroyed.` or `Room <room> destroyed and its history deleted.` A bookmark or history that could not be updated afterwards prints as its own error line. When the server refuses, only the error prints and nothing changes. When no answer comes, an error prints too, but the room may be destroyed all the same. Its history is then kept, even with `delete-history`
- `/invite <jid> [message]` — invite someone to the current room by their bare address. Prints `Invited <jid> to <room>.` once the invitation is sent. An invitation that comes back prints later as `error: <jid> could not be invited to <room>: <reason>`. Nothing prints when one arrives, or when the server drops it silently, as Openfire does for an unknown account
- `/voice grant|revoke <nickname>` — grant or revoke voice (moderator only)
- `/affiliations [member|admin|owner|banned]` — list the current room's members, admins, owners or banned (`outcast` also works). Without an argument it lists everyone with an affiliation, grouped Owners, Admins, Members, then Banned, and prints `No affiliations.` when the lists it got are empty. In that listing, lists the room refuses with `forbidden` are left out. It names them after the rest, as in `The room doesn't let you see: Owners` (JSON: `type: affiliations_refused` with `room` and an `affiliations` array). When the room refuses every list, that note is all it prints. A single named list the room refuses prints the error, and so does any other failure to fetch a list
- `/affiliate <jid> owner|admin|member|banned|none [room]` — set someone's affiliation in a room (current room if omitted), as the app's Members tab does on Save. `banned` sets `outcast` (`outcast` also works), and `none` or `remove` removes the affiliation. JSON: `action: set_affiliation` with `room`, `jid` and `affiliation`
- `/config [submit-default]` — show the room configuration form, or submit the defaults to unlock a new room. The form shows its title, instructions and fixed text, and each field with its description and a `(required)` marker, with text-private values as `********`. In JSON it is one `data_form` record with `title`, `instructions` and a `fields` array, which `/check-registration` nests under `form`. Text and JSON both leave out field options and hidden fields. To see a server's full form, run a throwaway Protocol-layer probe through `vm.sh itest --filter`
- `/rooms [service]` — discover available rooms on MUC service
- `/sendfile [jid] <path>` — send a file (uses current room if jid omitted)
- `/senddirect <jid> <path>` — send a file straight to one of the contact's online devices (XEP-0234) instead of uploading it. The contact's devices are asked first. The command prints an error when the file is missing or is a folder, or when no device takes direct transfers. Otherwise it prints `Sending <file> to <jid> directly. Use /transfers to check progress.` and the prompt returns. A decline, or a transfer that fails once under way, is printed when it happens. A failure before that point, such as the device refusing the offer or the file's contents not being readable, prints nothing and shows only in `/transfers` and the history.
- `/accept [id]` — accept an incoming file offer (Jingle or link) and save it to `~/Downloads`. The id is the one printed in the `[File offer]` line. Without an id, it takes this account's newest offer.
- `/decline [id]` — decline an incoming file offer. Without an id, it takes this account's newest offer.
- `/cancel [sid]` — cancel a direct file transfer still under way, sent or received, and tell the contact. The sid is the one `/transfers` prints. Without a sid, it takes this account's newest one. Prints `Canceled file transfer: <file>` once it stopped the transfer. When there is none to stop, it prints the error `Transfer not found: <sid>`, or `No direct file transfers under way.` without a sid. A transfer that ended just as it was canceled gets the same error.
- `/retry [jid|file]` — send again a file whose direct send failed, in its existing chat message. Only a failure stored in the history counts, and a file with an attempt already running is skipped. Without an argument, it takes this account's newest such file; with one, the file whose contact address or file name matches. It looks through each one-to-one chat's 200 newest messages. Prints `Sending <file> to <jid> directly again. Use /transfers to check progress.` (JSON: `action` `retry_transfer` with the new attempt's `offer_id`, `file_name` and `jid`). When nothing matches, it prints `No failed direct file transfer to retry.` When several different files match, it names them. When the matches all share a file name and a contact, it sends the newest again. A failed upload has no stored failure to retry from: a REPL upload reports its failure as the command's error.
- `/transfers` — list active file transfers with progress. A direct transfer moving bytes also shows its rate and time left once it has run for a second, e.g. `report.pdf (5 MB) [outgoing/jingle] transferring 50% · 250 kB/s · 10 sec left (sid: <sid>)`
- `/calls` — list the account's open calls in the order they became known, such as `[<timestamp>] <- bob@example.com: Audio call, waiting for an answer (id: <id>)`. A call the user placed on another device shows with `->`. One nobody answered within a minute reads `not answered in time` until its outcome is settled a few seconds later. A call that was answered, declined or given up is no longer listed. The CLI carries no sound, so it can neither place nor accept a call, and its session does not announce that it takes calls.
- `/decline-call [id]` — decline an incoming call, which stops it ringing on the user's other devices too. The id is the one the call's line prints. Without an id, it takes this account's newest incoming call. Prints `Declined the call from <jid>.` (JSON: `action` `decline_call` with `call_id` and `from`), or an error: `No incoming call is waiting for an answer.`, `Call not found: <id>. It may have ended.`, `You placed this call on another device. End it there.`, or, once the minute has passed, `The call is no longer ringing`. When several callers use one id, it asks to leave the id out.
- `/savefile <jid>` — decrypt the file the contact last shared in an encrypted message in that chat, and save it to `~/Downloads`. Output never prints such a file's link, which holds its key, so this is how the CLI opens one. Prints `Saved encrypted file to <path>`, or the error `No encrypted file received from <jid>.` when there is none. A link that arrived in a plaintext message is not opened, nor is one in a retracted message. Only the chat's newest 10,240 messages are searched.
- `/add <jid> [name]` — add contact to roster. Only a link can name a group here
- `/remove <jid>` — remove contact from roster
- `/group <jid> [group]` — put a contact in that one group on the server, or without a group take them out of every group. Their name and private alias stay. It prints a roster result as `/add` does, in JSON a `roster_command` record with `operation` `update`. A contact not in the roster prints the error `<jid> is not in your contacts.`
- `/group-add <jid> <group>` and `/group-remove <jid> <group>` — put a contact in one more group, or take them out of one. Their other groups stay, as with `roster group --add` and `--remove`. Everything after the address, trimmed at both ends, is the group's name, so `/group-add alice@example.com Close Friends` adds one group. They print as `/group` does.
- `/rename <jid> [name]` — set a contact's name on the server, or without a name clear it. Their groups stay, and their private alias is cleared once the server's roster matches. It prints as `/group` does.
- `/roster`, `/who`, `/group`, `/group-add`, `/group-remove`, `/rename`, `/pin`, `/mute` and `/pins` read the roster once it has synchronized, waiting up to 15 seconds when it hasn't yet, so they also work as a session's first command. A roster that can't be synchronized prints the error instead. While the account is not connected, `/pin`, `/mute` and `/pins` use the stored contacts.
- `/approve <jid>` — approve subscription request
- `/deny <jid>` — deny subscription request
- `/share-status <jid>` — share your status with a contact, as Contact Info's Share My Status does: approve their pending request, or, where the server supports it, pre-approve one they have yet to send. A contact who already sees your status, or is already pre-approved, is sent nothing. A server that can't pre-approve prints `error: The server can't share your status before they ask.`
- `/ask-to-see <jid>` — ask a contact to let you see their status, as Contact Info's Ask to See Their Status does. It sends a subscription request and leaves the roster entry's name and groups alone, unlike `/add`. Prints `Asked to see <jid>'s status.` (JSON: `action: ask_to_see` with `jid`)
- `/block <jid>` — block an address, as `blocklist add` does
- `/unblock <jid>` — unblock exactly that entry, as `blocklist remove` does
- `/blocklist` — fetch and show the block list, as `blocklist list` does
- `/avatar [jid]` — view avatar info (own if no JID, contact's if given)
- `/avatar remove` — remove your own avatar, as `avatar remove` does
- `/profile` — view own vCard profile
- `/connection-info` — show TLS connection info (protocol, cipher, certificate)
- `/encrypt <jid> on|off` — toggle OMEMO encryption for a conversation. `off` also keeps a contact's encrypted message from switching it back on.
- `/pin <jid> on|off` — pin or unpin the chat with a contact or a listed room, creating the chat when there is none, as the app's Pin does. A new pin goes to the bottom of the app's Pinned section. JSON prints a `command_result` with `action: set_pinned` and `pinned`
- `/pin <jid> up|down` — move a pin one place among the ones `/pins` lists, as the app's Move Up and Move Down do. It prints an error and changes nothing when the JID is not listed there or is already first (`up`) or last (`down`). JSON: `action: move_pin` with `direction`
- `/mute <jid> on|off` — mute or unmute the chat with a contact or a room, creating the chat when there is none. A muted chat neither notifies in the app nor counts toward its unread badges. JSON: `action: set_muted` with `muted`
- `/pins` — list the account's pinned contacts and rooms in the app's pin order, with their markers. It leaves out a pinned chat with someone not in the contacts and a pinned room removed from the list. Both keep their place in the pin order. A listed room prints as `listed_room` in JSON, with `jid`, `pinned`, `muted` and, when the room has one, `name`. Nothing pinned prints `No pinned contacts or rooms.` (JSON: `pins_empty`)
- `/omemo-devices <jid>` — list the contact's OMEMO devices, or your account's for your own JID, with fingerprint, trust and versions, as `omemo devices` does
- `/omemo-trust <jid> <device-id>` and `/omemo-untrust <jid> <device-id>` — trust or untrust a contact's device, as `omemo trust` and `omemo untrust` do
  - `/omemo-trust` takes no fingerprint. It approves only the key the session printed last for the device: with a held or refused send, by `/omemo-devices`, or as the new key in `/omemo-reset`. A later listing with `(no fingerprint)` leaves that key in place.
  - When the session has printed no fingerprint for the device, or only `(no fingerprint)`, it prints an error that points to `/omemo-devices` and trusts nothing.
  - When the device is known by another key by then, it prints the error and the device with that key, and waits for a new decision. A held send also needs a new decision about a device already decided on once the session prints another key for it.
- `/omemo-trust <jid>` — trust every undecided device that the held send in that chat listed, whoever owns it. For a room, give the room's address. With nothing held there, it prints the usage
- `/omemo-verify <jid> <device-id> <fingerprint>` — mark a device verified after comparing its fingerprint, as `omemo verify` does. The fingerprint is typed, so the session need not have printed it
- `/omemo-reset <jid> [device-id]` — reset the OMEMO sessions with the contact's devices, or with your other devices for your own JID, as `omemo reset` does
- `/omemo-setup` — try setting up this device's OMEMO encryption again at once, after an attempt left it incomplete or the server refused it. It prints "Retrying OMEMO setup.", and the attempt's outcome follows as an `OMEMO:` line, as every attempt's outcome does. While the account is not connected, while its first attempt is still running, or once setup is complete, it prints an error instead
- `/pref chatstates on|off` — toggle chat state notifications (typing indicators)
- `/pref markers on|off` — toggle displayed markers (read receipts)
- `/pref tofu on|off` — toggle Trust On First Use, off by default. While it is on, new devices count as trusted and hold nothing back. It applies to every `ducko` command, one-shot ones included, and not to the app, whose setting is its own. In a debug build, the two share the profile's setting
- `/reply <jid> <message>` — reply to the last incoming message from JID, or in the room JID, skipping a retracted message, one that could not be decrypted, and a room message without an id from the room. Ducko accepts a room's ids only when its disco#info lists `urn:xmpp:sid:0`. The reply starts with a quote of that message, unless the message was encrypted and the reply is not.
- `/react <jid> <emoji>` — add an emoji to the newest message in the chat with JID that takes a reaction, from either side, or remove it when you have it there. It looks at the ten newest messages. A room message takes one only once it has an id from the room, as for `/reply`. In a room and its private chats, the room's disco#info also has to list `urn:xmpp:occupant-id:0` or `muc_nonanonymous`. Prints `Added 👍 to message: <id>` or `Removed 👍 from message: <id>`, followed by ` (not encrypted)` when the chat or the message is encrypted and the reaction went out in the clear
- `/retract <jid>` — retract last sent message to JID (a room message only once the room has echoed it, in a room whose disco#info lists `urn:xmpp:sid:0`)
- `/edit <jid> <new-body>` — edit last sent message to JID
- In `/reply`, `/react`, `/retract` and `/edit`, `room@service/nick` names the private chat with that occupant. An address that names none of the account's chats, such as a contact's full JID, is reported as an error.
- `/moderate [reason]` — moderate last message in current room (MUC moderator)
- `/search <jid> <query>` — search the whole message history with JID. Prints the newest 20 matches, oldest first.
- `/searchall <query>` — search all the account's conversations, as `history --search <query>` does. Prints the newest 20 matches.
- `/directed-presence <jid>` — send directed presence to a JID
- `/check-registration [jid]` — show server registration form
- `/submit-registration [jid]` — submit registration to server/component. It prompts for every field the form asks for: a legacy form's elements, such as username, password, nick, name and email, all of them required, or a data form's fields. Enter keeps the current value. A required field asks again until it has one. Input that ends at a field's prompt submits nothing. A form that only names a web page is printed and not submitted. The legacy password and a text-private field read hidden input of at most 4094 bytes from the terminal. Without a terminal, a text-private field keeps its value, and a required one that has none ends with `No <field> provided…`. A boolean field takes yes or no (also y/n, on/off, true/false, 1/0) and asks again on any other answer. A list field takes only a listed option's value or label, comma-separated for list-multi. Text-multi and jid-multi read lines up to an empty one, and jid-multi also splits on commas.
- `/change-password` — change the account's password on the server, as `account change-password` does, then print `Password changed.`
- `/unregister-account` — unregister account from server
- `help` — show available commands
- `quit` / `exit` — disconnect and exit

Interactive mode also prints async events as they arrive: typing indicators, delivery receipts, read markers, warnings about messages that may not have been sent (see Plain), message corrections, reactions, messages about calls (see Plain), the timeline notes that a contact switched encryption on, asked for unencrypted messages, or sent encrypted ones again, Jingle transfer state changes, and MUC lifecycle events (`[new room]`, nickname changes, room destruction, a refused room join, an invitation that came back). A kick, ban or removal from the members names who did it when the room says, as `bob was kicked by alice: spam`. Terminal bell rings on incoming messages and file transfer offers, and not on reactions or messages about calls. A direct transfer's progress line names its sid. Once the transfer has run for a second, the line also shows the rate and the time left, as in plain output: `<sid> (<size>): transferring 50% · 250 kB/s · 20 sec left`.

```
ducko interactive
```

### `history [<jid>]`

View message history from the local database. With `--server`, connects to fetch from the XMPP server. The JID can be left out only together with `--search`.

| Option | Description |
|---|---|
| `--limit <n>` | Maximum number of messages (default: 20) |
| `--before <date>` | Show messages before this ISO 8601 date (pagination). Does not work with `--search`. |
| `--search <query>` | Show the newest messages that contain the keyword |
| `--server` | Fetch from server when local history is empty (requires connection). Does not work with `--search`. |

```
ducko history alice@example.com
ducko history alice@example.com --limit 5
ducko history alice@example.com --before 2026-03-01T00:00:00Z
ducko history alice@example.com --output json --limit 10
ducko history alice@example.com --server
ducko history alice@example.com --search invoice
ducko history --search invoice --limit 50
```

`--search` reads the whole stored history, not only its newest messages. A message matches when its text or the name of a file attached to it contains the keyword, ignoring case and diacritics. A retracted message never matches. Timeline notes are not printed.

With a JID it prints the newest matches of that conversation, up to `--limit`, oldest first.

Without a JID it covers every conversation of the selected account and prints the newest matches, up to `--limit`. They are grouped by conversation and UTC day, newest day first. Each group starts with a line naming the conversation, the day and the number of matches printed for it. Its matches follow, oldest first:

```
--- alice@example.com, 2026-03-12 (2 matches) ---
[2026-03-12T09:14:00.000Z] <- alice@example.com: The invoice is attached
[2026-03-12T09:20:00.000Z] -> alice@example.com: Got the invoice, thanks
--- bob@example.com, 2026-03-10 (1 match) ---
[2026-03-10T16:02:00.000Z] <- bob@example.com: Which invoice do you mean?
```

In JSON that line is a record of its own: `{"count":"2","day":"2026-03-12","jid":"alice@example.com","type":"search_day"}`.

A private chat with a room's occupant is named by the occupant's address, `room@conference.example.com/nick`, in the line and in the record's `jid`. The room itself keeps its bare address.

Without `--server`, `history` reads only the local database, but it still exits with "No accounts configured" until an account exists. Imported Adium conversations stay unlinked until their Adium source account itself is added: run `account add --no-connect` with the exact JID the import stored (the plain JID for Jabber/GTalk, `<escaped UID>@<service>.adium-import` otherwise). That account must also be the one `history` selects, the first account or `--account <uuid>`. Any other account passes the check but prints "No messages found."

A JID starting with `-` (an escaped Facebook import such as `-123\40chat.example.com@facebook.adium-import`) parses as an option: put the options first, then `--`, then the JID.

```
ducko account add --no-connect --password x -- '-456\40chat.example.com@facebook.adium-import'
ducko history --limit 5 -- '-123\40chat.example.com@facebook.adium-import'
```

### `account list`

List all configured accounts. Supports `--output` format. Plain and ANSI lines end with the sign-in settings: `Sign-in: password, PLAIN: refused, TLS: required` for a password account, `Sign-in: browser, TLS: optional` for a browser account. With `--output json` it prints one JSON object per line rather than an array. `sign_in_method` is `"password"` or `"browser"`, and `is_enabled`, `allows_plain` and `require_tls` are the strings `"true"` or `"false"`.

```
ducko account list
ducko account list --output json
```

### `account add <jid> [--password <password>] [--host <host>] [--port <port>] [--no-connect] [--allow-plain] [--sso [--client-id <id>] [--no-browser]]`

Add a new XMPP account. By default it connects to verify credentials and saves the password. Password is prompted interactively if `--password` is omitted. `--host`/`--port` override the connection endpoint. A bare `--port` without `--host` is rejected, and so is a port outside 1–65535. With `--no-connect` the account is persisted *without* connecting or verifying credentials — offline/manual setup; the password is still saved.

`--allow-plain` lets the account send its password to a server that offers only PLAIN (see `account set`). Without it, Ducko refuses to sign in to such a server and rolls the new account back. Stderr then names the command that tries again, `ducko account add <jid> --host <host> --port <port> --allow-plain`, with only the `--host`/`--port` that were given. When the sign-in fails because the server offers sign-in through the browser but no password mechanism the account may use, stderr also names `ducko account add <jid> [--host <host> --port <port>] --sso`. A server that offers only PLAIN and the browser therefore gets both commands.

With `--sso` the account signs in through the browser (XEP-0493) and stores no password. Stderr prints `Open this page to sign in: <url>`, which also opens in the default browser unless `--no-browser` is given. The command waits up to five minutes for the provider's redirect to a loopback port, then fails with `The sign-in was not completed in time`. It connects, and any failure removes the account and revokes its grant.

`--client-id` passes a client the server's administrator set up at the provider. A provider that needs one fails the command, and stderr names the provider, both redirect addresses its client must allow (`im.ducko:/oauth/callback/<digest>` and `http://127.0.0.1/oauth/callback/<digest>`), and the `--client-id <id>` re-run. `--sso` rejects `--password`, `--allow-plain` and `--no-connect`, and `--client-id`/`--no-browser` need `--sso`.

When the server refuses the password, the command exits 1 and prints `Error: The password is wrong for <jid>.`, or `Error: There's no account <jid> on this server.` when the server reports that the account does not exist. Connecting commands on a stored account print the same line. Other authentication failures print `Error: Authentication failed: <reason>`, where the reason is readable text such as "Temporary server failure, try again later".

`account add` has no `--output` option, so to observe a refused password as JSON, add the account with `--no-connect` and run a connecting subcommand with `--output json`, such as `profile`. It uses the first account unless `--account <uuid>` is passed. It emits `{"account":"<uuid>","condition":"not-authorized","kind":"credentials_rejected","message":"<reason>","type":"authentication_failed"}`. `kind` is `credentials_rejected` for a rejected password, `temporary` for a server failure that can clear by itself, `browser_sign_in_only` for a password sign-in to a server that offers only sign-in through the browser, `account_mismatch` for a browser sign-in that signed in to another account than the one entered, and `other` for anything else. `condition` is the server's raw failure condition, either a SASL `<failure>` condition such as `not-authorized` or a SCRAM `e=` value such as `invalid-proof`. It is absent when the server sent neither.

```
ducko account add alice@example.com
ducko account add alice@example.com --password secret
ducko account add alice@example.com --password secret --host 127.0.0.1 --port 5222 --no-connect
ducko account add alice@example.com --sso --no-browser
```

### `account browser-sign-in <jid> [--client-id <id>] [--no-browser] [--replace-password]`

Signs a browser account in through the browser again, replacing its grant once the new one connects, then prints `Signed in through the browser: <jid>`. With `--replace-password` it switches a password account to browser sign-in instead and deletes the stored password only once the account has connected with its grant. A failure keeps the account as it was. `--client-id` and `--no-browser` work as in `account add --sso`, including the client ID hint.

Run against an account that signs in the other way, it fails before opening any page, and stderr names the matching invocation: `--replace-password` for a password account, the plain form for a browser account.

```
ducko account browser-sign-in alice@example.com
ducko account browser-sign-in alice@example.com --replace-password --client-id ducko
```

### `account delete <jid>`

Delete an XMPP account by JID. Disconnects if connected, removes the account from the local database, and deletes stored credentials.

```
ducko account delete alice@example.com
```

### `account set <jid> [--allow-plain|--no-allow-plain] [--require-tls|--no-require-tls]`

Changes an account's sign-in settings without connecting, then prints the account as `account list` does (`--output` is supported). An omitted setting stays as it is. Passing neither, or both forms of one flag, fails with a usage error.

By default an account refuses to sign in to a server that offers only PLAIN, the mechanism that sends the password itself. The app and the CLI share this setting. A sign-in that verifies a SCRAM server signature turns PLAIN off again.

A refused connect exits 1 with `Error: Sign-in refused: …`. Its event line is the refusal text, and stderr follows it with `Run 'ducko account set <jid> --allow-plain' to send the password to this server.` in every output mode. In JSON the event is `{"account":"<uuid>","message":"<text>","reason":"plain_not_allowed","type":"sign_in_refused"}`. It is not an authentication failure, so the password is not to blame.

```
ducko account set alice@example.com --allow-plain
ducko account set alice@example.com --no-require-tls --allow-plain
```

To stage a refusal against the stub server, which offers only PLAIN, add its account as [references/stub-server-smoke-testing.md](references/stub-server-smoke-testing.md) shows, but leave PLAIN off with `ducko account set <jid> --no-require-tls --no-allow-plain`.

To check which SCRAM mechanism a sign-in verified, for example that a server-requested credential upgrade moved the account to a stronger hash on its next sign-in, read `DUCKO_PROFILE=<unique> .build/debug/DuckoCLI logs show --lines 300` for `Signed in with <mechanism>, so a sign-in offering only PLAIN is refused from now on`. A sign-in that verifies a SCRAM server signature logs that info line once it has turned PLAIN off, or `Could not record that the account no longer sends its password to a server offering only PLAIN` when saving that fails. A PLAIN sign-in logs neither.

### `account move <jid> --to <n>`

Moves the account to place `n` in the account order, 1 being the first. It then prints the accounts in their new order, as `account list` does. Every list of accounts follows this order, in the CLI and in the app. Commands without `--account` use its first account. A new account joins at the end. An `n` past the last account fails with "Place n is past the last account" and leaves the order as it was.

```
ducko account move bob@example.com --to 1
```

### `roster list`

List an authoritative, locally saved snapshot for the selected account, grouped with current presence indicators. Waits up to 15 seconds for the identified full roster response to be saved. An empty snapshot completes successfully; JSON emits a `roster_empty` record.

```
ducko roster list
ducko roster list --output json
ducko roster list --account <uuid>
```

Plain output shows `[+]` available, `[~]` away/xa, `[-]` dnd, `[ ]` offline. ANSI uses colored dots. JSON outputs one line per contact/group header.

After the subscription, Plain and ANSI print how long the contact has been idle, such as `idle 12 min`, once that is at least a minute. JSON carries since when as `idle_since`, and leaves the key out for a contact who is active or does not share it.

After that, Plain and ANSI print `[pinned]` and `[muted]` when the contact's chat is pinned or muted, and `[blocked]` when the contact is blocked. JSON carries `pinned`, `muted` and `blocked` as `"true"`/`"false"` on every contact record. A pin or mute made from a running app shows here at once, since the CLI reads the stored state, but a running app shows one made from the CLI only after it relaunches. A block goes through the server, so a connected app shows one made from the CLI as soon as the server announces it.

No format prints a contact's status message, so assert on the presence marker instead.

A contact shown offline is often correct: presence only arrives with `subscription` `to` or `both`. Read `roster list --output json` and check `subscription` before suspecting a rendering bug.

### `roster add <jid> [--name <name>] [--group <group>]`

Add a contact to the roster and send a presence subscription request. Full completion requires server acknowledgement and a saved full roster readback. A sent presence request does not mean the peer approved it.

Add/remove follow-up is bounded to five seconds from acknowledgement. Exit 0 means full completion. Exit 3 means the server confirmed the change but local synchronization or subscription transmission is incomplete, or the current roster differs from the request.

Inspect or synchronize the roster before another mutation. Do not automatically retry a confirmed change. Rejection and unconfirmed remote outcomes remain distinct errors.

JSON includes operation, account, JID, remote/local status, and subscription status. The REPL prints the same result and stays open.

```
ducko roster add alice@example.com
ducko roster add alice@example.com --name "Alice" --group "Friends"
```

### `roster remove <jid>`

Remove a contact from the roster (roster remove).

```
ducko roster remove alice@example.com
```

### `roster group <jid> (--set <group>… | --clear | [--add <group>…] [--remove <group>…])`

Change a contact's groups on the server in one roster update. Their name and private alias stay. `--set` makes the named groups their only ones, `--add` and `--remove` keep their other groups, and `--clear` takes them out of every group. Repeat an option for several groups. Each name is taken whole and verbatim, so `"Friends, Family"`, `None` and `" Work "` are ordinary group names.

It refuses before connecting, as a usage error, when no option is given, when `--set` or `--clear` is combined with another option, when a name is blank, or when a name is in both `--add` and `--remove`. A contact not in the roster exits 1 with `<jid> is not in your contacts.` The change is checked against the roster as just synchronized.

The output is a `roster_command` record with `operation` `update`, and the exit status follows `roster add`: 1 when the change was refused, rejected or unconfirmed, 3 when it only partly completed.

```
ducko roster group alice@example.com --set Friends --set Work
ducko roster group alice@example.com --remove Friends --add Family
ducko roster group alice@example.com --add Family
ducko roster group alice@example.com --clear
```

### `profile`

View own vCard profile.

```
ducko profile
ducko profile --output json
```

### `presence [status] [message] [--for <duration> | --keep-alive]`

Get or set presence status. Without arguments, shows current presence. With a status argument, sets presence.

Valid statuses: `available`, `away`, `xa`, `dnd`, `offline`.

A bare `presence <status>` is one-shot. It connects, sets the status and disconnects, and the disconnect sends unavailable, so peers see the account offline once it exits (stderr says so). To keep a status visible, hold it with `--for <duration>` (a positive whole number ending in `s`, `m` or `h`, such as `30s`, `15m` or `2h`; at most 24h), which disconnects cleanly when the time is up (exit 0), or with `--keep-alive`, which holds until SIGINT, SIGTERM or SIGHUP (exit 130/143/129). The two flags are mutually exclusive, need a status, and refuse `offline`.

```
ducko presence                    # show current
ducko presence away "brb"         # set away with message
ducko presence available          # set available
ducko presence --output json      # JSON output
ducko presence away "brb" --for 15m   # hold away for 15 minutes
ducko presence dnd --keep-alive       # hold dnd until interrupted
```

### `bookmarks list`

List server-side PEP bookmarks.

```
ducko bookmarks list
ducko bookmarks list --output json
```

### `bookmarks add <jid> [--name <name>] [--nickname <nick>] [--autojoin] [--password <pw>]`

Add a bookmark for a room. Publishes to PEP with XEP-0223 persistent storage options.

```
ducko bookmarks add chat@conference.example.com --name "Main Chat" --autojoin
ducko bookmarks add chat@conference.example.com --nickname alice --autojoin
```

### `bookmarks remove <jid>`

Remove a bookmark. Retracts the PEP item.

```
ducko bookmarks remove chat@conference.example.com
```

### `blocklist list`

List the account's block list (XEP-0191) as the server holds it, one address per line, sorted. An entry is a bare JID or a full JID, which blocks only that device of the contact. JSON emits one `block_list_entry` record (`jid`) per entry, or `block_list_empty` (with `account`). Against a server that does not advertise blocking, every `blocklist` subcommand exits 1 and prints `Error: The server does not support blocking`.

```
ducko blocklist list
ducko blocklist list --output json
```

### `blocklist add <jid>`

Block an address, which need not be in the roster. A full JID blocks only that device. Prints `Blocked <jid>.` once the server confirms.

```
ducko blocklist add spam@example.com
ducko blocklist add alice@example.com/laptop
```

### `blocklist remove <jid>`

Unblock exactly the entry the address names, as `blocklist list` prints it: removing a contact's bare JID leaves the entries for their devices in place. Prints `Unblocked <jid>.` once the server confirms.

```
ducko blocklist remove alice@example.com/laptop
```

### `avatar get <jid> [--save <path>]`

Fetch and save a contact's avatar. Tries PEP (XEP-0084) first, falls back to vCard (XEP-0054). By default it saves to `<jid>.<ext>`, with the extension taken from the avatar's MIME type (`png` if the type is unknown).

```
ducko avatar get alice@example.com
ducko avatar get alice@example.com --save alice.jpg
```

### `avatar set <path>`

Publish own avatar from an image file, converted to PNG and scaled down to at most 512 pixels on its longer side. A PNG still larger than 128 KiB is scaled down further, because servers close the connection over a stanza that is too large. Checks the account's server for PEP first, and without it exits 1 with `Error: The server cannot share avatars, so the picture was not published`. It publishes via PEP and updates vCard if server lacks XEP-0398 conversion, then prints the PNG's hash and size. When the server does not store the picture in the vCard, the picture stays published over PEP, and the command exits 1 with `Error: The server did not save the picture in your profile, so some contacts can't see it. Try again.`

```
ducko avatar set photo.png
```

### `avatar remove`

Remove own avatar from PEP and the vCard, as My Profile does. Prints `Avatar removed.` (JSON: `action: remove_avatar`), also when there was none. When the server keeps the picture in the vCard, contacts can still see it, and the command exits 1 with `Error: The server kept the picture in your profile, so contacts can still see it`. When only the picture data may have stayed on the server, the avatar is removed all the same, and the command exits 1 with `Error: Your picture was removed, but the server kept a copy of it`.

```
ducko avatar remove
```

### `account register --server <domain> --username <user> --password <pw> [--email <email>] [--host <host>] [--port <port>]`

Register a new account on a server via XEP-0077 In-Band Registration. Fetches the server's form first and registers on the same connection, then saves the account locally and signs in. With `--host`, and `--port` when given, every connection goes through that endpoint. As in `account add`, a bare `--port` without `--host` is rejected, and `--port` must be between 1 and 65535. When the form asks for more than username, password and email, or for an email `--email` did not give, the command prints it. It does the same with a fresh form when the server refuses the registration. It then prompts for the form's fields as `/submit-registration` does, with the given values filled in. When stdin is not a terminal, the command can submit the form without printing it or prompting, and then reads nothing piped on stdin. It does so only when the form, with the flags' and the server's values, already holds every required value and does not send the user to a web page, and the server has refused nothing yet. `openfire.ducko.test`'s form is one such case. A refusal of that submission ends the command with the error. A form that only names a web page is printed, and the command exits 1. The new account starts with PLAIN allowed, since the registration already gave the server the password over TLS. A sign-in that verifies a SCRAM server signature turns it off (see `account set`).

```
ducko account register --server example.com --username alice --password secret
ducko account register --server example.com --username alice --password secret --email alice@mail.com
```

### `account check-registration --server <domain> [--host <host>] [--port <port>]`

Fetch and display a server's XEP-0077 registration form without registering: its instructions (a data form's own, not the reply's), the web page it names for registering (`Register at:`), and every field it asks for, with the password obscured. Useful for inspecting required fields or CAPTCHAs before calling `account register`. As in `account add`, a bare `--port` without `--host` is rejected, and `--port` must be between 1 and 65535. In JSON, the `registration_form` record carries `redirect_url`, a legacy form's `fields` as `{name, value}` objects (every one required), and a data form under `form`.

```
ducko account check-registration --server example.com
```

### `account change-password <jid>`

Change an account's password on its server via XEP-0077, then print `Password changed: <jid>`. A password account also saves the new password. A browser account keeps signing in with its grant, so nothing is stored. It prompts twice for the new password, reading hidden input from the terminal.

It exits 1 without asking the server when:

- the first entry is empty: `The new password is empty.`
- the second entry differs: `The new passwords do not match.`
- there is no terminal: `No new password provided…`
- the connection is unencrypted: the error names `Sending a password needs an encrypted connection`

```
ducko account change-password alice@example.com
```

### `account unregister <jid> [--include-history]`

Unregister an account from its server via XEP-0077 and remove it locally. With `--include-history`, also deletes stored chat transcripts for the account.

It asks for confirmation and accepts only the full word: pipe `yes`, since `y` prints "Canceled." and keeps the account.

```
ducko account unregister alice@example.com
ducko account unregister alice@example.com --include-history
```

### `server-info`

Show server contact information (XEP-0157) via disco#info.

```
ducko server-info
ducko server-info --output json
```

### `room list [--service <jid>] [--search <keyword>]`

Discover available rooms on a MUC service. Auto-discovers the server's MUC service if `--service` is omitted. Use `--search` / `-q` to search via XEP-0433 Extended Channel Search. When the search service rate-limits the search, the command exits 1 with `Error: The server is limiting channel searches, try again in <n> s`. The wait is the service's `retry-after`, else 10 seconds, doubling with each further limit in a row. It is stored with the account per search service, so later `room list --search` runs, the REPL and the app wait it out too, across relaunches.

```
ducko room list
ducko room list --service conference.example.com
ducko room list --search "test"
ducko room list -q "general"
```

### `room join <jid> [--nickname <nick>]`

Join a room and monitor incoming messages. Stays connected until `quit` or stdin EOF. Supports `send <message>` to send to the room.

`room join`, `room members` and `room send` are visits: they add no room to the app's list, leave the nickname the app rejoins with alone, and are not joined again on connect. A room that refuses the join prints the refusal as `error: <room>: Refused: members only` (in JSON a `room_join_refused` record), and the command exits 1.

```
ducko room join chat@conference.example.com
ducko room join chat@conference.example.com --nickname alice
```

### `room members <jid> [--nickname <nick>]`

Show room occupants grouped by affiliation. Joins the room temporarily to retrieve the occupant list.

```
ducko room members chat@conference.example.com
```

### `room send <jid> <body> [--nickname <nick>]`

Send a single message to a room. Joins the room, sends the message, then leaves and disconnects.

```
ducko room send chat@conference.example.com "Hello everyone"
```

### `omemo fingerprint`

Display own OMEMO device fingerprint (the local device's identity key). Fingerprints show in the form XEP-0384 recommends: the key's Curve25519 form as eight groups of eight lowercase hex digits, matching what other OMEMO 2 clients display. The stored, raw form is the Ed25519 key in hex.

```
ducko omemo fingerprint
ducko omemo fingerprint --output json
```

### `omemo devices <jid>`

List a contact's OMEMO devices with trust status. Only devices on the contact's current device lists are shown, each once; while either list cannot be read, every stored device is. Each line ends with the versions whose list holds the device, OMEMO 2 first: `OMEMO 2`, `legacy` (`eu.siacs.conversations.axolotl`, which Conversations, Monal and Gajim use) or `OMEMO 2, legacy`. A device on no list read on this connection shows no versions. A device without a session shows the key it publishes, or `(no fingerprint)` when it publishes no usable key or its key could not be read. The trust is `undecided`, `trusted`, `verified`, or `untrusted`, as decided, whatever Trust On First Use is set to. With no devices, it prints "No known OMEMO devices for <jid>." when the lists were read, which means the contact has no encryption. It prints "The OMEMO devices of <jid> can't be listed right now." when they couldn't be read and nothing is stored, such as offline.

```
  12345  d9f71a68 33945da8 bda259e2 9a179ad2 e5092fe1 4d7372af 800da323 3b16ce4f  [trusted]  OMEMO 2, legacy
```

```
ducko omemo devices alice@example.com
ducko omemo devices alice@example.com --output json
```

### `omemo trust <jid> <device-id> <fingerprint>...`

Trust an OMEMO device under the key with that fingerprint, so that encrypted messages go to it. Copy the fingerprint from `omemo devices`. It is joined and matched as `omemo verify` does, so paste it unquoted, or give the raw form. It prints the key, as in `Trusted device 12345 for alice@example.com: d9f71a68 …`. Without a fingerprint, the command fails with its usage before it connects.

It exits 1, trusts nothing, and prints the error on stderr for a fingerprint that names another key (`The fingerprint does not match the key of device <id> for <jid>.`), for an unknown device ID or one no longer on the contact's device list, and for a device without a fingerprint: `The key of device <id> for <jid> could not be read, so the device cannot be trusted.`

```
ducko omemo trust alice@example.com 12345 d9f71a68 33945da8 bda259e2 9a179ad2 e5092fe1 4d7372af 800da323 3b16ce4f
```

### `omemo untrust <jid> <device-id>`

Untrust an OMEMO device. Marks the device as untrusted, preventing encrypted sessions with it.

```
ducko omemo untrust alice@example.com 12345
```

### `omemo verify <jid> <device-id> <fingerprint>...`

Mark an OMEMO device verified, after comparing its fingerprint with the one the contact's device shows. The command joins its remaining arguments, so the fingerprint can be pasted unquoted as `omemo devices` prints it. Case and spacing don't matter, and the raw form that `--output json` shows as `fingerprint` is accepted too. It prints `Verified device <id> for <jid>: <fingerprint>`, and JSON emits an `omemo_trust` record with `trust` `verified`.

It exits 1 for a fingerprint that names another key (`The fingerprint does not match the key of device <id> for <jid>.`), and for a device that is unknown or no longer on the contact's device list (`Device <id> not found for <jid>.`). A device whose key could not be read cannot be verified either.

```
ducko omemo verify alice@example.com 12345 d9f71a68 33945da8 bda259e2 9a179ad2 e5092fe1 4d7372af 800da323 3b16ce4f
```

### `omemo reset <jid> [--device <id>]`

Reset the OMEMO sessions with every device on either of the contact's current device lists, in each version whose list holds it, or with one device. With the account's own JID it resets the account's other devices, and naming this device with `--device` is refused. A trusted or undecided device gets a new session and an empty key-exchange message. It is reported as still needing trusting when it is not trusted for encryption, as an undecided device is unless Trust On First Use is on. A device marked untrusted only has its sessions discarded, as do a `--device` on neither list and a device that publishes no usable keys. Keys are unusable when there are none, when their signature does not verify, or when they carry the known key without a pre-key to start a session with. A device whose bundles all carry another identity key is marked untrusted under the new key. When one of its bundles still carries the known key, the device keeps its trust and gets a new session in that version. The other key is then reported as refused. The command prints each device's outcome, with both fingerprints of a changed key, and leaves a note in the chat with the contact (none for the account's own JID).

JSON emits one `omemo_session_reset` record with `jid` and a `devices` list. Each entry has `device_id` and `outcome`: `rebuilt` (with `needs_trusting`, `"true"` or `"false"`), `rebuilt_key_refused` (with `needs_trusting`, and the refused key as raw `new_fingerprint` and displayed `new_display_fingerprint`), `discarded`, `key_changed` (raw `previous_fingerprint`/`new_fingerprint`, displayed `previous_display_fingerprint`/`new_display_fingerprint`), `no_bundle`, `not_listed`, or `failed` (with `error`).

```
ducko omemo reset alice@example.com
ducko omemo reset alice@example.com --device 12345 --output json
```

### `logs show [--lines <n>]`

Print recent entries from `~/Library/Application Support/<app-dir>/Logs/ducko.log`. Default: 50 lines.

Every Ducko process on one `DUCKO_PROFILE` (the app, an `interactive` session, a one-shot command) appends to the same `ducko.log`, so their lines interleave. A line does not name its process. To attribute an event to one process, such as the app's own `Connected via` line, take it from a moment when only that process was running.

```
ducko logs show
ducko logs show --lines 200
```

### `logs export <destination>`

Copy all log files (current + rotated archives) to a directory.

```
ducko logs export ~/Desktop/ducko-logs
```

### `logs path`

Print the absolute path to the log directory.

### `import adium [--path <dir>] [--dry-run]`

Import chat history from Adium logs. Auto-discovers Adium's default logs directory if `--path` is omitted. With `--dry-run`, scans and reports discovered accounts/contacts/files without writing transcripts.

```
ducko import adium
ducko import adium --path ~/Library/Application\ Support/Adium\ 2.0/Users/Default/Logs --dry-run
```

## Output Formats

### Plain

```
[2026-02-27T10:00:00.000Z] <- alice@example.com: Hello
[2026-02-27T10:00:05.000Z] -> alice@example.com: Hi there [delivered]
[2026-02-27T10:00:10.000Z] <- alice@example.com: corrected text [edited]
[2026-02-27T10:00:15.000Z] <- alice@example.com: Secret message [encrypted]
```

`<-` = incoming, `->` = outgoing. In history, one marker shows how far a sent message is known to have come: `[sent]` once the server has it, then `[delivered]` once the contact's receipt arrived, then `[read]` once the contact has read it. `[unconfirmed]` means that it may not have been sent. A message still on its way in the same session has no such marker. Neither has one of which nothing is known, as on a server without stream management (XEP-0198), until something else shows that it arrived. A `history` command run while another Ducko process is still sending the message shows `[unconfirmed]`, since only the sending process knows that it is on its way. The other markers are `[edited]` for corrected messages, `[encrypted]` for OMEMO-encrypted messages, `[untrusted device]` for messages sent, edited or retracted from a device not trusted for encryption, until that device is trusted, `[error: ...]` for errors, and `[reactions: 👍 bob@example.com, alice@example.com; ❤️ bob@example.com]` for who reacted with what, naming occupants by nickname. A retracted message reads `<jid>: [retracted]` in place of its body and files, without `[edited]`. An encrypted message that could not be decrypted reads `<jid>: error: <notice>` in place of its body, and is also marked `[encrypted]`. The notice says why:

- `This message could not be decrypted`
- `This message was not encrypted for this device`
- `This message could not be trusted, because its encryption names another sender, recipient, or time`
- `This message could not be trusted, because it claims to come from a device marked as untrusted`
- `This message could not be trusted, because its device key does not match the stored fingerprint`
- `This message could not be decrypted, because the room does not reveal who sent it`
- `This message is encrypted with <method>, which Ducko cannot decrypt`, for a message encrypted with something other than OMEMO, such as OpenPGP

`interactive` prints an encrypted room message as it prints a plaintext one, `<room>/<nick>: <body>`, followed by `[encrypted]`. One in a room's private chat gets the `[PM]` prefix as well.

A message whose session ended without the server confirming it prints a warning with its text on one line, such as `This message may not have been sent to bob@example.com: Hello`. `send` and `room send` print it on stdout as they disconnect, and still exit 0. `interactive` and `room join` print it when they disconnect, as on `quit`. After a dropped connection, they print it once a new session starts, and not at all when the old one resumes.

A call shows in history as one line that tells how it went, such as `<- bob@example.com: Missed audio call` or `-> alice@example.com: Audio call, 12:34`. A connected session also prints each message about a call as it arrives, such as `<- bob@example.com: Incoming audio call (id: <id>) — /decline-call to decline`, `<- bob@example.com: Stopped calling (id: <id>)` or `-> bob@example.com: Answered on another device (id: <id>) [carbon]`. `[carbon]` marks a copy of what another of the user's devices sent or received. Calls ring no terminal bell.

History also prints timeline notes, which are not messages, on lines of their own, such as `[<timestamp>] -- Encryption enabled because <jid> sent an encrypted message`. Other notes say that a contact asked for unencrypted messages (with any reason they gave), that they sent an encrypted message again after you switched encryption off, or that the encryption sessions with them were reset (listing the devices that need attention). A file a contact was sending directly that did not arrive leaves the note `<file> from <contact> did not arrive: <reason>`. The reason reads, for example, `You canceled the transfer`, `The transfer was canceled`, `The contact went offline` or `The transfer stopped when you went offline`.

### ANSI

Same as plain with color codes (green incoming, cyan outgoing, red errors, dim timestamps). A sent message shows dim `[sent]`, one green checkmark once delivered and two once read, or yellow `[unconfirmed]`. The warning about a message that may not have been sent is a yellow line starting with `⚠ `. Edited shown as dim `[edited]`, retracted as dim `[retracted]`, encrypted as dim green `[encrypted]`, an untrusted device as yellow `[untrusted device]`, reactions as dim `[reactions: …]`, notes dimmed. Default in terminal.

### JSON

Every line on stdout is one JSON record. Prompts go to stderr in every format: registration and data form fields, CAPTCHA image paths, and the confirmations of `account unregister` and `/unregister-account`. So do guidance lines: the `interactive` banner, the hints of `room join`, the unjoined-room hint of `send`, the sign-in hints (see Authentication), the hint after a refused send that names `omemo trust`, and "Room created and locked".

```json
{"body":"Hello","direction":"incoming","from":"alice@example.com","timestamp":"2026-02-27T10:00:00Z","type":"message"}
```

Optional keys: `"action":"true"` for a `/me` message (an outgoing one in history also carries `"actor"`, the account's address), `"attachments":"..."` (comma-separated attachment URLs, leaving out one whose URL is the whole body), `"encrypted_file":"true"` when an attachment is an `aesgcm://` link, `"sent":"true"` for a sent message the server is known to have, `"delivered":"true"` (with `"sent"` also set on a sent message; in `history` every received one carries it too), `"read":"true"` (with `"sent"` and `"delivered"` also set), `"unconfirmed":"true"` for one that may not have been sent, `"edited":"true"`, `"retracted":"true"` for a retracted message (its `body` is then empty, and it names no attachments), `"encrypted":"true"`, `"untrusted_device":"true"` for one that a device not trusted for encryption sent, edited or retracted, `"error":"..."`, `"reactions":[{"emojis":"👍 ❤️","from":"bob@example.com"}]` with an object for each person who reacted (`from` is an occupant's nickname), and `"undecryptable":"true"` for an encrypted message that could not be decrypted (its `body` is then empty, and `"notice"` says why). `attachments` names an `aesgcm://` link by its file name, since the link holds the file's key. An encrypted room message `interactive` prints is a `room_message` record, and one in a room's private chat a `muc_private_message` record, each with `room` and `nickname` in place of `from`. Keys are sorted alphabetically.

`interactive` and `room join` print a `server_ack` record with `message_id` and `account` when the server confirms a message. A one-shot `send` may disconnect before printing it, so read `sent` from `history` there. The warning about a message that may not have been sent is a `send_unconfirmed` record with `message_id`, `to` (or `room`, plus `nickname` in a room's private chat), `body`, `notice` and `account`, plus `attachments` and `encrypted_file` where a `message` record has them. In both, `message_id` is the message's stanza id, as in `delivery_receipt` and `read_marker`.

A call in history is a `message` record whose `body` tells how it went, plus a `call` object with `call_id`, `media` (`audio`, or `audio,video`), `outcome`, `length` (whole seconds, as a string) and `problem` (a phrase such as `Connection lost`), the last three only when known. `outcome` is `answered`, `answered_elsewhere`, `declined`, `declined_elsewhere`, `missed`, `missed_while_on_call`, `busy`, `no_answer`, `cancelled` or `failed`.

A message about a call prints a `call_proposed` (with `media`), `call_ringing`, `call_answered`, `call_declined`, `call_cancelled` (the caller stopped calling) or `call_ended` record. Each has `call_id`, `direction` (who sent the message, not who placed the call), `from` or `to`, `account`, `timestamp`, and `"carbon":"true"` for a copy of what another of the user's devices sent or received. The last three add `reason` and `reason_text` when the message gives them. `"tie_break":"true"` marks a proposal that gave way because both sides called at the same moment. `/calls` prints one `call` record per open call, with the same keys, where `direction` says who placed it, and a `state` of `waiting` or `unanswered`.

A timeline note in history is a record of its own: `{"kind":"encryption_enabled_by_contact","text":"...","timestamp":"...","type":"note"}`. `kind` is also `plaintext_requested` (with `detail` holding the reason when one was given, and in a room `subject` holding the requesting occupant's nickname), `encryption_resumed_by_contact`, `sessions_reset` (with `detail` listing the devices that need attention, if any) or `incoming_file_failed` (with `file_name`, and `detail` holding the reason). `interactive` and `room join` print the first three kinds as they arrive, with `account` and the chat: `from` for a contact, or `room` and `nickname` for an occupant. The text formats then name an occupant as `<room>/<nick>`.

A `jingle_transfer_progress` event carries `sid`, `offer_id`, `progress`, `bytes_transferred` and `total_bytes`, and adds `bytes_per_second` and `seconds_remaining` (whole numbers, as strings) only when they are known. `jingle_transfer_completed` and `jingle_transfer_failed` also carry `offer_id`. For an incoming transfer it matches the `offer_id` of its `file_offer` record. Every event of one transfer carries the same `offer_id`, and a later transfer that reuses the `sid` gets a different one, so `offer_id` rather than `sid` tells two transfers apart. Each account picks its own random `offer_id`, so the sender's and the receiver's `offer_id` for one transfer differ; only the `sid` is the same on both sides.

Every key is snake_case. Values Ducko defines are snake_case too, such as `not_started` in `local_status` or a note's `kind`. A Jingle `reason` is the exception: it keeps the Jingle spelling, such as `transport-reject` or `checksum-mismatch`. Values XMPP defines keep their spelling: message types, presence values, data form field types, stanza and SASL error conditions, and MUC roles and affiliations. An occupant with no affiliation reads `none`, in `room_participant_group` too.

Empty lists emit one `<kind>_empty` record instead of text: `accounts_empty`, `roster_empty`, `bookmarks_empty`, `block_list_empty`, `rooms_empty`, `room_participants_empty`, `searched_channels_empty`, `messages_empty`, `omemo_identity_empty` or `omemo_devices_empty`. `interactive` adds `online_contacts_empty` (`/who`), `pins_empty` (`/pins`), `transfers_empty`, `calls_empty` (`/calls`), `affiliations_empty` (with `room`, and `affiliation` unless a bare `/affiliations` found no one with any affiliation), `room_config_empty` (with `room`), `tls_info_empty` (`/connection-info`), `own_avatar_empty`, `avatar_empty` (with `jid`, also from `avatar get`), `recent_message_empty` (with `purpose`: `retract`, `edit`, `reply` or `react`) and `moderatable_message_empty`. Account-scoped records carry `"account"`. `omemo_devices_empty` adds `"jid"` and `"listed"`, which is `"true"`, or `"false"` when the device lists couldn't be read, and `room_participants_empty` carries `"room"`.

Every OMEMO record writes `device_id` as a string. OMEMO commands emit `omemo_fingerprint` (`fingerprint` and `display_fingerprint`), `omemo_device` (`jid`, `device_id`, `trust`, `versions`, and `fingerprint` and `display_fingerprint` when known), `omemo_trust` (`jid`, `device_id`, `trust`, and, except for `untrusted`, `fingerprint` and `display_fingerprint`) and `omemo_session_reset` records. `versions` is a list such as `["omemo2","legacy"]`, `omemo2` first, and is empty when no list holding the device was read. `fingerprint` is the raw form Ducko stores: the 64 hex digits of an OMEMO 2 key's Ed25519 form, or for a key first seen through legacy OMEMO the 66 hex digits of its `05`-prefixed Curve25519 form. `display_fingerprint` is the grouped Curve25519 form the text output shows, the same for either.

A connected command prints each device list it fetches again or is notified of, one line per version: `OMEMO devices for <jid> (OMEMO 2): 12, 34`, or `(legacy)`. In JSON it is an `omemo_device_list` record with `jid`, `devices` (comma-separated ids), `version` (`omemo2` or `legacy`) and `account`. `omemo_session_established` carries the session's `version` the same way.

A send that skips any trusted device, the contact's or the account's own, such as one with no published keys, prints an `omemo_recipients_partial` record with `conversation`, `dropped` (a list of `jid` and `device_id` objects), `dropped_count` and `account`.

A message or file that undecided devices can't read prints an `omemo_devices_left_out` record with the same keys. Its `dropped` has an entry for each of these devices, and one with only a `jid` for a room member without any device. A send refused because nobody has a trusted device prints an `omemo_device` record for each device beside its `error` record, all on stdout.

`interactive` and `room join` print an `omemo_setup` record for each setup attempt's outcome, with `account`, `status` (`complete`, `incomplete` or `refused`) and, for `refused`, the server's `condition`. Other commands print none.

A confirmation or single answer is a `command_result` record: an `action`, its fields and the human `message`. For example `{"action":"block","jid":"carol@example.com","message":"Blocked carol@example.com.","type":"command_result"}`. The actions are `block`, `unblock`, `add_bookmark`, `remove_bookmark`, `save_avatar` and `publish_avatar` (with `hash` and `size`, and `save_avatar` adding `path` and `mime_type`), `remove_avatar`, and `register_account`.

`interactive` adds `unregister_account` (with `result`: `cancelled`, or `unregistered` with `history_deleted`), `submit_registration`, `change_password`, `send_file_directly`, `accept_transfer`, `decline_transfer`, `cancel_transfer`, `retry_transfer` (with `offer_id`), `decline_call` (with `call_id` and `from`), `save_encrypted_file` (with `path`), `react` (with `original_id`, `emoji`, `added`, and `encrypted`, which is `"true"` when the reaction went out encrypted), `retract`, `edit`, `get_preference` and `set_preference` (with `key` and `enabled`), `set_encryption`, `set_pinned` (with `pinned`), `set_muted` (with `muted`), `move_pin` (with `direction`: `up` or `down`), `share_status` (with `jid` and `result`: `approved`, `pre_approval_sent`, `already_shared` or `already_pre_approved`), `ask_to_see` (with `jid`), `retry_omemo_setup` (with `account`), `hold_send` (with `jid`), `drop_held_send` (with `jid` and `reason`: `encryption_off` or `already_done`), `send_presence`, `approve_subscription`, `deny_subscription`, `leave_room`, `remove_room` (with `room` and `history_deleted`), `destroy_room` (with `room` and `history_deleted`, which is `"true"` only when `delete-history` was given and worked), `invite_user` (with `jid` and `room`), `current_room`, `grant_voice`, `revoke_voice`, `kick`, `submit_room_config`, `set_affiliation` (with `room`, `jid` and `affiliation`), `moderate`, `send_private_message`, `own_avatar` and `avatar`. There, `help` prints one `{"text":"...","type":"help"}` record, and `/affiliations` prints an `affiliation_group` record (`affiliation`, `count`) before one `affiliation` record (`jid`, `affiliation`, `nickname`) per entry, for each affiliation it lists. `/transfers` prints one `transfer` record per transfer, with `file_name`, `file_size`, `file_size_bytes`, `direction`, `method`, `state` and `account`, and `sid` and `offer_id` once set. `state` is a token such as `transferring`, and `progress`, `bytes_per_second`, `seconds_remaining`, `url`, `reason` or `path` come in fields of their own.

A room that refuses a join prints a `room_join_refused` record with `room`, `condition` (the stanza error condition, such as `registration-required`), `text` when the room gave one, and `account`. A `room_occupant_left` record of a kick, ban or removal from the members carries `moderator`, the nickname of who did it, when the room names one.

An invitation that comes back prints a `room_invite_bounced` record with `room`, `jid` (who was invited), `condition`, `text` when the answer gave one, and `account`.

A `message_reacted` record names the message in `original_id`. Its `emojis` holds the sender's whole set, separated by spaces, and is empty once they removed their reactions. The set leaves out what is not a single emoji, and everything after the first 50.

A `message_corrected`, `message_retracted` or `message_reacted` record from a room or a room's private chat carries `nickname`, the occupant's nickname, beside the room's address in `from`. So does a `room_invite` record the room relayed from the inviter's occupant address. The text formats name that nickname in place of the room.

A correction, retraction or reaction that came encrypted from a device not trusted for encryption is marked in every kind of chat. The text formats end its line with `[untrusted device]`, and its JSON record carries `"untrusted_device":"true"`.

Errors are `error` records with a `message`. In `interactive`, a usage mistake prints one carrying the usage line, and an unknown command one naming it. A mistake in the arguments themselves, caught before the command runs, prints only on stderr. A command that throws an error once it runs prints one on stdout, while stderr gets `Error: …` and the exit status is the same as in the other formats.

Two failures get no such added record. A roster change prints its own record instead: an `error` record when it fails, or a `roster_command` record with `result: partial` and exit status 3 when it only partly succeeds. An interrupted `presence --for`/`--keep-alive` hold ends with exit status 130, 143 or 129 alone.

Event records, such as `connected` or `omemo_device_list`, print from background tasks, so one can land between a command's own records or after its `error` record. Pick a command's records by `type` rather than by line position. `message` is the exception: `/history` rows and live messages share that type, and a live one carries a `timestamp` from after the command ran. Tell a one-shot command's failure by its exit status. `interactive` exits 0 once connected, so there a command's failure shows only as its `error` record; a failed connect exits 1. `account register` and `/submit-registration` can print an `error` record for a refused attempt and still succeed. The exit status marks success, or for `/submit-registration` a `command_result` with `submit_registration`.

## Throwaway Profiles

Test runs use the debug binary `.build/debug/DuckoCLI` with a `DUCKO_PROFILE=<unique>` prefix on every command; release builds ignore `DUCKO_PROFILE` and write to the production store, and shell state does not carry between Bash tool calls, so an `export` is lost. Run these commands unsandboxed: the profile lives under `~/Library/Application Support/Ducko-Dev-<unique>/`, which the Bash sandbox refuses to create with "You don't have permission to save the file". Every live run uses a profile in the VM (Live Smoke Testing). That profile lives in the guest's home, so run each command below for it through `vm.sh gui`.

Clean up afterwards:

```bash
rm -rf "$HOME/Library/Application Support/Ducko-Dev-<unique>"
defaults delete im.ducko.dev.<unique>
rm -f "$HOME/Library/Preferences/im.ducko.dev.<unique>.plist"
```

`defaults delete` leaves the domain's plist behind empty, hence the final `rm`.

Any command except `logs` creates the directory of a profile that has none yet, read-only `account list` included. To find a profile with an account, list `~/Library/Application Support/Ducko-Dev-*` and run `account list` only against the names it shows, rather than against guessed names.

The first sign-in on a fresh profile publishes a new OMEMO device to the account's device list, which the cleanup above does not remove. The next reset of the account's server removes it with the rest of the account's data. For `ducko.test` that is a `vm.sh fixture reset` or `vm.sh itest` without `--server openfire`. For `openfire.ducko.test` it is either one with `--server openfire` or `all`.

## Live Smoke Testing

Live runs go against the Lume VM's test servers (the `/lume-vm` skill, Test servers), whose accounts and passwords are in `Skills/lume-vm/fixture/fixture.env`, and Openfire's in `openfire.env` beside it. Their CA is trusted only inside the VM, so run a DuckoCLI built there. After a `vm.sh sync`, build it with `vm.sh gui 'cd /Users/lume/work/ducko && swift build --product DuckoCLI'`, then run each command as `vm.sh gui 'DUCKO_PROFILE=<unique> /Users/lume/work/ducko/.build/debug/DuckoCLI …'`.

The commands below write a password as `ALICE_FIXTURE_PASSWORD`, `BOB_FIXTURE_PASSWORD` and so on, for that account's `DUCKO_TEST_<NAME>_PASSWORD` in `fixture.env`. What the servers offer:

- `ducko.test` (Prosody) holds alice, bob, carol and dave, and one public room, `lobby@conference.ducko.test`. It allows in-band registration of any name.
- `ejabberd.ducko.test` (ejabberd, port 5322) allows registration only of `ducko-it-*` names, behind a CAPTCHA. Pass `--host ejabberd.ducko.test --port 5322`, since it has no service record.
- `openfire.ducko.test` (Openfire, port 5422) holds alice, bob, carol and dave, with the passwords in `Skills/lume-vm/fixture/openfire.env`, and the public room `lobby@conference.openfire.ducko.test`. Its service record points at 5422, so it needs no `--host` or `--port`. Only `vm.sh fixture reset --server openfire` or `all`, the Openfire passes of `vm.sh itest`, and `vm.sh provision` reset it.
- Every `vm.sh itest` and `vm.sh fixture reset`, unless given `--server openfire`, deletes the `ducko.test` accounts' data and seeds them again.

Drive the REPL non-interactively against a live account by piping one command per line into `interactive`, ending with `quit`. Pass `--output plain`: the default format keys off stdout being a terminal, so piped stdin alone still yields ANSI. The session exits 0 even when commands fail, so read the transcript for the outcome. Piped commands run only once the connect has completed. When the connect fails, the REPL exits 1 before reading them: stderr shows `Error: …` and no "Connected." line, and nothing runs.

```bash
vm() { zsh Skills/lume-vm/scripts/vm.sh "$@"; }
vm gui 'DUCKO_PROFILE=<unique> /Users/lume/work/ducko/.build/debug/DuckoCLI account add --no-connect --password ALICE_FIXTURE_PASSWORD alice@ducko.test'
vm gui "printf '/status\n/roster\n/join lobby@conference.ducko.test alice\n/members\n/leave\nquit\n' | DUCKO_PROFILE=<unique> /Users/lume/work/ducko/.build/debug/DuckoCLI interactive --output plain"
```

Each line of output reaches a pipe or file as soon as it is printed. A script can therefore read results while the session runs, for example to wait for an incoming offer before answering it. Keep the REPL's standard input open and read its standard output line by line. A line reader sees the ANSI upload progress bar only once the upload ends, since the bar redraws its line without ending it.

To keep a REPL running in the VM while other commands act, start it detached through `gui`, following a file for its input. Append each command to that file and read the log:

```bash
vm gui ": >/tmp/<unique>.in; nohup sh -c 'tail -f /tmp/<unique>.in | DUCKO_PROFILE=<unique> /Users/lume/work/ducko/.build/debug/DuckoCLI interactive --output plain' >/tmp/<unique>.log 2>&1 &"
vm sh 'echo "/status" >>/tmp/<unique>.in'
vm sh 'cat /tmp/<unique>.log'
vm sh 'echo quit >>/tmp/<unique>.in; sleep 2; pkill -f "tail -f /tmp/<unique>.in"; rm -f /tmp/<unique>.in'   # end it
```

To verify a command that changes an account on the server, such as `account change-password` or `account unregister`, register a throwaway account on `ducko.test` in a throwaway profile and leave the test accounts alone: a changed password would break every run until the next reset.

`account change-password` reads the new password twice from hidden prompts, `New password: ` and `Confirm new password: `, which need a terminal. The guest has no tmux, so drive it with `expect`, which macOS ships. Write a script like this in a scratch folder on the Mac, then run `vm push <script> /tmp/<unique>.exp` and `vm gui 'expect /tmp/<unique>.exp'`, and remove it afterwards.

```
set timeout 60
spawn env DUCKO_PROFILE=<unique> /Users/lume/work/ducko/.build/debug/DuckoCLI account change-password <jid>
expect_after timeout { puts stderr "timed out"; exit 124 }
expect "New password: "
send "<new password>\r"
expect "Confirm new password: "
send "<new password>\r"
expect eof
exit [lindex [wait] 3]
```

`expect` exits with DuckoCLI's status, or 124 when a prompt doesn't come. Declare `expect_after` after `spawn`, since it applies to the process spawned before it.

A pseudo-terminal echoes what a script types, so waiting for a part of the command's own text returns on the echo, before the REPL has answered. Wait for text only the answer holds: in plain or ANSI output, after `/status away marker-1`, wait for `: marker-1`, since only the REPL's line puts a colon before the message.

`account change-password` takes no `--output` and always prints plain text. Given `--username` and `--password`, `account register` on `ducko.test` asks for nothing, since that server asks no CAPTCHA. Under a pseudo-terminal such as `expect`'s, pass `--output plain` to `account register`, since a pseudo-terminal counts as a terminal. When the server asks for a CAPTCHA, as `ejabberd.ducko.test` does, `account register` prompts for the username (`User`), then the password, then the CAPTCHA answer. The first two are prefilled from the flags, so an `expect` driver sends just `\r` for each. It prints `CAPTCHA image for <field>: <path>` on stderr and deletes the image once the prompt ends, so read the image while the prompt waits, before sending the answer. On ejabberd, `CAPTCHA verification has failed` means a wrong answer, not a refused username, since ejabberd checks the CAPTCHA before the username policy. Every attempt gets a new CAPTCHA: after a refusal, the same run prints the error and a fresh form, with a new image path, and prompts again, up to three submissions.

Confirm the change by signing in from a fresh throwaway profile (`account add <jid> --password <new>`). Afterwards `account unregister` the account, and check that a fresh sign-in now fails. Keep failed sign-ins few, since a server can ban an address after repeated failures.

`/approve <jid>` adds a `subscription=none` roster stub for that JID on the server even when no request was pending. Remove it afterwards with `roster remove <jid>`, or use a syntactically invalid JID when only the error path matters.

To stage a pending subscription request, read the requester's `roster list --output json`, then run `roster add <target>` from that account, which must not be subscribed to the target. For an entry the snapshot already shows, pass its `--name` and `--group`, since `roster add` without them clears both. The target's REPL prints `Subscription request from <jid>`, and its GUI shows `<jid> wants to subscribe` in a banner in the Contacts window. Undo the request with `/deny <requester>` in the target's REPL. When the requester had no entry for the target before, `/deny` leaves the new one at `subscription=none`, so also run `roster remove <target>` from the requester. When the entry existed before, leave it in place: `roster remove` would also cancel a `from` subscription it had.

To check server discovery without writing to the server:

- **HTTP upload**: discovery runs before the slot request. `send --file <path> --method http <jid>` with a sparse file larger than the server's limit (`mkfile -n 100g <path>`) exits 1 with `Error: The file is too large: the server accepts up to <size>`, and uploads nothing.
- **Proxy65**: discovery runs before a Jingle offer goes out. `send --file <small file> --method jingle <contact>/<resource that does not exist>` logs `Discovered a Proxy65 streamhost` in the file log, then exits 1 with `Error: File transfer negotiation failed: The service is unavailable`, delivering nothing. Use a small file: a Jingle send copies and hashes the whole file before discovery. A profile logs at info level, so the streamhost's host and port appear only after `defaults write im.ducko.dev.<unique> advancedLogLevel debug` before the run. The profile cleanup removes the setting.
- **Rooms and channel search**: the test server lists one public room, `lobby@conference.ducko.test`, besides any room a run left open. It has no channel search service, so `room list --search` exits 1 with `Error: The server does not offer channel search`, whether or not discovery works.

The info-level file log names the transport once it is chosen (`Jingle transfer is using a direct connection`, `… the server's proxy` or `… in-band bytestreams`). It also says why each SOCKS5 candidate failed (`A <direct|proxy> SOCKS5 candidate failed: <reason>`). Both appear only in a transfer the contact accepts, since candidates are dialed after `session-accept`. An accepted transfer without a `Jingle transfer is using …` line chose no transport. The debug setting above adds each failed candidate's cid.

No output tells which session a contact is online with: the roster, presence, message and file-offer lines all print the bare JID. To target one session with `--method jingle`, start that contact's own REPL with `--output json` and take `jid` from its `connected` record. Run the `send` in the background, since it returns only once the transfer has ended. Wait for the offer in the contact's REPL, answer it with `/accept`, then collect the send's result. A script that waits for the send before it accepts hangs.

Two profiles in the VM reach each other directly, so to send such a transfer through the server's proxy, prefix the sender's command with `DUCKO_JINGLE_PROXY_ONLY=1`. A debug build then offers no direct candidates. The receiver offers none of its own, so only the sender needs the variable. A release build ignores it.

Ducko cannot send an XEP-0066 `jabber:iq:oob` offer, and neither the app nor the CLI sends a link as an OOB attachment without uploading the file. An unencrypted `send --file --method http` already carries `<x xmlns='jabber:x:oob'><url>…</url></x>` for the file it uploaded. To stage an incoming OOB offer, or such a message with a link Ducko did not upload, use a small raw XMPP client. Between two Ducko profiles, use a Jingle offer to the peer's full JID instead.

## Stream-Level Smoke Testing

To exercise a connect that fails or hangs, STARTTLS negotiation, stream features, sign-in failures, a rejected server certificate, injected server data, a failure in the setup after sign-in, or a whole session with a made-up roster without a live server, follow [references/stub-server-smoke-testing.md](references/stub-server-smoke-testing.md).

## Connection Smoke Testing

To verify a change to connection or disconnection handling against the test server, run the VM's DuckoCLI in a throwaway profile, as Live Smoke Testing describes:

```
vm gui 'DUCKO_PROFILE=smoke-connect /Users/lume/work/ducko/.build/debug/DuckoCLI account add alice@ducko.test --password ALICE_FIXTURE_PASSWORD --no-connect'
vm gui 'DUCKO_PROFILE=smoke-connect /Users/lume/work/ducko/.build/debug/DuckoCLI presence available --output json'   # one full connect and disconnect handshake
vm gui 'DUCKO_PROFILE=smoke-connect /Users/lume/work/ducko/.build/debug/DuckoCLI profile --output json'              # a clean reconnect proves the close left no pending session
vm gui 'DUCKO_PROFILE=smoke-connect /Users/lume/work/ducko/.build/debug/DuckoCLI logs show'                          # handshake lines for this profile
vm gui 'DUCKO_PROFILE=smoke-connect /Users/lume/work/ducko/.build/debug/DuckoCLI account delete alice@ducko.test'
```

Then clean up the profile in the VM as Throwaway Profiles describes. The fresh profile's first sign-in publishes an OMEMO device, which the next `vm.sh fixture reset` or `vm.sh itest` without `--server openfire` removes with the rest of the account's data.

To stage a connection that drops and resumes, run the relay in the VM, detached, and add the account pointing at it, since the account needs the relay's host and port:

```
vm gui 'nohup /opt/homebrew/bin/python3 /Users/lume/work/ducko/Skills/ducko-cli/scripts/tcp-relay.py <port> <control-port> ducko.test >/tmp/relay-<port>.log 2>&1 &'   # forwards 127.0.0.1:<port> to ducko.test:5222
vm gui 'DUCKO_PROFILE=smoke-relay /Users/lume/work/ducko/.build/debug/DuckoCLI account add alice@ducko.test --password ALICE_FIXTURE_PASSWORD --host 127.0.0.1 --port <port> --no-connect'
```

STARTTLS passes through the relay, and the certificate is still checked against the JID's domain. Run the account's REPL detached, as Live Smoke Testing describes, and send the relay `drop` with `vm sh 'echo drop | nc 127.0.0.1 <control-port>'` to close the relayed sockets while it keeps listening. The client reports the connection lost, reconnects through the relay and resumes its stream, and its file log records `Stream resumed`. A GUI instance started under the same profile uses that account once its status is set to Available, so the relay drops its connection the same way. Afterwards stop the relay by its PID, from `vm sh 'ps -axo pid,args | grep "[t]cp-relay.py <port>"'`, and clean up the profile as Throwaway Profiles describes.

The control port takes three more commands. `withhold` holds back what the server sends on the open connections, so a message the client sends reaches the server while its confirmation does not come back. `refuse` turns new connections away and leaves the open ones alone. `allow` delivers what was held back and takes connections again. To stage a message that reached the server but was not confirmed, send `withhold`, send the message in the REPL, then send `refuse` and `drop`. The `refuse` keeps the client from reconnecting until `allow`. Once the client reconnects, the server can still confirm the message.

To check a room across the drop, add a second account, say bob, in its own throwaway profile, connected directly, and run both REPLs detached. In the relayed REPL run `/join <new-room>@<muc-service> <nick>` and then `/config submit-default`, since a new room starts locked, and `/join` it from the second REPL. Send the relay `drop` and have the second account send to the room right away. The relayed account resumes a few seconds later and prints that message, which the server replays, just before its `stream resumed as <jid>` line. `/members` and `/history <room>` in the relayed REPL then show both occupants and the message, a message it sends reaches the second REPL, and the second REPL shows no leave or join of the relayed account across the drop. `/leave` in both REPLs so the server removes the room, and clean up the second profile as Throwaway Profiles describes.

## Encryption Smoke Testing

To verify OMEMO between two accounts on the test server, give a receiver and a sender each a throwaway profile in the VM, say bob and alice, and run each REPL detached as Live Smoke Testing describes. A REPL that exits early leaves the reason in its log. A check that includes a stream resume puts the receiver behind the relay and drops its connection with `drop`, as Connection Smoke Testing describes.

A test account's device lists hold every device that signed in since the last reset, including the integration suites' and earlier profiles'. A send in the REPL waits for a decision about each undecided device of either account that has usable keys. Run `vm.sh fixture reset` first, so that only the receiver's device is left to decide about, and start the receiver's REPL before the sender's. Then append `/encrypt bob@ducko.test on` and `send bob@ducko.test <text>` to the sender's REPL input. The sender prints bob's devices and holds the message. Append `/omemo-trust bob@ducko.test`, which trusts them and sends it.

To trust the receiver's new device alone, find its ID and trust it before the send, with the fingerprint that `omemo devices` shows for it:

```
vm gui 'grep "OMEMO setup complete, device ID" "$HOME/Library/Application Support/Ducko-Dev-<receiver-profile>/Logs/ducko.log"'   # the receiver's new device
vm gui 'DUCKO_PROFILE=<sender-profile> /Users/lume/work/ducko/.build/debug/DuckoCLI omemo devices bob@ducko.test'                # repeat until the device ID is listed with a fingerprint
vm gui 'DUCKO_PROFILE=<sender-profile> /Users/lume/work/ducko/.build/debug/DuckoCLI omemo trust bob@ducko.test <device-id> <fingerprint>'
```

With the chat's encryption on, the one-shot `send` then goes to that device and names the others as left out. In the REPL, use `/omemo-untrust` to refuse each other device that the held send lists.

The receiver's REPL prints an incoming encrypted message as it arrives, and `/history alice@ducko.test` shows it again. A decrypted message ends in `[encrypted]`, followed by `[untrusted device]` until the receiver trusts the sender's device. A failed one is also marked `[encrypted]` and reads `error:` and a notice in place of its text. `This message was not encrypted for this device` means it carried no key for the receiver's device, because the sender did not trust the receiver's device, so check the trusted device ID. Otherwise it reads `This message could not be decrypted`, and the failure logs a warning in the receiver's file log. The warning is `OMEMO key exchange rejected: …` when the sender used a pre-key the receiver no longer has, and `OMEMO decryption failed: <error>` otherwise. A repeated key exchange prints no message line and logs `OMEMO key exchange ignored: …`. A copy of a message already decrypted, such as a room's history replayed on rejoin, prints no line either, and logs only at debug level.

On the test server, a 1:1 message sent while the receiver is offline can come both ways at its next sign-in: through the archive sync, and live from Prosody's offline storage, stamped with a delay. Prosody stores encrypted messages there like any other. Ducko decrypts whichever copy it reads first and ignores the other, so a decrypted message alone does not show which path decrypted it. To check archive decryption alone, empty the receiver's offline storage before the sign-in, as the lume-vm skill's Test servers section describes.

Each throwaway profile adds a device to both of its account's device lists, and a legacy bundle node. The next `vm.sh fixture reset` or `vm.sh itest` without `--server openfire` removes them with the rest of the account's data. End both REPLs, then clean up both profiles in the VM as Throwaway Profiles describes.

## Examples

```bash
# Send a message (password from Keychain)
ducko send alice@example.com "Hello"

# Send with JSON output
ducko send --output json alice@example.com "Hello" | jq .

# View recent history
ducko history alice@example.com --limit 10

# Start interactive session
ducko interactive

# Use a specific account
ducko send --account 12345678-1234-1234-1234-123456789abc bob@example.com "Hey"
```
