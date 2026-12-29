import Foundation

package extension String {
    /// The MIME type's type and subtype, lowercased and without the parameters it can carry.
    var bareMediaType: String {
        prefix { $0 != ";" }.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }
}
