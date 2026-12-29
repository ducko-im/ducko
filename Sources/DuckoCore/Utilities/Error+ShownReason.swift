import Foundation

package extension Error {
    /// Why a file could not be read or written, as macOS puts it where it says so. The error's own description can name a
    /// file or folder that means nothing to the user.
    var shownReason: String {
        (self as NSError).localizedFailureReason ?? localizedDescription
    }
}
