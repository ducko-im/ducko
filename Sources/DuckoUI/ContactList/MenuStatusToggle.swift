import DuckoCore
import SwiftUI

/// A menu item that sets a status and carries the menu's own mark, which VoiceOver reads.
struct MenuStatusToggle: View {
    /// A checkmark for the active status, or a dash (the macOS mixed state) for one only some accounts show.
    enum Mark {
        case none
        case checked
        case mixed
    }

    let status: PresenceService.PresenceStatus
    let label: String
    let mark: Mark
    /// Runs on every pick, also of a status that is checked already.
    let action: () -> Void

    var body: some View {
        Toggle(sources: sources, isOn: \.self) {
            MenuStatusRow(status: status, label: label)
        }
    }

    /// Differing values give the mixed state. A pick writes to every source, so only one of them runs the action.
    private var sources: [Binding<Bool>] {
        switch mark {
        case .none: [source(false)]
        case .checked: [source(true)]
        case .mixed: [.constant(true), source(false)]
        }
    }

    private func source(_ isOn: Bool) -> Binding<Bool> {
        Binding(get: { isOn }, set: { _ in action() })
    }
}
