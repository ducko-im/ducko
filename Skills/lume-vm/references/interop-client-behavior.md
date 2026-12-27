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

## Call signalling

Read in the sources of Conversations and Dino on 2026-12-24. What live calls with them showed is in `SKILL.md`, "Calls with other apps".

- Conversations rings through messages only for devices that advertise `urn:xmpp:jingle-message:0`, a feature XEP-0353 doesn't define. It takes one video per call.
- Conversations ends the whole call on almost any IQ error to what it sent, except a `tie-break` to a `content-add` or an ICE restart. It also ends it on a `content-remove` for an accepted content, on a `content-modify` that takes away the only sender, and when the accepted media differ from the offer.
- Conversations restarts ICE with a `transport-info` that holds new credentials and no candidates, and reads a `transport-info` that also holds candidates as the answer to its restart. It ignores `finish`.
- Dino takes new ICE credentials but never answers with its own. It has no BUNDLE. It always writes `creator="initiator"`, answers `content-remove` with an error, adds its camera one way, and starts and stops video with `mute` and `unmute`.
