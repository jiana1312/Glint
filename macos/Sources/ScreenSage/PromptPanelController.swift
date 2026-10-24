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
        let size = CGSize(width: 440, height: 150)
        let cursor = NSEvent.mouseLocation
        let screen = screenContaining(cursor)
        let visible = screen?.visibleFrame ?? NSScreen.main?.visibleFrame ?? .zero
        let origin = CGPoint(
            x: min(max(cursor.x + 24, visible.minX), visible.maxX - size.width),
            y: min(max(cursor.y - size.height - 24, visible.minY), visible.maxY - size.height)
        )

        let panel = NSPanel(
            contentRect: CGRect(origin: origin, size: size),
            styleMask: [.titled, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.isMovableByWindowBackground = true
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

private struct PromptView: View {
    @State private var question = ""
    @FocusState private var focused: Bool

    let onSubmit: (String) -> Void
    let onCancel: () -> Void

    private var trimmed: String { question.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label("Ask about this screen", systemImage: "sparkles")
                    .font(.headline)
                Spacer()
                Button(action: onCancel) {
                    Image(systemName: "xmark")
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Close")
            }

            HStack(spacing: 10) {
                TextField("What should I look at?", text: $question)
                    .textFieldStyle(.roundedBorder)
                    .focused($focused)
                    .onSubmit(submit)
                    .accessibilityLabel("Question about the screen")

                Button("Ask", action: submit)
                    .buttonStyle(.borderedProminent)
                    .disabled(trimmed.isEmpty)
            }
        }
        .padding(20)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .onAppear { focused = true }
        .onExitCommand(perform: onCancel)
    }

    private func submit() {
        guard !trimmed.isEmpty else { return }
        onSubmit(String(trimmed.prefix(1000)))
    }
}
