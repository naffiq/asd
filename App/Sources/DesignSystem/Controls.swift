import SwiftUI

// MARK: - Button styles
//
// Three weights, and the rule for picking one: there is exactly one primary action on a screen,
// tinted actions belong to a status, and everything else is soft. A screen with two filled blue
// buttons has not decided what it is for.

/// The one action a screen exists to perform.
struct PrimaryButtonStyle: ButtonStyle {
    var height: CGFloat = 28
    var tint: SwiftUI.Color = Palette.accent
    /// The foreground on top of `tint`. Dark on the light status colours, where white text on
    /// green or orange is unreadable at 12pt.
    var foreground: SwiftUI.Color = .white

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(Typography.controlEmphasis)
            .foregroundStyle(foreground)
            .padding(.horizontal, Spacing.md + 2)
            .frame(height: height)
            .background(tint.opacity(configuration.isPressed ? 0.78 : 1), in: Radius.small.shape)
            .contentShape(Radius.small.shape)
    }
}

/// Everything that is not the primary action but is still a button.
struct SoftButtonStyle: ButtonStyle {
    var height: CGFloat = 28
    var tint: SwiftUI.Color = Palette.textSecondary

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(Typography.control)
            .foregroundStyle(tint)
            .padding(.horizontal, Spacing.sm + 2)
            .frame(height: height)
            .background(
                configuration.isPressed ? Palette.controlFillHover : Palette.controlFill,
                in: Radius.small.shape
            )
            .overlay { Radius.small.shape.strokeBorder(Palette.hairline, lineWidth: 1) }
            .contentShape(Radius.small.shape)
    }
}

/// An action that belongs to a status — "Start agent", "Review diff", "Answer". Reads as that
/// status without competing with the screen's primary button.
struct TintedButtonStyle: ButtonStyle {
    let tint: SwiftUI.Color
    var height: CGFloat = 22

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(Typography.controlEmphasis)
            .foregroundStyle(tint)
            .padding(.horizontal, Spacing.sm)
            .frame(height: height)
            .background(
                tint.opacity(configuration.isPressed ? 0.26 : 0.16),
                in: Radius.small.shape
            )
            .contentShape(Radius.small.shape)
    }
}

/// A link-weight action inside a panel: "+ Add path", "View diff", "Compact".
struct GhostButtonStyle: ButtonStyle {
    var tint: SwiftUI.Color = Palette.accent

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(Typography.controlEmphasis)
            .foregroundStyle(tint.opacity(configuration.isPressed ? 0.6 : 1))
            .contentShape(.rect)
    }
}

/// The dashed "+ Add card" / "+ Add column" affordance: a placeholder for a thing that is not
/// there yet, which is why it is an outline rather than a filled control.
struct AddSlotButtonStyle: ButtonStyle {
    var height: CGFloat = 34

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(Typography.control)
            .foregroundStyle(configuration.isPressed ? Palette.textSecondary : Palette.textTertiary)
            .frame(maxWidth: .infinity)
            .frame(height: height)
            .background(
                configuration.isPressed ? Palette.controlFill : SwiftUI.Color.clear,
                in: Radius.medium.shape
            )
            .overlay {
                Radius.medium.shape
                    .strokeBorder(
                        SwiftUI.Color.white.opacity(0.12),
                        style: StrokeStyle(lineWidth: 1, dash: [4, 3])
                    )
            }
            .contentShape(Radius.medium.shape)
    }
}

// MARK: - Composites

/// A figure and what it counts. Four across the top of All Sessions, three on the project home.
struct StatTile: View {
    let title: LocalizedStringKey
    let value: String
    var symbol: String?
    /// A tinted tile is a tile that wants something from you. At most one per row.
    var tint: SwiftUI.Color?

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.xs - 1) {
            HStack(spacing: Spacing.xs + 2) {
                if let symbol {
                    Image(systemName: symbol).font(.system(size: 9, weight: .bold))
                }
                Text(title)
            }
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(tint ?? Palette.textTertiary)

            Text(value)
                .font(Typography.numericLarge)
                .foregroundStyle(Palette.textPrimary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, Spacing.md + 2)
        .padding(.vertical, Spacing.md)
        .modifier(StatTileBackground(tint: tint))
    }
}

private struct StatTileBackground: ViewModifier {
    let tint: SwiftUI.Color?

    func body(content: Content) -> some View {
        if let tint {
            content.softCallout(tint)
        } else {
            content.surface(.raised, radius: .medium)
        }
    }
}

/// A setting: what it does, what that means, and the switch.
///
/// The explanation is not optional. "Stop at 90% of the context window" is a sentence only its
/// author understands; "offers to compact instead of silently truncating" is the reason someone
/// would turn it on.
struct SettingRow: View {
    let title: LocalizedStringKey
    let explanation: LocalizedStringKey
    @Binding var isOn: Bool

    var body: some View {
        HStack(alignment: .center, spacing: Spacing.md) {
            VStack(alignment: .leading, spacing: Spacing.hairline) {
                Text(title)
                    .font(Typography.control)
                    .foregroundStyle(Palette.textPrimary)
                Text(explanation)
                    .font(.system(size: 10))
                    .foregroundStyle(Palette.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Toggle("", isOn: $isOn)
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
                // Green, not the accent: "on" here means something is running or protected, and
                // the accent is already the colour of the screen's primary action.
                .tint(Palette.running)
        }
        .padding(.horizontal, Spacing.md)
        .padding(.vertical, Spacing.md - 1)
        .surface(.card, radius: .medium)
    }
}

/// The segmented control used in panel headers — Details / Context / Activity, Active / History.
struct SegmentedTabs<Value: Hashable>: View {
    let options: [(value: Value, title: LocalizedStringKey)]
    @Binding var selection: Value

    var body: some View {
        HStack(spacing: Spacing.hairline) {
            ForEach(options, id: \.value) { option in
                Button {
                    selection = option.value
                } label: {
                    Text(option.title)
                        .font(selection == option.value
                            ? Typography.controlEmphasis
                            : Typography.control)
                        .foregroundStyle(selection == option.value
                            ? Palette.textPrimary
                            : Palette.textTertiary)
                        .frame(maxWidth: .infinity)
                        .frame(height: 22)
                        .background(
                            selection == option.value
                                ? Palette.selectedSegment
                                : SwiftUI.Color.clear,
                            in: Radius.small.shape
                        )
                        .contentShape(Radius.small.shape)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(Spacing.hairline)
        .background(Palette.controlFill, in: Radius.small.shape)
    }
}

/// A progress bar for a proportion — how full a context window is, how far a run has got.
///
/// Three points tall and unlabelled on purpose: it sits under a line of text that already says
/// the number, and a bar that competes with its own caption is read twice.
struct ProportionBar: View {
    /// Clamped, because a ratio computed from live counters goes out of range before it settles.
    let fraction: Double
    var tint: SwiftUI.Color = Palette.running
    var height: CGFloat = 3

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                Capsule().fill(SwiftUI.Color.white.opacity(0.09))
                Capsule()
                    .fill(tint)
                    .frame(width: geometry.size.width * min(max(fraction, 0), 1))
            }
        }
        .frame(height: height)
    }
}
