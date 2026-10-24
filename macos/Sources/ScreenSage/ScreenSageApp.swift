import AppKit
import ApplicationServices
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
    private lazy var hotKey = GlobalHotKey(
        onPressed: { [weak self] in self?.startListening() },
        onReleased: { [weak self] in self?.stopListening() }
    )
    private let capture = ScreenCaptureService()
    private let transcriber = SpeechTranscriber()
    private let speaker = AVSpeechSynthesizer()
    private var hotKeyHeld = false

    func start() {
        overlay.start()
        let permissionPrompt = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
        if !AXIsProcessTrustedWithOptions(permissionPrompt) || !hotKey.register() {
            status = "Accessibility permission required"
            overlay.showMessage(
                "Allow ScreenSage in Privacy & Security › Accessibility, then relaunch it.",
                activity: .failed,
                for: .seconds(8)
            )
        }
    }

    func stop() {
        hotKeyHeld = false
        hotKey.unregister()
        transcriber.cancel()
        prompt.dismiss()
        overlay.stop()
        speaker.stopSpeaking(at: .immediate)
    }

    private func startListening() {
        guard !isWorking else { return }
        hotKeyHeld = true
        isWorking = true
        status = "Preparing microphone…"
        speaker.stopSpeaking(at: .immediate)
        overlay.model.target = nil
        overlay.model.message = nil
        overlay.model.audioPowerLevel = 0
        overlay.model.activity = .listening

        Task { [weak self] in
            guard let self else { return }
            do {
                try await transcriber.start { [weak self] level in
                    guard let self else { return }
                    overlay.model.audioPowerLevel = max(
                        level,
                        overlay.model.audioPowerLevel * 0.72
                    )
                }
                guard hotKeyHeld else {
                    _ = await transcriber.stop()
                    overlay.model.audioPowerLevel = 0
                    isWorking = false
                    status = "Ready"
                    overlay.model.activity = .idle
                    return
                }
                status = "Listening…"
            } catch {
                show(error: (error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
            }
        }
    }

    private func stopListening() {
        hotKeyHeld = false
        guard isWorking, transcriber.isRecording else { return }

        Task { [weak self] in
            guard let self else { return }
            status = "Transcribing…"
            overlay.model.activity = .processing
            let question = await transcriber.stop()
            overlay.model.audioPowerLevel = 0
            guard !question.isEmpty else {
                show(error: "ScreenSage did not hear a question. Hold Control–Option while you speak.")
                return
            }
            isWorking = false
            await ask(question)
        }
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
        overlay.model.audioPowerLevel = 0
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

            Text("Hold Control–Option while you speak, then release to ask about the display under your pointer.")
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
