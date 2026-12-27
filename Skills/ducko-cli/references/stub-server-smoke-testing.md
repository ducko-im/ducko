# Stub-Server Smoke Testing

Exercise stream-level behavior (STARTTLS negotiation, stream features, sign-in failures, a rejected server certificate, injected or malformed server data, a failure in the setup after sign-in) through the CLI against a local stub instead of a live server, or run a whole session against a stub that serves a made-up roster.

## Point the CLI at the Stub

Run a one-connection Python stub on a free `127.0.0.1` port. Check the port with `lsof -iTCP:<port> -sTCP:LISTEN` first, record the stub's PID for cleanup, and start a fresh stub per scenario. Binary, profile prefix and cleanup follow the Throwaway Profiles section of SKILL.md.

- **Pre-auth, creates no account**: `.build/debug/DuckoCLI account check-registration --server example.com --host 127.0.0.1 --port <port>`
- **Login path**: `DUCKO_PROFILE=<unique> .build/debug/DuckoCLI account add alice@example.com --password x --host 127.0.0.1 --port <port>`.

Failures exit 1 with `Error: <summary>[: <reason>]`. `account check-registration` reports a rejected stream header or features element only as `Error: Unexpected response from the server`.

## Stub Requirements

1. Read until `<stream:stream` arrives.
2. Reply with a stream header carrying `version='1.0'`, then a `<stream:features>` element. The client rejects a version other than 1.0, or a features element with a different name, before reaching the code under test.
   ```xml
   <?xml version='1.0'?><stream:stream xmlns='jabber:client' xmlns:stream='http://etherx.jabber.org/streams' from='example.com' version='1.0' id='stub'><stream:features><starttls xmlns='urn:ietf:params:xml:ns:xmpp-tls'><required/></starttls></stream:features>
   ```
3. Read until the client's next element (e.g. `<starttls`) arrives before answering it, unless the scenario deliberately pipelines ahead of the client.
4. When the scenario depends on elements arriving together (e.g. `<proceed/>` plus injected data), send them in a single `sendall`.
5. Log every byte string sent and received, so a surprising result can be traced to what actually went over the wire.
6. Hold the socket open until the client closes it, with a socket timeout so the stub never lingers.

## Stage a Connect That Fails or Hangs

This needs no stub. Add the account with `--no-connect` and one of these endpoints as its `--host` and `--port`:

- **Fails at once:** a closed port on `127.0.0.1`. In an integration test, take the port from `CLIProcess.reserveClosedLoopbackPort()`. A command that connects exits 1 with `Error: Could not connect to the server: The connection was refused`.
- **Hangs:** a listener on `127.0.0.1` that accepts the connection and never writes. The client stays connecting until a signal ends it or its sign-in timeout does, 60 seconds by default. In an integration test, use `LoopbackStallServer` and await its `waitForAcceptedConnection()` before sending a signal: DuckoCLI's `presence` hold installs its signal handling before it connects.

`192.0.2.1` doesn't work for the hang. A machine without a route to it fails at once, and with one the connection is never accepted and times out after 30 seconds.

## Pair Negative Scenarios with a Control

A rejection only means something when a control that differs in the dimension under test reaches the code beyond it. For example, a stub that answers `<starttls/>` with `<proceed xmlns='urn:ietf:params:xml:ns:xmpp-tls'/>` plus an injected `<message>` in one send expects `Secure connection failed: The server sent unexpected data after agreeing to start TLS`. Its control sends only the `<proceed/>`, so the client starts a real TLS ClientHello. Answering that with non-TLS junk such as `HTTP/1.1 400 Bad Request\r\n\r\n` yields a handshake reason (e.g. `Secure connection failed: record overflow`), which proves the upgrade was reached.

## Stage Sign-In Failures

In place of a fresh stub per scenario, one stub that serves repeated connections on one port can pick each sign-in scenario by the `to` domain of the client's stream header, with one account per domain (`user@<scenario>.test`). Add each with `--host 127.0.0.1 --port <port> --no-connect`, then `account set <jid> --no-require-tls`, adding `--allow-plain` for a PLAIN scenario. Offer only the mechanism under test in `<mechanisms>`, without `<starttls>`.

