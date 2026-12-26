/// The reactions that show as chips of their own, and the rest, which "+N" stands for.
struct ReactionSelection {
    let shown: ArraySlice<TranscriptRow.Reaction>
    let hidden: ArraySlice<TranscriptRow.Reaction>

    /// The selections to try, the widest first, for a row of chips to take the first that fits. Where not even one chip
    /// fits beside "+N", all of them are behind it. A lone one goes behind it only with `hidesLone`.
    static func candidates(for reactions: [TranscriptRow.Reaction], limit: Int, hidesLone: Bool) -> [Self] {
        let widest = min(limit, reactions.count)
        return stride(from: widest, through: reactions.count > 1 || hidesLone ? 0 : widest, by: -1).map { count in
            Self(shown: reactions.prefix(count), hidden: reactions.dropFirst(count))
        }
    }
}
