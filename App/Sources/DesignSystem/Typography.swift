import SwiftUI

/// The type roles every screen is built from.
///
/// Named for the job, not the size: `cardTitle` stays the card's title when the size changes,
/// where `.system(size: 13, weight: .semibold)` scattered across five files does not.
///
/// Numbers read against each other — token counts, durations, diff stats — are monospaced and
/// tabular, so a column of them does not shimmer as it updates.
enum Typography {
    /// The name of the thing the whole screen is about.
    static let screenTitle = Font.system(size: 22, weight: .semibold)
    /// The title of a panel or a sheet.
    static let panelTitle = Font.system(size: 17, weight: .semibold)
    /// The title in a toolbar or a pane header.
    static let paneTitle = Font.system(size: 15, weight: .semibold)
    /// Use through `SectionHeader`, which also applies the tracking and the casing.
    static let sectionHeader = Font.system(size: 11, weight: .semibold)
    static let cardTitle = Font.system(size: 13, weight: .semibold)
    static let cardBody = Font.system(size: 13)
    /// Timestamps, provenance, counts in prose — anything qualifying the line above it.
    static let metadata = Font.system(size: 11)
    /// A control's label.
    static let control = Font.system(size: 12)
    static let controlEmphasis = Font.system(size: 12, weight: .semibold)
    /// Figures compared against each other.
    static let numeric = Font.system(size: 12, design: .monospaced).monospacedDigit()
    static let numericSmall = Font.system(size: 10, design: .monospaced).monospacedDigit()
    /// The single big figure on a stat tile.
    static let numericLarge = Font.system(size: 24, weight: .semibold).monospacedDigit()
    /// Paths, branches, identifiers — anything the user might retype.
    static let code = Font.system(size: 12, design: .monospaced)
    static let codeSmall = Font.system(size: 11, design: .monospaced)
    /// A keyboard shortcut printed inside a control.
    static let keycap = Font.system(size: 10, design: .monospaced)
}
