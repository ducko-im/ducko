import SwiftUI

/// The label of a collapsible form section. A click anywhere in its row opens or closes the section, as the chevron does,
/// which is all that macOS makes clickable on its own.
struct DisclosureLabel: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let title: String
    @Binding var isExpanded: Bool

    init(_ title: String, isExpanded: Binding<Bool>) {
        self.title = title
        self._isExpanded = isExpanded
    }

    var body: some View {
        Button {
            withAnimation(reduceMotion ? nil : .default) { isExpanded.toggle() }
        } label: {
            Text(title)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityValue(isExpanded ? Text("Expanded") : Text("Collapsed"))
    }

    /// The label as a section's header, which assistive apps list among the headings only without the button trait. It can
    /// still be pressed.
    func sectionHeading() -> some View {
        accessibilityRemoveTraits(.isButton)
            .accessibilityAddTraits(.isHeader)
    }
}
