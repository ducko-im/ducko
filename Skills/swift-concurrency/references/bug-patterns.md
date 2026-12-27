# Bug patterns

Real concurrency failure modes that LLMs produce frequently, with the preferred fix for each.

## Actor reentrancy: check-then-act across `await`

**Failure:** Actor method checks state, awaits, then acts on the stale check. Other callers may have mutated state during the suspension.

```swift
// BUG: Two callers can both see nil and both download.
// The force unwrap can crash if a third caller clears the cache mid-flight.
actor Cache {
    var data: [String: Data] = [:]

    func load(_ key: String) async throws -> Data {
        if data[key] == nil {
            data[key] = try await download(key)
        }
        return data[key]!
    }
}
```

**Fix:** Capture the async result into a local before writing. For deduplication, store in-flight `Task` handles so concurrent callers await the same computation:

```swift
actor Cache {
    private var data: [String: Data] = [:]
    private var inFlight: [String: Task<Data, any Error>] = [:]

    func load(_ key: String) async throws -> Data {
        if let cached = data[key] { return cached }
        if let task = inFlight[key] { return try await task.value }

        let task = Task {
            try await download(key)
        }
        inFlight[key] = task
        defer { inFlight.removeValue(forKey: key) }

        let result = try await task.value
        data[key] = result
        return result
    }
}
```

Multiple callers safely `await task.value` on the same `Task` handle — tasks are `Sendable` and thread-safe. See `actors.md` for more on reentrancy.

A merge after the await has the same hazard. If a load fills the gaps in the cache from its snapshot (`where current[k] == nil`), it brings back entries that another method deliberately removed during the suspension, because a missing entry looks the same as a deleted one. Keep a per-key generation counter: read it before the await, bump it in every destructive mutator (clear, replace, purge), and skip the merge when it changed.

Skipping is enough for a stale load, but not for a stale write to the source behind the cache, such as a server. The write may have reached the source only after a load with the newer generation read the old value and cached it. When a write finishes with a stale generation, mark the cached value as unknown, not as absent. Bump the generation so that loads already under way are skipped too, then start a new load, unless the key was purged.

Before fixing the first such race, list every path that writes the state or starts a load, including the refused, failed and cancelled ones. Check the generation in each one that resumes from an await, and bump it in each one that makes loads already under way outdated.

A method that checks its generation, awaits a write and then calls a separate reload method is not covered by its own check. The reload captures a fresh generation on entry, so a purge that landed during the write looks unchanged to it, and it publishes for state that is gone. Check the caller's original generation again right before the call, or pass it into the reload.


## Guarding a long operation with a new state case

**Failure:** To keep `disconnect()` from running twice, a `.disconnecting` case is added to the state enum and set at the start. Every method that guards on `case .connected` now rejects the calls that `disconnect()` itself still makes, such as a goodbye message. When such a call is wrapped in `try?`, it is skipped without a trace.

**Fix:** Keep the state enum as it is and mark the operation with a `Bool`. On an actor, a check and set with no `await` between them is atomic:

```swift
guard !teardownStarted else { return }
teardownStarted = true
```

When the instance never comes back from the operation, never reset the flag. Set it in every method that can start the operation, before that method's first teardown `await`. An error handler that reaches the teardown another way, or a callback the teardown itself calls, otherwise starts a second one.

To tell whether a teardown has begun, check that flag. Where there is none, check a field that the teardown clears before its first `await`. The state it sets last still shows the old value while the teardown is suspended.


## Snapshot under one lock, mutation under a second

**Failure:** Code copies an entry out of lock-guarded state, takes the lock again to change the entry, then acts on the copy. Between the two locks the entry can be removed and a different one stored under the same key. Checking `items[key] != nil` in the second lock doesn't notice that, so the code changes the new entry and acts on the old one's fields.

**Fix:** Look up, validate, mutate and copy out what the next step needs in a single `withLock`. Return a small enum and do the async work outside the lock:

```swift
enum Resolution { case notFound, rejected, send(to: Peer) }

let resolution = state.withLock { state -> Resolution in
    guard let item = state.items[key] else { return .notFound }
    guard item.accepts(change) else { return .rejected }
    state.items[key]?.apply(change)
    return .send(to: item.peer)
}
```


## Restoring the previous state after a failed attempt

**Failure:** A method publishes a transient state such as `.connecting` before its first `await`, and restores the previous state when it fails. A newer attempt captured the older attempt's `.connecting` as its previous state, so restoring it leaves `.connecting` showing with nothing running. The restore can also overwrite a state that someone else set in the meantime.

