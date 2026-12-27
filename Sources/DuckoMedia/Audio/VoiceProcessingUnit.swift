import AudioToolbox
import CoreAudio
import Foundation
import Logging

private let log = Logger(label: "im.ducko.media.audio")

/// Apple's voice processing: echo cancellation, noise suppression and gain control over one input and one output device.
final class VoiceProcessingUnit: VoiceIOUnit {
    private static let outputBus: AudioUnitElement = 0
    private static let inputBus: AudioUnitElement = 1
    private static let fallbackSampleRate = 48000.0
    private static let fallbackBufferFrames: UInt32 = 512
    /// The first tries can fail while another app changes the same device.
    private static let initializationAttempts = 5

    private var callbacks: Callbacks?
    private var isInitialized = false
    private var sampleRate = fallbackSampleRate

    deinit {
        stop()
        guard let unit = callbacks?.unit else { return }
        if isInitialized { AudioUnitUninitialize(unit) }
        AudioComponentInstanceDispose(unit)
    }

    /// Creates the unit, which takes seconds for the first one of a process. The microphone stays closed until `start(_:)`.
    func prepare() throws(VoiceIOError) {
        _ = try audioUnit()
    }

    func configure(for route: AudioRoute?) throws(VoiceIOError) -> VoiceIOFormat {
        guard let route else {
            throw VoiceIOError(operation: "No microphone and speaker available", status: kAudioHardwareBadDeviceError)
        }
        let unit = try audioUnit()
        if isInitialized {
            try check(AudioUnitUninitialize(unit), "Resetting the voice processing")
            isInitialized = false
        }
        try set(kAudioOutputUnitProperty_CurrentDevice, bus: Self.inputBus, route.input.id, "Choosing the microphone")
        try set(kAudioOutputUnitProperty_CurrentDevice, bus: Self.outputBus, route.output.id, "Choosing the speaker")
        sampleRate = try setStreamFormats()
        try setCallbacks()
        try initialize(unit)
        isInitialized = true
        logFormats(route)
        return format(sampleRate: sampleRate, route: route)
    }

    func start(_ io: RealtimeIO) throws(VoiceIOError) {
        guard let callbacks else { return }
        io.open(sampleRate: sampleRate)
        callbacks.io = io
        try check(AudioOutputUnitStart(callbacks.unit), "Starting the audio")
    }

    func stop() {
        guard let callbacks else { return }
        let status = AudioOutputUnitStop(callbacks.unit)
        if status != noErr { log.warning("Stopping the audio failed (\(status))") }
        callbacks.io?.close()
    }

    private func audioUnit() throws(VoiceIOError) -> AudioUnit {
        if let unit = callbacks?.unit { return unit }
        var description = AudioComponentDescription(
            componentType: kAudioUnitType_Output, componentSubType: kAudioUnitSubType_VoiceProcessingIO,
            componentManufacturer: kAudioUnitManufacturer_Apple, componentFlags: 0, componentFlagsMask: 0
        )
        var created: AudioUnit?
        guard let component = AudioComponentFindNext(nil, &description) else {
            throw VoiceIOError(operation: "Finding the voice processing", status: kAudioUnitErr_NoConnection)
        }
        try check(AudioComponentInstanceNew(component, &created), "Creating the voice processing")
        guard let created else {
            throw VoiceIOError(operation: "Creating the voice processing", status: kAudioUnitErr_NoConnection)
        }
        callbacks = Callbacks(unit: created)
        // macOS makes other sound quieter as soon as the unit exists, so this cannot wait for a route.
        limitDucking()
        return created
    }

    /// Voice processing converts both directions to the input device's rate, so asking for more gains nothing.
    private func setStreamFormats() throws(VoiceIOError) -> Double {
        let reported = streamFormat(kAudioUnitScope_Output, bus: Self.inputBus)?.mSampleRate ?? 0
        let sampleRate = reported > 0 ? reported : Self.fallbackSampleRate
        let bytes = UInt32(MemoryLayout<Int16>.size)
        let format = AudioStreamBasicDescription(
            mSampleRate: sampleRate, mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked, mBytesPerPacket: bytes,
            mFramesPerPacket: 1, mBytesPerFrame: bytes, mChannelsPerFrame: 1,
            mBitsPerChannel: bytes * 8, mReserved: 0
        )
        try set(
            kAudioUnitProperty_StreamFormat, scope: kAudioUnitScope_Output, bus: Self.inputBus, format,
            "Setting the microphone's format"
        )
        try set(
            kAudioUnitProperty_StreamFormat, scope: kAudioUnitScope_Input, bus: Self.outputBus, format,
            "Setting the speaker's format"
        )
        return sampleRate
    }

    private func setCallbacks() throws(VoiceIOError) {
        guard let callbacks else { return }
        let reference = Unmanaged.passUnretained(callbacks).toOpaque()
        try set(
            kAudioOutputUnitProperty_SetInputCallback, bus: Self.inputBus,
            AURenderCallbackStruct(inputProc: recordCallback, inputProcRefCon: reference), "Connecting the microphone"
        )
        try set(
            kAudioUnitProperty_SetRenderCallback, scope: kAudioUnitScope_Input, bus: Self.outputBus,
            AURenderCallbackStruct(inputProc: playCallback, inputProcRefCon: reference), "Connecting the speaker"
        )
    }

