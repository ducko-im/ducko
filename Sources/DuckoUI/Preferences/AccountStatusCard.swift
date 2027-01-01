import DuckoCore
import SwiftUI

/// The Accounts detail's Connection, Blocked contacts and Server contact rows, and the sheets they open.
struct AccountStatusCard: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(\.openXMPPLink) private var openXMPPLink
    let account: Account
    @State private var serverContact: AccountDetailDisplay.ServerContactLookup?
    @State private var isShowingConnectionInfo = false
    @State private var isShowingBlockedContacts = false
    @State private var isShowingServerInfo = false

    private var connectionState: AccountService.ConnectionState? {
        environment.accountService.connectionStates[account.id]
    }

    /// The connection's TLS details, read only while it is connected.
    private var tlsInfo: TLSInfo? {
        AccountDetailDisplay.isConnected(connectionState) ? environment.accountService.tlsInfo(for: account.id) : nil
    }

    var body: some View {
        let isConnected = AccountDetailDisplay.isConnected(connectionState)
        Section {
            connectionRow
            blockedContactsRow
            if isConnected {
                serverContactRow
            }
        }
        .task(id: isConnected) {
            serverContact = nil
            guard isConnected else { return }
            do {
                let info = try await environment.accountService.fetchServerInfo(accountID: account.id)
                serverContact = .loaded(info)
            } catch {
                guard !Task.isCancelled else { return }
                serverContact = .failed
            }
        }
        .sheet(isPresented: $isShowingConnectionInfo) {
            if let tlsInfo {
                ConnectionInfoView(tlsInfo: tlsInfo)
            }
        }
        .onChange(of: tlsInfo == nil) { _, unavailable in
            if unavailable { isShowingConnectionInfo = false }
        }
        .sheet(isPresented: $isShowingBlockedContacts) {
            BlockedContactsSheet(accountID: account.id)
        }
        .sheet(isPresented: $isShowingServerInfo) {
            ServerInfoView(accountID: account.id)
        }
    }

    private var connectionRow: some View {
        let connection = AccountDetailDisplay.connection(connectionState, tlsInfo: tlsInfo)
        return LabeledContent("Connection") {
            HStack {
                if connection.showsEncryptionDetails {
                    Image(systemName: "lock.fill")
                        .accessibilityHidden(true)
                }
                Text(connection.text)
                    .singleLine()
                if connection.showsEncryptionDetails {
                    Button("Details…") {
                        isShowingConnectionInfo = true
                    }
                    .accessibilityIdentifier("account-connection-details-button")
                }
            }
        }
    }

    private var blockedContactsRow: some View {
        let blocked = AccountDetailDisplay.blockedContacts(
            connectionState, count: environment.rosterService.blockList(for: account.id).count
        )
        return LabeledContent("Blocked contacts") {
            HStack {
                Text(blocked.text)
                Button("Manage…") {
                    isShowingBlockedContacts = true
                }
                .disabled(!blocked.isManageEnabled)
                .accessibilityIdentifier("account-blocked-manage-button")
            }
        }
    }

    private var serverContactRow: some View {
        LabeledContent("Server contact") {
            if let serverContact {
                let contact = AccountDetailDisplay.serverContact(serverContact)
                HStack {
                    if let url = contact.url {
                        Link(destination: url) {
                            Text(contact.text)
                                .singleLine()
                        }
                        .pointerStyle(.link)
                        .environment(\.openURL, MessageLinks.openAction(openXMPPLink.from(account.id)))
                    } else {
                        Text(contact.text)
                            .singleLine()
                    }
                    if contact.showsDetails {
                        Button("Details…") {
                            isShowingServerInfo = true
                        }
                        .accessibilityIdentifier("account-server-details-button")
                    }
                }
            } else {
                ProgressView()
                    .controlSize(.small)
            }
        }
    }
}
