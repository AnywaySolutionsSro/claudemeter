import Foundation

/// One JSONL line as bytes: parsed straight from the file's buffer (no `String`
/// round trip), with byte-level checks that let a parser skip lines it provably
/// cannot want.
enum JSONLine {
    /// The line's top-level object, or `nil`. The raw bytes are tried first; on
    /// failure the line is decoded lossily and trimmed, then tried again — exactly
    /// what the old `String` path did, so a line with an invalid UTF-8 byte or edge
    /// Unicode whitespace still parses, while the common case pays for one parse.
    static func object(_ line: Data) -> [String: Any]? {
        if let object = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any] {
            return object
        }
        let text = String(decoding: line, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        return (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any]
    }

    /// Whether `needle` occurs anywhere in `line`.
    static func contains(_ line: Data, _ needle: [UInt8]) -> Bool {
        guard !needle.isEmpty else { return true }
        return line.withUnsafeBytes { haystack in
            needle.withUnsafeBytes { pattern in
                guard let base = haystack.baseAddress, let needleBase = pattern.baseAddress else { return false }
                return memmem(base, haystack.count, needleBase, pattern.count) != nil
            }
        }
    }

    /// A string an ASCII word can be checked for with `mayContain`.
    struct Probe: Sendable {
        let word: [UInt8]
        /// `\u00` plus the high hex digit of each of the word's bytes: the only way
        /// a JSON escape can spell one of its characters (`\u0061` = `a`).
        let escapePrefixes: [[UInt8]]

        init(_ word: String) {
            let bytes = Array(word.utf8)
            precondition(!bytes.isEmpty && bytes.allSatisfy { $0 < 0x80 }, "probe words are ASCII")
            self.word = bytes
            escapePrefixes = Set(bytes.map { $0 >> 4 }).sorted()
                .map { Array(#"\u00"#.utf8) + [UInt8(ascii: "0") + $0] }
        }
    }

    /// Whether `line` could decode to an object holding `probe.word` in a string (a
    /// value or a key). A decoded string's characters come from their own bytes or
    /// from a `\uXXXX` escape — JSON has no other escape that yields a printable
    /// ASCII character, and an ASCII escape always starts `\u00` — so a line with
    /// neither the word's bytes nor an escape that could spell one of its characters
    /// cannot hold the word. Conservative: a literal `\\u00…` in text also passes.
    static func mayContain(_ line: Data, _ probe: Probe) -> Bool {
        contains(line, probe.word) || probe.escapePrefixes.contains { contains(line, $0) }
    }
}
