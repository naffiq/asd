import ASDCore
import SwiftUI

/// The one place a session state becomes a name, a symbol and a colour.
///
/// The chips on a board card and the badge in the panels have to agree: the same session shown
/// green on the board and orange in the inspector reads as two different sessions. Spec §10 asks
/// for the card's colour to be the state's colour, which only means anything if there is exactly
/// one mapping.
///
/// `SwiftUI.Color` is spelled out because `SwiftTerm` exports a `Color` of its own, and the
/// terminal views that use this file import it.
extension SessionState {
    var displayName: String {
        switch self {
        case .starting: "Starting"
        case .running: "Running"
        case .waitingInput: "Waiting for you"
        case .resumable: "Resumable"
        case .ended: "Ended"
        case .failed: "Failed"
        }
    }

    var symbolName: String {
        switch self {
        case .starting: "circle.dotted"
        case .running: "play.circle.fill"
        case .waitingInput: "exclamationmark.bubble.fill"
        case .resumable: "pause.circle"
        case .ended: "checkmark.circle"
        case .failed: "xmark.octagon.fill"
        }
    }

    /// Spec §7 leans on these: something waiting for a person has to stand out from something
    /// merely running.
    var tint: SwiftUI.Color {
        switch self {
        case .starting: .secondary
        case .running: .green
        case .waitingInput: .orange
        case .resumable: .blue
        case .ended: .secondary
        case .failed: .red
        }
    }
}
