import AppKit
import ApplicationServices
import AVFoundation
import Combine
import os
import Speech
import SwiftUI

@MainActor
final class AppModel: ObservableObject {
    private static let logger = Logger(subsystem: "com.screensage.companion", category: "permissions")

    @Published private(set) var isWorking = false
    @Published private(set) var status = "Ready"
    @Published private(set) var needsAccessibility = false
    @Published private(set) var micGranted = false
    @Published private(set) var speechGranted = false
    @Published private(set) var screenGranted = false

    let overlay = OverlayController()
    private lazy var prompt = PromptPanelController { [weak self] question in
        Task { await self?.ask(question) }
    }
    private lazy var hotKey = GlobalHotKey(
        onPressed: { [weak self] in self?.handleHotKeyPressed() },
        onReleased: { [weak self] in self?.handleHotKeyReleased() }
    )
    private let capture = ScreenCaptureService()
    private let transcriber = SpeechTranscriber()
    private let speaker = AVSpeechSynthesizer()
    private var hotKeyHeld = false
    private var dictationStartedForChord = false
    private var hotKeyHoldTask: Task<Void, Never>?
    private var permissionTask: Task<Void, Never>?

    func start() {
        overlay.start()
        refreshAccessibility(promptIfNeeded: true)
        refreshPermissionFlags()
        watchAccessibility()
    }

    var allPermissionsGranted: Bool {
        !needsAccessibility && micGranted && speechGranted && screenGranted
    }

    var statusLabel: String {
        if needsAccessibility { return "Setup" }
        switch overlay.model.activity {
        case .listening: return "Listening"
        case .processing: return "Processing"
        case .speaking: return "Responding"
        default: return isWorking ? "Working" : "Ready"
        }
    }

    var statusDotColor: Color {
        if needsAccessibility { return DS.Colors.warning }
        switch overlay.model.activity {
        case .listening, .processing: return DS.Colors.blue400
        case .failed: return DS.Colors.destructive
        default: return DS.Colors.success
        }
    }

    var permissionSummary: String {
        allPermissionsGranted
            ? "Hold Control–Option to talk."
            : "Grant the permissions below to start."
    }

    private func refreshPermissionFlags() {
        micGranted = AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
        speechGranted = SFSpeechRecognizer.authorizationStatus() == .authorized
        screenGranted = CGPreflightScreenCaptureAccess()
    }

    func refreshPermissions() {
        refreshAccessibility()
        refreshPermissionFlags()
    }

    func requestMicrophone() {
        if AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined {
            AVCaptureDevice.requestAccess(for: .audio) { [weak self] _ in
                Task { @MainActor in self?.refreshPermissionFlags() }
            }
        } else {
            openSettings("Privacy_Microphone")
        }
    }

    func requestSpeech() {
        if SFSpeechRecognizer.authorizationStatus() == .notDetermined {
            SFSpeechRecognizer.requestAuthorization { [weak self] _ in
                Task { @MainActor in self?.refreshPermissionFlags() }
            }
        } else {
            openSettings("Privacy_SpeechRecognition")
        }
    }

