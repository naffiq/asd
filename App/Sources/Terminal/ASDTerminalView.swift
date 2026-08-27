import AppKit
import ASDApp
import SwiftTerm

/// The terminal view the app puts on screen.
///
/// SwiftTerm emulates a terminal faithfully and leaves the host application to decide the rest:
/// which macOS editing shortcuts exist, and what a click on a link is allowed to do. Those are
/// the only two things added here, and the rules behind both live in `ASDApp`
/// (`TerminalKeyBindings`, `TerminalLinkPolicy`) so they can be tested without an `NSWindow`.
///
/// Invariant §2.1 still holds: this view runs an attach command, it never starts an agent.
final class ASDTerminalView: LocalProcessTerminalView {
    override init(frame: CGRect) {
        super.init(frame: frame)
        configure()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        configure()
    }

    private func configure() {
        // `.hover` underlines a link as the pointer crosses it and opens it on a plain click.
        // SwiftTerm's default wants ⌘-click *and* shows no underline until ⌘ is down, so a link
        // is indistinguishable from ordinary text and the terminal reads as one where links
        // simply do not work.
        linkHighlightMode = .hover
        // OSC 8 hyperlinks first — those are the ones the agent emits — then the URLs and paths
        // it merely prints.
        linkReporting = .implicit
    }

    // MARK: - Links

    override func requestOpenLink(source: TerminalView, link: String, params: [String: String]) {
        switch TerminalLinkPolicy.action(for: link) {
        case .open(let url):
            NSWorkspace.shared.open(url)
        case .revealInFinder(let url):
            NSWorkspace.shared.activateFileViewerSelecting([url])
        case .ignore:
            break
        }
    }

    // MARK: - Keys

    /// SwiftTerm's `keyDown` is not open, so the interception happens one step earlier: AppKit
    /// offers a modified key press to the view hierarchy as a possible key equivalent before the
    /// first responder sees it. The main menu is offered it first, so an app shortcut still wins.
    ///
    /// This is reached for ⌃ and ⌘ combinations but not for ⌥ alone, which AppKit sends straight
    /// to `keyDown`. That costs nothing for ⌥⌫ — SwiftTerm already sends `ESC DEL` for it, which
    /// is exactly what `TerminalKeyBindings` would have chosen.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard window?.firstResponder === self,
              let bytes = Self.deleteSequence(for: event, terminal: getTerminal())
        else {
            return super.performKeyEquivalent(with: event)
        }
        send(bytes)
        return true
    }

    /// The bytes a modified ⌫ or ⌦ should send, or `nil` when this is not one of ours.
    private static func deleteSequence(for event: NSEvent, terminal: Terminal) -> [UInt8]? {
        // With the Kitty keyboard protocol on, the program asked to receive keys and modifiers
        // as they are and encodes the deletion itself; substituting a fixed sequence would throw
        // away the information it wanted.
        guard terminal.keyboardEnhancementFlags.isEmpty else { return nil }

        // Key codes, not characters: they are the same on every keyboard layout, and ⌥⌫ produces
        // a different character than ⌫ does.
        let key: TerminalDeleteKey
        switch event.keyCode {
        case 51: key = .backward
        case 117: key = .forward
        default: return nil
        }

        let flags = event.modifierFlags
        var modifiers: TerminalModifiers = []
        if flags.contains(.control) { modifiers.insert(.control) }
        if flags.contains(.option) { modifiers.insert(.option) }
        if flags.contains(.command) { modifiers.insert(.command) }

        return TerminalKeyBindings.sequence(for: key, modifiers: modifiers)
    }
}
