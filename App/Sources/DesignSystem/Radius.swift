import SwiftUI

/// Three corner radii, continuous.
///
/// The views had 7, 8, 10 and 12 in circulation for one idea. Three steps is enough: a control,
/// a card, a container. A `RoundedRectangle(cornerRadius:)` with a literal is what this replaces.
enum Radius {
    /// Chips, pills, buttons, list rows — anything the pointer treats as one control.
    case small
    /// Cards, and the boxes that hold a group of rows.
    case medium
    /// Columns, sheets and panels — the containers other surfaces sit inside.
    case large

    var value: CGFloat {
        switch self {
        case .small: 6
        case .medium: 10
        case .large: 16
        }
    }

    /// `.continuous` throughout: a circular corner beside a continuous one reads as a mistake,
    /// and macOS draws its own chrome continuous.
    var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: value, style: .continuous)
    }
}
