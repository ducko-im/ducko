# How the test Prosody behaves

Facts for writing a test or a probe against `ducko.test`. Except where a line names the fixture, they were probed on another Prosody 13 with the same community modules (`sasl2`, `sasl2_bind2`, `sasl2_sm`, `http_oauth2`, `muc_moderation`), on the dates given, or before 2026-12-04 where a section gives none. Expect the same on the fixture, and check there before a test depends on one.

## Disco, IDs and occupant IDs (2026-11-08)

- An account's bare JID advertises `urn:xmpp:mam:2`, `urn:xmpp:mam:2#extended` and `urn:xmpp:sid:0`. The domain advertises none of them.
- The MUC service advertises `urn:xmpp:occupant-id:0`, so XEP-0421 is on for every room.
- A new room is `muc_semianonymous` and advertises occupant-id, `sid:0`, `mam:2` and `mam:2#extended`, without a XEP-0424 `max-age` form.
- `<occupant-id>` is stamped on self-presence, groupchat echoes, room private messages and room archive results.
- Room archive results carry neither a `<stanza-id>` nor a `muc#user` item. A live groupchat echo carries a `<stanza-id>` by the room, and a room private message one by the account.
- A disco IQ sent right after a join presence was answered before the room's presences and history in 3 of 3 trials. That order is observed, not guaranteed.

## Rooms with one occupant

- A room that only its creator joined stays locked until its configuration is submitted (`/config submit-default` in the REPL).
- Such a room is gone once everyone has left, and also when its only occupant changes nickname. The nickname change sends status 303 and a new self-presence but no destroy, so the loss shows only when the next message fails with `item-not-found`. For a rename test, have a second account create and unlock the room first.

## Requests to a room, beside ejabberd (2026-12-28)

Probed with a raw client on throwaway containers of Prosody 13.0 and ejabberd's latest image, without the community modules above. The Openfire facts below come from the fixture's own, probed the same day.

| Request | Prosody | ejabberd |
|---|---|---|
| Topic the room refuses | `error` from the room's bare address with the message's id, `auth`/`forbidden`, and a text | the same, and the error also carries the `<subject>` |
| Topic the room accepts, as its sender sees it | from the sender's occupant address, without an id | the same, with the id |
| Direct invitation (XEP-0249) to an unknown address | `error` from the invitee's bare address with the id, `service-unavailable` | the same, and the error also carries the invitation's `jabber:x:conference` element |
| Archive query by a user without an affiliation who has not joined the open room | `auth`/`forbidden`, "You must be joined to access the message archive" | answered |
| Join of a destroyed temporary room's address | status 201: a new room, owned by who joined | the same |
| Destroy by an owner who is not in the room | an IQ result, and no other notice | the same |

- Match the echo of an accepted topic by the sender's own occupant address, never by id.
- Check `type='error'` before reading a message's payload. An ejabberd or Openfire bounce, which repeats the invitation, otherwise passes for an incoming one.
- Prosody 13 archives an error that goes to a full JID, and sends copies of it to the account's other sessions as carbons (seen on the fixture, with errors sent from a Lua chunk). Check `type='error'` in archive results and carbons as well.
- Openfire drops a message to a local account that doesn't exist, invitations included, without an error to the sender. To get a bounce from it, address an unreachable domain or subdomain: the message comes back within milliseconds as `service-unavailable`, from that address, with the id.
- To check that a temporary room is gone, ask with service discovery, since joining it creates it again.
- A persistent room leaves a tombstone on Prosody (`muc_tombstones`, on by default). A join is then refused with `cancel`/`gone`. The `<gone/>` element holds the replacement as an `xmpp:` link, and the error's text is the destroy reason. In a Lua chunk, `get_room_from_jid` still returns such a room, with `_data.destroyed` set.

## Sign-in (2026-10-19)

- SASL2, Bind 2 and inline stream management are on, FAST is off, and SASL1 is still offered. Ducko takes the SASL2 path.
- Bind 2 inlines carbons, CSI and stream management. For a client that sends a user-agent id, the resource is `<tag>~<hash of that id>`, and the conflict policy is `kick_old`. Ducko sends no id, so every connection gets a resource of its own and none kicks another.
- `mod_sasl2` sends stream features after every SASL2 `<success>`. After a resumed one, which XEP-0198 §9.2 rules out, they follow the replayed stanzas.
- SCRAM's server-first message carries only `r`, `s` and `i`: no XEP-0474 `h`, no XEP-0515 `t` and no XEP-0480 upgrade.
- A raw PLAIN probe uses the bare localpart as its authcid.
- On the fixture (2026-12-04), Ducko signs in to Prosody with `SCRAM-SHA-1-PLUS` and the GS2 header `p=tls-exporter`.

## OAuth (XEP-0493)

Registration with a loopback redirect, login and consent also work on the fixture (2026-12-04).

- **Endpoints:** metadata at `/.well-known/oauth-authorization-server`, then `/oauth2/authorize`, `/oauth2/token`, `/oauth2/register` and `/oauth2/revoke`.
- **SASL:** `OAUTHBEARER` is offered in SASL1 and SASL2. An empty token gets a challenge with `openid-configuration`, to be answered with `\x01`.
- **Tokens:** request the scopes `xmpp offline_access`. Access tokens last 3600 seconds and refresh tokens 604800, and refresh tokens rotate. A revoked one gets a 400 with `invalid_grant`. A refresh token is issued only when `grant_types` names `refresh_token` and `offline_access` was requested.
- **Registration:** `client_name` is required. `client_uri` must be https and not localhost. Use `application_type: native`. A private-use scheme needs a dot. Register a loopback redirect without a port, which is ignored when matching. `token_endpoint_auth_method: none` works. The `client_id` is a JWT that doesn't expire.
- **Scripted browser:** GET the authorize URL. POST `username` (the localpart) and `password`. Then POST `user_token`, one `scope` per scope and `consent=granted`. The answer is a 303 to the redirect with `code`, `iss` and `state`.

## Roster and PEP

- Reading a peer's PEP nodes with `access_model=presence`, the server's default, needs a presence subscription. Avatars (`urn:xmpp:avatar:*`) keep that default, so the seed sets alice ↔ bob and alice ↔ carol to `both`. Ducko publishes its OMEMO device lists and bundles as `open`, so those need none.
- `roster remove` can leave the peer behind as an entry with `subscription=none`.
