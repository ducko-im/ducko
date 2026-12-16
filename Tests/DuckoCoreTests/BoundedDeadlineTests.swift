import Foundation
import Testing
@testable import DuckoCore

enum BoundedDeadlineTests {
    struct RunBounded {
        @Test
        func `returns at the deadline when work outlasts it`() async {
            let clock = ContinuousClock()
            let deadline = Duration.milliseconds(200)
            let elapsed = await clock.measure {
                await runBounded(within: deadline) {
                    try? await Task.sleep(for: .seconds(10))
                }
            }
            #expect(elapsed >= deadline)
            #expect(elapsed < deadline + .seconds(1))
        }

        @Test
        func `returns as soon as work finishes, well before the deadline`() async {
            let clock = ContinuousClock()
            let elapsed = await clock.measure {
                await runBounded(within: .seconds(5)) {}
            }
            #expect(elapsed < .seconds(1))
        }

        @Test
        func `returns the work's value when it finishes first`() async {
            let value = await runBounded(within: .seconds(5), orElse: 0) { 42 }
            #expect(value == 42)
        }

        /// A cancelled caller stops waiting at once, gets the fallback, and the work it started is cancelled. The time
        /// limit fails a run whose work never reports back instead of hanging it.
        @Test(.timeLimit(.minutes(1)))
        func `a cancelled caller gets the fallback at once and cancels the work`() async {
            let (workEnded, ended) = AsyncStream<Bool>.makeStream()
            let caller = Task {
                await runBounded(within: .seconds(30), orElse: 0) {
                    let wasCancelled = await (try? Task.sleep(for: .seconds(30))) == nil
                    ended.yield(wasCancelled)
                    return 42
                }
            }
            caller.cancel()

            let clock = ContinuousClock()
            let start = clock.now
            let value = await caller.value
            #expect(value == 0)
            #expect(clock.now - start < .seconds(5))
            var iterator = workEnded.makeAsyncIterator()
            let workWasCancelled = await iterator.next()
            #expect(workWasCancelled == true)
        }
    }
}
