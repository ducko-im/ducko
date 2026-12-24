import DuckoCore
import SwiftUI

struct BlockedContactsSheet: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(\.dismiss) private var dismiss
    let accountID: UUID

    @State private var isLoading = true
    @State private var loadError: String?
    @State private var newAddress = ""
    @State private var changeError: String?

    private var entries: [BlockListEntry] {
        environment.rosterService.blockList(for: accountID)
    }

    private var isConnected: Bool {
        environment.accountService.isConnected(accountID)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Blocked Contacts")
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)
                Text("Blocked people can't message you or see your status.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .groupedFormTextInset()
            .padding(.top, 20)

            Form {
                Section {
                    if isLoading {
                        ProgressView()
                            .controlSize(.small)
                            .frame(maxWidth: .infinity)
                    } else {
                        settledRows
                            // Only the settled states carry this, so automation can tell a loaded sheet from one
                            // still waiting on the server.
                            .containerAccessibilityIdentifier("blocked-contacts-content")
                    }
                }

                Section {
                    LabeledContent("Address") {
                        HStack {
                            TextField("Address", text: $newAddress, prompt: Text(verbatim: "name@example.com"))
                                .labelsHidden()
                                // The sheet has no default button, so Return in the field never reaches Done.
                                .onSubmit(block)
                                .accessibilityIdentifier("block-address-field")

                            Button("Block", action: block)
                                .buttonStyle(.link)
                                .disabled(trimmedAddress.isEmpty)
                                .accessibilityIdentifier("block-address-button")
                        }
                    }
                }
            }
            .formStyle(.grouped)

            if let changeError {
                Text(changeError)
                    .inlineErrorText()
                    .groupedFormTextInset()
                    .accessibilityIdentifier("blocked-contacts-error")
            }

            HStack {
                Spacer()
                Button("Done") {
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.cancelAction)
            }
            .taskButtonRowPadding()
        }
        .frame(width: 400, height: 300)
        .task(id: isConnected) {
            loadError = nil
            guard isConnected else {
                isLoading = false
                return
            }
            changeError = nil
            await loadBlockList()
        }
        .containerAccessibilityIdentifier("blocked-contacts-view")
    }

    private var trimmedAddress: String {
        newAddress.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The rows of the list card once loading has finished.
    @ViewBuilder
    private var settledRows: some View {
        if let loadError {
            Text(loadError)
                .inlineErrorText()
        } else if entries.isEmpty, !isConnected {
            Text("You're offline. Blocked contacts can't be shown until you're connected.")
                .foregroundStyle(.secondary)
        } else if entries.isEmpty {
            Text("No blocked contacts.")
                .foregroundStyle(.secondary)
        } else {
            ForEach(entries) { entry in
                LabeledContent {
                    Button("Unblock") {
                        unblock(entry)
                    }
                    // Without a bezel the title ends on the row's inner edge, as the address starts on it. The Block
                    // button uses the link style for the same reason.
                    .buttonStyle(.link)
                    .accessibilityIdentifier("unblock-button-\(entry.jidString)")
                } label: {
                    Text(entry.jidString)
                        .singleLine()
                        .accessibilityIdentifier("blocked-contact-\(entry.jidString)")
                }
            }
        }
    }

    private func loadBlockList() async {
        isLoading = true
        do {
            try await environment.rosterService.loadBlockList(accountID: accountID)
        } catch {
            // The connection ended meanwhile, which the sheet says by itself.
            guard !Task.isCancelled else { return }
            loadError = error.localizedDescription
        }
        isLoading = false
    }

    private func block() {
        let address = trimmedAddress
        guard !address.isEmpty else { return }
        changeError = nil
        Task {
            do {
                try await environment.rosterService.blockContact(jidString: address, accountID: accountID)
                newAddress = ""
            } catch {
                changeError = error.localizedDescription
            }
        }
    }

    private func unblock(_ entry: BlockListEntry) {
        changeError = nil
        Task {
            do {
                try await environment.rosterService.unblockContact(jidString: entry.jidString, accountID: accountID)
            } catch {
                changeError = error.localizedDescription
            }
        }
    }
}
