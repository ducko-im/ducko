/// The reactions the open "+N" popover lists. One that nobody has anymore stays in its place without people, so nothing
/// moves under the pointer and the user can put it back.
struct ListedReactions {
    private(set) var reactions: [TranscriptRow.Reaction]

    init(_ reactions: [TranscriptRow.Reaction]) {
        self.reactions = reactions
    }

    /// Takes over what the message has now. New reactions come last.
    mutating func update(with current: [TranscriptRow.Reaction]) {
        let currentByID = Dictionary(uniqueKeysWithValues: current.map { ($0.id, $0) })
        let listedIDs = Set(reactions.map(\.id))
        let kept = reactions.map { listed in
            currentByID[listed.id] ?? TranscriptRow.Reaction(id: listed.id, emoji: listed.emoji, people: [], isOwn: false)
        }
        reactions = kept + current.filter { !listedIDs.contains($0.id) }
    }
}
