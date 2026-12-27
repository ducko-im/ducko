import DuckoCore
import SwiftUI

/// What stands in the way of a call the user places, and what they can do about it.
enum CallQuestion: Equatable {
    /// Calling would show the user's address to someone outside the contact list, or answering their waiting call would.
    case directConnection(answering: UUID?)
    case microphone
}

/// The words for a call that would show the user's address, wherever the question is asked.
enum DirectConnectionQuestion {
    static func title(address: String) -> String {
        "Show \(address) your IP address?"
    }

    static let message = "They aren’t in your contacts, and your server offers no relay that would hide your address. The call can only connect directly."
}

enum MicrophoneNotAllowed {
    static let title = "Ducko can’t use the microphone"
    static let message = "Allow it in System Settings, under Privacy & Security."
    static let settingsLabel = "Open System Settings"
    static let settingsURL = URL(string: "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_Microphone")
}

extension View {
    /// Shows what stands in the way of a call placed in one of the chat window's tabs, whichever tab is selected by then.
    func callQuestionAlert(for state: ChatWindowState?) -> some View {
        modifier(CallQuestionAlert(windowState: state))
    }
}

private struct CallQuestionAlert: ViewModifier {
    @Environment(\.openURL) private var openURL
    let windowState: ChatWindowState?

    private var title: String {
        switch windowState?.callQuestion {
        case .directConnection: DirectConnectionQuestion.title(address: windowState?.jidString ?? "")
        case .microphone: MicrophoneNotAllowed.title
        case nil: ""
        }
    }

    func body(content: Content) -> some View {
        content
            .alert(
                title,
                isPresented: Binding(
                    get: { windowState?.callQuestion != nil },
                    set: { if !$0 { windowState?.callQuestion = nil } }
                ),
                presenting: windowState?.callQuestion
            ) { question in
                switch question {
                case let .directConnection(callID):
                    Button("Cancel", role: .cancel) {}
                    Button("Call Anyway") {
                        guard let windowState else { return }
                        Task { await windowState.placeCall(answering: callID, allowsDirectConnection: true) }
                    }
                    .accessibilityIdentifier("call-direct-connection-confirm")
                case .microphone:
                    Button("OK", role: .cancel) {}
                    Button(MicrophoneNotAllowed.settingsLabel) {
                        if let url = MicrophoneNotAllowed.settingsURL { openURL(url) }
                    }
                    .accessibilityIdentifier("call-microphone-settings")
                }
            } message: { question in
                switch question {
                case .directConnection: Text(DirectConnectionQuestion.message)
                case .microphone: Text(MicrophoneNotAllowed.message)
                }
            }
    }
}
