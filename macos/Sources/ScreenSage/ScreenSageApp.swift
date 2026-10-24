import AppKit
import AVFoundation
import Combine
import SwiftUI

@MainActor
final class AppModel: ObservableObject {
    @Published private(set) var isWorking = false
    @Published private(set) var status = "Ready"

    let overlay = OverlayController()
    private lazy var prompt = PromptPanelController { [weak self] question in
        Task { await self?.ask(question) }
    }
    private lazy var hotKey = GlobalHotKey { [weak self] in
        self?.askAboutScreen()
    }
    private let capture = ScreenCaptureService()
    private let speaker = AVSpeechSynthesizer()

    func start() {
        overlay.start()
        hotKey.register()
    }

    func stop() {
        hotKey.unregister()
        prompt.dismiss()
        overlay.stop()
        speaker.stopSpeaking(at: .immediate)
    }

    func askAboutScreen() {
        guard !isWorking else { return }
        prompt.show()
    }

    private func ask(_ question: String) async {
        guard !isWorking else { return }
        let cursor = NSEvent.mouseLocation
        guard let screen = screenContaining(cursor), let id = displayID(for: screen) else {
            show(error: "ScreenSage could not identify the display under the pointer.")
            return
        }

        isWorking = true
        status = "Reading screen…"
        overlay.model.activity = .processing
        overlay.model.message = "Reading this screen…"

        do {
            let jpeg = try await capture.capture(displayID: id)
            let guidance = try await APIClient().ask(question: question, jpeg: jpeg)
            status = "Ready"
            overlay.model.activity = .speaking

            if let point = guidance.point {
                overlay.point(
                    to: guidanceLocation(point, in: screen.frame),
                    on: id,
                    label: point.label
                )
            } else {
                overlay.showMessage(guidance.answer, activity: .speaking, for: .seconds(7))
            }
            speaker.speak(AVSpeechUtterance(string: guidance.answer))
        } catch {
            show(error: (error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
        }
        isWorking = false
    }

    private func show(error: String) {
        status = "Needs attention"
        overlay.showMessage(error, activity: .failed, for: .seconds(7))
        isWorking = false
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let model = AppModel()

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        model.start()
    }

    func applicationWillTerminate(_ notification: Notification) {
        model.stop()
    }
}

@main
struct ScreenSageApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        MenuBarExtra("ScreenSage", systemImage: "cursorarrow.rays") {
            CompanionMenu(model: appDelegate.model)
        }
        .menuBarExtraStyle(.window)
    }
}

private struct CompanionMenu: View {
    @ObservedObject var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 10) {
                Image(systemName: "sparkles")
                    .foregroundStyle(Color(red: 0.27, green: 0.33, blue: 0.78))
                VStack(alignment: .leading, spacing: 2) {
                    Text("ScreenSage")
                        .font(.headline)
                    Text(model.status)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Text("The companion follows your pointer. Ask a question and it will read only the display under the pointer.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            Button {
                model.askAboutScreen()
            } label: {
                Label(model.isWorking ? "Reading screen…" : "Ask about this screen", systemImage: "rectangle.and.text.magnifyingglass")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .disabled(model.isWorking)
            .keyboardShortcut(.return, modifiers: [.control, .option])

            Divider()

            HStack {
                Button("Quit") { NSApp.terminate(nil) }
                Spacer()
                Text("Screen capture stays local until you ask.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(18)
        .frame(width: 340)
    }
}
