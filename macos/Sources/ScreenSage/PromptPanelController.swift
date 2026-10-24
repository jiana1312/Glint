import AppKit
import SwiftUI

@MainActor
final class PromptPanelController {
    private var panel: NSPanel?
    private let onSubmit: (String) -> Void

    init(onSubmit: @escaping (String) -> Void) {
        self.onSubmit = onSubmit
    }

    func show() {
        let size = CGSize(width: 336, height: 56)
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
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        panel.contentView = NSHostingView(rootView: PromptView(
            onSubmit: { [weak self] question in
                self?.dismiss()
                self?.onSubmit(question)
            },
            onCancel: { [weak self] in self?.dismiss() }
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

    let onSubmit: (String) -> Void
    let onCancel: () -> Void

    private var trimmed: String { question.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "sparkles")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Color(red: 51 / 255, green: 128 / 255, blue: 1))
                .frame(width: 32, height: 32)
                .background(.white.opacity(0.08), in: Circle())

            TextField("Ask about this screen…", text: $question)
                .textFieldStyle(.plain)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.white)
                .focused($focused)
                .onSubmit(submit)
                .accessibilityLabel("Question about the screen")

            Button(action: submit) {
                Image(systemName: "arrow.up")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 32, height: 32)
                    .background(
                        trimmed.isEmpty
                            ? Color.white.opacity(0.1)
                            : Color(red: 51 / 255, green: 128 / 255, blue: 1),
                        in: Circle()
                    )
            }
            .buttonStyle(.plain)
            .disabled(trimmed.isEmpty)
            .accessibilityLabel("Ask")
        }
        .padding(.horizontal, 10)
        .frame(width: 336, height: 56)
        .background(
            Capsule()
                .fill(Color.black.opacity(0.9))
                .overlay {
                    Capsule().stroke(.white.opacity(0.14), lineWidth: 1)
                }
        )
        .onAppear { focused = true }
        .onExitCommand(perform: onCancel)
    }

    private func submit() {
        guard !trimmed.isEmpty else { return }
        onSubmit(String(trimmed.prefix(1000)))
    }
}
