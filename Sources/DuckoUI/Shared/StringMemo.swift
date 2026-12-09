import Foundation

/// Values worked out from strings, kept for as long as memory allows.
final class StringMemo<Value> {
    private final class Entry {
        let value: Value

        init(_ value: Value) {
            self.value = value
        }
    }

    private let cache = NSCache<NSString, Entry>()

    func value(for key: String, compute: (String) -> Value) -> Value {
        if let cached = cache.object(forKey: key as NSString) {
            return cached.value
        }
        let value = compute(key)
        cache.setObject(Entry(value), forKey: key as NSString)
        return value
    }
}
