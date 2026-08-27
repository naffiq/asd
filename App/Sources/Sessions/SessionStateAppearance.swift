import ASDCore
import SwiftUI

/// The one place a session state becomes a name, a symbol and a colour.
///
/// The chips on a board card and the badge in the panels have to agree: the same session shown
/// green on the board and orange in the inspector reads as two different sessions. Spec §10 asks
/// for the card's colour to be the state's colour, which only means anything if there is exactly
/// one mapping.
///
/// The symbol is load-bearing, not decoration — colour only reinforces it. `running` and
/// `waitingInput` are the two this app can least afford to blur, and they are green and orange.
///
/// `SwiftUI.Color` is spelled out because `SwiftTerm` exports a `Color` of its own, and the
/// terminal views that use this file import it.
extension SessionState {
    var displayName: String {
        switch self {
        case .starting: "Starting"
        case .running: "Running"
        // "Needs you", not "Waiting": waiting is what a queue does, and this is a person being
        // asked a question.
        case .waitingInput: "Needs you"
        case .resumable: "Resumable"
        case .ended: "Ended"
        case .failed: "Failed"
        }
    }

    var symbolName: String {
        switch self {
        case .starting: "circle.dotted"
        case .running: "play.fill"
        case .waitingInput: "exclamationmark"
        case .resumable: "diamond.fill"
        case .ended: "checkmark"
        case .failed: "xmark"
        }
    }

    /// Spec §7 leans on these: something waiting for a person has to stand out from something
    /// merely running.
    var tint: SwiftUI.Color {
        switch self {
        case .starting: Palette.idle
        case .running: Palette.running
        case .waitingInput: Palette.attention
        case .resumable: Palette.review
        case .ended: Palette.settled
        case .failed: Palette.failure
        }
    }

    /// How loudly a card in this state asks to be looked at.
    ///
    /// A running agent gets a ring; one waiting on a person gets a ring *and* the quote of what
    /// it asked. Everything else is a plain card — a board where every card glows says nothing.
    var boardEmphasis: SwiftUI.Color? {
        switch self {
        case .running: Palette.running
        case .waitingInput: Palette.attention
        case .failed: Palette.failure
        case .resumable: Palette.review
        case .starting, .ended: nil
        }
    }

    /// Sort key for "who needs you first" — the order All Sessions and the board footer use.
    /// Not the declaration order: `starting` is early in the lifecycle and last in urgency.
    var urgency: Int {
        switch self {
        case .waitingInput: 0
        case .failed: 1
        case .running: 2
        case .starting: 3
        case .resumable: 4
        case .ended: 5
        }
    }
}
