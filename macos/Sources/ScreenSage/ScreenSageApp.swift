import AppKit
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
    @Published private(set) var inputMonitoringGranted = false
    @Published private(set) var micGranted = false
    @Published private(set) var speechGranted = false
    @Published private(set) var screenGranted = false
    @Published private(set) var serverModel: String?
    @Published private(set) var serverReady: Bool?
    @Published private(set) var spokenResponsesAllowed = UserDefaults.standard.bool(
        forKey: "spokenResponsesAllowed"
    )

    let overlay = OverlayController()
    private lazy var prompt = PromptPanelController(
        onSubmit: { [weak self] question in
            Task { await self?.ask(question) }
        },
        onCancel: { [weak self] in self?.cancelInteraction() }
    )
    private lazy var hotKey = GlobalHotKey(
        onPressed: { [weak self] in self?.handleHotKeyPressed() },
        onReleased: { [weak self] in self?.handleHotKeyReleased() }
    )
    private struct ActiveScreenFrame {
        let displayID: CGDirectDisplayID
        let screenFrame: CGRect
        let jpeg: Data
        let capturedAt: Date
    }

    private let capture = ScreenCaptureService()
    private let transcriber = SpeechTranscriber()
    private let speaker = AVSpeechSynthesizer()
    private var activeScreenFrame: ActiveScreenFrame?
    private var screenReadingTask: Task<Void, Never>?
    private var interactionFocus: CGPoint?
    private var hotKeyHeld = false
    private var dictationStartedForChord = false
    private var hotKeyHoldTask: Task<Void, Never>?
    private var permissionTask: Task<Void, Never>?

    func start() {
        overlay.start()
        refreshPermissions()
        watchPermissions()
        refreshServerModel()
    }

    func setSpokenResponsesAllowed(_ allowed: Bool) {
        spokenResponsesAllowed = allowed
        UserDefaults.standard.set(allowed, forKey: "spokenResponsesAllowed")
        if !allowed { speaker.stopSpeaking(at: .immediate) }
    }

    var allPermissionsGranted: Bool {
        inputMonitoringGranted && micGranted && speechGranted && screenGranted
    }

    var statusLabel: String {
        if !allPermissionsGranted { return "Setup" }
        if serverReady == false { return "Model offline" }
        switch overlay.model.activity {
        case .listening: return "Listening"
        case .processing: return "Processing"
        case .speaking: return "Responding"
        default: return "Ready"
        }
    }

    var statusDotColor: Color {
        if !allPermissionsGranted { return DS.Colors.textTertiary }
        switch overlay.model.activity {
        case .listening, .processing, .speaking: return DS.Colors.blue400
        case .failed: return DS.Colors.destructive
        default: return DS.Colors.success
        }
    }

    private struct ServerHealth: Decodable {
        let ok: Bool
        let model: String?
    }

    func refreshServerModel() {
        guard let url = URL(string: "http://127.0.0.1:3000/health") else { return }
        var request = URLRequest(url: url)
        request.timeoutInterval = 3
        Task { [weak self] in
            do {
                let (data, _) = try await URLSession.shared.data(for: request)
                let health = try JSONDecoder().decode(ServerHealth.self, from: data)
                self?.serverModel = health.model
                self?.serverReady = health.ok
            } catch {
                self?.serverModel = nil
                self?.serverReady = false
            }
        }
    }

    private func refreshPermissionFlags() {
        inputMonitoringGranted = CGPreflightListenEventAccess()
        micGranted = AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
        speechGranted = SFSpeechRecognizer.authorizationStatus() == .authorized
        screenGranted = CGPreflightScreenCaptureAccess()
    }

    func refreshPermissions() {
        refreshPermissionFlags()
        if inputMonitoringGranted {
            if !hotKey.isRegistered, !hotKey.register() {
                status = "Restart to activate Fn–Option"
            }
        } else if hotKey.isRegistered {
            hotKey.unregister()
        }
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
        let granted = CGRequestScreenCaptureAccess()
        refreshPermissionFlags()
        if !granted { openSettings("Privacy_ScreenCapture") }
    }

    func openSettings(_ pane: String) {
        guard let url = URL(
            string: "x-apple.systempreferences:com.apple.preference.security?\(pane)"
        ) else { return }
        NSWorkspace.shared.open(url)
    }

    /// Menu bar apps do not reliably become active after System Settings closes,
    /// so keep all four displayed permission states in sync.
    private func watchPermissions() {
        permissionTask?.cancel()
        permissionTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard let self else { return }
                let hadInputMonitoring = self.inputMonitoringGranted
                self.refreshPermissions()
                if !hadInputMonitoring, self.inputMonitoringGranted {
                    self.overlay.showMessage(
                        "Input Monitoring enabled. Tap or hold Fn–Option.",
                        activity: .idle,
                        for: .seconds(5)
                    )
                }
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

    func requestInputMonitoring() {
        let granted = CGRequestListenEventAccess()
        refreshPermissions()
        if !granted { openInputMonitoringSettings() }
    }

    func revealAppInFinder() {
        NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
    }

    func openInputMonitoringSettings() {
        openSettings("Privacy_ListenEvent")
    }

    func stop() {
        hotKeyHeld = false
        dictationStartedForChord = false
        hotKeyHoldTask?.cancel()
        hotKeyHoldTask = nil
        permissionTask?.cancel()
        permissionTask = nil
        stopActiveScreenReading()
        interactionFocus = nil
        hotKey.unregister()
        transcriber.cancel()
        prompt.dismiss()
        overlay.stop()
        speaker.stopSpeaking(at: .immediate)
    }

    private func handleHotKeyPressed() {
        guard !isWorking else { return }

        overlay.dismissResponse()
        speaker.stopSpeaking(at: .immediate)
        let focus = NSEvent.mouseLocation
        interactionFocus = focus
        overlay.focus(at: focus)
        if let screen = screenContaining(focus) {
            overlay.beginDrawSession(on: screen.frame)
        }
        beginActiveScreenReading()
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
                    cancelInteraction()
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
                show(error: "ScreenSage did not hear a question. Hold Fn–Option while you speak.")
                return
            }
            isWorking = false
            await ask(question)
        }
    }

    private func beginActiveScreenReading() {
        stopActiveScreenReading()
        screenReadingTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                guard let focus = interactionFocus else { return }
                if let screen = screenContaining(focus), let id = displayID(for: screen) {
                    do {
                        let jpeg = try await capture.capture(displayID: id)
                        guard !Task.isCancelled else { return }
                        activeScreenFrame = ActiveScreenFrame(
                            displayID: id,
                            screenFrame: screen.frame,
                            jpeg: jpeg,
                            capturedAt: Date()
                        )
                    } catch {
                        // Submission reports capture failures if no usable frame is available.
                    }
                }
                try? await Task.sleep(for: .milliseconds(750))
            }
        }
    }

    private func stopActiveScreenReading() {
        screenReadingTask?.cancel()
        screenReadingTask = nil
        activeScreenFrame = nil
    }

    private func cancelInteraction() {
        stopActiveScreenReading()
        interactionFocus = nil
        overlay.stopDrawCapture()
        overlay.clearFocus()
    }

    private func takeActiveScreenFrame() -> ActiveScreenFrame? {
        screenReadingTask?.cancel()
        screenReadingTask = nil
        defer { activeScreenFrame = nil }
        guard let frame = activeScreenFrame,
              Date().timeIntervalSince(frame.capturedAt) < 2 else { return nil }
        return frame
    }

    private func ask(_ question: String) async {
        guard !isWorking else { return }
        let activeFrame = takeActiveScreenFrame()
        let focus = interactionFocus ?? NSEvent.mouseLocation
        guard let screen = screenContaining(focus), let id = displayID(for: screen) else {
            show(error: "ScreenSage could not identify the display under the pointer.")
            return
        }

        isWorking = true
        status = "Reading screen…"
        overlay.model.activity = .processing
        overlay.model.dictationText = "Reading this screen"
        overlay.model.message = nil

        // Input capture stops the moment the question is submitted; the
        // drawn circle has already faded out on its own by now, but its
        // path data is kept here so the close-up targets what was circled.
        overlay.stopDrawCapture()

        do {
            let requestFrame: ActiveScreenFrame
            if let activeFrame {
                requestFrame = activeFrame
            } else {
                requestFrame = ActiveScreenFrame(
                    displayID: id,
                    screenFrame: screen.frame,
                    jpeg: try await capture.capture(displayID: id),
                    capturedAt: Date()
                )
            }

            // Whatever the person circled becomes the subject of the
            // question: its centre replaces the frozen focus, and its area
            // is captured as a close-up the model can read in more detail.
            let closeUpRegion = drawnRegion(
                for: overlay.model.drawnPath,
                in: requestFrame.screenFrame
            )
            let focusPoint = closeUpRegion.map { ScreenPoint(x: $0.midX, y: $0.midY) }
                ?? normalizedScreenPoint(focus, in: requestFrame.screenFrame)
            let detailJPEG: Data?
            if let closeUpRegion {
                detailJPEG = try? await capture.captureRegion(
                    closeUpRegion,
                    displayID: requestFrame.displayID
                )
            } else {
                detailJPEG = nil
            }

            let guidance = try await APIClient().ask(
                question: question,
                jpeg: requestFrame.jpeg,
                detailJPEG: detailJPEG,
                focus: focusPoint
            )
            interactionFocus = nil
            status = "Ready"
            overlay.model.dictationText = ""
            overlay.model.activity = .speaking

            if let point = guidance.point {
                overlay.point(
                    to: guidanceLocation(point, in: requestFrame.screenFrame),
                    on: requestFrame.displayID,
                    label: point.label,
                    circleDiameter: guidanceCircleDiameter(point, in: requestFrame.screenFrame),
                    answer: guidance.answer
                )
            } else {
                overlay.showMessage(guidance.answer, activity: .speaking, for: .seconds(7))
            }
            if shouldSpeakResponse(guidance.answer, whenAllowed: spokenResponsesAllowed) {
                speaker.speak(AVSpeechUtterance(string: guidance.answer))
            }
        } catch {
            show(error: (error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
        }
        isWorking = false
    }

    private func show(error: String) {
        stopActiveScreenReading()
        interactionFocus = nil
        overlay.stopDrawCapture()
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
    @State private var panelWindow: NSWindow?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            panelHeader
            Divider()
                .background(DS.Colors.borderSubtle)
                .padding(.horizontal, 16)

            permissionsCopySection
                .padding(.top, 16)
                .padding(.horizontal, 16)

            Spacer().frame(height: 12)
            modelPickerRow
                .padding(.horizontal, 16)
            spokenResponsesRow
                .padding(.horizontal, 16)

            if model.allPermissionsGranted {
                Spacer().frame(height: 16)
                feedbackCard
                    .padding(.horizontal, 16)
            } else {
                Spacer().frame(height: 16)
                settingsSection
                    .padding(.horizontal, 16)
            }

            Spacer().frame(height: 12)
            Divider()
                .background(DS.Colors.borderSubtle)
                .padding(.horizontal, 16)

            footerSection
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
        }
        .frame(width: 320)
        .background(panelBackground)
        .background(PanelWindowReader { panelWindow = $0 })
        .onAppear {
            model.refreshPermissions()
            model.refreshServerModel()
        }
    }

    private var panelHeader: some View {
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

            Button {
                panelWindow?.orderOut(nil)
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundColor(DS.Colors.textTertiary)
                    .frame(width: 20, height: 20)
                    .background(Circle().fill(Color.white.opacity(0.08)))
            }
            .buttonStyle(.plain)
            .pointerCursor()
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
    }

    @ViewBuilder
    private var permissionsCopySection: some View {
        if model.allPermissionsGranted {
            Text("Tap Fn+Option to type · hold to speak.")
                .font(.system(size: 12, weight: .medium))
                .foregroundColor(DS.Colors.textSecondary)
                .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            VStack(alignment: .leading, spacing: 6) {
                Text("Permissions needed")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundColor(DS.Colors.textSecondary)
                Text("Grant all four below, then tap to type or hold to speak.")
                    .font(.system(size: 11))
                    .foregroundColor(DS.Colors.textTertiary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var settingsSection: some View {
        VStack(spacing: 2) {
            Text("PERMISSIONS")
                .font(.system(size: 10, weight: .semibold, design: .rounded))
                .foregroundColor(DS.Colors.textTertiary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.bottom, 6)

            permissionRow(
                icon: "mic",
                label: "Microphone",
                granted: model.micGranted,
                action: model.requestMicrophone
            )
            permissionRow(
                icon: "keyboard",
                label: "Input Monitoring",
                granted: model.inputMonitoringGranted,
                showsFindApp: true,
                action: model.requestInputMonitoring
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
                detail: model.screenGranted
                    ? "Only takes a screenshot when you use the hotkey"
                    : "Quit and reopen after granting",
                action: model.requestScreenRecording
            )
        }
    }

    private func permissionRow(
        icon: String,
        label: String,
        granted: Bool,
        detail: String? = nil,
        showsFindApp: Bool = false,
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
                if let detail {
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
                HStack(spacing: 6) {
                    Button(action: action) {
                        Text("Grant")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundColor(DS.Colors.textOnAccent)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            .background(Capsule().fill(DS.Colors.accent))
                    }
                    .buttonStyle(.plain)
                    .pointerCursor()

                    if showsFindApp {
                        Button {
                            model.revealAppInFinder()
                            model.openInputMonitoringSettings()
                        } label: {
                            Text("Find App")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundColor(DS.Colors.textSecondary)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 4)
                                .background(Capsule().stroke(DS.Colors.borderSubtle, lineWidth: 0.8))
                        }
                        .buttonStyle(.plain)
                        .pointerCursor()
                    }
                }
            }
        }
        .padding(.vertical, 6)
    }

    private var modelPickerRow: some View {
        HStack {
            Text("Model")
                .font(.system(size: 13, weight: .medium))
                .foregroundColor(DS.Colors.textSecondary)

            Spacer()

            Text(model.serverReady == false ? "Offline" : model.serverModel ?? "Connecting…")
                .font(.system(size: 11, weight: .medium))
                .foregroundColor(model.serverReady == false ? DS.Colors.destructive : DS.Colors.textTertiary)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(Color.white.opacity(0.1))
                )
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(Color.white.opacity(0.06))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .stroke(DS.Colors.borderSubtle, lineWidth: 0.5)
                )
        }
        .padding(.vertical, 4)
    }

    private var spokenResponsesRow: some View {
        Toggle(
            isOn: Binding(
                get: { model.spokenResponsesAllowed },
                set: model.setSpokenResponsesAllowed
            )
        ) {
            VStack(alignment: .leading, spacing: 1) {
                Text("Speak responses")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundColor(DS.Colors.textSecondary)
                Text("Off until you allow it")
                    .font(.system(size: 10))
                    .foregroundColor(DS.Colors.textTertiary)
            }
        }
        .toggleStyle(.switch)
        .controlSize(.small)
        .padding(.vertical, 4)
    }

    private var feedbackCard: some View {
        Button {
            if let url = URL(string: "https://github.com/jiana1312/Glint") {
                NSWorkspace.shared.open(url)
            }
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "bubble.left.fill")
                    .font(.system(size: 12, weight: .medium))
                VStack(alignment: .leading, spacing: 2) {
                    Text("Got feedback? Open Glint")
                        .font(.system(size: 12, weight: .semibold))
                    Text("Bugs, ideas, anything — open an issue on Glint.")
                        .font(.system(size: 10))
                        .foregroundColor(DS.Colors.textTertiary)
                }
            }
            .foregroundColor(DS.Colors.textSecondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(
                RoundedRectangle(cornerRadius: DS.CornerRadius.medium, style: .continuous)
                    .fill(Color.white.opacity(0.06))
            )
            .overlay(
                RoundedRectangle(cornerRadius: DS.CornerRadius.medium, style: .continuous)
                    .stroke(DS.Colors.borderSubtle, lineWidth: 0.5)
            )
        }
        .buttonStyle(.plain)
        .pointerCursor()
    }

    private var footerSection: some View {
        HStack {
            Button {
                NSApp.terminate(nil)
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "power")
                        .font(.system(size: 11, weight: .medium))
                    Text("Quit ScreenSage")
                        .font(.system(size: 12, weight: .medium))
                }
                .foregroundColor(DS.Colors.textTertiary)
            }
            .buttonStyle(.plain)
            .pointerCursor()

            if model.allPermissionsGranted {
                Spacer()
                Button {
                    model.restartApp()
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 11, weight: .medium))
                        Text("Relaunch ScreenSage")
                            .font(.system(size: 12, weight: .medium))
                    }
                    .foregroundColor(DS.Colors.textTertiary)
                }
                .buttonStyle(.plain)
                .pointerCursor()
            }
        }
    }

    private var panelBackground: some View {
        RoundedRectangle(cornerRadius: DS.CornerRadius.extraLarge, style: .continuous)
            .fill(DS.Colors.background)
            .shadow(color: .black.opacity(0.5), radius: 20, x: 0, y: 10)
            .shadow(color: .black.opacity(0.3), radius: 4, x: 0, y: 2)
    }
}

private struct PanelWindowReader: NSViewRepresentable {
    let onWindow: (NSWindow?) -> Void

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async { onWindow(view.window) }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        DispatchQueue.main.async { onWindow(nsView.window) }
    }
}
