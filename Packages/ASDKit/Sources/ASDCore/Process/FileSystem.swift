import Foundation

/// The one question `ExecutableLocator` needs to ask of the filesystem.
public protocol FileProbing: Sendable {
    func isExecutableFile(atPath path: String) -> Bool
}

/// The read-only filesystem surface the app's checks rely on.
///
/// A protocol rather than a `FileManager` because `FileManager` is not `Sendable`, and because
/// tests for onboarding checks should not depend on what happens to be on the test machine.
public protocol FileSystemReading: FileProbing {
    func fileExists(atPath path: String) -> Bool
    func isDirectory(atPath path: String) -> Bool
    func isWritable(atPath path: String) -> Bool
    func contents(atPath path: String) -> Data?

    /// The path with symlinks resolved.
    ///
    /// Needed because tools print resolved paths while the app computes unresolved ones. On
    /// macOS `/tmp` and `/var` are symlinks, so comparing raw strings makes a path fail to match
    /// itself — and a worktree that exists then looks like one that does not.
    func resolvingSymlinks(atPath path: String) -> String
}

/// The write side. Separate from reading so a type that only needs to look at the filesystem
/// cannot accidentally change it.
public protocol FileSystemWriting: Sendable {
    func createDirectory(atPath path: String) throws
    func write(_ data: Data, toPath path: String) throws
    func removeItem(atPath path: String) throws
}

public struct SystemFileSystem: FileSystemReading, FileSystemWriting {
    public init() {}

    public func fileExists(atPath path: String) -> Bool {
        FileManager.default.fileExists(atPath: path)
    }

    public func isDirectory(atPath path: String) -> Bool {
        var isDirectory: ObjCBool = false
        let exists = FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory)
        return exists && isDirectory.boolValue
    }

    public func isWritable(atPath path: String) -> Bool {
        FileManager.default.isWritableFile(atPath: path)
    }

    public func contents(atPath path: String) -> Data? {
        FileManager.default.contents(atPath: path)
    }

    public func isExecutableFile(atPath path: String) -> Bool {
        guard !isDirectory(atPath: path) else { return false }
        return FileManager.default.isExecutableFile(atPath: path)
    }

    public func resolvingSymlinks(atPath path: String) -> String {
        URL(fileURLWithPath: path).resolvingSymlinksInPath().path
    }

    public func createDirectory(atPath path: String) throws {
        try FileManager.default.createDirectory(
            atPath: path, withIntermediateDirectories: true
        )
    }

    public func write(_ data: Data, toPath path: String) throws {
        try createDirectory(atPath: (path as NSString).deletingLastPathComponent)
        // Atomic: a half-written context file would be handed to the agent as if it were whole.
        try data.write(to: URL(fileURLWithPath: path), options: .atomic)
    }

    public func removeItem(atPath path: String) throws {
        try FileManager.default.removeItem(atPath: path)
    }
}
