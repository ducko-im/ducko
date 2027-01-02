import SwiftUI

/// Orange warning banner with a message, an optional trailing control, a dismiss button, and optional details below the
/// message.
struct DismissibleBanner<Accessory: View, Details: View>: View {
    let message: String
    let symbol: String
    let alignment: VerticalAlignment
    let dismissalLabel: String
    let dismissalShortcut: KeyboardShortcut?
    let onDismiss: () -> Void
    let accessory: Accessory
    let details: Details

    init(
        message: String,
        symbol: String = "exclamationmark.triangle.fill",
        alignment: VerticalAlignment = .top,
        dismissalLabel: String = "Dismiss error",
        dismissalShortcut: KeyboardShortcut? = nil,
        onDismiss: @escaping () -> Void,
        @ContentBuilder accessory: () -> Accessory,
        @ContentBuilder details: () -> Details
    ) {
        self.message = message
        self.symbol = symbol
        self.alignment = alignment
        self.dismissalLabel = dismissalLabel
        self.dismissalShortcut = dismissalShortcut
        self.onDismiss = onDismiss
        self.accessory = accessory()
        self.details = details()
    }

    var body: some View {
        HStack(alignment: alignment, spacing: 8) {
            Image(systemName: symbol)
                .foregroundStyle(.orange)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: alignment, spacing: 8) {
                    Text(message.withUnhyphenatedBreaks)
                        .font(.callout)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityLabel(message)
                    accessory
                    Button(action: onDismiss) {
                        Image(systemName: "xmark.circle.fill")
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(dismissalLabel)
                    .keyboardShortcut(dismissalShortcut)
                }
                details
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Color.orange.opacity(0.1))
    }
}

extension DismissibleBanner where Details == EmptyView {
    init(
        message: String,
        symbol: String = "exclamationmark.triangle.fill",
        alignment: VerticalAlignment = .top,
        dismissalLabel: String = "Dismiss error",
        onDismiss: @escaping () -> Void,
        @ContentBuilder accessory: () -> Accessory
    ) {
        self.init(
            message: message, symbol: symbol, alignment: alignment, dismissalLabel: dismissalLabel, onDismiss: onDismiss,
            accessory: accessory, details: { EmptyView() }
        )
    }
}

extension DismissibleBanner where Accessory == EmptyView, Details == EmptyView {
    init(
        message: String,
        symbol: String = "exclamationmark.triangle.fill",
        dismissalLabel: String = "Dismiss error",
        dismissalShortcut: KeyboardShortcut? = nil,
        onDismiss: @escaping () -> Void
    ) {
        self.init(
            message: message, symbol: symbol, dismissalLabel: dismissalLabel, dismissalShortcut: dismissalShortcut,
            onDismiss: onDismiss, accessory: { EmptyView() }, details: { EmptyView() }
        )
    }
}
