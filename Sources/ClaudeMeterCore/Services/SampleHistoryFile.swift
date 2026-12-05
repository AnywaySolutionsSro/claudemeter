import Foundation

/// A JSON file of `UsageSample`s, by default in Application Support/ClaudeMeter.
/// Decoding is all-or-nothing and tolerant: a missing or unreadable file is an empty
/// history.
public struct SampleHistoryFile: Sendable {
    public let name: String
    /// The folder holding the file; `nil` means Application Support/ClaudeMeter.
    private let directory: URL?

    public init(name: String, directory: URL? = nil) {
        self.name = name
        self.directory = directory
    }

    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        return encoder
    }()

    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return decoder
    }()

    public func load() -> [UsageSample] {
        guard let url, let data = try? Data(contentsOf: url) else { return [] }
        return (try? Self.decoder.decode([UsageSample].self, from: data)) ?? []
    }

    public enum SaveError: Error, Equatable { case noLocation }

    /// Writes `samples` **atomically**: decoding is all-or-nothing, so a write cut short
    /// (crash, full disk) would otherwise leave a truncated file that loads as an empty
    /// history. Throws on failure so the caller can log it; the previous file stands.
    public func save(_ samples: [UsageSample]) throws {
        guard let url else { throw SaveError.noLocation }
        let data = try Self.encoder.encode(samples)
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
        )
        try data.write(to: url, options: .atomic)
    }

    public func remove() {
        guard let url else { return }
        try? FileManager.default.removeItem(at: url)
    }

    private var url: URL? {
        if let directory { return directory.appendingPathComponent(name) }
        return FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)
            .first?
            .appendingPathComponent("ClaudeMeter", isDirectory: true)
            .appendingPathComponent(name)
    }
}
