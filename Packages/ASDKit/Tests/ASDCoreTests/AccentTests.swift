import Testing
@testable import ASDCore

@Suite("Accent")
struct AccentTests {

    // `hashValue` is seeded per process, so a palette index built on it changes on every launch
    // — the one thing an identity colour must never do.
    @Test("the same key always lands on the same colour")
    func indexIsStable() {
        let first = Accent.index(for: "tracker", among: 8)
        let second = Accent.index(for: "tracker", among: 8)

        #expect(first == second)
        #expect(first == Accent.index(for: "tracker", among: 8))
    }

    @Test("the index stays inside the palette", arguments: ["a", "tracker", "", "Проект", "🙂"])
    func indexIsInRange(key: String) {
        #expect((0..<8).contains(Accent.index(for: key, among: 8)))
    }

    @Test("an empty palette does not divide by zero")
    func emptyPaletteIsSafe() {
        #expect(Accent.index(for: "tracker", among: 0) == 0)
    }

    @Test("different projects mostly get different colours")
    func indexSpreads() {
        let keys = (0..<40).map { "project-\($0)" }
        let used = Set(keys.map { Accent.index(for: $0, among: 8) })

        #expect(used.count >= 6, "a palette of 8 collapsing to \(used.count) buckets is not a palette")
    }
}
