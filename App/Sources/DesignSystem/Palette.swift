import SwiftUI

/// Every colour the app draws, in one place.
///
/// The values are literal rather than semantic (`.background.secondary` and friends) because the
/// design is a single dark appearance with a named four-step surface stack, and the system's
/// materials do not give that stack — two of them collapse onto the same grey in dark mode, and
/// the board loses the separation between a column and the cards inside it. `ASDTrackerApp`
/// pins the window to `.dark` for the same reason: these are dark values, not light ones.
///
/// `SwiftUI.Color` is spelled out throughout: `SwiftTerm` exports a `Color` of its own, and the
/// terminal views reach in here.
enum Palette {

    // MARK: - Surfaces
    //
    // Four steps, darkest to lightest, plus the two chrome surfaces. A view picks the one that
    // matches what it *is*; nothing composes a new grey out of an opacity.

    /// Behind everything a board or a list scrolls over.
    static let canvas = SwiftUI.Color(hex: 0x161618)
    /// The sidebar. A shade lighter than the chrome so the split is visible without a border.
    static let sidebar = SwiftUI.Color(hex: 0x1F1F21)
    /// Toolbars, panels, columns, status bars — the frame around the content.
    static let chrome = SwiftUI.Color(hex: 0x1C1C1E)
    /// Same value as `chrome`, named for content that is raised off the canvas rather than
    /// framing it: a grouped list, a stat tile.
    static let raised = SwiftUI.Color(hex: 0x1C1C1E)
    /// A card sitting inside a raised container.
    static let card = SwiftUI.Color(hex: 0x2C2C2E)
    /// Wells: the terminal, code blocks, the inside of a checklist box.
    static let sunken = SwiftUI.Color(hex: 0x09090A)
    /// A popover floating over a dimmed screen.
    static let floating = SwiftUI.Color(hex: 0x28282B)

    // MARK: - Lines

    /// The default border on every surface. Present on all of them, so a card keeps its edge
    /// where two surfaces happen to be close in value.
    static let hairline = SwiftUI.Color.white.opacity(0.07)
    /// Where a container has to read as lifted off the screen — a sheet, a popover.
    static let hairlineStrong = SwiftUI.Color.white.opacity(0.13)
    /// Between rows inside one box, where a full hairline would look like a stack of boxes.
    static let divider = SwiftUI.Color.white.opacity(0.055)

    // MARK: - Text

    static let textPrimary = SwiftUI.Color.white.opacity(0.92)
    static let textSecondary = SwiftUI.Color.white.opacity(0.72)
    /// Metadata: the line that qualifies the one above it.
    static let textTertiary = SwiftUI.Color.white.opacity(0.46)
    /// Counts and hints that should be findable but never read first.
    static let textQuaternary = SwiftUI.Color.white.opacity(0.32)

    // MARK: - Fills

    /// The soft grey behind a secondary control.
    static let controlFill = SwiftUI.Color.white.opacity(0.06)
    static let controlFillHover = SwiftUI.Color.white.opacity(0.10)
    /// A segmented control's selected segment.
    static let selectedSegment = SwiftUI.Color.white.opacity(0.14)

    // MARK: - Accent

    static let accent = SwiftUI.Color(hex: 0x0A84FF)
    /// The accent as a foreground on a dark fill, where the pure accent is too dim to read.
    static let accentText = SwiftUI.Color(hex: 0x4DA3FF)

    // MARK: - Status
    //
    // Six meanings, six colours. `SessionStateAppearance` maps a `SessionState` onto these; no
    // view picks one directly, or the board and the panels drift into disagreeing about what a
    // session is doing.

    static let idle = SwiftUI.Color(hex: 0x98989D)
    static let running = SwiftUI.Color(hex: 0x30D158)
    /// Something is waiting on a person. The one colour allowed to interrupt.
    static let attention = SwiftUI.Color(hex: 0xFF9F0A)
    static let review = SwiftUI.Color(hex: 0x0A84FF)
    static let failure = SwiftUI.Color(hex: 0xFF453A)
    /// Finished and no longer asking for anything.
    static let settled = SwiftUI.Color(hex: 0x8E8E93)

    /// The one soft backing for a status colour.
    ///
    /// There used to be three opacities in the views for exactly this — 0.10, 0.12 and 0.15 —
    /// which is why the same chip looked like two different chips on two screens. One function,
    /// one value.
    static func statusFill(_ tint: SwiftUI.Color) -> SwiftUI.Color { tint.opacity(0.16) }
    /// A banner or a callout tinted by a status: fainter than a chip because it is much larger.
    static func softFill(_ tint: SwiftUI.Color) -> SwiftUI.Color { tint.opacity(0.11) }
    /// The border that goes with `softFill`.
    static func softStroke(_ tint: SwiftUI.Color) -> SwiftUI.Color { tint.opacity(0.24) }

    // MARK: - Project accents

    /// Deterministically indexed by `Accent`, never by `hashValue` — Swift's hashing is seeded
    /// per process, so a project picked out of this by `hashValue` changes colour every launch.
    static let projectAccents: [SwiftUI.Color] = [
        SwiftUI.Color(hex: 0x0A84FF),
        SwiftUI.Color(hex: 0xBF5AF2),
        SwiftUI.Color(hex: 0xFF375F),
        SwiftUI.Color(hex: 0xFF9F0A),
        SwiftUI.Color(hex: 0x30D158),
        SwiftUI.Color(hex: 0x64D2FF),
    ]

    // MARK: - Diff

    static let added = SwiftUI.Color(hex: 0x30D158)
    static let removed = SwiftUI.Color(hex: 0xFF453A)
}

extension SwiftUI.Color {
    /// `0xRRGGBB`. Hex because that is how the design states them, and a round trip through
    /// decimal components is a transcription error waiting to happen.
    init(hex: UInt32) {
        self.init(
            .sRGB,
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255,
            opacity: 1
        )
    }
}
