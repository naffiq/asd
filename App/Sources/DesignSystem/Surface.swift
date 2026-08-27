import SwiftUI

/// Which step of the surface stack a view sits on.
///
/// Naming the step rather than the colour is what keeps the stack legible: a card is `.card`
/// wherever it appears, and moving it from the board into a panel does not become an occasion to
/// pick a new grey.
enum SurfaceLevel {
    case canvas
    case sidebar
    case chrome
    case raised
    case card
    case sunken
    case floating

    var fill: SwiftUI.Color {
        switch self {
        case .canvas: Palette.canvas
        case .sidebar: Palette.sidebar
        case .chrome: Palette.chrome
        case .raised: Palette.raised
        case .card: Palette.card
        case .sunken: Palette.sunken
        case .floating: Palette.floating
        }
    }
}

extension View {
    /// A rounded surface with the standard hairline.
    ///
    /// The border is not optional decoration: `raised` and `card` are close enough in value that
    /// a card laid on a raised container disappears without it.
    func surface(
        _ level: SurfaceLevel,
        radius: Radius,
        stroke: SwiftUI.Color = Palette.hairline
    ) -> some View {
        background(level.fill, in: radius.shape)
            .overlay { radius.shape.strokeBorder(stroke, lineWidth: 1) }
    }

    /// A surface with no corners of its own — full-bleed chrome: a toolbar, a sidebar, a pane.
    func surface(_ level: SurfaceLevel) -> some View {
        background(level.fill)
    }

    /// The selection or drop-target ring. Drawn inside the bounds so it never nudges layout.
    func focusRing(_ tint: SwiftUI.Color, radius: Radius, width: CGFloat = 2) -> some View {
        overlay { radius.shape.strokeBorder(tint, lineWidth: width) }
    }

    /// A tinted callout: a banner, an inline explanation, a status-coloured box.
    func softCallout(_ tint: SwiftUI.Color, radius: Radius = .medium) -> some View {
        background(Palette.softFill(tint), in: radius.shape)
            .overlay { radius.shape.strokeBorder(Palette.softStroke(tint), lineWidth: 1) }
    }
}

/// A one-pixel rule between rows inside a single box.
///
/// `Divider()` picks up the system separator colour, which in this appearance is heavy enough to
/// cut a grouped list into a stack of separate boxes.
struct Hairline: View {
    var color: SwiftUI.Color = Palette.divider

    var body: some View {
        Rectangle()
            .fill(color)
            .frame(height: 1)
    }
}
