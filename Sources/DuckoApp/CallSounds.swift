import DuckoCore
import Foundation

/// Lets the user hear what a call they are in does: the other side rings, the call connects or ends, and their microphone is
/// muted or not. It lives for the app's lifetime, since its observation never ends.
@MainActor
final class CallSounds {
    /// The part of a call that is heard.
    struct Moment: Equatable {
        let callID: UUID
        var isRingingThere = false
        var isConnected = false
        var isMuted = false
    }

    private let ringback = RepeatedSound(.ringback, every: .seconds(3))
    private var moment: Moment?
    /// The speaker of the call, or `nil` for the system's.
    private var speakerID: String?

    init(calls: CallService) {
        Task { [weak self] in
            for await call in Observations({ calls.current }) {
                self?.follow(call)
            }
        }
    }

    private func follow(_ call: Call?) {
        let next = call.flatMap(Moment.init)
        // The sound of the end comes from where the call was heard.
        if next != nil { speakerID = call?.audioDevices?.speaker?.id }
        guard next != moment else { return }
        let sound = Self.sound(from: moment, to: next)
        moment = next
        if next?.isRingingThere == true {
            ringback.start { [weak self] in self?.speakerID }
        } else {
            ringback.stop()
        }
        if let sound { SoundPlayer.play(sound, on: speakerID) }
    }

    /// What is heard once when a call goes from `old` to `new`, where `nil` stands for no call.
    static func sound(from old: Moment?, to new: Moment?) -> CallSound? {
        guard let old else { return new?.isConnected == true ? .connected : nil }
        guard let new, new.callID == old.callID else { return .ended }
        if new.isConnected, !old.isConnected { return .connected }
        if new.isMuted != old.isMuted { return new.isMuted ? .muted : .unmuted }
        return nil
    }
}

extension CallSounds.Moment {
    /// Nil for a call that this device neither placed nor answered, for which the ringtone is there.
    init?(_ call: Call) {
        switch call.phase {
        case .proposing, .peerRinging, .connecting, .live: break
        case .ringingHere, .quiet, .placedElsewhere, .undecided: return nil
        }
        self.callID = call.id
        if case .peerRinging = call.phase { self.isRingingThere = true }
        self.isConnected = call.connectedAt != nil
        self.isMuted = call.isMuted
    }
}
