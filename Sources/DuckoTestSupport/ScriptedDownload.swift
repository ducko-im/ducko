import DuckoCore
import Foundation
import os

/// A stand-in for the download of pictures and encrypted files. It writes its answers in turn, the last one repeating, and
/// records the size limit of each call. Like a real download, it fails when its task was cancelled meanwhile.
///
/// When it is held, each call waits for a `release()`. Without one it fails after half a minute, so a test that gets more calls
/// than it releases fails instead of hanging.
public final class ScriptedDownload: Sendable {
    public typealias Answer = Result<[UInt8], FileTransferService.FileTransferError>

    private struct NeverReleased: Error {}

    private let state: OSAllocatedUnfairLock<(answers: [Answer], sizeLimits: [Int64])>
    private let gate = AsyncSemaphore()
    private let isHeld: Bool

    public init(_ answers: Answer..., isHeld: Bool = false) {
        self.state = OSAllocatedUnfairLock(initialState: (answers, []))
        self.isHeld = isHeld
    }

    public var requestCount: Int {
        sizeLimits.count
    }

    /// The size limit each call was given, oldest first.
    public var sizeLimits: [Int64] {
        state.withLock { $0.sizeLimits }
    }

    public func release() async {
        await gate.signal()
    }

    public var download: FileTransferService.RemoteFileDownload {
        { [self] _, fileURL, maxSize in
            let answer = state.withLock { state in
                state.sizeLimits.append(maxSize)
                return state.answers.count > 1 ? state.answers.removeFirst() : state.answers[0]
            }
            if isHeld, try await boundedOutcome(timeout: .seconds(30), of: { [gate] in await gate.wait() }) == nil {
                throw NeverReleased()
            }
            try Task.checkCancellation()
            try Data(answer.get()).write(to: fileURL)
        }
    }
}
