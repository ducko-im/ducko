import DuckoCore
import SwiftUI

/// The Import from Adium window: the import Welcome shows, with Choose Folder…. It can't be closed while an import
/// runs, so an import always reports in its own window and a reopened window can't start a second one.
public struct ImportFromAdiumWindow: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(\.dismissWindow) private var dismissWindow
    @State private var cache: AdiumImportCache?
    @State private var isImporting = false
    @State private var opening = UUID()

    public init() {}

    /// Read by each discovery, which keeps its own copy, so an account this window adds doesn't flip to added while it
    /// connects.
    private var existingAccountJIDs: Set<String> {
        Set(environment.accountService.accounts.map(\.jid.description))
    }

    public var body: some View {
        AdiumOnboardingImportView(
            // Only Welcome waits for a running import before it moves on to Contacts.
            importInProgress: .constant(false),
            isImporting: $isImporting,
            cache: $cache,
            existingAccountJIDs: existingAccountJIDs,
            showsChooseFolder: true,
            onFinish: { dismissWindow(id: "import-adium") }
        )
        .id(opening)
        .frame(width: 400)
        .frame(minHeight: 360, idealHeight: 480)
        .containerAccessibilityIdentifier("import-adium-window")
        .windowDismissBehavior(isImporting ? .disabled : .enabled)
        // A closed window keeps its state, so each opening discovers the folder again.
        .onDisappear {
            cache = nil
            opening = UUID()
        }
    }
}
