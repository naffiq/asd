import ASDCore
import ASDData
import ASDTestSupport
import Foundation
import Testing
@testable import ASDApp

@MainActor
@Suite("Command palette ranking")
struct CommandPaletteRankingTests {

    private func task(_ title: String, subtitle: String = "Sprint 24") -> PaletteItem {
        PaletteItem(
            target: .task(id: title, boardID: "b1"),
            kind: .task,
            title: title,
            subtitle: subtitle
        )
    }

    private func session(
        _ title: String,
        state: SessionState = .running,
        subtitle: String = ""
    ) -> PaletteItem {
        PaletteItem(
            target: .session(id: title),
            kind: .session(state),
            title: title,
            subtitle: subtitle
        )
    }

    // MARK: - Empty query

    // "Ranked by what is live right now": opening the palette with no query is someone reaching
    // for the thing they were just doing, and that is almost always a running agent.
    @Test("with no query, live sessions come first")
    func liveFirstWhenEmpty() {
        let sections = PaletteRanking.sections(
            for: "",
            in: [task("Extract tokens"), session("Rebuild TaskCardView")]
        )

        #expect(sections.first?.title == "Live sessions")
    }

    @Test("an empty section is left out rather than shown empty")
    func emptySectionsAreOmitted() {
        let sections = PaletteRanking.sections(for: "", in: [task("Extract tokens")])

        #expect(sections.map(\.title) == ["Tasks"])
    }

    @Test("no items, no sections")
    func nothingAtAll() {
        #expect(PaletteRanking.sections(for: "anything", in: []).isEmpty)
    }

    // MARK: - Matching

    @Test("matching ignores case")
    func caseInsensitive() {
        let sections = PaletteRanking.sections(for: "TOKEN", in: [task("Extract tokens")])

        #expect(sections.first?.items.count == 1)
    }

    @Test("something that matches nothing is dropped")
    func nonMatchesAreDropped() {
        let sections = PaletteRanking.sections(
            for: "worktree",
            in: [task("Extract tokens"), task("Rich-text paste")]
        )

        #expect(sections.isEmpty)
    }

    @Test("a match in the subtitle counts, so a board name finds its cards")
    func subtitleMatches() {
        let sections = PaletteRanking.sections(
            for: "sprint",
            in: [task("Extract tokens", subtitle: "Sprint 24 · Ready")]
        )

        #expect(sections.first?.items.count == 1)
    }

    // MARK: - Ordering

    @Test("a title match outranks a subtitle match")
    func titleBeatsSubtitle() {
        let sections = PaletteRanking.sections(
            for: "token",
            in: [
                task("Rich-text paste", subtitle: "token board"),
                task("Extract tokens", subtitle: "Sprint 24"),
            ]
        )

        #expect(sections.first?.items.first?.title == "Extract tokens")
    }

    @Test("a title that starts with the query outranks one that merely contains it")
    func prefixBeatsContains() {
        let sections = PaletteRanking.sections(
            for: "token",
            in: [task("Extract token layer"), task("Token reference docs")]
        )

        #expect(sections.first?.items.first?.title == "Token reference docs")
    }

    // Two cards called almost the same thing should not swap places between keystrokes.
    @Test("equally good matches keep a stable order")
    func stableOrder() {
        let items = [task("Token a"), task("Token b"), task("Token c")]

        let once = PaletteRanking.sections(for: "token", in: items)
        let again = PaletteRanking.sections(for: "token", in: items)

        #expect(once.first?.items.map(\.title) == ["Token a", "Token b", "Token c"])
        #expect(once.first?.items.map(\.title) == again.first?.items.map(\.title))
    }

    @Test("sections keep their order regardless of how well their items matched")
    func sectionOrderIsFixed() {
        let sections = PaletteRanking.sections(
            for: "token",
            in: [
                PaletteItem(target: .command(.openAllSessions), kind: .command,
                            title: "token command", subtitle: ""),
                task("token task"),
                session("token session"),
            ]
        )

        #expect(sections.map(\.title) == ["Live sessions", "Tasks", "Commands"])
    }

    // A palette that scrolls has stopped being a palette.
    @Test("a section is capped, so one noisy kind cannot fill the list")
    func sectionsAreCapped() {
        let many = (0..<40).map { task("Token \($0)") }

        let sections = PaletteRanking.sections(for: "token", in: many, limitPerSection: 5)

        #expect(sections.first?.items.count == 5)
    }

    // MARK: - Selection

    @Test("the first result is selected, so Return always does something")
    func firstIsSelected() {
        var model = PaletteSelection(sections: PaletteRanking.sections(
            for: "token",
            in: [task("Token a"), task("Token b")]
        ))

        #expect(model.selected?.title == "Token a")
    }

    @Test("arrowing past the end wraps to the top rather than sticking")
    func selectionWraps() {
        var model = PaletteSelection(sections: PaletteRanking.sections(
            for: "token",
            in: [task("Token a"), task("Token b")]
        ))

        model.move(by: 1)
        #expect(model.selected?.title == "Token b")
        model.move(by: 1)
        #expect(model.selected?.title == "Token a")
        model.move(by: -1)
        #expect(model.selected?.title == "Token b")
    }

    @Test("selection crosses section boundaries — the list is one list to the keyboard")
    func selectionCrossesSections() {
        var model = PaletteSelection(sections: PaletteRanking.sections(
            for: "token",
            in: [task("Token task"), session("Token session")]
        ))

        #expect(model.selected?.title == "Token session")
        model.move(by: 1)
        #expect(model.selected?.title == "Token task")
    }

    @Test("nothing to select in an empty result")
    func nothingSelected() {
        var model = PaletteSelection(sections: [])

        #expect(model.selected == nil)
        model.move(by: 1)
        #expect(model.selected == nil)
    }
}
