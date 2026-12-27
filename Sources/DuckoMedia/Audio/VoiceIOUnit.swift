import AudioToolbox

/// Moves audio between the engine and the hardware in both directions at once. `VoiceUnitKeeper` alone uses it, since
/// every call can take seconds and may never return.
protocol VoiceIOUnit: AnyObject {
    /// Does what takes long and needs no device, ahead of `configure(for:)`. The microphone stays closed.
    func prepare() throws(VoiceIOError)
    /// Sets the stopped unit up for a route, for the first time or again. `route` is `nil` without audio hardware.
    func configure(for route: AudioRoute?) throws(VoiceIOError) -> VoiceIOFormat
    func start(_ io: RealtimeIO) throws(VoiceIOError)
    /// No callback runs any more once this returns.
    func stop()
}

/// What the engine has to know about the unit. The unit runs both directions at one rate, in mono.
struct VoiceIOFormat {
    /// What Opus and the engine work at.
    static let engineSampleRate = 48000.0

    var sampleRate: Double
    /// Never zero, because the engine ignores a format without a buffer length.
    var bufferDuration: Double
    var inputLatency: Double
    var outputLatency: Double
}

struct VoiceIOError: Error, CustomStringConvertible {
    var operation: String
    var status: OSStatus

    var description: String {
        "\(operation) (\(status))"
    }
}
