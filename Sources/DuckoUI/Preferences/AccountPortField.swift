import Foundation

/// Checks a Port field's text, on its own and against the Server field it goes with.
enum AccountPortField {
    /// The port a server without one connects on.
    static let defaultPort = 5222

    /// Whether the text is empty, which means no port, or a port from 1 to 65535.
    static func isValid(_ text: String) -> Bool {
        text.isEmpty || Int(text).map { (1 ... 65535).contains($0) } == true
    }

    /// Why the server and port can't be saved as typed, or nil when they can.
    static func problem(host: String, port: String) -> String? {
        let port = port.trimmingCharacters(in: .whitespacesAndNewlines)
        if !isValid(port) {
            return "Enter a port from 1 to 65535, or leave it empty."
        }
        if !port.isEmpty, host.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return "Enter a server to use this port."
        }
        return nil
    }
}