    func requestScreenRecording() {
        if CGPreflightScreenCaptureAccess() {
            openSettings("Privacy_ScreenCapture")
            return
        }
        _ = CGRequestScreenCaptureAccess()
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(700))
            refreshPermissionFlags()
        }
    }

    func openSettings(_ pane: String) {
        guard let url = URL(
            string: "x-apple.systempreferences:com.apple.preference.security?\(pane)"
        ) else { return }
        NSWorkspace.shared.open(url)
    }

    /// Accessory apps rarely receive `applicationDidBecomeActive` after the
    /// person switches to System Settings, so poll while permission is missing
    /// and install the hot key as soon as the toggle flips on.
    private func watchAccessibility() {
        permissionTask?.cancel()
        permissionTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard let self else { return }
                self.refreshPermissionFlags()
                guard self.needsAccessibility else {
                    // Permission dropped (revoked) or we were never blocked.
                    if !AXIsProcessTrusted() {
                        self.refreshPermissions()
                    }
                    continue
                }
                guard AXIsProcessTrusted() else { continue }
                self.refreshPermissions()
                guard !self.needsAccessibility else { continue }
                self.overlay.showMessage(
                    "Accessibility enabled. Tap or hold Control–Option.",
                    activity: .idle,
                    for: .seconds(5)
                )
                return
            }
        }
    }

    func restartApp() {
        let url = Bundle.main.bundleURL
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.createsNewApplicationInstance = true
        NSWorkspace.shared.openApplication(at: url, configuration: configuration) { _, _ in
            DispatchQueue.main.async { NSApp.terminate(nil) }
        }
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

        guard trusted else {
            Self.logger.notice("accessibility trusted=false prompt=\(promptIfNeeded)")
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

        guard hotKey.register() else {
            Self.logger.notice("accessibility trusted=true but hot key registration failed")
            // Permission is on, but macOS still refuses the event tap for this
            // build (ad-hoc signatures change on every rebuild, so a previous
            // grant may belong to an older binary).
            needsAccessibility = true
            status = "Restart to activate Control–Option"
            if promptIfNeeded {
                overlay.showMessage(
                    "Permission is on. Restart ScreenSage to attach the hot key.",
                    activity: .failed,
                    for: .seconds(8)
                )
            }
            return
        }

        if needsAccessibility {
            Self.logger.notice("accessibility trusted=true, hot key attached")
        }
        needsAccessibility = false
        if !isWorking { status = "Ready" }
    }

    /// Ask macOS to (re)register this build for Accessibility and open the pane.
    /// A grant is tied to the exact signed build, so this is what refreshes the
    /// entry after a rebuild replaced the binary.
    func requestAccessibility() {
        _ = AXIsProcessTrustedWithOptions(
            ["AXTrustedCheckOptionPrompt": true] as CFDictionary
        )
        openAccessibilitySettings()
    }

    func openAccessibilitySettings() {
        guard let url = URL(
            string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"
        ) else { return }
        NSWorkspace.shared.open(url)
    }

    func stop() {
        hotKeyHeld = false
        dictationStartedForChord = false
        hotKeyHoldTask?.cancel()
        hotKeyHoldTask = nil
        permissionTask?.cancel()
        permissionTask = nil
        hotKey.unregister()
        transcriber.cancel()
        prompt.dismiss()
        overlay.stop()
        speaker.stopSpeaking(at: .immediate)
    }

    private func handleHotKeyPressed() {
        guard !isWorking else { return }

        hotKeyHeld = true
        dictationStartedForChord = false
        hotKeyHoldTask?.cancel()
        overlay.model.dictationText = "Tap to type · hold to talk"
        overlay.model.activity = .armed

        hotKeyHoldTask = Task { [weak self] in
            do {
                try await Task.sleep(for: .milliseconds(220))
            } catch {
                return
            }
            guard let self, hotKeyHeld else { return }
            dictationStartedForChord = true
            startListening()
        }
    }

    private func handleHotKeyReleased() {
        guard hotKeyHeld || dictationStartedForChord else { return }
        let shouldStopDictation = dictationStartedForChord
        hotKeyHeld = false
        dictationStartedForChord = false
        hotKeyHoldTask?.cancel()
        hotKeyHoldTask = nil

        if shouldStopDictation {
            stopListening()
        } else {
            overlay.model.dictationText = ""
            overlay.model.activity = .idle
            prompt.show()
        }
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
        model.refreshPermissions()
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
        VStack(alignment: .leading, spacing: 0) {
            header
            divider

            Text(model.permissionSummary)
                .font(.system(size: 12, weight: .medium))
                .foregroundColor(DS.Colors.textSecondary)
                .padding(.top, 14)
                .padding(.horizontal, 16)

            permissions
                .padding(.top, 12)
                .padding(.horizontal, 16)

            shortcutCard
                .padding(.top, 12)
                .padding(.horizontal, 16)

            Button {
                model.askAboutScreen()
            } label: {
                Label(
                    model.isWorking ? "Reading screen…" : "Ask about this screen",
                    systemImage: "rectangle.and.text.magnifyingglass"
                )
            }
            .buttonStyle(DSPrimaryButtonStyle())
            .disabled(model.isWorking)
            .opacity(model.isWorking ? 0.55 : 1)
            .padding(.top, 14)
            .padding(.horizontal, 16)

            divider
                .padding(.top, 16)

            footer
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
        }
        .frame(width: 320)
        .background(panelBackground)
        .onAppear { model.refreshPermissions() }
    }

    private var divider: some View {
        Rectangle()
            .fill(DS.Colors.borderSubtle)
            .frame(height: 1)
            .padding(.horizontal, 16)
    }

    private var header: some View {
        HStack {
            HStack(spacing: 8) {
                Circle()
                    .fill(model.statusDotColor)
                    .frame(width: 8, height: 8)
                    .shadow(color: model.statusDotColor.opacity(0.6), radius: 4)
                Text("ScreenSage")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(DS.Colors.textPrimary)
            }
            Spacer()
            Text(model.statusLabel)
                .font(.system(size: 12, weight: .medium))
                .foregroundColor(DS.Colors.textTertiary)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 13)
    }

    private var permissions: some View {
        VStack(spacing: 2) {
            Text("PERMISSIONS")
                .font(.system(size: 10, weight: .semibold, design: .rounded))
                .foregroundColor(DS.Colors.textTertiary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.bottom, 5)

            permissionRow(
                icon: "hand.raised",
                label: "Accessibility",
                granted: !model.needsAccessibility,
                action: model.requestAccessibility
            )
            permissionRow(
                icon: "mic",
                label: "Microphone",
                granted: model.micGranted,
                action: model.requestMicrophone
            )
            permissionRow(
                icon: "waveform",
                label: "Speech Recognition",
                granted: model.speechGranted,
                action: model.requestSpeech
            )
            permissionRow(
                icon: "rectangle.dashed.badge.record",
                label: "Screen Recording",
                granted: model.screenGranted,
                detail: "Captured only when you ask",
                action: model.requestScreenRecording
            )
        }
    }

    private func permissionRow(
        icon: String,
        label: String,
        granted: Bool,
        detail: String? = nil,
        action: @escaping () -> Void
    ) -> some View {
        HStack(spacing: 8) {
            Image(systemName: icon)
                .font(.system(size: 12, weight: .medium))
                .foregroundColor(granted ? DS.Colors.textTertiary : DS.Colors.warning)
                .frame(width: 16)

            VStack(alignment: .leading, spacing: 1) {
                Text(label)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundColor(DS.Colors.textSecondary)
                if let detail, !granted {
                    Text(detail)
                        .font(.system(size: 10))
                        .foregroundColor(DS.Colors.textTertiary)
                }
            }

            Spacer()

            if granted {
                HStack(spacing: 4) {
                    Circle()
                        .fill(DS.Colors.success)
                        .frame(width: 6, height: 6)
                    Text("Granted")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundColor(DS.Colors.success)
                }
            } else {
                Button(action: action) {
                    Text("Grant")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(DS.Colors.textOnAccent)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(Capsule().fill(DS.Colors.accent))
                }
                .buttonStyle(.plain)
                .onHover { hovering in
                    if hovering { NSCursor.pointingHand.push() } else { NSCursor.pop() }
                }
            }
        }
        .padding(.vertical, 5)
    }

    private var shortcutCard: some View {
        HStack(spacing: 10) {
            HStack(spacing: 4) {
                keyCap("⌃")
                keyCap("⌥")
            }
            VStack(alignment: .leading, spacing: 1) {
                Text("Hold to talk, tap to type")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(DS.Colors.textSecondary)
                Text("Reads the display under your pointer")
                    .font(.system(size: 10))
                    .foregroundColor(DS.Colors.textTertiary)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(
            RoundedRectangle(cornerRadius: DS.CornerRadius.medium, style: .continuous)
                .fill(DS.Colors.surface2)
        )
        .overlay(
            RoundedRectangle(cornerRadius: DS.CornerRadius.medium, style: .continuous)
                .stroke(DS.Colors.borderSubtle.opacity(0.7), lineWidth: 0.5)
        )
    }

    private func keyCap(_ symbol: String) -> some View {
        Text(symbol)
            .font(.system(size: 12, weight: .semibold))
            .foregroundColor(DS.Colors.textPrimary)
            .frame(width: 24, height: 24)
            .background(
                RoundedRectangle(cornerRadius: DS.CornerRadius.small, style: .continuous)
                    .fill(DS.Colors.surface4)
            )
            .overlay(
                RoundedRectangle(cornerRadius: DS.CornerRadius.small, style: .continuous)
                    .stroke(DS.Colors.borderSubtle, lineWidth: 0.5)
            )
    }

    private var footer: some View {
        HStack {
            Button {
                NSApp.terminate(nil)
            } label: {
                Label("Quit ScreenSage", systemImage: "power")
            }
            .buttonStyle(DSTextButtonStyle())

            Spacer()

            Button {
                if let url = URL(string: "https://github.com/jiana1312/Glint") {
                    NSWorkspace.shared.open(url)
                }
            } label: {
                Label("Glint", systemImage: "chevron.left.forwardslash.chevron.right")
            }
            .buttonStyle(DSTextButtonStyle())
        }
    }

    private var panelBackground: some View {
        RoundedRectangle(cornerRadius: DS.CornerRadius.extraLarge, style: .continuous)
            .fill(DS.Colors.background)
            .shadow(color: .black.opacity(0.5), radius: 20, x: 0, y: 10)
            .shadow(color: .black.opacity(0.3), radius: 4, x: 0, y: 2)
    }
}
