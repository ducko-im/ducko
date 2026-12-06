public extension Int {
    /// The count followed by `singular` for one and by `plural` otherwise, as in "1 file" and "2 files".
    func counted(_ singular: String, _ plural: String) -> String {
        "\(self) \(self == 1 ? singular : plural)"
    }
}
