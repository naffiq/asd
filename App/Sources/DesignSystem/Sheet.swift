import SwiftUI

/// The shape every sheet in the app takes.
///
/// One column, one primary action, Return confirms, Escape cancels. Sheets in this app ask for a
/// decision and then get out of the way; the moment one grows a second column it has stopped
/// being a decision and become a screen.
struct SheetFrame<Content: View>: View {
    let title: LocalizedStringKey
    /// What the decision costs, or what can still be changed afterwards. Not a restatement of
    /// the title — a sheet whose subtitle repeats its heading has wasted the only line the
    /// reader was going to read.
    let explanation: LocalizedStringKey?
    let confirmTitle: LocalizedStringKey
    var cancelTitle: LocalizedStringKey = "Cancel"
    var isConfirmEnabled = true
    var isDestructive = false
    /// A failure that leaves the sheet open. Without it, the button simply appears to do nothing.
    var error: String?
    let cancel: () -> Void
    let confirm: () async -> Void
    @ViewBuilder let content: Content

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: Spacing.sm - 2) {
                Text(title)
                    .font(Typography.panelTitle)
                    .foregroundStyle(Palette.textPrimary)
                if let explanation {
                    Text(explanation)
                        .font(Typography.control)
                        .foregroundStyle(Palette.textTertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, Spacing.xl)
            .padding(.top, Spacing.xl - 4)
            .padding(.bottom, Spacing.lg)

            ScrollView {
                VStack(alignment: .leading, spacing: Spacing.lg + 2) {
                    content
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, Spacing.xl)
                .padding(.bottom, Spacing.lg)
            }
            .scrollBounceBehavior(.basedOnSize)

            if let error {
                HStack(alignment: .top, spacing: Spacing.sm) {
                    Image(systemName: "exclamationmark.triangle")
                        .font(.system(size: 11))
                        .foregroundStyle(Palette.failure)
                    Text(error)
                        .font(Typography.metadata)
                        .foregroundStyle(Palette.textSecondary)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, Spacing.xl)
                .padding(.vertical, Spacing.sm + 2)
                .background(Palette.softFill(Palette.failure))
            }

            HStack(spacing: Spacing.sm + 2) {
                Spacer(minLength: 0)
                Button(cancelTitle, action: cancel)
                    .buttonStyle(SoftButtonStyle(height: 30))
                    .keyboardShortcut(.cancelAction)
                Button {
                    Task { await confirm() }
                } label: {
                    HStack(spacing: Spacing.sm - 1) {
                        Text(confirmTitle)
                        Keycap("⏎", onAccent: true)
                    }
                }
                .buttonStyle(PrimaryButtonStyle(
                    height: 30,
                    tint: isDestructive ? Palette.failure : Palette.accent
                ))
                .keyboardShortcut(.defaultAction)
                .disabled(!isConfirmEnabled)
                .opacity(isConfirmEnabled ? 1 : 0.45)
            }
            .padding(.horizontal, Spacing.xl)
            .padding(.vertical, Spacing.md + 2)
            .surface(.chrome)
            .overlay(alignment: .top) { Hairline(color: Palette.hairline) }
        }
        .frame(width: 480)
        .frame(maxHeight: 620)
        .background(Palette.sidebar)
    }
}

/// One labelled thing to fill in or decide.
struct SheetField<Content: View>: View {
    let title: LocalizedStringKey
    @ViewBuilder let content: Content

    init(_ title: LocalizedStringKey, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.sm - 1) {
            SectionHeader(title)
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// A read-only fact inside a sheet: what a name resolved to, which branch will be made.
struct SheetFact: View {
    let label: LocalizedStringKey
    let value: String

    init(_ label: LocalizedStringKey, value: String) {
        self.label = label
        self.value = value
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Spacing.md) {
            Text(label)
                .font(Typography.control)
                .foregroundStyle(Palette.textTertiary)
            Spacer(minLength: Spacing.sm)
            Text(value)
                .font(Typography.codeSmall)
                .foregroundStyle(Palette.textPrimary)
                .textSelection(.enabled)
                .multilineTextAlignment(.trailing)
                .lineLimit(2)
                .truncationMode(.head)
        }
    }
}

/// The one text field style used in sheets and panels.
struct SheetTextField: View {
    let prompt: LocalizedStringKey
    @Binding var text: String
    var font: Font = Typography.cardBody
    var isFocused = false
    var onSubmit: () -> Void = {}

    var body: some View {
        TextField(prompt, text: $text)
            .textFieldStyle(.plain)
            .font(font)
            .foregroundStyle(Palette.textPrimary)
            .padding(.horizontal, Spacing.sm + 2)
            .frame(height: 32)
            .surface(.sunken, radius: .small, stroke: isFocused ? Palette.accent : Palette.hairline)
            .onSubmit(onSubmit)
    }
}

/// A pickable card: "Delivery flow" vs "Empty", one Jira board vs another.
///
/// A radio button with a paragraph beside it is the same control, drawn so the paragraph looks
/// like fine print. Here the explanation is the thing being chosen between.
struct ChoiceCard: View {
    let title: LocalizedStringKey
    let explanation: LocalizedStringKey
    let isSelected: Bool
    let select: () -> Void

    var body: some View {
        Button(action: select) {
            VStack(alignment: .leading, spacing: Spacing.xs - 1) {
                Text(title)
                    .font(Typography.controlEmphasis)
                    .foregroundStyle(Palette.textPrimary)
                Text(explanation)
                    .font(.system(size: 10))
                    .foregroundStyle(Palette.textTertiary)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(Spacing.md - 1)
            .background(
                isSelected ? Palette.accent.opacity(0.14) : Palette.card,
                in: Radius.medium.shape
            )
            .overlay {
                Radius.medium.shape.strokeBorder(
                    isSelected ? Palette.accent.opacity(0.5) : Palette.hairline,
                    lineWidth: 1
                )
            }
            .contentShape(Radius.medium.shape)
        }
        .buttonStyle(.plain)
    }
}
