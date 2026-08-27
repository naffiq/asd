import ASDApp
import ASDCore
import SwiftUI

/// ⌘K: everything in the app, reachable by typing part of its name.
///
/// Ranked by what is live right now, so opening it with an empty field puts the running agents
/// under the cursor — the thing somebody reaching for ⌘K in this app is usually reaching for.
struct CommandPaletteView: View {
    @Bindable var model: CommandPaletteModel
    let activate: (PaletteTarget) -> Void
    let dismiss: () -> Void

    @FocusState private var isFieldFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            field
            Hairline(color: Palette.hairlineStrong)
            results
            Hairline(color: Palette.hairlineStrong)
            legend
        }
        .frame(width: 640)
        .frame(maxHeight: 460)
        .background(Palette.floating)
        .clipShape(Radius.large.shape)
        .overlay { Radius.large.shape.strokeBorder(Palette.hairlineStrong, lineWidth: 1) }
        .task {
            await model.load()
            isFieldFocused = true
        }
    }

    private var field: some View {
        HStack(spacing: Spacing.sm + 2) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 13))
                .foregroundStyle(Palette.textTertiary)

            TextField("Search tasks, sessions, notes — or run a command", text: $model.query)
                .textFieldStyle(.plain)
                .font(.system(size: 16))
                .foregroundStyle(Palette.textPrimary)
                .focused($isFieldFocused)
                .onSubmit(activateSelection)
                .onExitCommand(perform: dismiss)
                // The arrows drive the list, not the caret. Without this Up and Down move
                // through the text field and the list never responds.
                .onKeyPress(.upArrow) { model.move(by: -1); return .handled }
                .onKeyPress(.downArrow) { model.move(by: 1); return .handled }

            Keycap("esc")
        }
        .padding(.horizontal, Spacing.lg)
        .frame(height: 50)
    }

    @ViewBuilder
    private var results: some View {
        if model.sections.isEmpty {
            Text(model.isLoading ? "Looking…" : "Nothing matches “\(model.query)”.")
                .font(Typography.cardBody)
                .foregroundStyle(Palette.textTertiary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, Spacing.lg)
                .padding(.vertical, Spacing.lg)
        } else {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: Spacing.hairline) {
                        ForEach(model.sections) { section in
                            SectionHeader(LocalizedStringKey(section.title))
                                .padding(.horizontal, Spacing.sm + 2)
                                .padding(.top, Spacing.sm + 2)
                                .padding(.bottom, Spacing.xs)

                            ForEach(section.items) { item in
                                PaletteRow(item: item, isSelected: model.selected == item)
                                    .id(item.id)
                                    .onTapGesture {
                                        model.select(item)
                                        activateSelection()
                                    }
                                    .onHover { hovering in
                                        // Hovering moves the highlight rather than adding a
                                        // second one: two highlights and Return becomes a guess.
                                        if hovering { model.select(item) }
                                    }
                            }
                        }
                    }
                    .padding(Spacing.sm)
                }
                .scrollBounceBehavior(.basedOnSize)
                .onChange(of: model.selected) { _, selected in
                    guard let selected else { return }
                    withAnimation(.easeOut(duration: 0.12)) {
                        proxy.scrollTo(selected.id, anchor: .center)
                    }
                }
            }
        }
    }

    private var legend: some View {
        HStack(spacing: Spacing.md + 2) {
            Text("↑↓ navigate")
            Text("⏎ open")
            Spacer(minLength: 0)
            Text("^[\(model.selection.flattened.count) result](inflect: true)")
        }
        .font(Typography.numericSmall)
        .foregroundStyle(Palette.textQuaternary)
        .padding(.horizontal, Spacing.md + 2)
        .padding(.vertical, Spacing.sm)
        .background(SwiftUI.Color.black.opacity(0.2))
    }

    private func activateSelection() {
        guard let selected = model.selected else { return }
        activate(selected.target)
    }
}

private struct PaletteRow: View {
    let item: PaletteItem
    let isSelected: Bool

    var body: some View {
        HStack(spacing: Spacing.sm + 2) {
            Image(systemName: symbol)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(isSelected ? SwiftUI.Color.white : tint)
                .frame(width: 14)

            VStack(alignment: .leading, spacing: 1) {
                Text(item.title)
                    .font(Typography.cardTitle)
                    .foregroundStyle(isSelected ? SwiftUI.Color.white : Palette.textPrimary)
                    .lineLimit(1)
                if !item.subtitle.isEmpty {
                    Text(item.subtitle)
                        .font(Typography.numericSmall)
                        .foregroundStyle(isSelected
                            ? SwiftUI.Color.white.opacity(0.75)
                            : Palette.textTertiary)
                        .lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if isSelected {
                Text("⏎ open")
                    .font(Typography.numericSmall)
                    .foregroundStyle(SwiftUI.Color.white.opacity(0.8))
            } else if let shortcut = item.shortcut {
                Keycap(shortcut)
            }
        }
        .padding(.horizontal, Spacing.sm + 2)
        .padding(.vertical, Spacing.sm + 1)
        .background(
            isSelected ? Palette.accent : SwiftUI.Color.clear,
            in: Radius.small.shape
        )
        .contentShape(Radius.small.shape)
    }

    private var symbol: String {
        // A command's symbol comes from the command itself, which lives on the target — the kind
        // only says which section the row is in.
        if case .command(let command) = item.target { return command.symbolName }
        switch item.kind {
        case .session(let state): return state.symbolName
        case .task: return "square.stack"
        case .note: return "text.alignleft"
        case .board: return "rectangle.grid.2x2"
        case .command: return "command"
        }
    }

    private var tint: SwiftUI.Color {
        if case .session(let state) = item.kind { return state.tint }
        return Palette.textTertiary
    }
}