    /// Calls work without this, so a system that refuses it only keeps other sound quieter.
    private func limitDucking() {
        let status = setProperty(
            kAUVoiceIOProperty_OtherAudioDuckingConfiguration, scope: kAudioUnitScope_Global, bus: Self.outputBus,
            AUVoiceIOOtherAudioDuckingConfiguration(mEnableAdvancedDucking: false, mDuckingLevel: .min)
        )
        if status != noErr { log.info("Other sound stays quieter during calls (\(status))") }
    }

    private func initialize(_ unit: AudioUnit) throws(VoiceIOError) {
        var status = AudioUnitInitialize(unit)
        for _ in 1 ..< Self.initializationAttempts where status != noErr {
            log.debug("Starting the voice processing failed (\(status)), trying again")
            usleep(100_000)
            status = AudioUnitInitialize(unit)
        }
        try check(status, "Starting the voice processing")
    }

    private func format(sampleRate: Double, route: AudioRoute) -> VoiceIOFormat {
        var frames: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        if let unit = callbacks?.unit {
            AudioUnitGetProperty(
                unit, kAudioDevicePropertyBufferFrameSize, kAudioUnitScope_Global, Self.outputBus, &frames, &size
            )
        }
        let deviceRate = route.output.sampleRate > 0 ? route.output.sampleRate : sampleRate
        return VoiceIOFormat(
            sampleRate: sampleRate,
            bufferDuration: Double(frames > 0 ? frames : Self.fallbackBufferFrames) / deviceRate,
            inputLatency: latency(of: route.input, scope: kAudioObjectPropertyScopeInput),
            outputLatency: latency(of: route.output, scope: kAudioObjectPropertyScopeOutput)
        )
    }

    private func latency(of device: AudioDeviceInfo, scope: AudioObjectPropertyScope) -> Double {
        guard device.sampleRate > 0 else { return 0 }
        let frames = [kAudioDevicePropertyLatency, kAudioDevicePropertySafetyOffset]
            .compactMap { device.id.value($0, scope: scope) as UInt32? }
            .reduce(0, +)
        return Double(frames) / device.sampleRate
    }

    private func logFormats(_ route: AudioRoute) {
        let hardware = streamFormat(kAudioUnitScope_Input, bus: Self.inputBus)
        log.debug("""
        Audio set up with \(route.input.name) (\(route.input.sampleRate) Hz, \(hardware?.mChannelsPerFrame ?? 0) channels) and \(route.output.name) \
        (\(route.output.sampleRate) Hz) at \(sampleRate) Hz
        """)
    }

    private func streamFormat(_ scope: AudioUnitScope, bus: AudioUnitElement) -> AudioStreamBasicDescription? {
        guard let unit = callbacks?.unit else { return nil }
        var format = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        guard AudioUnitGetProperty(unit, kAudioUnitProperty_StreamFormat, scope, bus, &format, &size) == noErr else {
            return nil
        }
        return format
    }

    private func set(
        _ property: AudioUnitPropertyID, scope: AudioUnitScope = kAudioUnitScope_Global, bus: AudioUnitElement,
        _ value: some BitwiseCopyable, _ operation: String
    ) throws(VoiceIOError) {
        try check(setProperty(property, scope: scope, bus: bus, value), operation)
    }

    private func setProperty<Value: BitwiseCopyable>(
        _ property: AudioUnitPropertyID, scope: AudioUnitScope, bus: AudioUnitElement, _ value: Value
    ) -> OSStatus {
        guard let unit = callbacks?.unit else { return kAudioUnitErr_Uninitialized }
        return withUnsafePointer(to: value) {
            AudioUnitSetProperty(unit, property, scope, bus, $0, UInt32(MemoryLayout<Value>.size))
        }
    }

    private func check(_ status: OSStatus, _ operation: String) throws(VoiceIOError) {
        if status != noErr { throw VoiceIOError(operation: operation, status: status) }
    }
}

/// The client data of both render callbacks. Lives as long as the unit.
private final class Callbacks {
    let unit: AudioUnit
    /// Changes only while the unit is stopped.
    var io: RealtimeIO?
    let samples = UnsafeMutableBufferPointer<Int16>.allocate(capacity: RealtimeIO.maximumFrames)

    init(unit: AudioUnit) {
        self.unit = unit
    }

    deinit {
        samples.deallocate()
    }
}

private let recordCallback: AURenderCallback = { reference, flags, time, bus, frames, _ in
    let callbacks = Unmanaged<Callbacks>.fromOpaque(reference).takeUnretainedValue()
    guard let io = callbacks.io else { return kAudioUnitErr_Uninitialized }
    guard frames <= RealtimeIO.maximumFrames else { return kAudioUnitErr_TooManyFramesToProcess }
    var buffers = AudioBufferList(
        mNumberBuffers: 1,
        mBuffers: AudioBuffer(
            mNumberChannels: 1, mDataByteSize: frames * UInt32(MemoryLayout<Int16>.size),
            mData: UnsafeMutableRawPointer(callbacks.samples.baseAddress)
        )
    )
    let status = AudioUnitRender(callbacks.unit, flags, time, bus, frames, &buffers)
    guard status == noErr else {
        io.lastRenderError.store(status, ordering: .relaxed)
        return status
    }
    return io.record(flags, time, frames, &buffers)
}

private let playCallback: AURenderCallback = { reference, flags, time, _, frames, buffers in
    guard let buffers else { return kAudio_ParamError }
    guard let io = Unmanaged<Callbacks>.fromOpaque(reference).takeUnretainedValue().io else { return kAudioUnitErr_Uninitialized }
    return io.play(flags, time, frames, buffers)
}
