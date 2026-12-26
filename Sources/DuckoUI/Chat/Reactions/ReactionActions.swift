/// What the user can do with the reactions shown on a message. Only a chat has them, since Chat History changes nothing.
struct ReactionActions {
    /// Whether the message takes this emoji from the user, who does not have it there yet.
    let canAdd: (String) -> Bool
    /// Whether what the user changes would go out in the clear although the chat or the message is encrypted.
    let goUnencrypted: Bool
    /// Adds or removes the emoji. `acceptsUnencrypted` is whether the user was told that it goes out in the clear.
    let toggle: (_ emoji: String, _ acceptsUnencrypted: Bool) -> Void
    /// Has `goUnencrypted` brought up to date before the user can click a reaction.
    let refreshEncryption: () -> Void

    /// What a click on `reaction` does, or nil where it could only fail. The user's own can always be removed.
    func toggle(_ reaction: TranscriptRow.Reaction) -> (() -> Void)? {
        guard reaction.isOwn || canAdd(reaction.emoji) else { return nil }
        // The reaction says what `goUnencrypted` says, so a click goes by that, whatever is found out until it is sent.
        return { toggle(reaction.emoji, goUnencrypted) }
    }
}
