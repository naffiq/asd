import Foundation

/// The colour a project is drawn with.
///
/// Derived from what the project *is*, so nothing has to be stored and nothing has to be picked
/// by hand — and the same project looks the same on every launch.
public enum Accent {

    /// A stable index into a palette of `count` colours.
    ///
    /// Deliberately not `hashValue`: Swift seeds its hasher per process, so a project would
    /// change colour on every launch — the one thing an identity colour must never do.
    public static func index(for key: String, among count: Int) -> Int {
        guard count > 0 else { return 0 }
        // FNV-1a over the UTF-8 bytes: tiny, deterministic, and spreads short strings well.
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in key.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x0000_0100_0000_01b3
        }
        return Int(hash % UInt64(count))
    }
}
