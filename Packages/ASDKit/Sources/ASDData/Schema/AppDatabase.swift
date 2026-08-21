import Foundation
import GRDB

/// Owns the SQLite connection and the migration history.
///
/// Everything that touches persistence goes through here; nothing else opens a database.
public struct AppDatabase: Sendable {
    public let writer: any DatabaseWriter

    /// Reads may run concurrently with a write on a pool; on a queue they serialise. Either way
    /// callers should read through this rather than reaching for `writer` for a read.
    public var reader: any DatabaseReader { writer }

    public init(writer: any DatabaseWriter) throws {
        self.writer = writer
        try Self.migrator.migrate(writer)
    }

    /// A throwaway database for tests. Fast, isolated, and identical in schema to the real one.
    public static func inMemory() throws -> AppDatabase {
        try AppDatabase(writer: DatabaseQueue(configuration: baseConfiguration))
    }

    /// The on-disk database, creating the containing directory if needed.
    public static func open(at url: URL) throws -> AppDatabase {
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        return try AppDatabase(
            writer: DatabasePool(path: url.path, configuration: baseConfiguration)
        )
    }

    /// Default location: `~/Library/Application Support/ASD/asd.sqlite`.
    public static func defaultURL(fileManager: FileManager = .default) throws -> URL {
        let support = try fileManager.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )
        return support.appendingPathComponent("ASD/asd.sqlite")
    }

    static var baseConfiguration: Configuration {
        var configuration = Configuration()
        configuration.foreignKeysEnabled = true
        return configuration
    }
}
