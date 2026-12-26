import SwiftUI

/// The face that stands for reacting.
struct ReactSymbol: View {
    @Environment(\.colorScheme) private var colorScheme

    /// The outlined face. The system fills its plain one in Dark, which would stand out from the other symbols.
    var body: some View {
        Image(systemName: colorScheme == .dark ? "face.smiling.inverse" : "face.smiling")
    }
}
