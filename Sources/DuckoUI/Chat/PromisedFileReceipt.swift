import AppKit

/// Receives the files another app promised with a drag and writes only once they are asked for, as a browser does with a
/// picture. Reports them together, once each has arrived or failed: the receivers in the order they were dragged, and the
/// files of one receiver as they arrived.
@MainActor
final class PromisedFileReceipt {
    typealias Outcome = Result<URL, any Error>

    private let receivers: [NSFilePromiseReceiver]
    private var outcomes: [[Outcome]]
    private let onFinish: @MainActor ([(name: String?, outcome: Outcome)]) -> Void
    private var hasFinished = false

    private init(_ receivers: [NSFilePromiseReceiver], onFinish: @escaping @MainActor ([(name: String?, outcome: Outcome)]) -> Void) {
        self.receivers = receivers
        self.outcomes = receivers.map { _ in [] }
        self.onFinish = onFinish
    }

    /// Asks for the files, all into `folder`, since the receivers of one drag must share their destination. Call it while the
    /// drop is performed: AppKit raises an exception at any other time.
    static func receive(
        _ receivers: [NSFilePromiseReceiver], into folder: URL,
        onFinish: @escaping @MainActor ([(name: String?, outcome: Outcome)]) -> Void
    ) {
        let receipt = PromisedFileReceipt(receivers, onFinish: onFinish)
        // The files are waited for on this queue, which must not be the main one.
        let queue = OperationQueue()
        for (index, receiver) in receivers.enumerated() {
            receiver.receivePromisedFiles(atDestination: folder, options: [:], operationQueue: queue) { @Sendable url, error in
                let outcome: Outcome = error.map { .failure($0) } ?? .success(url)
                Task { @MainActor in receipt.note(outcome, at: index) }
            }
        }
    }

    private func note(_ outcome: Outcome, at index: Int) {
        guard !hasFinished else { return }
        outcomes[index].append(outcome)
        // One receiver can stand for several files, whose names it knows by now.
        guard zip(receivers, outcomes).allSatisfy({ $1.count >= max($0.fileNames.count, 1) }) else { return }
        hasFinished = true
        onFinish(zip(receivers, outcomes).flatMap { receiver, outcomes in
            outcomes.enumerated().map { offset, outcome in
                (receiver.fileNames.indices.contains(offset) ? receiver.fileNames[offset] : nil, outcome)
            }
        })
    }
}
