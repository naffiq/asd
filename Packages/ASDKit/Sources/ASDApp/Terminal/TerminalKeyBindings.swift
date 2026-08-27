import Foundation

/// The delete keys, as AppKit delivers them.
public enum TerminalDeleteKey: Sendable, Equatable {
    /// ⌫ — the key above Return. AppKit calls it `delete`, everyone else calls it backspace.
    case backward
    /// ⌦ — `fn`+`delete` on a laptop keyboard, a dedicated key on a full-size one.
    case forward
}

/// The modifiers that change what a delete key means.
public struct TerminalModifiers: OptionSet, Sendable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }

    public static let control = TerminalModifiers(rawValue: 1 << 0)
    public static let option = TerminalModifiers(rawValue: 1 << 1)
    public static let command = TerminalModifiers(rawValue: 1 << 2)
}

/// Turns a modified delete key into the bytes the program on the other end of the PTY understands.
///
/// A terminal has no notion of ⌃⌫: the only thing that travels down a PTY is bytes, so a
/// modifier means whatever the terminal decides to encode it as, and anything it declines to
/// encode simply never happens. SwiftTerm encodes ⌥⌫ and drops ⌃⌫ — its control table maps
/// letters and a handful of punctuation, and DEL falls through to the empty sequence, so the key
/// press reaches the agent as nothing at all. That is why deleting a word did not work.
///
/// The sequences are readline's, which is what agents, shells and REPLs all read:
/// `ESC DEL` and `ESC d` kill a word backwards and forwards, `^U` and `^K` kill to the start and
/// the end of the line.
public enum TerminalKeyBindings {
    /// `nil` means "not ours" — the terminal view's own handling should run, which is what makes
    /// an unmodified ⌫ still a plain backspace.
    public static func sequence(
        for key: TerminalDeleteKey,
        modifiers: TerminalModifiers
    ) -> [UInt8]? {
        // ⌘⌫ deletes to the start of the line in every macOS text field, so when it is held it
        // wins over the word-wise modifiers rather than combining with them.
        if modifiers.contains(.command) {
            return key == .backward ? [0x15] : [0x0b]
        }
        guard modifiers.contains(.control) || modifiers.contains(.option) else { return nil }
        // ⌥⌫ is what macOS terminals already send for "delete a word", so ⌃⌫ — which is the same
        // gesture on a PC keyboard — is given the same bytes rather than a second dialect.
        return key == .backward ? [0x1b, 0x7f] : [0x1b, 0x64]
    }
}
