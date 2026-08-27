import Foundation
import Testing

@testable import ASDApp

@Suite("Terminal key bindings")
struct TerminalKeyBindingsTests {
    @Test("control and option delete a word backwards, the way readline expects")
    func wordBackwards() {
        let escapeDelete: [UInt8] = [0x1b, 0x7f]

        #expect(TerminalKeyBindings.sequence(for: .backward, modifiers: .control) == escapeDelete)
        #expect(TerminalKeyBindings.sequence(for: .backward, modifiers: .option) == escapeDelete)
        #expect(
            TerminalKeyBindings.sequence(for: .backward, modifiers: [.control, .option])
                == escapeDelete
        )
    }

    @Test("control and option delete a word forwards")
    func wordForwards() {
        let escapeD: [UInt8] = [0x1b, 0x64]

        #expect(TerminalKeyBindings.sequence(for: .forward, modifiers: .control) == escapeD)
        #expect(TerminalKeyBindings.sequence(for: .forward, modifiers: .option) == escapeD)
    }

    // ⌘⌫ deletes to the start of the line everywhere else on macOS; the terminal says the same
    // thing with ^U.
    @Test("command deletes to the start or the end of the line")
    func lineDeletion() {
        #expect(TerminalKeyBindings.sequence(for: .backward, modifiers: .command) == [0x15])
        #expect(TerminalKeyBindings.sequence(for: .forward, modifiers: .command) == [0x0b])
    }

    @Test("command wins over the word modifiers rather than combining with them")
    func commandTakesPrecedence() {
        #expect(
            TerminalKeyBindings.sequence(for: .backward, modifiers: [.command, .option]) == [0x15]
        )
    }

    // Returning bytes here would replace the terminal view's own handling of a plain backspace,
    // which is the one case it already gets right.
    @Test("an unmodified delete is left to the terminal view")
    func unmodifiedIsNotOurs() {
        #expect(TerminalKeyBindings.sequence(for: .backward, modifiers: []) == nil)
        #expect(TerminalKeyBindings.sequence(for: .forward, modifiers: []) == nil)
    }
}

@Suite("Terminal link policy")
struct TerminalLinkPolicyTests {
    @Test("web and mail links open")
    func webLinksOpen() {
        #expect(
            TerminalLinkPolicy.action(for: "https://example.com/docs")
                == .open(URL(string: "https://example.com/docs")!)
        )
        #expect(
            TerminalLinkPolicy.action(for: "http://127.0.0.1:3000")
                == .open(URL(string: "http://127.0.0.1:3000")!)
        )
        #expect(
            TerminalLinkPolicy.action(for: "mailto:someone@example.com")
                == .open(URL(string: "mailto:someone@example.com")!)
        )
    }

    // Anything on the screen was written by a process, so a click must not be able to reach an
    // arbitrary URL handler.
    @Test("other schemes do nothing")
    func otherSchemesAreIgnored() {
        for link in ["tel:+15551234", "magnet:?xt=urn:btih:abc", "ssh://box", "git://host/repo"] {
            #expect(TerminalLinkPolicy.action(for: link) == .ignore, "\(link) should be inert")
        }
    }

    // Opening a file means launching whatever claims it — an app bundle or a shell script would
    // simply run. Revealing shows the user what they hit instead.
    @Test("files are revealed, never opened")
    func filesAreRevealed() {
        #expect(
            TerminalLinkPolicy.action(for: "file:///tmp/notes.md")
                == .revealInFinder(URL(string: "file:///tmp/notes.md")!)
        )
        #expect(
            TerminalLinkPolicy.action(for: "/tmp/notes.md")
                == .revealInFinder(URL(fileURLWithPath: "/tmp/notes.md"))
        )
        #expect(
            TerminalLinkPolicy.action(for: "~/notes.md", homeDirectory: "/Users/x")
                == .revealInFinder(URL(fileURLWithPath: "/Users/x/notes.md"))
        )
    }

    // `Sources/Foo.swift:42` is one match, and there is no file by that name.
    @Test("a file:line location is not part of the path")
    func locationSuffixIsStripped() {
        #expect(
            TerminalLinkPolicy.action(for: "/src/Foo.swift:42")
                == .revealInFinder(URL(fileURLWithPath: "/src/Foo.swift"))
        )
        #expect(
            TerminalLinkPolicy.action(for: "/src/Foo.swift:42:7")
                == .revealInFinder(URL(fileURLWithPath: "/src/Foo.swift"))
        )
    }

    // The pane's shell may have cd'd anywhere since; guessing would reveal the wrong file.
    @Test("a relative path is not resolved")
    func relativePathsAreIgnored() {
        #expect(TerminalLinkPolicy.action(for: "Sources/Foo.swift") == .ignore)
        #expect(TerminalLinkPolicy.action(for: "./Foo.swift") == .ignore)
    }

    @Test("nothing at all is nothing to do")
    func emptyIsIgnored() {
        #expect(TerminalLinkPolicy.action(for: "   ") == .ignore)
    }
}
