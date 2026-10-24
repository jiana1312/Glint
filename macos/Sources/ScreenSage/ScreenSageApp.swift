import AppKit
import ApplicationServices
import AVFoundation
import Combine
import SwiftUI

@MainActor
final class AppModel: ObservableObject {
    @Published private(set) var isWorking = false
    @Published private(set) var status = "Ready"
    @Published private(set) var needsAccessibility = false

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
        refreshAccessibility(promptIfNeeded: true)
    }

    func refreshAccessibility(promptIfNeeded: Bool = false) {
        let trusted: Bool
        if promptIfNeeded {
            trusted = AXIsProcessTrustedWithOptions(
                ["AXTrustedCheckOptionPrompt": true] as CFDictionary
            )
        } else {
            trusted = AXIsProcessTrusted()
        }

        guard trusted, hotKey.register() else {
            needsAccessibility = true
            status = "Accessibility permission required"
            if promptIfNeeded {
                overlay.showMessage(
                    "Enable ScreenSage in Privacy & Security › Accessibility.",
                    activity: .failed,
                    for: .seconds(8)
                )
            }
            return
        }

        needsAccessibility = false
        if !isWorking { status = "Ready" }
    }

    func openAccessibilitySettings() {
        guard let url = URL(
            string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"
        ) else { return }
        NSWorkspace.shared.open(url)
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
        overlay.model.dictationText = "Ask about anything on screen"
        overlay.model.activity = .listening

        Task { [weak self] in
            guard let self else { return }
            do {
                try await transcriber.start(
                    onAudioPower: { [weak self] level in
                        guard let self else { return }
                        overlay.model.audioPowerLevel = max(
                            level,
                            overlay.model.audioPowerLevel * 0.72
                        )
                    },
                    onTranscript: { [weak self] transcript in
                        self?.overlay.model.dictationText = transcript
                    }
                )
                guard hotKeyHeld else {
                    _ = await transcriber.stop()
                    overlay.model.audioPowerLevel = 0
                    overlay.model.dictationText = ""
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
            overlay.model.dictationText = "Finishing your question"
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
        overlay.model.dictationText = "Reading this screen"
        overlay.model.message = nil

        do {
            let jpeg = try await capture.capture(displayID: id)
            let guidance = try await APIClient().ask(question: question, jpeg: jpeg)
            status = "Ready"
            overlay.model.dictationText = ""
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
        overlay.model.dictationText = ""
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

    func applicationDidBecomeActive(_ notification: Notification) {
        model.refreshAccessibility()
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

            if model.needsAccessibility {
                Button {
                    model.openAccessibilitySettings()
                } label: {
                    Label("Enable Control–Option", systemImage: "keyboard.badge.ellipsis")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
            }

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
