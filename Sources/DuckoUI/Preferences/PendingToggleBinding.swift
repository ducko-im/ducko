import SwiftUI

@MainActor
extension Binding where Value == Bool {
    /// A toggle's value that shows the clicked value in `pending` until `save` finishes, then the stored value again.
    /// `save` must return only after the stored value reflects the save, or the toggle snaps back to the old value. A
    /// later click keeps its own value shown while an earlier save finishes.
    static func pending(_ pending: Binding<Bool?>, stored: Bool, save: @escaping (Bool) async -> Void) -> Binding<Bool> {
        Binding(
            get: { pending.wrappedValue ?? stored },
            set: { value in
                pending.wrappedValue = value
                Task {
                    await save(value)
                    if pending.wrappedValue == value {
                        pending.wrappedValue = nil
                    }
                }
            }
        )
    }
}
