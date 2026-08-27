import CoreGraphics

/// The spacing scale, base 4.
///
/// Before this existed the views used sixteen distinct paddings, and 10 and 12 both meant
/// "card inset" — the same intent written twice, drifting apart every time one screen was
/// touched and the other was not. A literal in a `.padding()` anywhere in `App/Sources` is a
/// value that has escaped this scale; if none of these fits, the scale is wrong, not the site.
///
/// 18 and 28 round down. Optical adjustments belong to the component, not to the scale.
enum Spacing {
    /// Separator thickness, and the gap that only has to prove two things are not touching.
    static let hairline: CGFloat = 2
    static let xs: CGFloat = 4
    static let sm: CGFloat = 8
    /// The card inset. Chips, rows and cards all sit on this.
    static let md: CGFloat = 12
    static let lg: CGFloat = 16
    static let xl: CGFloat = 24
    static let xxl: CGFloat = 32
}
