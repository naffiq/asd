import ASDCore
import Foundation

/// An in-memory filesystem for tests: a set of executable paths, a set of writable paths, and a
/// map of file contents. Nothing here touches disk, so onboarding tests give the same answer on
/// every machine.
public struct StubFileSystem: FileSystemReading {
    public var executables: Set<String>
    public var directories: Set<String>
    public var files: [String: Data]
    /// Paths that may be written. `nil` means everything is writable, which is the common case.
    public var writablePaths: Set<String>?
    /// Symlink targets. Anything not listed resolves to itself.
    public var symlinks: [String: String]

    public init(
        executables: Set<String> = [],
        directories: Set<String> = [],
        files: [String: Data] = [:],
        writablePaths: Set<String>? = nil,
        symlinks: [String: String] = [:]
    ) {
        self.executables = executables
        self.directories = directories
        self.files = files
        self.writablePaths = writablePaths
        self.symlinks = symlinks
    }

    public init(
        executables: Set<String> = [],
        directories: Set<String> = [],
        textFiles: [String: String],
        writablePaths: Set<String>? = nil,
        symlinks: [String: String] = [:]
    ) {
        self.init(
            executables: executables,
            directories: directories,
            files: textFiles.mapValues { Data($0.utf8) },
            writablePaths: writablePaths,
            symlinks: symlinks
        )
    }

    public func fileExists(atPath path: String) -> Bool {
        files[path] != nil || executables.contains(path) || directories.contains(path)
    }

    public func isDirectory(atPath path: String) -> Bool {
        directories.contains(path)
    }

    public func isWritable(atPath path: String) -> Bool {
        writablePaths?.contains(path) ?? true
    }

    public func contents(atPath path: String) -> Data? {
        files[path]
    }

    public func isExecutableFile(atPath path: String) -> Bool {
        executables.contains(path)
    }

    public func resolvingSymlinks(atPath path: String) -> String {
        symlinks[path] ?? path
    }
}

/// Records writes instead of performing them, so a test can assert on what would have been
/// written without leaving anything behind.
///
/// Lock-guarded rather than an actor: a write has to be visible to the assertion on the very next
/// line, and hopping to an actor to record it would either race that assertion or deadlock the
/// caller waiting for the hop.
public final class RecordingFileWriter: FileSystemWriting, @unchecked Sendable {
    private let lock = NSLock()
    private var _written: [String: Data] = [:]
    private var _createdDirectories: [String] = []
    private var _removed: [String] = []
    private let failure: (any Error)?

    public init(failure: (any Error)? = nil) {
        self.failure = failure
    }

    public var written: [String: Data] {
        lock.lock(); defer { lock.unlock() }
        return _written
    }

    public var createdDirectories: [String] {
        lock.lock(); defer { lock.unlock() }
        return _createdDirectories
    }

    public var removed: [String] {
        lock.lock(); defer { lock.unlock() }
        return _removed
    }

    public func text(atPath path: String) -> String? {
        written[path].map { String(decoding: $0, as: UTF8.self) }
    }

    public func createDirectory(atPath path: String) throws {
        if let failure { throw failure }
        lock.lock(); defer { lock.unlock() }
        _createdDirectories.append(path)
    }

    public func write(_ data: Data, toPath path: String) throws {
        if let failure { throw failure }
        lock.lock(); defer { lock.unlock() }
        _written[path] = data
    }

    public func removeItem(atPath path: String) throws {
        if let failure { throw failure }
        lock.lock(); defer { lock.unlock() }
        _removed.append(path)
    }
}
