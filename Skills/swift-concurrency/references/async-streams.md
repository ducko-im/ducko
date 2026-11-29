# Async streams

## Prefer `makeStream(of:)` factory

The modern way to create an `AsyncStream` is the static factory method, which returns both the stream and its continuation as a tuple. This avoids capturing the continuation in a closure.

```swift
// OLD: Closure-based, awkward to store the continuation.
var continuation: AsyncStream<Event>.Continuation?
let stream = AsyncStream<Event> { cont in
    continuation = cont
}

// NEW: Clean, no closure capture needed.
let (stream, continuation) = AsyncStream.makeStream(of: Event.self)
```

This also works with `AsyncThrowingStream.makeStream(of:throwing:)`.


## Continuation lifecycle

A continuation must always be finished exactly once. Failing to finish it causes the consumer's `for await` loop to hang indefinitely. Finishing it twice is a programmer error (although `AsyncStream.Continuation` tolerates it, `CheckedContinuation` does not).

Always finish in cleanup paths:

```swift
let (stream, continuation) = AsyncStream.makeStream(of: Event.self)

let monitor = NetworkMonitor()

monitor.onEvent = { event in
    continuation.yield(event)
}

monitor.onComplete = {
    continuation.finish()
}

// If the monitor can be deallocated before completing:
continuation.onTermination = { _ in
    monitor.stop()
}
```

A `for await` loop also ends normally when the stream is finished without a single yield, and a non-throwing loop ends the same way when its task is cancelled. So `for await _ in stream { break }` followed by `return true` reports success on a cleanup path that only called `finish()`. Record a flag inside the loop body and return it.


## Buffering and back pressure

`AsyncStream` has a default buffer of unlimited size. For high-throughput producers, this can cause unbounded memory growth. Specify a buffering policy:

```swift
let (stream, continuation) = AsyncStream.makeStream(
    of: SensorReading.self,
    bufferingPolicy: .bufferingNewest(100)
)
```

Choose from:

- `.bufferingNewest(n)` keeps the most recent `n` elements, dropping older ones.
- `.bufferingOldest(n)` keeps the first `n` elements, dropping newer ones.
- `.unbounded` is the default; use only when the consumer keeps up.


## `for await` and cancellation

A `for await` loop automatically stops when the task is cancelled or the stream finishes. You do not need to manually check cancellation inside the loop – but code *after* the loop does run, so handle cleanup there if needed.

Cancelling a task that is suspended iterating an `AsyncStream` terminates the stream for every later consumer, whose `for await` then ends at once. So a `withThrowingTaskGroup` timeout race with `defer { group.cancelAll() }` over a long-lived shared stream breaks every wait after the first timeout. Give each wait its own stream, or replace the shared stream with a registry of one-shot waiters. If events must be buffered for waiters that register later, buffer only while no waiter is active and remove events as a new waiter drains them. An append-only history lets stale events satisfy fresh waits.


## Owning a single-consumer iterator without `@unchecked Sendable`

`AsyncStream.Iterator` is not `Sendable`. To wrap one in a class that an actor owns, keep the class non-`Sendable`, mark its async methods `nonisolated(nonsending)` so they run on the caller's isolation, and read with `await iterator.next(isolation: #isolation)`. No `@unchecked Sendable` is needed, and no actor hop is added per element.

```swift
final class Reader {
    private var iterator: AsyncStream<Event>.Iterator

    init(stream: AsyncStream<Event>) {
        iterator = stream.makeAsyncIterator()
    }

    nonisolated(nonsending) func next() async -> Event? {
        await iterator.next(isolation: #isolation)
    }
}
```

To hand such a reader to a read-loop task, pass it into the method that starts the task as a `sending` parameter (`func startReader(reader: sending Reader)`). When the owner is an `actor` instance, the `Task { [weak self] in … }` closure then stays nonisolated. In a `@MainActor` or other global-actor class, the closure takes on that global actor's isolation even with `[weak self]`. Capturing the reader from an actor-isolated parameter instead fails with "passing closure as a 'sending' parameter risks causing data races". A strong `[self]` capture also compiles, because it makes the closure actor-isolated, but the actor then stays alive through its stored task until the stream ends. Keep `[weak self]` plus `sending` when the owner must be releasable while the loop waits.

The compiler checks each handoff between isolation domains. It does not stop two reentrant calls on the owning actor from awaiting `next()` at once. With the iterator held as a mutable stored property, overlapping `next()` calls most likely trip Swift's exclusivity check ("simultaneous accesses") first, and `AsyncStream` also traps on concurrent `next()`, so guard against overlapping consumers in code.
