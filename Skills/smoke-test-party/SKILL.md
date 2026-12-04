---
name: smoke-test-party
description: "Multi-account CLI smoke test using an agent team. Each XMPP test account gets its own agent that runs CLI commands via DUCKO_PROFILE isolation. Use when asked to \"smoke test party\", \"multi-account smoke test\", \"test with alice and bob\", or \"team smoke test\"."
---

# Smoke Test Party

Multi-account smoke test using an agent team. Each XMPP account runs as a separate agent via `DUCKO_PROFILE` isolation.

## Step 1: Run `/smoke-test` and `/ducko-cli`

Run the `/smoke-test` skill first. Use its output to determine scope, approach, and baseline test results for a single account. Then run `/ducko-cli` to load the CLI command reference.

If `/smoke-test` reveals build failures or fundamental issues, stop — fix those first.

## Step 2: Prepare the Accounts

The party runs against the Lume VM's test servers (the `/lume-vm` skill, Test servers), so it needs no real account. Their CA is trusted only inside the VM, so every agent runs a DuckoCLI built in the VM, through `vm.sh gui`. Use the accounts in `Skills/lume-vm/fixture/fixture.env`: alice, bob, carol and dave on `ducko.test`. The table writes their passwords as placeholders for the values there. Each agent gets one account and a `DUCKO_PROFILE` of its own:

| Agent | Account | Profile | Password placeholder |
|-------|---------|---------|----------------------|
| team-lead (you) | `alice@ducko.test` | `DUCKO_PROFILE=party-alice` | `ALICE_FIXTURE_PASSWORD` (`DUCKO_TEST_ALICE_PASSWORD`) |
| teammate-1 | `bob@ducko.test` | `DUCKO_PROFILE=party-bob` | `BOB_FIXTURE_PASSWORD` (`DUCKO_TEST_BOB_PASSWORD`) |
| teammate-2 | `carol@ducko.test` | `DUCKO_PROFILE=party-carol` | `CAROL_FIXTURE_PASSWORD` (`DUCKO_TEST_CAROL_PASSWORD`) |

As team lead, start the VM if needed, then reset the servers and build the VM's DuckoCLI. `fixture reset` copies the working tree into the VM first:

```bash
zsh Skills/lume-vm/scripts/vm.sh fixture reset
zsh Skills/lume-vm/scripts/vm.sh gui 'cd /Users/lume/work/ducko && swift build --product DuckoCLI'
```

Every agent then runs CLI commands as `zsh Skills/lume-vm/scripts/vm.sh gui 'DUCKO_PROFILE=<profile> /Users/lume/work/ducko/.build/debug/DuckoCLI <command>'`. It first adds its account with `account add <jid> --password <password>`, using the `fixture.env` value its placeholder stands for. No `vm.sh itest` or `fixture reset` may run during the party, since the reset deletes the party's accounts' data. When the party ends, remove each profile in the VM by running the `/ducko-cli` skill's Throwaway Profiles cleanup through `vm.sh gui`.

## Step 3: Create Team and Tasks

Use `TeamCreate` to create a team (e.g., `smoke-party`). Design test phases based on the `/smoke-test` results and cross-account interaction opportunities:

- **Setup phase** — each account verifies identity, sets presence
- **Cross-account phases** — roster management, direct messaging, MUC rooms, etc.
- **Advanced features** — bookmarks, OMEMO, server-info, history
- **Cleanup phase** — remove test roster entries, reset presence

Create tasks with `TaskCreate` and set up dependencies with `TaskUpdate` so phases run in order.

## Step 4: Spawn Teammates

Spawn agents with the Agent tool using `team_name` and `mode: "bypassPermissions"`. Each agent's prompt must include:

1. Instruction to run `/ducko-cli` to load the CLI command reference
2. Their account, password and `DUCKO_PROFILE`, and the `vm.sh gui` command form from Step 2
3. `dangerouslyDisableSandbox: true` for all Bash commands (`vm.sh` needs it)
4. CoreData noise filter: `2>&1 | grep -v "^CoreData:"`
5. Workflow: check TaskList → claim tasks → execute → report → check TaskList
6. Use `room send` not `room join` (which blocks)

## Step 5: Coordinate

As team lead, run your own account's commands directly while teammates work in parallel. For each phase:

1. Run your part of the phase
2. Wait for teammate reports
3. Mark phase task as completed to unblock the next phase
4. Send messages to teammates to notify them of unblocked tasks
5. Nudge idle teammates if they don't pick up tasks

## Step 6: Report and Shutdown

After all phases complete:

1. Compile results from all accounts into a summary table
2. Note any cross-account observations (message delivery, subscription requests, etc.)
3. Send shutdown requests to all teammates
4. Present the final report

## Rules

- Never modify code. Read-only verification.
- All `vm.sh` commands need `dangerouslyDisableSandbox: true`.
- Always clean up: remove roster entries and reset presence in the final phase.
- If a teammate goes idle, nudge them with a direct `SendMessage` — they may need explicit task instructions.
- If a teammate fails to respond after two nudges, continue with remaining agents and note the gap in the report.
