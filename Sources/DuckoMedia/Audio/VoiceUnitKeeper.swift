import AudioToolbox
import DuckoCore
import Foundation
import Logging

private let log = Logger(label: "im.ducko.media.audio")

/// Owns the audio unit of one call and brings it to what the call wants. Everything that calls into CoreAudio happens
/// here, on a queue of its own, because CoreAudio can block for many seconds or for good. Nobody waits for this actor:
/// whoever wants something from it notes that in the `VoiceAudioDevice` and leaves.
///
/// No method suspends, so each one runs to its end before the next. After every call that can block, it asks whether the
/// call is over, so that a unit CoreAudio took too long with is stopped as soon as it comes back.
actor VoiceUnitKeeper {
    typealias MakeUnit = @Sendable () -> any VoiceIOUnit

    /// What a unit was meant for: the chosen devices, and the system's for when those refuse.
    private struct Target: Equatable {
        let chosen: AudioRoute?
        let standard: AudioRoute?
    }

    /// A unit that is set up for a route.
    private struct Setup {
        let unit: any VoiceIOUnit
        let target: Target
        let route: AudioRoute?
        let number: Int
        var isStarted = false

        /// Whether the unit still uses the right hardware. An empty `target` comes from a list that could not be read, which
        /// is no reason to give up a unit that runs.
        func fits(_ target: Target) -> Bool {
            guard let chosen = target.chosen else { return true }
            guard self.target.chosen?.usesSameDevices(as: chosen) == true, let route else { return false }
            return route.usesSameDevices(as: chosen) || target.standard?.usesSameDevices(as: route) == true
        }
    }

    private let directory: any AudioDeviceDirectory
    private let makeUnit: MakeUnit
    private let queue = DispatchSerialQueue(label: "im.ducko.media.audio-unit", qos: .userInitiated, autoreleaseFrequency: .workItem)

    nonisolated var unownedExecutor: UnownedSerialExecutor {
        queue.asUnownedSerialExecutor()
    }

    private var preparedUnit: (any VoiceIOUnit)?
    private var setup: Setup?
    private var setupCount = 0
    /// What no unit could be set up for. Trying again without a change could go on forever, since every try changes the
    /// system's list of devices for a moment.
    private var failedTarget: Target?
    // periphery:ignore - Held to keep the observation alive
    private var observation: (any AudioDeviceObservation)?

    init(directory: any AudioDeviceDirectory, makeUnit: @escaping MakeUnit) {
        self.directory = directory
        self.makeUnit = makeUnit
    }

    /// Reads the devices and makes a unit ahead of its use, which leaves the microphone closed.
    func prepare(for device: VoiceAudioDevice) {
        guard setup == nil, preparedUnit == nil, !device.hasEnded else { return }
        let devices = directory.devices()
        let route = directory.route(for: device.selection, among: devices)
        observe(route, for: device)
        device.tell(devices, inUse: route)
        guard !device.hasEnded else { return release() }
        let unit = makeUnit()
        do {
            try unit.prepare()
        } catch {
            log.warning("Preparing the audio failed: \(error)")
            return
        }
        guard !device.hasEnded else { return release() }
        preparedUnit = unit
    }

    /// Brings the unit to what the call wants at this moment.
    func follow(_ device: VoiceAudioDevice) {
        let wish = device.takeWish()
        guard !wish.hasEnded else { return release() }
        let devices = directory.devices()
        let target = Target(
            chosen: directory.route(for: wish.selection, among: devices), standard: directory.route(for: AudioDeviceSelection(), among: devices)
        )
        guard wish.isActive else {
            // Until the unit is gone, the microphone counts as in use and other apps' sound stays quieter.
            setup?.unit.stop()
            setup = nil
            failedTarget = nil
            device.tell(devices, inUse: target.chosen)
            return
        }
        if let setup, !wish.needsRestart, setup.fits(target) {
            device.tell(devices, inUse: setup.route)
            if setup.isStarted { device.audioStarted() }
        } else if failedTarget == target {
            device.tell(devices, inUse: nil)
        } else {
            setUp(for: target, among: devices, for: device)
        }
    }

    /// Starts the unit once the engine knows its format, unless another setup took its place meanwhile.
    private func start(_ number: Int, for device: VoiceAudioDevice) {
        guard let setup, setup.number == number, !setup.isStarted, let io = device.activeIO else { return }
        do {
            try setup.unit.start(io)
        } catch {
            setup.unit.stop()
            self.setup = nil
            failedTarget = setup.target
            return device.audioFailed(error)
        }
        guard !device.hasEnded else { return release() }
        self.setup?.isStarted = true
        device.audioStarted()
    }

    /// Stops and frees everything. The unit goes away here too, since that calls into CoreAudio.
    func release() {
        setup?.unit.stop()
        setup = nil
        preparedUnit = nil
        observation = nil
    }

    // MARK: - Setting Up

    /// Sets a unit up for the chosen devices. One that refuses is replaced, and then the system's devices are tried.
    private func setUp(for target: Target, among devices: [AudioDeviceInfo], for device: VoiceAudioDevice) {
        var unit = setup?.unit ?? preparedUnit
        preparedUnit = nil
        setup = nil
        failedTarget = nil
        unit?.stop()
        device.audioStopped()
        if let unit, configure(unit, for: target.chosen, of: target, among: devices, device: device) == nil { return }
        // Gone before its successor claims the same devices.
        unit = nil

        var failure: VoiceIOError?
        for route in target.standard == target.chosen ? [target.chosen] : [target.chosen, target.standard] {
            guard !device.hasEnded else { return release() }
            failure = configure(makeUnit(), for: route, of: target, among: devices, device: device)
            if failure == nil { return }
        }
        failedTarget = target
        observe(nil, for: device)
        device.tell(devices, inUse: nil)
        if let failure { device.audioFailed(failure) }
    }

    private func configure(
        _ unit: any VoiceIOUnit, for route: AudioRoute?, of target: Target, among devices: [AudioDeviceInfo], device: VoiceAudioDevice
    ) -> VoiceIOError? {
        let format: VoiceIOFormat
        do {
            format = try unit.configure(for: route)
        } catch {
            log.debug("Setting up the audio failed: \(error)")
            return error
        }
        setupCount += 1
        let number = setupCount
        setup = Setup(unit: unit, target: target, route: route, number: number)
        guard !device.hasEnded else {
            release()
            return nil
        }
        observe(route, for: device)
        device.tell(devices, inUse: route)
        device.tellEngine(format) { [weak self, weak device] in
            Task {
                guard let device else { return }
                await self?.start(number, for: device)
            }
        }
        return nil
    }

    private func observe(_ route: AudioRoute?, for device: VoiceAudioDevice) {
        observation = directory.observeChanges(of: route) { [weak device] in device?.followSoon() }
    }
}
