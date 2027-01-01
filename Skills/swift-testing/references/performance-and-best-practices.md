# Performance and Best Practices

## When to use this reference

Use this file when test runs are slow, flaky, or not scaling in CI, and when you need practical patterns for fast, deterministic Swift Testing suites.

## Core principles

- Prefer deterministic tests over timing-sensitive tests.
- Prefer synchronous verification when asynchronous waiting is not required.
- Keep tests independent so parallel execution remains safe and effective.
- Treat `.serialized` as a temporary compromise, not a default architecture.

## 1) Keep tests synchronous where possible

Synchronous tests generally run faster and are easier to reason about.

```swift
import Testing

struct PriceCalculator {
 static func total(_ subtotal: Int, discount: Int) -> Int { subtotal - discount }
}

@Test func totalCalculation() {
 #expect(PriceCalculator.total(100, discount: 20) == 80)
}
```

Avoid introducing `async` or sleeps for purely synchronous logic.

```swift
// Avoid:
// @Test func totalCalculation() async {
//   try await Task.sleep(nanoseconds: 100_000_000)
//   #expect(...)
// }
```

## 2) Avoid unnecessary main-actor isolation

`@MainActor` can reduce useful parallelization and should be used only when code truly needs main-thread isolation.

```swift
import Testing

// Good: non-UI logic stays non-main-actor.
@Test func parserIsStable() {
 #expect("A,B,C".split(separator: ",").count == 3)
}

// Use @MainActor only for UI/main-thread sensitive code.
@MainActor
@Test func viewModelMutation() {
 #expect(true)
}
```

## 3) Remove shared mutable state

Shared mutable state is a major source of flakiness and parallel failures.

```swift
import Testing

enum Globals {
 static var token: String?
}

// Flaky pattern:
@Test func writeToken() {
 Globals.token = "abc"
 #expect(Globals.token == "abc")
}

@Test func expectsNoToken() {
 #expect(Globals.token == nil)
}
```

Better: create isolated state per test.

```swift
import Testing

struct SessionState {
 var token: String?
}

@Test func isolatedTokenState() {
 var state = SessionState()
 state.token = "abc"
 #expect(state.token == "abc")
}
```

## 4) Prefer in-memory dependencies for the fast path

Use fakes/in-memory repositories for high-volume test runs; reserve real integration dependencies for dedicated plans.

```swift
import Testing

protocol CacheStore {
 func put(key: String, value: String)
 func get(key: String) -> String?
}

final class InMemoryCacheStore: CacheStore {
 private var values: [String: String] = [:]
 func put(key: String, value: String) { values[key] = value }
 func get(key: String) -> String? { values[key] }
}

@Test func cacheRoundTrip() {
 let cache = InMemoryCacheStore()
 cache.put(key: "user", value: "42")
 #expect(cache.get(key: "user") == "42")
}
```

## 5) Use parameterized tests to reduce overhead and improve diagnostics

```swift
import Testing

func isValidPort(_ value: Int) -> Bool { (1...65535).contains(value) }

@Test(arguments: [1, 80, 443, 65535])
func validPorts(_ port: Int) {
 #expect(isValidPort(port))
}
```

This reduces duplicated setup code and gives argument-level failure visibility.

## 6) Keep setup cheap and scoped

- Build expensive fixtures only when needed.
- Prefer per-suite immutable setup for shared readonly data.
- Avoid network/file-system setup in unit tests unless behavior depends on it.

```swift
import Testing

struct CurrencyTests {
 let rates: [String: Double]

 init() {
 rates = ["USD": 1.0, "EUR": 0.92]
 }

 @Test func hasEURRate() {
 #expect(rates["EUR"] != nil)
 }
}
```

## 7) Use `.serialized` narrowly

`.serialized` is scope-dependent (see `async-tests.md`): `@Suite(.serialized)` serializes the suite's contained tests relative to each other, a parameterized `@Test` serializes its argument cases, and a bare non-parameterized function is unaffected. It is a coarse, suite-local guard — prefer isolating shared state, which survives tests being split across suites or run individually.

```swift
import Testing

// On a suite, `.serialized` keeps these tests from running concurrently.
@Suite(.serialized)
struct TemporarySerialDBTests {
 @Test func seedThenRead() async throws { #expect(try await seedAndRead()) }
 @Test func writeThenVerify() async throws { #expect(try await writeAndVerify()) }
}
```

Add TODO context and remove once dependencies are isolated.

## 8) Flakiness reduction checklist

- No reliance on execution order.
- No shared mutable globals/singletons without reset.
- No arbitrary sleeps as synchronization.
- No hidden external dependencies in unit tests.
- Deterministic fixtures and stable clocks/random sources.
- Explicit known-issue wrappers for temporary failures.

Reproduce a suspected flake before fixing it, and confirm the fix the same way: `swift test --filter <test or suite> --maximum-repetitions <N> --repeat-until fail`. SwiftPM has no `--repetitions` flag. A rare race may need thousands of repetitions, so count a fix only when far more repetitions pass than it took to reproduce the failure.

