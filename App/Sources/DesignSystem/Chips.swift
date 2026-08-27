import ASDCore
import SwiftUI

/// A small label with a symbol, in a status colour on its own soft backing.
///
/// The symbol is not decoration. Someone who cannot separate green from orange gets nothing at
/// all from a chip that is only a coloured word, and "running" and "needs you" are precisely the
/// two this app must never blur. Colour reinforces; the symbol carries.
struct StatusChip: View {
    enum Size {
        /// Inside a card, where the chip is one detail among several.
        case small
        /// In a header or a row, where the chip is the first thing to read.
        case medium

        var height: CGFloat {
            switch self {
            case .small: 20
            case .medium: 24
            }
        }

        var font: Font {
            switch self {
            case .small: Font.system(size: 11, weight: .semibold)
            case .medium: Font.system(size: 12, weight: .medium)
            }
        }
    }

    let symbol: String
    let title: String
    let tint: SwiftUI.Color
    var size: Size = .small
    /// Running work pulses; everything else holds still. A screen where several things breathe
    /// at once has no way left to say "this one is moving".
    var isAnimated = false

    @State private var isPulsing = false

    var body: some View {
        HStack(spacing: Spacing.xs + 1) {
            Image(systemName: symbol)
                .font(.system(size: size == .small ? 9 : 10, weight: .bold))
                .opacity(isAnimated && isPulsing ? 0.35 : 1)
                .animation(
                    isAnimated
                        ? .easeInOut(duration: 0.8).repeatForever(autoreverses: true)
                        : nil,
                    value: isPulsing
                )
            Text(title)
        }
        .font(size.font)
        .foregroundStyle(tint)
        .padding(.horizontal, Spacing.sm)
        .frame(height: size.height)
        .background(Palette.statusFill(tint), in: Radius.small.shape)
        .onAppear { if isAnimated { isPulsing = true } }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(title)
    }
}

extension StatusChip {
    /// The chip for a session, so no caller has to assemble one from a state.
    init(state: SessionState, size: Size = .small) {
        self.init(
            symbol: state.symbolName,
            title: state.displayName,
            tint: state.tint,
            size: size,
            isAnimated: state.expectsLiveProcess
        )
    }
}

/// A neutral tag: a path, a branch, a file count — a fact about the card, not its status.
///
/// Deliberately grey. Every tag in a status colour is one less colour available for the two
/// states that actually need to interrupt someone.
struct MetaChip: View {
    let symbol: String?
    let text: String
    var tint: SwiftUI.Color = Palette.textSecondary
    var fill: SwiftUI.Color = Palette.controlFill

    init(
        _ text: String,
        symbol: String? = nil,
        tint: SwiftUI.Color = Palette.textSecondary,
        fill: SwiftUI.Color = Palette.controlFill
    ) {
        self.text = text
        self.symbol = symbol
        self.tint = tint
        self.fill = fill
    }

    var body: some View {
        HStack(spacing: Spacing.xs) {
            if let symbol {
                Image(systemName: symbol).font(.system(size: 9))
            }
            Text(text)
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .font(Typography.numericSmall)
        .foregroundStyle(tint)
        .padding(.horizontal, Spacing.sm - 1)
        .frame(height: 20)
        .background(fill, in: Radius.small.shape)
    }
}

/// How many things are in the thing this sits next to. Never the point of the row.
struct CountBadge: View {
    let count: Int
    var tint: SwiftUI.Color = Palette.textQuaternary

    var body: some View {
        Text("\(count)")
            .font(Typography.numeric)
            .foregroundStyle(tint)
    }
}

/// A keyboard shortcut printed inside a control, so the shortcut is learned from the button
/// rather than from a menu nobody opens.
struct Keycap: View {
    let text: String
    var onAccent = false

    init(_ text: String, onAccent: Bool = false) {
        self.text = text
        self.onAccent = onAccent
    }

    var body: some View {
        Text(text)
            .font(Typography.keycap)
            .foregroundStyle(onAccent ? SwiftUI.Color.white.opacity(0.75) : Palette.textQuaternary)
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .background(
                SwiftUI.Color.white.opacity(onAccent ? 0.16 : 0.07),
                in: RoundedRectangle(cornerRadius: 4, style: .continuous)
            )
    }
}

/// The uppercase rule above a group.
///
/// Tracking and casing live here rather than at every call site, because a section header that
/// is uppercase on four screens and title-case on the fifth is how a screen stops looking like
/// part of the same app.
struct SectionHeader: View {
    private let text: Text
    var tint: SwiftUI.Color = Palette.textTertiary

    init(_ title: LocalizedStringKey, tint: SwiftUI.Color = Palette.textTertiary) {
        self.text = Text(title)
        self.tint = tint
    }

    /// For a heading that *is* user data — a column's name. Running it through
    /// `LocalizedStringKey` would put a person's own words in the string catalogue.
    init(verbatim title: String, tint: SwiftUI.Color = Palette.textTertiary) {
        self.text = Text(verbatim: title)
        self.tint = tint
    }

    var body: some View {
        text
            .font(Typography.sectionHeader)
            .tracking(0.7)
            .textCase(.uppercase)
            .foregroundStyle(tint)
    }
}
