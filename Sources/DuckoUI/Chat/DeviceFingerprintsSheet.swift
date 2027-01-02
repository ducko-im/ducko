import DuckoCore
import Logging
import SwiftUI

private let log = Logger(label: "im.ducko.ui.devicefingerprints")

/// The fingerprints of this Mac, of the chat's contact's devices and of the account's other devices, with a pop-up per
/// device for its trust. One trust change or reset runs at a time, and the sheet stays open until it and the reload
/// after it are done.
struct DeviceFingerprintsSheet: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(\.dismiss) private var dismiss
    let peerJID: String
    /// The name the chat's header shows: the contact's, or the room's.
    let peerName: String
    let isRoom: Bool
    let accountID: UUID
    /// The chat, which can hold a message until the sheet is closed.
    let windowState: ChatWindowState?

    @State private var devices: [OMEMODeviceInfo] = []
    /// Whether `devices` was read from the server, rather than taken from what is stored because it couldn't be.
    @State private var isListed = false
    @State private var ownDevice: OMEMODeviceInfo?
    @State private var otherOwnDevices: [OMEMODeviceInfo] = []
    @State private var isLoading = true
    @State private var isBusy = false
    @State private var isResettingAll = false
    @State private var isConfirmingResetAll = false
    @State private var deviceStatus: DeviceStatus?
    @State private var resetAllProblems: [String] = []

    /// What the last reset did, or why the last reset or trust change failed, shown under the device's row until the
    /// next action. A device that is no longer listed has no row, so its status shows above the buttons instead.
    private struct DeviceStatus {
        let deviceInfoID: String
        let deviceID: UInt32
        let text: String
        let isProblem: Bool
        /// Whether `text` names the device, as a report's summary does. An error's text does not.
        let namesDevice: Bool

        /// The failure of an action on `device`, in the words of its error.
        static func failure(of device: OMEMODeviceInfo, _ error: any Error) -> DeviceStatus {
            DeviceStatus(deviceInfoID: device.id, deviceID: device.deviceID, text: error.localizedDescription, isProblem: true, namesDevice: false)
        }

        /// The status away from the device's row, which has to say which device it is about.
        var standaloneText: String {
            namesDevice ? text : "Device \(String(deviceID)): \(text)"
        }
    }

    private var ownJID: String? {
        environment.accountService.accounts.first { $0.id == accountID }?.jid.description
    }

    private var trustsOnFirstUse: Bool {
        environment.omemoService.trustOnFirstUse()
    }

    private var layout: DeviceFingerprintsLayout {
        DeviceFingerprintsLayout(isRoom: isRoom, peerJID: peerJID, ownJID: ownJID)
    }

    private var controls: DeviceFingerprintsLayout.Controls {
        let isConnected = if case .connected = environment.accountService.connectionStates[accountID] { true } else { false }
        return DeviceFingerprintsLayout.controls(
            isBusy: isBusy, isConnected: isConnected, hasResettableDevice: !(devices + otherOwnDevices).isEmpty
        )
    }

    /// The last action's status when its device has no row to show it under.
    private var unlistedDeviceStatus: DeviceStatus? {
        guard let deviceStatus, !(otherOwnDevices + devices).contains(where: { $0.id == deviceStatus.deviceInfoID }) else { return nil }
        return deviceStatus
    }

    /// The device to show when the sheet opens with more devices than fit.
    private var firstUndecidedDevice: OMEMODeviceInfo? {
        guard !trustsOnFirstUse else { return nil }
        return (devices + otherOwnDevices).first { $0.trustLevel == .undecided }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            content
            bottomRow
        }
        .frame(width: 520)
        .frame(minHeight: 360, idealHeight: 560)
        .interactiveDismissDisabled(isBusy)
        .containerAccessibilityIdentifier("device-fingerprints-sheet")
        .task { await loadDevices() }
        .confirmationDialog(resetAllTitle, isPresented: $isConfirmingResetAll, titleVisibility: .visible) {
            Button("Reset Sessions", role: .destructive) {
                Task { await resetAll() }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(resetAllMessage)
        }
    }

    // MARK: - Subviews

    /// Lines up with the section headings and row text, which the grouped form insets by 20 points and its rows by 10
    /// more.
    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(isRoom ? "Encryption in \(peerName)" : "Encryption with \(peerName)")
                .font(.headline)
            if layout.showsContactDevices {
                Text("Compare these fingerprints with \(peerName), in person or on a call, then mark the devices that match as verified.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, 30)
        .padding(.top, 20)
    }

    @ViewBuilder
    private var content: some View {
        if isLoading {
            ProgressView()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollViewReader { proxy in
                Form {
                    ForEach(layout.sections(hasThisMac: ownDevice != nil, hasOtherOwnDevices: !otherOwnDevices.isEmpty), id: \.self) { section in
                        switch section {
                        case .thisMac:
                            thisMacSection
                        case .contactDevices:
                            contactDevicesSection
                        case .otherOwnDevices:
                            Section("Your Other Devices") {
                                deviceRows(otherOwnDevices)
                            }
                        }
                    }
                }
                .formStyle(.grouped)
                .onAppear {
                    guard let firstUndecidedDevice else { return }
                    proxy.scrollTo(firstUndecidedDevice.id, anchor: .center)
                }
            }
        }
    }

    @ViewBuilder
    private var thisMacSection: some View {
        if let ownDevice {
            Section("This Mac") {
                deviceDetails(ownDevice)
                    .containerAccessibilityIdentifier("device-row-\(ownDevice.deviceID)")
            }
        }
    }

    private var contactDevicesSection: some View {
        Section("\(peerName)'s Devices") {
            if devices.isEmpty {
                Text(DeviceFingerprintsLayout.emptyContactDevicesText(peerName: peerName, isListed: isListed))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                deviceRows(devices)
            }
        }
    }

    private func deviceRows(_ devices: [OMEMODeviceInfo]) -> some View {
        ForEach(devices) { device in
            HStack(alignment: .firstTextBaseline) {
                deviceDetails(device)
                Spacer()
                trustPopUp(device)
            }
            .containerAccessibilityIdentifier("device-row-\(device.deviceID)")
        }
    }

    private func deviceDetails(_ device: OMEMODeviceInfo) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Device \(String(device.deviceID))")
            if !device.fingerprint.isEmpty {
                Text(DeviceFingerprintsLayout.fingerprintLines(device.fingerprint))
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
            if let deviceStatus, deviceStatus.deviceInfoID == device.id {
                deviceStatusCaption(deviceStatus, text: deviceStatus.text)
            }
        }
    }

    private func trustPopUp(_ device: OMEMODeviceInfo) -> some View {
        Picker("Trust for Device \(String(device.deviceID))", selection: trustSelection(of: device)) {
            ForEach(DeviceTrustChoice.choices(for: device.trustLevel, trustOnFirstUse: trustsOnFirstUse), id: \.self) { choice in
                trustLabel(choice)
                    .tag(choice)
                    .selectionDisabled(choice.isDisabled(forFingerprint: device.fingerprint))
            }
            Divider()
            Text(DeviceTrustChoice.resetSession.title).tag(DeviceTrustChoice.resetSession)
        }
        .pickerStyle(.menu)
        .labelsHidden()
        .fixedSize()
        .disabled(controls.isTrustPopUpDisabled)
        .accessibilityIdentifier("trust-popup-\(device.deviceID)")
    }

    @ViewBuilder
    private func trustLabel(_ choice: DeviceTrustChoice) -> some View {
        if let systemImage = choice.systemImage {
            Label(choice.title, systemImage: systemImage)
        } else {
            Text(choice.title)
        }
    }

    /// Shows the device's trust. Choosing another state changes it, and choosing Reset Session resets the device while
    /// the pop-up keeps showing its trust.
    private func trustSelection(of device: OMEMODeviceInfo) -> Binding<DeviceTrustChoice> {
        let current = DeviceTrustChoice(device.trustLevel, trustOnFirstUse: trustsOnFirstUse)
        return Binding {
            current
        } set: { choice in
            guard choice != current else { return }
            Task { await choose(choice, for: device) }
        }
    }

    private func deviceStatusCaption(_ status: DeviceStatus, text: String) -> some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(status.isProblem ? Color.orange : Color.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier("device-status-\(status.deviceID)")
    }

    private var bottomRow: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let unlistedDeviceStatus {
                deviceStatusCaption(unlistedDeviceStatus, text: unlistedDeviceStatus.standaloneText)
            }
            if !resetAllProblems.isEmpty {
                Text(resetAllProblems.joined(separator: "\n"))
                    .inlineErrorText()
                    .accessibilityIdentifier("reset-all-sessions-error")
            }

            HStack {
                if layout.offersResetAll {
                    ProgressButton(
                        title: "Reset All Sessions…",
                        identifier: "reset-all-sessions-button",
                        isDisabled: controls.isResetAllDisabled,
                        isInProgress: isResettingAll
                    ) {
                        isConfirmingResetAll = true
                    }
                }

                Spacer()

                Button(windowState?.sendsOnFingerprintSheetClose == true ? "Send Message" : "Done") { dismiss() }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(controls.isDoneDisabled)
                    .accessibilityIdentifier("device-fingerprints-done-button")
            }
        }
        .taskButtonRowPadding()
    }

    private var resetAllTitle: String {
        layout.isSelfChat ? "Reset all encryption sessions with your other devices?" : "Reset all encryption sessions with \(peerName)?"
    }

    private var resetAllMessage: String {
        layout.isSelfChat
            ? "This resets the sessions with your other devices. Messages already on the way to them may not decrypt."
            : "This resets the sessions with \(peerName)'s devices and your other devices. Messages already on the way to them may not decrypt."
    }

    // MARK: - Actions

    private func loadDevices() async {
        let omemoService = environment.omemoService
        let ownDevice = await omemoService.ownDeviceInfo(accountID: accountID)
        self.ownDevice = ownDevice
        if let ownDevice {
            otherOwnDevices = await omemoService.deviceInfoListing(for: ownDevice.peerJID, accountID: accountID, lookingUpKeys: true).devices
                .filter { $0.deviceID != ownDevice.deviceID }
        } else {
            otherOwnDevices = []
        }
        if layout.showsContactDevices {
            (devices, isListed) = await omemoService.deviceInfoListing(for: peerJID, accountID: accountID, lookingUpKeys: true)
        } else {
            devices = []
        }
        isLoading = false
    }

    /// Runs `operation`, then reloads the devices, with every control disabled and the sheet held open until both are
    /// done, so no two operations overlap and no older reload replaces a newer one.
    private func perform(_ operation: () async -> Void) async {
        guard !isBusy else { return }
        isBusy = true
        defer { isBusy = false }
        deviceStatus = nil
        resetAllProblems = []
        await operation()
        await loadDevices()
    }

    private func choose(_ choice: DeviceTrustChoice, for device: OMEMODeviceInfo) async {
        let omemoService = environment.omemoService
        switch choice {
        case .verified:
            await changeTrust(of: device) {
                try await omemoService.verifyDevice(
                    accountID: accountID, peerJID: device.peerJID, deviceID: device.deviceID, fingerprint: device.fingerprint
                )
            }
        case .trusted:
            await changeTrust(of: device) {
                try await omemoService.trustDevice(
                    accountID: accountID, peerJID: device.peerJID, deviceID: device.deviceID, fingerprint: device.fingerprint
                )
            }
        case .notTrusted:
            await changeTrust(of: device) {
                try await omemoService.untrustDevice(accountID: accountID, peerJID: device.peerJID, deviceID: device.deviceID)
            }
        case .resetSession:
            await resetSession(device)
        case .undecided:
            // The pop-up does not offer it.
            break
        }
    }

    /// The row says why a trust change failed, such as a fingerprint that no longer matches the device's key.
    private func changeTrust(of device: OMEMODeviceInfo, _ change: () async throws -> Void) async {
        await perform {
            do {
                try await change()
            } catch {
                deviceStatus = .failure(of: device, error)
                log.warning("A device's trust could not be changed")
                log.debug("Changing the trust of device \(device.deviceID) failed with: \(error)")
            }
        }
    }

    /// The row shows what the reset did, since only the chat with a contact notes it and the account's other devices
    /// have no chat.
    private func resetSession(_ device: OMEMODeviceInfo) async {
        await perform {
            do {
                // A reset of one device reports that device alone.
                let report = try await environment.omemoService.resetSessions(peerJID: device.peerJID, deviceID: device.deviceID, accountID: accountID)
                if let reset = report.devices.first {
                    deviceStatus = DeviceStatus(
                        deviceInfoID: device.id, deviceID: device.deviceID, text: reset.summary, isProblem: reset.needsAttention, namesDevice: true
                    )
                }
            } catch {
                deviceStatus = .failure(of: device, error)
                log.warning("An encryption session could not be reset")
                log.debug("Resetting the session with device \(device.deviceID) failed with: \(error)")
            }
        }
    }

    private func resetAll() async {
        guard let ownJID else { return }
        let omemoService = environment.omemoService
        await perform {
            isResettingAll = true
            defer { isResettingAll = false }
            let result = await Self.resetAllSessions(peerJID: peerJID, ownJID: ownJID, accountID: accountID) { jid, accountID in
                try await omemoService.resetSessions(peerJID: jid, deviceID: nil, accountID: accountID)
            }
            resetAllProblems = result.problems(peerName: peerName)
        }
    }
}
