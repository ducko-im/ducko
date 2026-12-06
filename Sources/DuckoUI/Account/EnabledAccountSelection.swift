import DuckoCore
import SwiftUI

/// Keeps a sheet's account selection on an enabled account: the first one until the user picks another, and the first
/// one again when the picked account is disabled or removed while the sheet is open. `AccountPicker` shows nothing
/// with a single account, so the sheet applies this rather than the picker. A selection `isFixed` to one account is
/// left as it is, enabled or not.
private struct EnabledAccountSelection: ViewModifier {
    @Environment(AppEnvironment.self) private var environment
    @Binding var selection: UUID?
    let isFixed: Bool

    func body(content: Content) -> some View {
        let enabledIDs = environment.accountService.enabledAccounts.map(\.id)
        content
            .onChange(of: enabledIDs, initial: true) { _, newIDs in reconcile(with: newIDs) }
    }

    private func reconcile(with enabledIDs: [UUID]) {
        guard !isFixed else { return }
        if let selection, enabledIDs.contains(selection) { return }
        selection = enabledIDs.first
    }
}

extension View {
    func enabledAccountSelection(_ selection: Binding<UUID?>, isFixed: Bool = false) -> some View {
        modifier(EnabledAccountSelection(selection: selection, isFixed: isFixed))
    }
}
