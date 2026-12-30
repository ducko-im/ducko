import SwiftUI

/// The pictures Quick Look goes through with the arrow keys, such as those of a photo grid.
struct QuickLookGroup {
    /// The pictures' attachments, in their order.
    let ids: [UUID]
    let hosts: QuickLookHosts
}

/// Where each picture of a group is shown, by attachment id.
@MainActor
final class QuickLookHosts {
    private let hosts = NSMapTable<NSUUID, QuickLookHostView>.strongToWeakObjects()

    subscript(id: UUID) -> QuickLookHostView? {
        get { hosts.object(forKey: id as NSUUID) }
        set { hosts.setObject(newValue, forKey: id as NSUUID) }
    }
}

extension EnvironmentValues {
    /// The group the view's picture belongs to, or nil when Quick Look shows it alone.
    @Entry var quickLookGroup: QuickLookGroup?
}