A SCRAM scenario decodes the client-first-message from `<auth>` and starts the server nonce with its `r=` value. Its `i=` is at least 4096 and at most the hash's cap, which is 1,400,000 for SHA-1 and 600,000 for SHA-256, SHA-512 and SHA3-512. Otherwise the client fails on the nonce or iteration check before reaching the case under test.

Drive each account with `profile --account <uuid> --output json`, which prints the `authentication_failed` record. A server `<failure><not-authorized/></failure>` is the control and reads "Incorrect username or password". To see the raw error behind a message, run `defaults write im.ducko.dev.<unique> advancedLogLevel debug` and read the profile's `ducko.log` for `The sign-in failed with …`.

## Rejected Server Certificate

To check how a rejected certificate is reported, run the repo's TLS fixture peer instead of a hand-written stub. It prints one JSON line carrying its `port` on stdout, then accepts a single connection within 10 seconds and exits. An account keeps the port it was added with and a JID can't be added twice, so every run needs a fresh peer and a fresh throwaway profile. Run the whole sequence as one command, so the connect lands inside the peer's window:

```
/opt/homebrew/bin/python3 Tests/DuckoXMPPTests/Fixtures/xmpp-tls-peer.py client-untrusted > <scratch>/peer.json &
sleep 1
PORT=$(python3 -c 'import json, sys; print(json.load(open(sys.argv[1]))["port"])' <scratch>/peer.json)
DUCKO_PROFILE=<unique> .build/debug/DuckoCLI account add alice@localhost --password x --host 127.0.0.1 --port "$PORT" --no-connect
DUCKO_PROFILE=<unique> .build/debug/DuckoCLI profile
```

The fixture's root is in no trust store, so `profile` exits 1 with `Error: The server's certificate is not trusted: Not signed by a trusted authority`. A connect that misses the window, or reuses an earlier peer's port, fails with "Could not connect to the server" instead.

## Probe a Real Server's Raw Replies

Use `openssl s_client` to see what a live server answers after STARTTLS. Pipe a post-TLS stream header plus the stanzas to send, and bound the run, since `s_client` otherwise holds the connection open:

```
(printf "<stream:stream xmlns='jabber:client' xmlns:stream='http://etherx.jabber.org/streams' from='<user>@<domain>' to='<domain>' version='1.0'><iq type='get' id='q1'><query xmlns='jabber:iq:register'/></iq>"; perl -e 'select(undef,undef,undef,5)') \
  | perl -e 'alarm 10; exec @ARGV' openssl s_client -connect <host>:5222 -starttls xmpp -xmpphost <domain> -quiet > "$TMPDIR/probe.txt" 2>&1
