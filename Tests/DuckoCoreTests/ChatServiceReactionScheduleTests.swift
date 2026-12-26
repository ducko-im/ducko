import DuckoTestSupport
import Foundation
import Testing
@testable import DuckoCore
@testable import DuckoXMPP

/// Random schedules of clicks, failed sends, refusals at any time, changes from another of the user's devices and reads of
/// the archive, each from a fixed seed. Whatever comes, the last set that was sent and not refused shows in the end.
///
/// Everything happens within a second or so, which is where times tell nothing. So the other device's reactions carry the
/// times of a server whose clock runs behind, each its own, since two of one second are a tie that no client can settle.
@MainActor
struct ChatServiceReactionScheduleTests {
    @Test(arguments: 0 ..< 4)
    func `after any schedule, the last set that was not refused shows`(batch: UInt64) async throws {
        try await ReactionSendHarness.run { harness in
            for seed in batch * 15 ..< (batch + 1) * 15 {
                var schedule = try await ReactionSchedule(seed: seed, harness: harness)
                try await schedule.run(steps: 40)
                try await schedule.finish()
            }
        }
    }
}

/// One schedule on a message of its own in the 1:1 chat, with what the server has seen.
@MainActor
private struct ReactionSchedule {
    /// A set of the user's that reached the server.
    private struct ServerEntry {
        let stanza: XMPPMessage
        let date: Date
        let isFromHere: Bool
        var isRefused = false
    }

    private let harness: ReactionSendHarness
    private let seed: UInt64
    private let chat: Conversation
    private let message: ChatMessage
    private var random: SeededGenerator
    private var log: [ServerEntry] = []
    private var clicks: [Task<ChatService.ReactionToggle, any Error>] = []

    init(seed: UInt64, harness: ReactionSendHarness) async throws {
        self.harness = harness
        self.seed = seed
        self.random = SeededGenerator(state: seed)
        self.chat = try #require(harness.conversations[.direct])
        // A day of its own gives it a file of its own.
        self.message = ReactionSendHarness.message(
            in: chat, reference: "schedule-\(seed)", sentAt: Date(timeIntervalSince1970: 1_700_000_000 + Double(seed) * 86400)
        )
        try await harness.transcripts.appendMessage(message)
        await harness.holdSends()
    }

    mutating func run(steps: Int) async throws {
        for _ in 0 ..< steps {
            switch Int.random(in: 0 ..< 10, using: &random) {
            case 0 ..< 4: click()
            case 4 ..< 7: try await endSend(succeeds: Int.random(in: 0 ..< 5, using: &random) > 0)
            case 7: await refuseOne()
            case 8: await reactElsewhere()
            default: try await readArchive()
            }
        }
    }

    /// Ends what is still going on and checks what shows, before and after another read of the archive.
    mutating func finish() async throws {
        while !clicks.isEmpty {
            try await endSend(succeeds: true)
        }
        let expected = log.last { !$0.isRefused }?.stanza.reactions?.emojis ?? []
        #expect(try await harness.ownReaction(on: message)?.emojis ?? [] == expected, "Seed \(seed)")
        try await readArchive()
        #expect(try await harness.ownReaction(on: message)?.emojis ?? [] == expected, "Seed \(seed), after the archive was read")
    }

    private mutating func click() {
        let emoji = ["👍", "😂", "🎉"].randomElement(using: &random)!
        let (harness, message, chat) = (harness, message, chat)
        clicks.append(Task { try await harness.chatService.toggleReaction(emoji, on: message, in: chat, acceptsUnencrypted: false, accountID: harness.accountID) })
    }

    /// Ends the oldest send, which the server can have refused before.
    private mutating func endSend(succeeds: Bool) async throws {
        guard !clicks.isEmpty else { return }
        let stanza = try await harness.heldSend()
        var isRefused = false
        if succeeds {
            log.append(ServerEntry(stanza: stanza, date: Date(), isFromHere: true))
            isRefused = Int.random(in: 0 ..< 5, using: &random) == 0
            if isRefused { await refuse(at: log.count - 1) }
            await harness.transport.releaseBlockedSends { _ in true }
        } else {
            await harness.transport.failBlockedSends(with: ReactionSendHarness.SendFailure()) { _ in true }
        }
        let result = try #require(try await boundedResult(of: clicks.removeFirst(), timeout: arrivalTimeout))
        #expect(((try? result.get()) != nil) == (succeeds && !isRefused), "Seed \(seed)")
    }

    private mutating func refuseOne() async {
        guard let index = log.indices.filter({ log[$0].isFromHere && !log[$0].isRefused }).randomElement(using: &random) else { return }
        await refuse(at: index)
    }

    private mutating func refuse(at index: Int) async {
        log[index].isRefused = true
        await harness.refuse(log[index].stanza)
    }

    /// Another device's change, unless a send is on its way, whose order with it only the server knows.
    private mutating func reactElsewhere() async {
        guard clicks.isEmpty else { return }
        let emojis = ["👍", "😂", "🎉", "😮"].shuffled(using: &random).prefix(Int.random(in: 0 ... 3, using: &random))
        let stanza = reactionMessage(
            Array(emojis), to: "schedule-\(seed)", from: "\(testJIDString)/phone", at: ReactionSendHarness.contact.description, id: "phone-\(log.count)"
        )
        let entry = ServerEntry(stanza: stanza, date: Date(timeIntervalSinceNow: -3600 + 10 * Double(log.count)), isFromHere: false)
        log.append(entry)
        let forwarded = ForwardedMessage(message: stanza, timestamp: entry.date.formatted(.iso8601))
        await harness.chatService.handleEvent(.messageCarbonSent(forwarded), accountID: harness.accountID)
    }

    private func readArchive() async throws {
        for entry in log {
            try await harness.readArchive([entry.stanza], sentAt: entry.date)
        }
    }
}
