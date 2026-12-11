import AppKit
import SwiftUI

@MainActor
final class PromptPanelController {
    private var panel: NSPanel?
    private let onSubmit: (String) -> Void
    private let onCancel: () -> Void

    init(onSubmit: @escaping (String) -> Void, onCancel: @escaping () -> Void) {
        self.onSubmit = onSubmit
        self.onCancel = onCancel
    }

    func show(
        placeholder: String = "Ask about anything on this screen",
        showsAnswerOverride: Bool = false
    ) {
        let size = CGSize(width: showsAnswerOverride ? 480 : 392, height: 64)
        let cursor = NSEvent.mouseLocation
        let screen = screenContaining(cursor)
        let visible = screen?.visibleFrame ?? NSScreen.main?.visibleFrame ?? .zero
        let origin = CGPoint(
            x: min(max(cursor.x + 26, visible.minX + 8), visible.maxX - size.width - 8),
            y: min(max(cursor.y - size.height - 18, visible.minY + 8), visible.maxY - size.height - 8)
        )

        let panel = PromptPanel(
            contentRect: CGRect(origin: origin, size: size),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        // The overlay takes the pointer at screen-saver level while an
        // interaction is open, so the composer has to float one level above
        // it for the text field to keep receiving clicks and typing.
        panel.level = NSWindow.Level(rawValue: OverlayController.overlayLevel.rawValue + 1)
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        panel.contentView = NSHostingView(rootView: PromptView(
            placeholder: placeholder,
            showsAnswerOverride: showsAnswerOverride,
            onSubmit: { [weak self] question in
                self?.dismiss()
                self?.onSubmit(question)
            },
            onCancel: { [weak self] in
                self?.dismiss()
                self?.onCancel()
            }
        ))

        self.panel?.close()
        self.panel = panel
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
    }

    func dismiss() {
        panel?.close()
        panel = nil
    }
}

private final class PromptPanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

private struct PromptView: View {
    @State private var question = ""
    @FocusState private var focused: Bool

    let placeholder: String
    let showsAnswerOverride: Bool
    let onSubmit: (String) -> Void
    let onCancel: () -> Void

    private var trimmed: String { question.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        HStack(spacing: DS.Spacing.md) {
            Image(systemName: "text.bubble.fill")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(DS.Colors.accentText)
                .frame(width: 32, height: 32)
                .background(DS.Colors.accent.opacity(0.16), in: Circle())

            TextField(placeholder, text: $question)
                .textFieldStyle(.plain)
                .font(.system(size: 14, weight: .regular))
                .foregroundStyle(DS.Colors.textPrimary)
                .focused($focused)
                .onSubmit(submit)
                .accessibilityLabel("Question about the screen")

            if showsAnswerOverride {
                Button("Show me") { onSubmit("show me") }
                    .buttonStyle(.plain)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(DS.Colors.textSecondary)
                    .accessibilityHint("Shows the full answer with an explanation")
            }

            Button(action: submit) {
                HStack(spacing: DS.Spacing.xs) {
                    Text("Ask")
                    Image(systemName: "arrow.up")
                }
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(trimmed.isEmpty ? DS.Colors.disabledText : DS.Colors.textOnAccent)
                .padding(.horizontal, 11)
                .frame(height: 32)
                .background(
                    trimmed.isEmpty ? DS.Colors.disabledBackground : DS.Colors.accent,
                    in: RoundedRectangle(cornerRadius: DS.CornerRadius.medium, style: .continuous)
                )
            }
            .buttonStyle(.plain)
            .disabled(trimmed.isEmpty)
            .accessibilityLabel("Ask")
        }
        .padding(.horizontal, DS.Spacing.md)
        .frame(width: showsAnswerOverride ? 480 : 392, height: 64)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(DS.Colors.surface1.opacity(0.97))
                .overlay {
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .stroke(DS.Colors.borderStrong.opacity(0.8), lineWidth: 1)
                }
                .shadow(color: .black.opacity(0.38), radius: 18, y: 8)
        )
        .onAppear { focused = true }
        .onExitCommand(perform: onCancel)
    }

    private func submit() {
        guard !trimmed.isEmpty else { return }
        onSubmit(String(trimmed.prefix(1000)))
    }
}
