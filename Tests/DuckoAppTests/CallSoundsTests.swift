import AVFAudio
import Foundation
import Testing
@testable import DuckoApp
@testable import DuckoCore
@testable import DuckoXMPP

@MainActor
struct CallSoundsTests {
    private typealias Moment = CallSounds.Moment

    private static let id = UUID()
    private let calling = Moment(callID: id)
    private let ringing = Moment(callID: id, isRingingThere: true)
    private let connected = Moment(callID: id, isConnected: true)
    private let muted = Moment(callID: id, isConnected: true, isMuted: true)

    @Test func `a call is heard when it connects and when it ends, however far it came`() {
        #expect(CallSounds.sound(from: nil, to: calling) == nil)
        #expect(CallSounds.sound(from: calling, to: ringing) == nil)
        #expect(CallSounds.sound(from: ringing, to: connected) == .connected)
        #expect(CallSounds.sound(from: connected, to: nil) == .ended)
        #expect(CallSounds.sound(from: ringing, to: nil) == .ended)
        #expect(CallSounds.sound(from: connected, to: Moment(callID: UUID())) == .ended)
    }

    @Test func `muting and unmuting sound different`() {
        #expect(CallSounds.sound(from: connected, to: muted) == .muted)
        #expect(CallSounds.sound(from: muted, to: connected) == .unmuted)
    }

    /// The sounds are for who is in the call. A call that waits for the user has the ringtone, and one on another device has
    /// that device.
    @Test(arguments: [
        (Call.Phase.proposing, true, false), (.peerRinging, true, true), (.connecting, true, false), (.live, true, false),
        (.ringingHere, false, false), (.quiet, false, false), (.placedElsewhere, false, false), (.undecided, false, false)
    ])
    func `only a call placed or answered here is heard, and only its caller hears that it rings`(phase: Call.Phase, isHeard: Bool, hearsRinging: Bool) throws {
        let moment = try Moment(call(phase))

        #expect((moment != nil) == isHeard)
        #expect((moment?.isRingingThere == true) == hearsRinging)
        #expect(moment?.isConnected != true)
    }

    @Test func `a call counts as connected from when its media flowed, and as muted while it is`() throws {
        var live = try call(.live)
        live.connectedAt = Date()
        live.isMuted = true

        #expect(Moment(live) == Moment(callID: live.id, isConnected: true, isMuted: true))
    }

    private func call(_ phase: Call.Phase) throws -> Call {
        try Call(
            id: UUID(), accountID: UUID(), peer: #require(BareJID.parse("bob@example.com")), callID: "call", direction: .outgoing, phase: phase,
            media: [.audio], startedAt: Date(), proposedAt: .now
        )
    }

    @Test(arguments: CallSound.allCases)
    func `every sound is one macOS plays, short, without distortion and silent at its end`(sound: CallSound) throws {
        let player = try AVAudioPlayer(data: sound.wave)
        #expect(player.numberOfChannels == 1)
        // The ringtone begins again after 3.8 seconds.
        #expect((0.1 ..< 3.8).contains(player.duration))

        let samples = sound.wave.dropFirst(44).withUnsafeBytes { bytes in
            stride(from: 0, to: bytes.count, by: 2).map { bytes.loadUnaligned(fromByteOffset: $0, as: Int16.self) }
        }
        let peak = samples.map(\.magnitude).max() ?? 0
        #expect((2000 ..< 16000).contains(peak))
        #expect(abs(Int(samples[0])) < 50)
        #expect(try abs(Int(#require(samples.last))) < 50)
    }
}
