# How other clients behave with Ducko

Facts for judging what an interop run shows. Each section says whether they were seen live or read in the clients' sources, and when.

## Messages: Conversations with legacy OMEMO

Seen live with Conversations 2.21.4:

- It can't apply a retraction in a 1:1 chat, since it reads `<retract>` only as room moderation. An encrypted fallback text shows as a new bubble, and only a plaintext `<body>` fallback is hidden. It has no retract action of its own.
- It never offers encrypted private messages in a room.
- It sends `aesgcm://` links with a 12-byte IV, as XEP-0454 requires.
- It draws the same two checks for a delivery receipt and a read marker, so its interface can't confirm a read marker.
- Ducko's corrections apply in place there. Its own corrections show as new messages in Ducko.
- Its fingerprint matches the one Ducko stores for a legacy key: 66 hex digits, `05` and the Curve25519 key. Ducko shows it without the `05`, in eight groups of eight.

## Reactions (XEP-0444)

Read in the clients' sources on 2026-12-24, not tried live:

- Conversations, Dino, Monal, Gajim and prose send them unencrypted, also in OMEMO chats. Kaidan encrypts them with OMEMO 2, and sends them unencrypted to devices that take only an encrypted body.
- In rooms, Conversations, Monal and Gajim need occupant ids. Dino also takes real JIDs in private rooms.
- Conversations keeps a message's first id after edits, so a reaction there names the original.

## Message ids and read state

Read in the sources on 2026-12-28, not tried live:

- Conversations and Dino add an origin-id to a room message only when the room lacks `muc#stable_id`. Gajim, Profanity, Monal, and Martin always add one.
- Smack, and so aTalk, uses a random origin-id that differs from the message id when the room lacks `muc#stable_id`. Its corrections name the message id.
- Openfire doesn't advertise `muc#stable_id`.
- biboumi, the gateway to IRC, relays each line of a message as one of its own, all under the origin-id of the message. Its rooms have no occupant ids.
- Conversations, Gajim, Dino, and Monal mark a chat as read on the user's own message from another device, in rooms too. In a 1:1 chat, they do the same on the user's own displayed marker.
- In rooms, Conversations and Gajim follow the user's own displayed marker everywhere, and Monal only in private groups, not in channels. Dino 0.5.1 follows it, but its development source has ignored it since 2026-08-02.
- Kaidan sends its displayed markers inside the OMEMO 2 envelope. Ducko reads a contact's when it arrives live, but not one in a carbon or an archive, so the user's own marker from Kaidan doesn't mark the chat as read.

## Idle time (XEP-0319)

Read in the sources on 2026-12-29, not tried live:

- Gajim sends the user's idle time by default, but only after it has turned the user away by itself.
- Monal sends it by default while its app is not in use. It shows a contact's idle time only when the contact's client lists `urn:xmpp:idle:1` among its features, which XEP-0319 doesn't ask for.
- Conversations sends it while it is in the background, and lists the feature, only with "Show last seen" on. That is off by default, and on in Quicksy.

## Call signalling

Read in the sources of Conversations and Dino on 2026-12-24. What live calls with them showed is in `SKILL.md`, "Calls with other apps".

- Conversations rings through messages only for devices that advertise `urn:xmpp:jingle-message:0`, a feature XEP-0353 doesn't define. It takes one video per call.
- Conversations ends the whole call on almost any IQ error to what it sent, except a `tie-break` to a `content-add` or an ICE restart. It also ends it on a `content-remove` for an accepted content, on a `content-modify` that takes away the only sender, and when the accepted media differ from the offer.
- Conversations restarts ICE with a `transport-info` that holds new credentials and no candidates, and reads a `transport-info` that also holds candidates as the answer to its restart. It ignores `finish`.
- Dino takes new ICE credentials but never answers with its own. It has no BUNDLE. It always writes `creator="initiator"`, answers `content-remove` with an error, adds its camera one way, and starts and stops video with `mute` and `unmute`.