**Fix:** On failure, write a terminal state (failed, or idle when cancelled), and only when both hold: this attempt is still the current one, and the state is still the transient value it published. Whoever cancels or replaces an attempt publishes their own state. When auditing, list every writer of the state and every exit of the method that publishes it.


## In-flight work bringing back a deleted entity

**Failure:** A delete completes while another task, suspended at an `await`, still holds a copy of the entity. That task resumes and saves its copy, and the entity is back. Actor isolation prevents the data race but not this interleaving.

**Fix:** Guard every path that writes the entity, not only the reported one:

- **Store:** update the row only if it still exists, as one call isolated to the store, in place of an upsert. A fetch followed by an upsert across two `await`s leaves the gap open.
- **Cache:** change the cached entry in place when it is still there. Publishing a freshly fetched list can put back a row deleted during the fetch.
- **Child data appended before its parent record is updated:** check that the parent exists after the appends, and delete what they recreated when it doesn't. A check before them proves nothing about the time they take.
- **Delete order:** delete child data before the record that leads to it, so that a failed child delete leaves the record for a retry. Delete the child data once more after the record is gone, because an append that ran between the two deletes still found its parent.

To test it without sleeps, hold the write at a gate in the test double, delete the entity from the store only, open the gate and await the pending tasks. Assert that there was at least one pending task, or the test also passes when none is started.


## Long operation that lost its entity to another one

**Failure:** An operation waits a long time, for example for a browser sign-in, and then changes a session that the user has meanwhile connected, disconnected or removed. Judging this from the error type, from an attempt ID or from a cleared marker gets cases wrong. The operation's own dropped connection can throw `CancellationError` too, and an automatic retry of its own connection gets a new attempt ID although nobody took the session over.

**Fix:** Keep a per-key counter of requested changes. Every entry point that the user or another operation calls to start or end a session raises it; automatic retries don't. The operation records the counter when it starts and adds one for each change it requests itself. After every `await`, and before each step that changes the session, its rollback included, it checks that the counter matches and the entity still exists. When it doesn't match, the operation cleans up only what it created itself and throws `CancellationError`. It leaves the session and shared markers alone, since they may belong to the newer owner.


## Continuation resumed zero times

**Failure:** A `withCheckedThrowingContinuation` callback never fires (object deallocated, network timeout with no callback, early return before registering the handler, etc). The caller hangs forever.

**Fix:** Audit every code path to confirm the continuation is resumed. If the underlying API can silently drop the callback, add a timeout or restructure so the caller isn't left waiting. Always use `withCheckedThrowingContinuation` (not the unsafe variant) so that missed resumes are easier to diagnose.


## Continuation resumed twice

**Failure:** Two callbacks (e.g., a success handler and a cancellation handler) both resume the same continuation. `CheckedContinuation` traps at runtime; `UnsafeContinuation` causes undefined behavior.

**Fix:** Restructure the callback wiring so only one path can reach the continuation. If that isn't possible, guard with a `Bool` flag or use an `actor` to serialize access. Always default to `CheckedContinuation` so double resumes surface immediately during development and testing. Watch for delivery that hops into a new `Task`. A snapshot of waiters taken before the hop is stale by the time the task runs, because a timeout, a teardown or a second event may already have resumed one. Re-check that the waiter is still registered inside the task before resuming it.

A stored continuation needs an ID only when its slot can be filled again, because a late timeout from an earlier waiter could otherwise resume a newer one. For a slot filled at most once per instance, have each resolver return when the slot is `nil`, clear it before resuming, and cancel the timeout. An ID there is dead code. If a resolver can run before the slot is filled, record that it ran and check that when storing the continuation (see "Early cancellation trap" in `cancellation.md`).


## Unstructured tasks in a loop

**Failure:** `for item in items { Task { await process(item) } }` creates fire-and-forget tasks with no cancellation propagation, no error collection, and no way to await completion.

**Fix:** Use `withTaskGroup` or `withThrowingTaskGroup`. See `structured.md`.


## Swallowed errors in Task closures

**Failure:** `Task { try await riskyWork() }` – if `riskyWork` throws, the error is silently lost. The user sees nothing; the operation just doesn't happen.

**Fix:** Handle the error inside the closure – show an alert, log to a visible surface, or propagate via a `@State` error property.

```swift
Task {
    do {
        try await riskyWork()
    } catch {
        self.errorMessage = error.localizedDescription
    }
}
```


## Blocking the main actor with synchronous work

