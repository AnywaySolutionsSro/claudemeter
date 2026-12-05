@testable import ClaudeMeterCore
import Foundation

/// What one `readLines` call delivered: the lines (decoded) and the resume offset.
struct ReadChunk: Equatable {
    let lines: [String]
    let endOffset: Int64
}

extension TranscriptDiscovering {
    /// Collects `readLines` into a `ReadChunk`; `nil` when the read failed.
    func chunk(of ref: TranscriptRef, fromByteOffset offset: Int64) -> ReadChunk? {
        var lines: [String] = []
        guard let end = readLines(
            of: ref,
            fromByteOffset: offset,
            { lines.append(String(decoding: $0, as: UTF8.self)) },
        )
        else { return nil }
        return ReadChunk(lines: lines, endOffset: end)
    }
}
