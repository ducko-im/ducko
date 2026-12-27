/// What a chat keeps of a call, on the message that stands for it.
public struct CallRecord: Sendable, Equatable, Codable {
    public enum Media: String, Sendable, Codable {
        case audio
        case video
    }

    /// The id both sides know the call by.
    public var callID: String
    /// The ids of the proposals that lost against this one when both sides called at once.
    public var lostCallIDs: [String]
    public var media: [Media]
    /// How the call ended, or that it was answered on this device and runs. Nil while neither is known, which it stays when
    /// no device learns of it.
    public var outcome: CallOutcome?
    /// How long the call lasted, in seconds.
    public var length: Int?
    /// Why the call failed or was cut off.
    public var problem: CallProblem?

    public init(
        callID: String, lostCallIDs: [String] = [], media: [Media] = [.audio], outcome: CallOutcome? = nil, length: Int? = nil, problem: CallProblem? = nil
    ) {
        self.callID = callID
        self.lostCallIDs = lostCallIDs
        self.media = media
        self.outcome = outcome
        self.length = length
        self.problem = problem
    }

    var callIDs: [String] {
        [callID] + lostCallIDs
    }

    /// Whether nobody took the call on any device, so that the user should learn of it.
    public var isMissed: Bool {
        switch outcome {
        case .missed, .missedWhileOnCall: true
        case .answered, .answeredElsewhere, .declined, .declinedElsewhere, .busy, .noAnswer, .cancelled, .failed, nil: false
        }
    }

    /// Whether how the call ended is still to be written, or no device learned of it.
    public var isOpen: Bool {
        outcome == nil || (outcome == .answered && length == nil)
    }

    // MARK: - Text

    /// What the call was, such as "Audio call" or "Missed audio call".
    public var title: String {
        let kind = media.contains(.video) ? "video call" : "audio call"
        return isMissed ? "Missed \(kind)" : kind.capitalizingFirstLetter
    }

    /// How the call went, below the title, such as "12:34 · Connection lost". Nil when there is nothing to add to that.
    public var detail: String? {
        let words = words(on: problem)
        return words.isEmpty ? nil : words.joined(separator: " · ")
    }

    /// The call in one line of plain text, which previews, history and search go by. It leaves out what a server or another
    /// app said, since a link in it would be looked up for a preview.
    var summary: String {
        var ownProblem = problem
        if case .refused = problem { ownProblem = nil }
        return ([title] + words(on: ownProblem).map(\.lowercasingFirstLetter)).joined(separator: ", ")
    }

    private func words(on problem: CallProblem?) -> [String] {
        let ending: String? = switch outcome {
        case .answered, .missed, nil: length.map(Self.time)
        case .answeredElsewhere: "Answered on another device"
        case .declined: "Declined"
        case .declinedElsewhere: "Declined on another device"
        case .missedWhileOnCall: "You were on a call"
        case .busy: "Busy"
        case .noAnswer: "No answer"
        case .cancelled: "Cancelled"
        case .failed: problem == nil ? "Could not connect" : nil
        }
        return [ending, problem?.text].compactMap(\.self)
    }

    /// `seconds` as a running or finished call shows it, such as "0:07", "12:34" or "1:02:03".
    public static func time(_ seconds: Int) -> String {
        func padded(_ number: Int) -> String {
            number < 10 ? "0\(number)" : "\(number)"
        }
        let (hours, minutes) = (seconds / 3600, seconds / 60 % 60)
        let end = padded(seconds % 60)
        return hours == 0 ? "\(minutes):\(end)" : "\(hours):\(padded(minutes)):\(end)"
    }
}

public extension CallProblem {
    var text: String {
        switch self {
        case .connectionLost: "Connection lost"
        case .microphoneNotAllowed: "Microphone not allowed"
        case .notEncrypted: "Not encrypted"
        case .noCommonFormat: "No common audio format"
        case let .refused(text): text.collapsedToOneLine ?? ""
        }
    }
}

private extension String {
    var capitalizingFirstLetter: String {
        prefix(1).uppercased() + dropFirst()
    }

    var lowercasingFirstLetter: String {
        prefix(1).lowercased() + dropFirst()
    }
}

public extension Call {
    /// What the call is, such as "Audio call".
    var title: String {
        CallRecord(self, ending: nil).title
    }
}

package extension CallRecord {
    func has(callID: String) -> Bool {
        callIDs.contains(callID)
    }
}

extension CallRecord {
    /// What is known of `call`, which ended as `ending` tells, or did not end yet.
    init(_ call: Call, ending: CallEnding?) {
        self.init(
            callID: call.callID, lostCallIDs: call.lostCallIDs,
            media: call.media.map { media in
                switch media {
                case .audio: .audio
                case .video: .video
                }
            },
            outcome: ending?.outcome ?? (call.isAnsweredHere ? .answered : nil),
            length: ending?.length.map { Int($0.components.seconds) }, problem: ending?.problem
        )
    }
}
