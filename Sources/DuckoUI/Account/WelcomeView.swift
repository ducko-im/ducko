import DuckoCore
import SwiftUI

public struct WelcomeView: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismissWindow) private var dismissWindow
    @State private var importInProgress = false
    /// Decided before each opening, so the Import tab neither appears nor goes away while Welcome is open.
    @State private var hasImportableData = AdiumAccountDiscovery.hasImportableData()
    @State private var opening = UUID()

    public init() {}

    public var body: some View {
        AccountSetupView(importInProgress: $importInProgress, hasImportableData: hasImportableData, onImportFinish: finishImport)
            .id(opening)
            .onChange(of: hasConnectedAccount) { _, isConnected in
                if isConnected, !importInProgress {
                    transitionToContacts()
                }
            }
            // A closed window keeps its state. Resetting it here means the next opening, once the last account is gone,
            // starts with an empty form and no typed password, and looks for Adium data again.
            .onDisappear {
                importInProgress = false
                hasImportableData = AdiumAccountDiscovery.hasImportableData()
                opening = UUID()
            }
    }

    private var hasConnectedAccount: Bool {
        environment.accountService.hasAnyConnectedAccount
    }

    private func finishImport() {
        if !environment.accountService.accounts.isEmpty {
            transitionToContacts()
        }
    }

    private func transitionToContacts() {
        openWindow(id: "contacts")
        dismissWindow(id: "welcome")
    }
}
