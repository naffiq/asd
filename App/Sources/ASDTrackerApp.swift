import ASDApp
import SwiftUI

@main
struct ASDTrackerApp: App {
    @State private var launch = LaunchState.loading

    var body: some Scene {
        WindowGroup {
            Group {
                switch launch {
                case .loading:
                    ProgressView().task { launch = LaunchState.start() }
                case .ready(let services):
                    RootView(services: services)
                case .failed(let message):
                    LaunchFailureView(message: message)
                }
            }
            .frame(minWidth: 960, minHeight: 600)
            // The design is a single dark appearance with a named four-step surface stack, and
            // the stack does not survive being reinterpreted in light mode — two of its greys
            // collapse onto the same value and a card stops being visible against its column.
            // A light palette is a design decision, not a mechanical inversion of this one.
            .preferredColorScheme(.dark)
            .tint(Palette.accent)
        }
        .windowToolbarStyle(.unified)
        .commands {
            CommandGroup(replacing: .newItem) {}
            CommandGroup(after: .toolbar) {
                Button("Find Anything…") {
                    NotificationCenter.default.post(name: .asdOpenCommandPalette, object: nil)
                }
                .keyboardShortcut("k", modifiers: .command)
            }
            CommandGroup(after: .saveItem) {
                Button("Close Tab by Policy") {
                    NotificationCenter.default.post(name: .asdCloseTabByPolicy, object: nil)
                }
                .keyboardShortcut("w", modifiers: [.option, .command])
            }
        }
    }
}

extension Notification.Name {
    /// ⌥⌘W. Menu commands live on the scene, the tab list lives in the window, so the two are
    /// joined by a notification rather than by threading state through the whole app.
    static let asdCloseTabByPolicy = Notification.Name("dev.naffiq.asd.closeTabByPolicy")

    /// ⌘K. Same reason as above: the command lives on the scene, the palette lives in the
    /// window, and a notification is what joins them without threading state through the app.
    static let asdOpenCommandPalette = Notification.Name("dev.naffiq.asd.openCommandPalette")
}

private enum LaunchState {
    case loading
    case ready(AppServices)
    case failed(String)

    @MainActor
    static func start() -> LaunchState {
        do {
            return .ready(try AppServices.live())
        } catch {
            return .failed(String(describing: error))
        }
    }
}

/// Opening the database is the one thing that can stop the app before it has any UI to report
/// with, so it gets an explicit screen rather than a crash.
private struct LaunchFailureView: View {
    let message: String

    var body: some View {
        ContentUnavailableView {
            Label("ASD could not start", systemImage: "exclamationmark.triangle")
        } description: {
            Text("The local database could not be opened.\n\n\(message)")
                .textSelection(.enabled)
        }
    }
}