```

Include `from` as the client does: Prosody advertises SASL2 with inline Bind 2 and Stream Management only when the header carries it. A probe without it shows only SASL1 `<mechanisms>`.

## Stub a Whole Session

To take the client past login to a connected session with a roster and contact presence, run [stub.py](../../demo-screenshots/scripts/stub.py):

```bash
python3 Skills/demo-screenshots/scripts/stub.py <port> <workdir>
```

`<workdir>` is an existing directory that receives `stub.log`. The stub plays the account `tobias@pond.example`, accepts repeated connections, and runs until killed, so record its PID for cleanup. For other server data, copy `Skills/demo-screenshots/content.json`, edit the copy, and pass its path as a third argument.

The stub speaks plaintext and offers only PLAIN, so the account needs Require TLS off and PLAIN allowed. Add the account, then change both:

```bash
DUCKO_PROFILE=<unique> .build/debug/DuckoCLI account add tobias@pond.example --password x --host 127.0.0.1 --port <port> --no-connect
DUCKO_PROFILE=<unique> .build/debug/DuckoCLI account set tobias@pond.example --no-require-tls --allow-plain
```

CLI commands on that profile then connect through the stub. A GUI instance on the same profile does so once its status is set to Available.

The stub serves no bookmarks: it answers PEP item requests with `item-not-found`. To exercise joining rooms on connect, seed a remembered room instead. Pipe `/join pondclub@conference.pond.example <nick>` and then `quit` into `interactive`, which stores the room for rejoining (`sqlite3 "$HOME/Library/Application Support/Ducko-Dev-<unique>/default.store" "SELECT ZJID, ZREJOINSONCONNECT FROM ZCONVERSATIONRECORD;"` prints `1` for it). Then run each command to compare, the rejoin check being a second `interactive` that is piped just `quit`. `stub.log` keeps growing across connections, and the seeding join is already in it, so note its line count before each run and read only the lines that run added. Each line starts with an `HH:MM:SS` timestamp before `RX` or `TX`, so match ` RX ` rather than `^RX`. A join shows there as an `RX` presence carrying `to="pondclub@conference.pond.example/<nick>"` and the MUC `<x/>`. Only `interactive` rejoins, while a one-shot command such as `presence available` sends none.

Beyond Stub Requirements 1 to 5, a stub written from scratch has to:

1. Offer only `PLAIN` in `<mechanisms>`, without `<starttls>`, and answer `<auth>` with `<success/>`.
2. Parse the restarted stream with a fresh XML parser and offer `<bind/>` in its features.
3. Answer the bind request with the full JID in `<bind><jid>`, and answer the roster request.
4. Send the contacts' `<presence>` after the client's first available presence.
5. Answer the client's other requests: a result for carbons enable, `item-not-found` for PEP item requests, an empty result for PEP publishes, and a `vCard` for `vcard-temp`. Send an empty `<blocklist/>` when the server's disco#info lists `urn:xmpp:blocking`. Without that feature, the client requests no block list. Answer an archive query with `<fin xmlns='urn:xmpp:mam:2' complete='true'>`. The client sends one only when the disco#info of the user's bare JID lists `urn:xmpp:mam:2`. Answer any other IQ request with `service-unavailable`.
6. Echo each request's `to` as the reply's `from`, and omit `from` when the request has no `to`. The client drops a reply to an addressed request that comes from any other JID.
7. When its features offer stream management (`<sm xmlns='urn:xmpp:sm:3'/>`), answer `<enable/>` with `<enabled/>`, and each `<r/>` with `<a h='…'/>`, all in that namespace. `h` counts every `<iq>`, `<message>` and `<presence>` received since `<enable/>`. The client sends an `<r/>` in the same write after each message with a body or an OMEMO payload, so match it anywhere in a read. A stub that sends `<enabled/>` but never answers an `<r/>` makes `send` print `This message may not have been sent to <jid>: <text>` and `history` mark the message `[unconfirmed]`. `stub.py` offers no stream management, so neither appears there.

## Stage a Session-Setup Failure

To check how a failure after the roster loads is handled, use a copy of `Skills/demo-screenshots/scripts/stub.py`. It signs in, serves a roster and presences, and answers joins of its rooms. Change the copy's `handle_iq` to return without answering a `set` in the `http://jabber.org/protocol/pubsub` namespace while `<workdir>/drop-pubsub` exists, and log each drop. The OMEMO publishes then go unanswered.

- Launch the copy as `python3 stub.py <port> <workdir> <path to Skills/demo-screenshots/content.json>`. Its default content path is relative to the script, so a copy needs the explicit path.
- Add its account as Stub a Whole Session does, under a unique `DUCKO_PROFILE`. For the GUI, also set `ZCONNECTONLAUNCH=1` in that profile's store as the demo-screenshots skill's account setup does, and run the stub copy and `content.json` inside the Lume VM, since the account points at `127.0.0.1`.
- Create `drop-pubsub` after the account has signed in once without it.
- With the drop file in place, the first setup attempt fails about 30 s after the roster loads, and the account stays online. `interactive` prints `OMEMO: this device's encryption setup is incomplete; encrypted replies may not reach it`, and the GUI shows `omemo-setup-banner` in a chat with encryption on. Ducko tries again 10 s, 60 s and then 300 s after each failed attempt, and `/omemo-setup` or the banner's Try Again starts one at once. A one-shot command waits for the first attempt, so it starts about 30 s late.
- The stub checks the file on every IQ, so deleting it takes effect on the next publish.
