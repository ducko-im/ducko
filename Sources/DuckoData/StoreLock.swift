import Foundation
import SwiftData

/// An exclusive lock on a file beside the store. The app and the CLI share one store, and the server tells each of them
/// of a new contact and of the first message of a new chat. Each therefore takes the lock before it looks whether the
/// contact or chat is stored.
struct StoreLock {
    private let descriptor: Int32

    /// Waits up to two seconds for the lock, and throws when cancelled meanwhile. Returns nil when another process still
    /// holds it by then, when the file cannot be opened or locked, and for a store in memory, which no other process
    /// opens. The system releases the lock of a process that ends.
    static func acquire(for container: ModelContainer) async throws -> StoreLock? {
        guard let storeURL = container.configurations.first(where: { !$0.isStoredInMemoryOnly })?.url else { return nil }
        let descriptor = open(storeURL.path + ".lock", O_RDWR | O_CREAT | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { return nil }
        let deadline = ContinuousClock.now + .seconds(2)
        while flock(descriptor, LOCK_EX | LOCK_NB) != 0 {
            guard errno == EWOULDBLOCK || errno == EINTR, ContinuousClock.now < deadline else {
                close(descriptor)
                return nil
            }
            do {
                try await Task.sleep(for: .milliseconds(10))
            } catch {
                close(descriptor)
                throw error
            }
        }
        return StoreLock(descriptor: descriptor)
    }

    func release() {
        close(descriptor)
    }
}
