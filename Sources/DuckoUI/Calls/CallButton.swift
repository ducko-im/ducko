import DuckoCore
import SwiftUI

/// The phone in the chat header: it calls, and during the call it opens the controls.
struct CallButton: View {
    let state: CallButtonState
    /// Calls, or answers the call it is given.
    let placeCall: (_ answering: UUID?) -> Void
    @State private var showsControls = false

    var body: some View {
        if state != .hidden {
            Button {
                if state == .controls {
                    showsControls.toggle()
                } else {
                    placeCall(state.waitingCallID)
                }
            } label: {
                label
            }
            .buttonStyle(.plain)
            .disabled(!state.isEnabled)
            .help(state.tooltip)
            // The label tells the rest already.
            .accessibilityHint(Text(verbatim: state.tooltip == state.label ? "" : state.tooltip))
            .accessibilityLabel(state.label)
            .accessibilityIdentifier("call-button")
            .popover(isPresented: $showsControls, arrowEdge: .bottom) {
                CallPopover { showsControls = false }
                    .presentationBackground(.windowBackground)
            }
            .onChange(of: state) {
                if state != .controls { showsControls = false }
            }
        }
    }

    private var label: some View {
        let hasCall = state == .controls || state.waitingCallID != nil
        return Image(systemName: hasCall ? "phone.fill" : "phone")
            .foregroundStyle(hasCall ? AnyShapeStyle(Palette.callMark) : AnyShapeStyle(.foreground))
            .opacity(state == .placing ? 0 : 1)
            .overlay {
                if state == .placing {
                    ProgressView()
                        .controlSize(.mini)
                        .accessibilityHidden(true)
                }
            }
    }
}
