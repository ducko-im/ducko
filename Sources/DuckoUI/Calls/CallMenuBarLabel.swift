import SwiftUI

/// Draws the call's item in the menu bar, anew only when what it says changes.
public struct CallMenuBarLabel: View {
    let model: CallMenuBarModel

    public init(model: CallMenuBarModel) {
        self.model = model
    }

    public var body: some View {
        if let item = model.item {
            Image(nsImage: item.image)
                // The item's accessibility value never reaches assistive technologies, so its label tells all.
                .accessibilityLabel(item.accessibilityLabel)
        }
    }
}
