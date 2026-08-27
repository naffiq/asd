import ASDCore
import ASDData
import Foundation
import Observation

// MARK: - What the palette can reach

/// Where activating a palette row takes you.
///
/// A target, not a closure: the palette is built in `ASDApp` and navigated in `App/`, and the
/// window is the only thing that knows what "open this" means for a tab, a board or a sheet.
public enum PaletteTarget: Sendable, Equatable, Hashable {
    case session(id: String)
    case task(id: String, boardID: String?)
    case note(id: String)
    case board(id: String)
    case command(PaletteCommand)
}

/// The things the palette can do that are not a place to go.
public enum PaletteCommand: String, Sendable, CaseIterable, Hashable {
    case openAllSessions
    case openWorkspaces
    case openJiraConnections
    case openSetup
    case newBoard
    case newNote

    public var title: String {
        switch self {
        case .openAllSessions: "All sessions"
        case .openWorkspaces: "Workspaces"
        case .openJiraConnections: "Jira connections"
        case .openSetup: "Setup and environment checks"
        case .newBoard: "New board…"
        case .newNote: "New note"
        }
    }

    public var symbolName: String {
        switch self {
        case .openAllSessions: "rectangle.split.3x1"
        case .openWorkspaces: "folder.badge.gearshape"
        case .openJiraConnections: "arrow.triangle.merge"
        case .openSetup: "checklist"
        case .newBoard: "plus.rectangle.on.rectangle"
        case .newNote: "plus.square.on.square"
        }
    }
}

/// One row.
public struct PaletteItem: Sendable, Equatable, Identifiable, Hashable {
    /// What sort of thing this is — which section it lands in, and which symbol it draws.
    public enum Kind: Sendable, Equatable, Hashable {
        /// Carries the state so the row can show the same chip the board does.
        case session(SessionState)
        case task
        case note
        case board
        case command

        /// Which heading this row falls under.
        var section: String {
            switch self {
            case .session: "Live sessions"
            case .task: "Tasks"
            case .note: "Notes"
            case .board: "Boards"
            case .command: "Commands"
            }
        }
    }

    public let target: PaletteTarget
    public let kind: Kind
    public let title: String
    /// Where this lives, or what it is doing. Matched as well as the title, so typing a board's
    /// name finds the cards on it.
    public let subtitle: String
    public let shortcut: String?

    public var id: PaletteTarget { target }

    public init(
        target: PaletteTarget,
        kind: Kind,
        title: String,
        subtitle: String,
        shortcut: String? = nil
    ) {
        self.target = target
        self.kind = kind
        self.title = title
        self.subtitle = subtitle
        self.shortcut = shortcut
    }
}

public struct PaletteSection: Sendable, Equatable, Identifiable {
    public let title: String
    public let items: [PaletteItem]

    public var id: String { title }
}

// MARK: - Ranking

/// Turns a query and everything the palette knows about into the list on screen.
///
/// A pure function on purpose: ranking is the part with the judgement in it, and judgement that
/// needs a database to test does not get tested.
public enum PaletteRanking {

    /// Sections in a fixed order. The order is fixed because a palette whose sections rearrange
    /// as you type makes muscle memory impossible — the row under your finger is never the row
    /// you reached for.
    private static let sectionOrder = [
        "Live sessions", "Tasks", "Notes", "Boards", "Commands",
    ]

    public static func sections(
        for query: String,
        in items: [PaletteItem],
        limitPerSection: Int = 6
    ) -> [PaletteSection] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        // Scored once, keeping the original index: a sort that is not stable makes two similar
        // cards trade places between keystrokes.
        let scored: [(item: PaletteItem, score: Int, index: Int)] = items
            .enumerated()
            .compactMap { index, item in
                guard let score = score(item, for: trimmed) else { return nil }
                return (item, score, index)
            }

        return sectionOrder.compactMap { title in
            let matching = scored
                .filter { $0.item.kind.section == title }
                .sorted {
                    $0.score != $1.score ? $0.score > $1.score : $0.index < $1.index
                }
                .prefix(limitPerSection)
                .map(\.item)
            return matching.isEmpty ? nil : PaletteSection(title: title, items: matching)
        }
    }

    /// Higher is better. Nil means the item does not match at all.
    ///
    /// An empty query matches everything equally — the section order alone decides, which is how
    /// "what is live right now" ends up at the top of a palette nobody has typed into yet.
    private static func score(_ item: PaletteItem, for query: String) -> Int? {
        guard !query.isEmpty else { return 0 }

        let title = item.title.lowercased()
        let subtitle = item.subtitle.lowercased()

        if title.hasPrefix(query) { return 100 }
        if title.split(whereSeparator: { !$0.isLetter && !$0.isNumber })
            .contains(where: { $0.hasPrefix(query) }) { return 80 }
        if title.contains(query) { return 60 }
        if subtitle.hasPrefix(query) { return 40 }
        if subtitle.contains(query) { return 20 }
        return nil
    }
}

