import DuckoCore
import SwiftUI

/// The panel's content for an incoming call.
public struct IncomingCallView: View {
    private static let width: CGFloat = 356

    @Environment(\.openURL) private var openURL
    let content: IncomingCallContent
    let model: IncomingCallModel

    public init(content: IncomingCallContent, model: IncomingCallModel) {
        self.content = content
        self.model = model
    }

    public var body: some View {
        Group {
            switch content.kind {
            case let .ringing(title, problem, canAccept):
                ringing(title: title, problem: problem, canAccept: canAccept)
            case .directConnection:
                message(title: DirectConnectionQuestion.title(address: content.caller.address), text: DirectConnectionQuestion.message) {
                    Button("Cancel") { model.dismissObstacle() }
                        .buttonStyle(IncomingCallButtonStyle(fill: nil))
                        .accessibilityIdentifier("incoming-call-direct-connection-cancel")
                    Button("Accept Anyway") { Task { await model.accept(content.callID, allowsDirectConnection: true) } }
                        .buttonStyle(IncomingCallButtonStyle(fill: Palette.callFill))
                        .accessibilityIdentifier("incoming-call-direct-connection-confirm")
                }
            case .microphoneNotAllowed:
                message(title: MicrophoneNotAllowed.title, text: MicrophoneNotAllowed.message) {
                    Button("OK") { model.dismissObstacle() }
                        .buttonStyle(IncomingCallButtonStyle(fill: nil))
                        .accessibilityIdentifier("incoming-call-microphone-dismiss")
                    Button(MicrophoneNotAllowed.settingsLabel) {
                        if let url = MicrophoneNotAllowed.settingsURL { openURL(url) }
                        model.dismissObstacle()
                    }
                    .buttonStyle(IncomingCallButtonStyle(fill: Palette.accent))
                    .accessibilityIdentifier("incoming-call-microphone-settings")
                }
            }
        }
        .padding(12)
        .frame(width: Self.width)
        .background(Color(nsColor: .windowBackgroundColor), in: .rect(cornerRadius: 16))
        .overlay {
            RoundedRectangle(cornerRadius: 16).strokeBorder(.separator)
        }
        .containerAccessibilityIdentifier("incoming-call")
    }

    private var avatar: some View {
        AvatarView(imageData: content.caller.avatarData, name: content.caller.name, address: content.caller.address, size: 42)
            .accessibilityHidden(true)
    }

    private func ringing(title: String, problem: String?, canAccept: Bool) -> some View {
        let problem = problem ?? (canAccept ? nil : IncomingCallContent.reconnecting)
        return HStack(spacing: 10) {
            avatar

            VStack(alignment: .leading, spacing: 1) {
                Text(content.caller.name)
                    .font(.headline)
                    .singleLine()
                Text(problem ?? title)
                    .font(.subheadline)
                    .foregroundStyle(problem == nil ? AnyShapeStyle(.secondary) : AnyShapeStyle(Palette.callWarningText(isOutgoing: false)))
                    .lineLimit(problem == nil ? 1 : 4)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("incoming-call-detail")
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Button("Decline") { model.decline(content.callID) }
                .buttonStyle(IncomingCallButtonStyle(fill: Palette.hangUpFill))
                .accessibilityIdentifier("incoming-call-decline")
            Button {
                Task { await model.accept(content.callID) }
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "phone.fill")
                        .accessibilityHidden(true)
                    Text("Accept")
                }
            }
            .buttonStyle(IncomingCallButtonStyle(fill: Palette.callFill))
            .disabled(!canAccept)
            .accessibilityIdentifier("incoming-call-accept")
        }
    }

    private func message(title: String, text: String, @ContentBuilder buttons: () -> some View) -> some View {
        HStack(alignment: .top, spacing: 10) {
            avatar

            VStack(alignment: .leading, spacing: 4) {
                Text(title.withUnhyphenatedBreaks)
                    .font(.headline)
                    .accessibilityLabel(title)
                Text(text)
                    .font(.subheadline)
                HStack(spacing: 8) {
                    Spacer()
                    buttons()
                }
                .padding(.top, 6)
            }
            .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// Drawn by itself, since the system's buttons turn gray in a window that never has the keyboard.
private struct IncomingCallButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    /// Nil for a plain button.
    let fill: Color?

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(fill == nil ? Color.primary : .white)
            .fixedSize()
            .padding(.horizontal, 12)
            .padding(.vertical, 5)
            .background(fill ?? .primary.opacity(0.08), in: .rect(cornerRadius: 7))
            .brightness(configuration.isPressed ? -0.08 : 0)
            .opacity(isEnabled ? 1 : 0.4)
            .contentShape(.rect(cornerRadius: 7))
    }
}