Code that queues a side effect and then changes its state can show the new state before the effect goes out. A test that waits for the state and then checks the effect at once therefore fails now and then under load. Wait for both in one polled condition, such as with DuckoTestSupport's `eventually`. To find the tests that expect such an effect too early, make the race near certain:

1. In an async part of the test double, add an `await Task.sleep` of a few dozen milliseconds before it records the effect. A blocking sleep can hold up the test as well and hide the race.
2. Run every suite that uses the double, and fix each test that checks too early.
3. Run them again with the sleep, where one pass is enough for a test that failed with it. Then remove the sleep and run them once more.

The sleep does not expose a test that expects no effect, or one that waits for the effect and then checks the state, so find those by reading. A suite that takes a fixed number of turns without work for the end of all work can fail only because the sleep outlasts them. Leave such a suite as it is and don't count that failure.

`NSCache` drops entries when the system reports memory pressure, so a test that expects the second lookup to return the same object fails now and then when memory runs low. Repeat the check with several fresh caches, filling each and looking the entry up again before making the next, and assert that at least one kept it. A cache that never keeps anything still fails that test.

## 9) Measure before changing waits

- Measure per-test wall time from the runner's own `passed after N seconds` lines before changing any wait; rank suites by that, not by grepping for `Task.sleep`. Swift Testing runs tests in parallel by default, so a suspicious duration includes sibling contention; confirm it on a serialized run (`swift test --no-parallel`).
- When many tests cluster at the same round duration (0.5 s, 1 s, 1.5 s), suspect a timeout in the code under test that the test double never answers: a teardown handshake, a sync ack, a close reply. Test-side sleeps of a few hundred milliseconds rarely add up to the observed total.
- Fix it at the double or the seam: make the double answer as a compliant peer would, or expose the timeout as a parameter the test shortens. Leave sleeps and timeouts that assert absence, expiry, or elapsed time in place.
- Measure with nothing else building or testing on the machine; a concurrent run inflates bounded waits and turns timing-sensitive tests flaky.
- When unrelated suites time out together at the same bounded limit, suspect machine load before the code: a concurrent build, or CPU-heavy tests in the same run (key derivation, large parameterized vectors). If a CPU-heavy suite pushes tight deadlines elsewhere past their limit, mark it `@Suite(.serialized)` with a comment saying why.

## 10) Check that a test can fail

Undo the fix, or change the condition under test, and confirm that the test fails.

- When the test command skips its own build, as `swift test --skip-build` does, start it only once the build itself exited 0. After a failed build it otherwise runs the old binary, and its passing tests look as if they missed the change. Chain the two with `&&`, and don't pipe the build, since a pipe reports the status of its last command. When the build runs in a call of its own, make it the last command there or save `$?` right after it, because a later `echo` or `grep` reports its own success instead. Plain `swift test` builds first and stops on a compile error.
- Bound each wait that the change could leave unmet, so the test fails instead of hanging.
- Size the input of a speed test so that the broken version also ends within seconds. One sized only for the fixed version took almost three minutes to fail.
- When one run tests several such changes at once, give a change that could loop or withhold an event a run of its own, since a hang hides the results of the others. When no test fails in a run with several changes, repeat them one by one.
- When there are many such changes, compile them all into one build, each behind a value of one environment variable, and run the affected suites once per value rather than building once per change. Run them once without a value too: that run must pass, or the others prove nothing. Remove the switches afterwards, since the tests pass with them still in the code.
- When no test fails for a change, find out first whether it alters anything a caller can observe. A later check can produce the same result, and then no test is missing.
- For a test named for a wait in the code, remove that wait from the code and see the test fail. Let a hook at the last step before the wait signal the test, then yield a number of times so the code can cover the rest of the way, and only then release the event the test holds back. Yields without such a signal can end before the code gets near the wait, and the test then passes without it.
- Let the helper that waits for all events to settle wait on something other than the mechanism under test. Otherwise it returns at once when that mechanism is broken, the checks run too early, and neither a pass nor a failure says anything about the mechanism.
- Give a helper that drains work "until none is left" a round limit that records an issue. Work that restarts itself otherwise keeps it going forever.

Make a test's input the way its real producer makes it, then confirm that it holds the condition under test. A hand-made stand-in can lack the property the check looks at, so the test can never fail, or can fail for a reason that never occurs in practice.

## 11) End a hung run and find the failures

- End a run that hangs with SIGINT, for example `timeout -s INT -k 30 <seconds> swift test …`. `swiftpm-testing-helper` runs in a process group of its own, so a SIGTERM or SIGKILL to `swift test` or its group leaves the helper running (Swift 6.4). After such a run, look for one with `pgrep -fl swiftpm-testing-helper`, and kill it only when its arguments name this package's build folder.
- In the output, search for `Test .* failed after` rather than for a marker symbol. Only a test with a display name or a raw identifier is printed in quotes, and a parameterized one has `with N test cases` before `failed`. To see which arguments failed, search for `recorded an issue with`, since a failing case has no "failed" line of its own.

## Quick do / don't

- Do optimize for determinism first, then speed.
- Do keep most tests parallel-safe and dependency-light.
- Don't treat test slowness as only a hardware problem.
- Don't move everything to `@MainActor` or `.serialized` to silence flakiness.