// MARK: - Selection

/// Which row Return would activate.
///
/// The sections are one list as far as the keyboard is concerned: arrowing down off the end of
/// "Live sessions" lands on the first task, because the reader sees one list and the headings
/// are labels, not walls.
public struct PaletteSelection: Sendable, Equatable {
    public private(set) var sections: [PaletteSection]
    private var index = 0

    public init(sections: [PaletteSection]) {
        self.sections = sections
    }

    public var flattened: [PaletteItem] { sections.flatMap(\.items) }

    public var selected: PaletteItem? {
        let items = flattened
        guard !items.isEmpty else { return nil }
        return items[min(index, items.count - 1)]
    }

    /// Wraps rather than sticking at the ends. A palette is a short list, and an arrow key that
    /// stops responding reads as the window having lost focus.
    public mutating func move(by offset: Int) {
        let count = flattened.count
        guard count > 0 else { return }
        index = ((index + offset) % count + count) % count
    }

    public mutating func select(_ item: PaletteItem) {
        guard let found = flattened.firstIndex(of: item) else { return }
        index = found
    }

    /// New results mean a new list — keeping the old offset would leave the highlight on
    /// whatever happens to be in that position now.
    public mutating func replace(sections: [PaletteSection]) {
        guard sections != self.sections else { return }
        self.sections = sections
        index = 0
    }
}

// MARK: - The model

/// What ⌘K opens.
///
/// The index is gathered when the palette opens rather than observed continuously: it is a
/// transient sheet, and a standing observation over every task on every board would be paid for
/// on every keystroke of every session for the sake of a window that is usually shut.
@Observable
@MainActor
public final class CommandPaletteModel {
    public var query = "" {
        didSet { refresh() }
    }
    public private(set) var selection = PaletteSelection(sections: [])
    public private(set) var isLoading = false

    private var index: [PaletteItem] = []

    private let boardsStore: BoardStore
    private let tasksStore: TaskStore
    private let notesStore: NoteStore
    private let sessionsStore: SessionStore
    /// Which project's notes to offer. Notes belong to a project; tasks and sessions do not.
    private let projectID: String?

    public init(
        boards: BoardStore,
        tasks: TaskStore,
        notes: NoteStore,
        sessions: SessionStore,
        projectID: String?
    ) {
        self.boardsStore = boards
        self.tasksStore = tasks
        self.notesStore = notes
        self.sessionsStore = sessions
        self.projectID = projectID
    }

    public var sections: [PaletteSection] { selection.sections }
    public var selected: PaletteItem? { selection.selected }

    public func load() async {
        isLoading = true
        defer { isLoading = false }

        var gathered: [PaletteItem] = []

        let boards = (try? await boardsStore.all()) ?? []
        let sessions = (try? await sessionsStore.all()) ?? []
        var titlesByTask: [String: String] = [:]
        var boardTitleByTask: [String: String] = [:]

        for board in boards {
            let tasks = (try? await tasksStore.tasks(onBoard: board.id)) ?? []
            for task in tasks {
                titlesByTask[task.id] = task.title
                boardTitleByTask[task.id] = board.title
                gathered.append(PaletteItem(
                    target: .task(id: task.id, boardID: board.id),
                    kind: .task,
                    title: task.title,
                    subtitle: [task.displayKey, board.title].compactMap { $0 }.joined(separator: " · ")
                ))
            }
            gathered.append(PaletteItem(
                target: .board(id: board.id),
                kind: .board,
                title: board.title,
                subtitle: board.isReadOnly ? "Board · mirrored from Jira" : "Board"
            ))
        }

        // Only what is live. A palette listing every session that ever ran is a history browser,
        // and the history already has a screen of its own.
        for session in sessions where session.state.expectsLiveProcess {
            let task = session.taskId.flatMap { titlesByTask[$0] }
            gathered.append(PaletteItem(
                target: .session(id: session.id),
                kind: .session(session.state),
                title: task ?? session.displayTitle,
                subtitle: [session.branch, session.state.rawValue]
                    .compactMap { $0 }
                    .joined(separator: " · ")
            ))
        }

        if let projectID {
            let notes = (try? await notesStore.notes(inProject: projectID)) ?? []
            for note in notes {
                gathered.append(PaletteItem(
                    target: .note(id: note.id),
                    kind: .note,
                    title: note.displayTitle,
                    subtitle: "Note"
                ))
            }
        }

        for command in PaletteCommand.allCases {
            gathered.append(PaletteItem(
                target: .command(command),
                kind: .command,
                title: command.title,
                subtitle: ""
            ))
        }

        index = gathered
        refresh()
    }

    public func move(by offset: Int) {
        selection.move(by: offset)
    }

    public func select(_ item: PaletteItem) {
        selection.select(item)
    }

    private func refresh() {
        selection.replace(sections: PaletteRanking.sections(for: query, in: index))
    }
}
