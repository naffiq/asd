import Testing
@testable import ASDCore

@Suite("Board presets")
struct BoardPresetTests {

    @Test("every preset offers at least one column", arguments: BoardPreset.all)
    func hasColumns(preset: BoardPreset) {
        #expect(!preset.columns.isEmpty, "a board with no columns has nowhere to put a card")
    }

    // A duplicate id would not look like a typo: the two columns would silently show each other's
    // cards, because the id is what `task.status` holds.
    @Test("column ids are unique within a preset", arguments: BoardPreset.all)
    func idsAreUnique(preset: BoardPreset) {
        let ids = preset.columns.map(\.id)
        #expect(Set(ids).count == ids.count)
    }

    @Test("column ids are usable as a status", arguments: BoardPreset.all)
    func idsAreSlugs(preset: BoardPreset) {
        for column in preset.columns {
            #expect(column.id == BoardColumn.makeID(from: column.id))
            #expect(!column.title.isEmpty)
        }
    }

    // The point of "Basic" is that it stores nothing: a board created from it keeps following
    // `BoardColumn.defaults` if those ever change.
    @Test("the basic preset is exactly the defaults")
    func basicMatchesDefaults() {
        #expect(BoardPreset.basic.columns == BoardColumn.defaults)
    }

    @Test("presets are distinguishable by id")
    func idsDiffer() {
        let ids = BoardPreset.all.map(\.id)
        #expect(Set(ids).count == ids.count)
    }
}
