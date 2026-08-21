import Foundation

/// A dotted version, compared numerically rather than lexically so 2.1.238 sorts above 2.1.9.
public struct SemanticVersion: Sendable, Equatable, Comparable, Codable, CustomStringConvertible {
    public var components: [Int]

    public init(_ components: [Int]) {
        self.components = components
    }

    public init(_ major: Int, _ minor: Int = 0, _ patch: Int = 0) {
        self.components = [major, minor, patch]
    }

    /// Pulls the first dotted number out of arbitrary tool output — `"tmux 3.5a"`,
    /// `"2.1.238 (Claude Code)"`, `"git version 2.39.5 (Apple Git-154)"`.
    ///
    /// Trailing letters (tmux's `3.5a`) and build suffixes are dropped: they never affect a
    /// minimum-version comparison, and refusing to parse them would fail the check outright.
    public init?(parsing text: String) {
        var token = ""
        for character in text {
            if character.isNumber || (character == "." && !token.isEmpty) {
                token.append(character)
            } else if !token.isEmpty {
                break   // first dotted number wins; the rest is build metadata
            }
        }

        let parsed = token.split(separator: ".").compactMap { Int($0) }
        guard !parsed.isEmpty else { return nil }
        self.components = parsed
    }

    public var description: String {
        components.map(String.init).joined(separator: ".")
    }

    public static func < (lhs: SemanticVersion, rhs: SemanticVersion) -> Bool {
        let count = max(lhs.components.count, rhs.components.count)
        for index in 0..<count {
            let left = index < lhs.components.count ? lhs.components[index] : 0
            let right = index < rhs.components.count ? rhs.components[index] : 0
            if left != right { return left < right }
        }
        return false
    }
}
