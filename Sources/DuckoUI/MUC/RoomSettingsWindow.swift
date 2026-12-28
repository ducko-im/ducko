import DuckoCore
import SwiftUI

/// A room's Settings window, one per room and account. Save sends the configuration and the picked role changes, and
/// closes the window once all went through. Cancel, or closing the window, sends nothing, except that a room this app
/// just created is unlocked with the server's defaults. The window can't be closed while Save or Destroy runs, so their
/// failures show in it. What fails once the room is destroyed shows in Contacts.
public struct RoomSettingsWindow: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(ContactListWindowState.self) private var contactList
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openWindow) private var openWindow
    private let ref: RoomSettingsRef
    @State private var state: RoomSettingsWindowState?
    /// Set when the state asks to close. Closing waits until the window is closable again, since it refuses to close
    /// while Save or Destroy runs.
    @State private var isCloseRequested = false

    public init(ref: RoomSettingsRef) {
        self.ref = ref
    }

    public var body: some View {
        content
            .navigationTitle("\(state?.roomName ?? "Room") Settings")
            .containerAccessibilityIdentifier(AccountIndicator.qualified(
                "room-settings-window-\(ref.roomJID)", accountID: ref.accountID, qualify: true, accountService: environment.accountService
            ))
            .task(id: ref) {
                guard state?.ref != ref else { return }
                let state = makeState()
                self.state = state
                await state.load()
            }
            .task(id: isCloseRequested) {
                guard isCloseRequested else { return }
                // SwiftUI hands the window its closable state again some time after the update that ends the write,
                // and drops a dismiss that comes earlier, so the dismiss repeats, for up to two seconds, until the
                // window closes and this task ends with it.
                for _ in 0 ..< 20 where !Task.isCancelled {
                    dismiss()
                    try? await Task.sleep(for: .milliseconds(100))
                }
            }
    }

    @ViewBuilder
    private var content: some View {
        if let state {
            RoomSettingsContent(state: state)
        } else {
            ProgressView()
                .frame(width: 480, height: 560)
        }
    }

    private func makeState() -> RoomSettingsWindowState {
        RoomSettingsWindowState(
            ref: ref,
            environment: environment,
            dismiss: { [$isCloseRequested] in $isCloseRequested.wrappedValue = true },
            reportLateFailure: { [contactList, environment, openWindow, ref] error in
                contactList.presentFailureInContacts(
                    error, subject: ref.roomJID, accountID: ref.accountID, environment: environment, openWindow: openWindow
                )
            }
        )
    }
}

/// The tabs, the error the last Save or Destroy left, and the bottom row.
private struct RoomSettingsContent: View {
    enum Tab: String, CaseIterable {
        case general = "General"
        case access = "Access"
        case members = "Members"
    }

    @Bindable var state: RoomSettingsWindowState
    @State private var selectedTab = Tab.general
    @State private var isMoreOptionsExpanded = false
    @State private var isDestroyConfirmPresented = false

    private var hasForm: Bool {
        !state.isLoading && state.configError == nil
    }

    var body: some View {
        VStack(spacing: 0) {
            Picker("Section", selection: $selectedTab) {
                ForEach(Tab.allCases, id: \.self) { tab in
                    Text(tab.rawValue).tag(tab)
                }
            }
            .labelsHidden()
            .roomSettingsTabsPickerStyle()
            .fixedSize()
            .padding(.top, 12)

            tabContent
                .frame(maxHeight: .infinity)

            if let actionError = state.actionError {
                Text(actionError)
                    .inlineErrorText()
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .groupedFormTextInset()
                    .accessibilityIdentifier("room-settings-error")
            }

            bottomRow
        }
        .disabled(state.isBusy)
        .frame(width: 480)
        .frame(minHeight: 560)
        .windowDismissBehavior(state.isWriting ? .disabled : .automatic)
        .onDisappear {
            state.windowClosed = true
            Task { await state.finishWithoutSaving() }
        }
        .onChange(of: state.isRoomNewlyCreated) { wasSet, isSet in
            Task { await state.newlyCreatedMarkChanged(from: wasSet, to: isSet) }
        }
    }

    @ViewBuilder
    private var tabContent: some View {
        if state.isLoading {
            ProgressView()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            Group {
                switch selectedTab {
                case .general:
                    configTab { RoomGeneralTab(form: $state.form) }
                case .access:
                    configTab { RoomAccessTab(state: state, isMoreOptionsExpanded: $isMoreOptionsExpanded) }
                case .members:
                    RoomMembersTab(state: state)
                }
            }
            // Only the settled states carry this, so automation can tell a loaded window from one still waiting on the
            // server.
            .containerAccessibilityIdentifier("room-settings-content")
        }
    }

    /// A tab showing the room's configuration, or why it could not be loaded.
    @ViewBuilder
    private func configTab(@ViewBuilder _ tab: () -> some View) -> some View {
        if let configError = state.configError {
            Text(configError)
                .inlineErrorText()
                .padding(30)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .accessibilityIdentifier("room-settings-error")
        } else {
            tab()
        }
    }

    private var bottomRow: some View {
        HStack {
            if hasForm {
                Button("Destroy Room…") {
                    isDestroyConfirmPresented = true
                }
                .destructivePushButtonStyle()
                .accessibilityIdentifier("room-settings-destroy")
            }

            Spacer()

            Button("Cancel") {
                Task { await state.finishWithoutSaving() }
            }
            .keyboardShortcut(.cancelAction)
            .accessibilityIdentifier("room-settings-cancel")

            if hasForm {
                Button {
                    Task { await state.save() }
                } label: {
                    Text("Save")
                        .opacity(state.completion == .saving ? 0 : 1)
                        .overlay {
                            if state.completion == .saving {
                                ProgressView()
                                    .controlSize(.small)
                            }
                        }
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(!state.canSave)
                // SwiftUI may drop this identifier on a button carrying `.defaultAction`, so automation falls back to
                // the title.
                .accessibilityIdentifier("room-settings-save")
            }
        }
        .taskButtonRowPadding()
        .confirmationDialog("Destroy Room?", isPresented: $isDestroyConfirmPresented) {
            Button("Destroy Room Only", role: .destructive) {
                Task { await state.destroy(includeHistory: false) }
            }
            Button("Destroy Room and Delete Chat History", role: .destructive) {
                Task { await state.destroy(includeHistory: true) }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This permanently destroys the room for everyone. The chat history on this Mac stays readable in History unless you delete it.")
        }
    }
}

private extension View {
    @ViewBuilder
    func roomSettingsTabsPickerStyle() -> some View {
        if #available(macOS 27, *) {
            pickerStyle(.tabs)
        } else {
            pickerStyle(.segmented)
        }
    }
}
