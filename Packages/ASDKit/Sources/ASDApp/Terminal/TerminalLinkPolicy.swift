import Foundation

/// What a click on a link in the terminal should do.
public enum TerminalLinkAction: Sendable, Equatable {
    /// Hand it to the user's browser or mail client.
    case open(URL)
    /// Select it in Finder. Deliberately not "open": see `TerminalLinkPolicy`.
    case revealInFinder(URL)
    /// Do nothing, and say nothing — the terminal is full of text that only looks like a link.
    case ignore
}

/// Decides what a clicked link is allowed to do.
///
/// Everything on a terminal screen was written there by a process, and the agent pipes other
/// people's files, diffs and web pages through it, so a link is untrusted input that the user
/// clicks. Handing it straight to `NSWorkspace` — which is what a terminal view does by default —
/// means any registered URL scheme can be reached with one click, and a `file:` URL pointing at
/// an application or a shell script *runs* it. So:
///
/// - web and mail links open, because that is the whole point of clicking one;
/// - files are revealed in Finder, which shows the user what they hit and never executes it;
/// - anything else does nothing.
public enum TerminalLinkPolicy {
    /// The schemes worth opening. Everything the terminal's own URL detection can produce beyond
    /// these — `tel:`, `magnet:`, `ssh:`, `git://` — hands control to whichever app claimed the
    /// scheme, which is not a decision a stray line of agent output gets to make.
    public static let openableSchemes: Set<String> = ["http", "https", "mailto"]

    public static func action(
        for link: String,
        homeDirectory: String = NSHomeDirectory()
    ) -> TerminalLinkAction {
        let trimmed = link.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .ignore }

        if let url = URL(string: trimmed), let scheme = url.scheme?.lowercased() {
            if openableSchemes.contains(scheme) { return .open(url) }
            if scheme == "file" { return .revealInFinder(url) }
            return .ignore
        }

        return fileAction(for: trimmed, homeDirectory: homeDirectory)
    }

    /// A bare path, as the terminal's implicit detection reports it.
    private static func fileAction(
        for link: String,
        homeDirectory: String
    ) -> TerminalLinkAction {
        // Agents print `Sources/Foo.swift:42` and `Foo.swift:42:7` constantly; the location is
        // part of the match, and no such file exists.
        let path = strippingLocation(from: link)

        if path.hasPrefix("/") {
            return .revealInFinder(URL(fileURLWithPath: path))
        }
        if path == "~" || path.hasPrefix("~/") {
            let expanded = homeDirectory + path.dropFirst()
            return .revealInFinder(URL(fileURLWithPath: expanded))
        }
        // A relative path is relative to the agent's working directory, which the view does not
        // know — the pane's shell may have cd'd anywhere since. Guessing would open the wrong
        // file, so it stays inert.
        return .ignore
    }

    private static func strippingLocation(from link: String) -> String {
        guard let range = link.range(of: ":[0-9]+(:[0-9]+)?$", options: .regularExpression) else {
            return link
        }
        return String(link[..<range.lowerBound])
    }
}
