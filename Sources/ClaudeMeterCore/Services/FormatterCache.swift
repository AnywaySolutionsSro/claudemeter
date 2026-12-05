import Foundation
import Synchronization

/// Reuses `DateFormatter` / `NumberFormatter` instances, which are expensive to build:
/// the dropdown re-renders every second and formats a dozen times per render.
///
/// Formatters are classes with mutable configuration, so each one is built once per key,
/// never reconfigured after, and only used while the lock is held — that keeps the cache
/// safe under Swift 6 strict concurrency without relying on Foundation's thread-safety
/// notes. The key set is small (a few patterns × time zones × currencies); `limit` only
/// guards against an unexpected flood of keys by starting over.
final class FormatterCache<Key: Hashable & Sendable, Formatter>: Sendable {
    private let make: @Sendable (Key) -> Formatter
    private let limit: Int
    private let storage = Mutex<[Key: Formatter]>([:])

    init(limit: Int = 64, make: @escaping @Sendable (Key) -> Formatter) {
        self.limit = limit
        self.make = make
    }

    /// Runs `body` with the formatter for `key`, building it on first use.
    func format<Result: Sendable>(_ key: Key, _ body: (Formatter) -> Result) -> Result {
        storage.withLock { formatters in
            if let formatter = formatters[key] { return body(formatter) }
            if formatters.count >= limit { formatters.removeAll() }
            let formatter = make(key)
            formatters[key] = formatter
            return body(formatter)
        }
    }
}