**Failure:** CPU-intensive work runs on `@MainActor` (or inside `Task {}` called from `@MainActor`), causing UI freezes. In Swift 6.2 this is more likely because `nonisolated` async functions now stay on the caller's executor by default.

**Fix:** Move the expensive work into an explicitly offloaded function using `@concurrent`, or use `Task.detached` as a last resort.


## Waiting until a work queue is empty

**Failure:** Code that needs settled state loops until no work is queued (`while let tail = queue.tail { await tail.value }`). While new work arrives faster than the loop gets to look, it never returns, so whatever waits on it, such as a view's refresh, freezes for as long as the work keeps coming. Awaiting the current tail only once does return, but the code then reads state that the next operation may be changing.

**Fix:** Run the read as an operation of the same queue. It waits only for what was queued before it, and no other operation runs while it reads. Code already running as an operation of the queue must not queue such a read and await it: the read waits for that operation to end, and the operation waits for the read, so neither finishes. Read the state directly there.


## Unbounded AsyncStream buffer

**Failure:** A high-throughput producer yields values faster than the consumer processes them. With the default `.unbounded` buffering policy, memory grows without limit.

**Fix:** Specify `.bufferingNewest(n)` or `.bufferingOldest(n)`. See `async-streams.md`.


## Ignoring `CancellationError` in catch blocks

**Failure:** A `catch` block retries or shows an error alert for `CancellationError`, which is a normal lifecycle event (e.g., user navigated away).

**Fix:** Check for cancellation before handling other errors:

```swift
do {
    try await loadData()
} catch is CancellationError {
    // Normal – view disappeared or task was cancelled. Do nothing.
} catch {
    self.errorMessage = error.localizedDescription
}
```


## `@unchecked Sendable` hiding real races

**Failure:** A class is marked `@unchecked Sendable` to suppress compiler errors, but its mutable `var` properties have no synchronization. The data race still exists at runtime.

**Fix:** Restructure to use value types, use an `actor`, or move state behind a lock. See `bridging.md`.


## Self-await deadlock: cancel + await `value` from inside the very task

**Failure:** A handler running inside a stored unstructured `Task` cancels that task and then awaits its `value` to "wait for cleanup". The handler is the task — it cannot make progress while waiting for itself, and the await never returns.

```swift
// BUG: the read loop calls handle(_:), which calls tearDown(), which awaits
// `connectionTask.value` — but the read loop *is* connectionTask.
private var connectionTask: Task<Void, Never>?

func openConnection() {
    connectionTask = Task {
        for await message in inbound.messages(...) {
            await handle(message)
        }
    }
}

func tearDown() async {
    connectionTask?.cancel()
    await connectionTask?.value   // deadlock: awaiting the running task from inside itself
    connectionTask = nil
}
```

**Fix:** Cancel from inside, but let the task unwind naturally — clear state in the *parent* `Task`'s `defer`, or detach the cleanup so it isn't running on the awaited task.

```swift
connectionTask = Task {
    defer {
        Task { @MainActor in
            self.connectionTask = nil
            self.connectionState = .disconnected
        }
    }
    for await message in inbound.messages(...) {
        await handle(message)
    }
}

func tearDown() async {
    connectionTask?.cancel()   // unblocks the iterator with CancellationError
    // do NOT await connectionTask?.value here — the parent's defer clears state.
}
```

If the caller is **outside** the awaited task (e.g. a SwiftUI menu action, not a closure dispatched from the read loop), `await task.value` is safe. The pitfall only applies when the await would block the task that needs to complete to fulfill the await.


## Main-actor closure called on a framework's own queue

**Failure:** A non-`@Sendable` closure written inside a `@MainActor` type or function is inferred `@MainActor`. It may be passed to an Objective-C API whose callback parameter is not `@Sendable` (check the generated interface, not whether the framework is annotated elsewhere), and that API may call it on a queue of its own. In Swift 6 language mode the runtime isolation check then traps, for example with `EXC_BREAKPOINT` in `_dispatch_assert_queue_fail`. It compiles without a warning. `ASWebAuthenticationSession`'s completion handler is one such callback: Apple documents no queue for it, and it was observed off the main queue when the user cancelled the sign-in.

**Fix:** Declare the closure's type explicitly `@Sendable`, so it stays nonisolated, and hop to the actor inside it:

```swift
let completion: @Sendable (URL?, (any Error)?) -> Void = { url, error in
    Task { @MainActor in
        handleSignInResult(url: url, error: error)
    }
}
let session = ASWebAuthenticationSession(url: url, callback: callback, completionHandler: completion)
```

When the closure only resumes a continuation, resume it directly; no hop is needed. See `bridging.md`.
