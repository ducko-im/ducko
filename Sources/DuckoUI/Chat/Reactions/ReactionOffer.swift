import Foundation

/// What a reaction picker offers, taken once when it opens so that nothing in it moves while it is open.
struct ReactionOffer: Identifiable {
    let id = UUID()
    let emojis: [String]
    /// Whether the message takes other emoji too, which the macOS emoji panel has.
    let takesOthers: Bool
    /// Whether a line says how reactions go out. It keeps its place while that is still being asked.
    let hasEncryptionLine: Bool

    /// Whether the line says that reactions go out in the clear. An emoji chosen before is not sent when it would.
    @MainActor
    func saysUnencrypted(_ encryption: ReactionEncryptionCheck) -> Bool {
        hasEncryptionLine && encryption.goUnencrypted
    }
}
