import AppKit
import AVFoundation
import Combine
import os
import Speech
import SwiftUI
import UserNotifications

@MainActor
final class AppModel: ObservableObject {
    private static let logger = Logger(subsystem: "com.screensage.companion", category: "permissions")

    @Published private(set) var isWorking = false
    @Published private(set) var status = "Ready"
    @Published private(set) var inputMonitoringGranted = false
    @Published private(set) var micGranted = false
    @Published private(set) var speechGranted = false
    @Published private(set) var screenGranted = false
    @Published private(set) var localModelState: LocalModelState = .preparing
    @Published private(set) var spokenResponsesAllowed = UserDefaults.standard.bool(
        forKey: "spokenResponsesAllowed"
    )
    @Published private(set) var visualDebugEnabled = UserDefaults.standard.bool(
        forKey: "visualDebugEnabled"
    )
    @Published private(set) var hasCompletedOnboarding = UserDefaults.standard.bool(
        forKey: "hasCompletedOnboarding"
    )
    @Published private(set) var hasSubmittedEmail = UserDefaults.standard.bool(
        forKey: "hasSubmittedEmail"
    )
    @Published private(set) var selectedAgent = LearningAgent(
        rawValue: UserDefaults.standard.string(forKey: "selectedLearningAgent") ?? ""
    ) ?? .automatic

    let overlay = OverlayController()
    private lazy var prompt = PromptPanelController(
        onSubmit: { [weak self] question in
            self?.submitQuestion(question)
        },
        onCancel: { [weak self] in self?.cancelInteraction() }
    )
    private lazy var hotKey = GlobalHotKey(
        onPressed: { [weak self] in self?.handleHotKeyPressed() },
        onReleased: { [weak self] in self?.handleHotKeyReleased() },
        onNotesRequested: { [weak self] in self?.openNotes() }
    )
    private struct ActiveScreenFrame {
        let displayID: CGDirectDisplayID
        let screenFrame: CGRect
        let jpeg: Data
        let geometry: CaptureGeometry
    }

    private let capture = ScreenCaptureService()
    private let transcriber = SpeechTranscriber()
    private let speaker = AVSpeechSynthesizer()
    private var screenReadingTask: Task<ActiveScreenFrame?, Never>?
    private var interactionFocus: CGPoint?
    private var hotKeyHeld = false
    private var dictationStartedForChord = false
    private var hotKeyHoldTask: Task<Void, Never>?
    private var permissionTask: Task<Void, Never>?
    private var onboardingTask: Task<Void, Never>?
    private var responseTask: Task<Void, Never>?
    private var responseGeneration = 0
    private let visionProvider: any VisionTutorProvider = LocalVisionModel()
    private var agentHistory: [AgentExchange] = []
    private var hintLadder = HintLadder() { didSet { hintLevel = hintLadder.level } }
    /// The Socratic tutor's current rung, shown in the menu.
    @Published private(set) var hintLevel: HintLevel = .guidingQuestion
    private let agentJobsWindow = AgentJobsWindowController()
    /// Background jobs ("Agents"): each step reads the main display.
    private(set) lazy var agentJobs: AgentJobRunner = {
        let runner = AgentJobRunner(provider: visionProvider) { [weak self] in
            guard let self else { throw CancellationError() }
            return try await self.captureMainDisplay()
        }
        runner.onFinish = { job in notifyAgentJobFinished(job) }
        return runner
    }()

    private func captureMainDisplay() async throws -> Data {
        guard let screen = NSScreen.main ?? NSScreen.screens.first, let id = displayID(for: screen) else {
            throw ScreenCaptureService.CaptureError.displayUnavailable
        }
        return try await capture.capture(displayID: id)
    }

    func showAgentJobs() {
        agentJobsWindow.show(runner: agentJobs)
    }

    // MARK: Socratic tutor controls

    func tutorHint() { submitQuestion("hint") }
    func tutorShowAnswer() { submitQuestion("show me the answer") }
    func tutorNewProblem() {
        hintLadder.resetForNewProblem()
        agentHistory.removeAll()
    }

    func start() {
        overlay.start()
        refreshPermissions()
        watchPermissions()
        prepareLocalModel()
    }

    func setSpokenResponsesAllowed(_ allowed: Bool) {
        spokenResponsesAllowed = allowed
        UserDefaults.standard.set(allowed, forKey: "spokenResponsesAllowed")
        if !allowed { speaker.stopSpeaking(at: .immediate) }
    }

    func setVisualDebugEnabled(_ enabled: Bool) {
        visualDebugEnabled = enabled
        UserDefaults.standard.set(enabled, forKey: "visualDebugEnabled")
    }

    func selectAgent(_ agent: LearningAgent) {
        selectedAgent = agent
        UserDefaults.standard.set(agent.rawValue, forKey: "selectedLearningAgent")
    }

    var allPermissionsGranted: Bool {
        inputMonitoringGranted && micGranted && speechGranted && screenGranted
    }

    /// Stores the first-run email on this Mac only. Model requests never
    /// include this field.
    func submitOnboardingEmail(_ email: String) {
        let trimmed = email.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        UserDefaults.standard.set(trimmed, forKey: "onboardingEmail")
        UserDefaults.standard.set(true, forKey: "hasSubmittedEmail")
        hasSubmittedEmail = true
    }

    func startOnboarding() {
        guard !hasCompletedOnboarding else { return }
        UserDefaults.standard.set(true, forKey: "hasCompletedOnboarding")
        hasCompletedOnboarding = true
        beginOnboardingWalkthrough()
    }

    /// Replays the walkthrough from the panel footer. Completion is already
    /// recorded, so only the walkthrough itself runs again.
    func replayOnboarding() {
        beginOnboardingWalkthrough()
    }

    /// Walks a first-time person through meeting the companion: a greeting
    /// typed onto the cursor, a live demonstration of the pointing guidance,
    /// then an invitation to try the shortcut. Everything here is on-device;
    /// the one network call is the demo question to the local server.
    private func beginOnboardingWalkthrough() {
        NotificationCenter.default.post(name: .glintDismissPanel, object: nil)
        overlay.dismissResponse()
        overlay.dismissOnboardingPrompt()
        onboardingTask?.cancel()
        onboardingTask = Task { [weak self] in
            guard let self else { return }

            // The greeting types itself onto the cursor, so the first thing a
            // person meets is the companion talking, not another panel.
            await typeOnCursor("hey, i'm glint — your \(selectedAgent.shortName.lowercased())")
            guard !Task.isCancelled else { return }

            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            overlay.dismissOnboardingPrompt()

            try? await Task.sleep(for: .milliseconds(260))
            guard !Task.isCancelled else { return }

            await runOnboardingDemo()
            guard !Task.isCancelled else { return }

            await waitForOnboardingDemoToFinish()
            guard !Task.isCancelled else { return }

            await streamOnboardingInvitation("tap fn–option and introduce yourself")
        }
    }

    /// Types a line onto the cursor at the pace the companion talks.
    private func typeOnCursor(_ text: String, icon: String? = nil) async {
        overlay.presentOnboardingPrompt(icon: icon)
        for character in text {
            guard !Task.isCancelled else { return }
            overlay.appendOnboardingPrompt(String(character))
            try? await Task.sleep(for: .milliseconds(30))
        }
    }

    /// Asks the local server for one concrete thing on screen to point at. The
    /// walkthrough carries on without the demo when the model is offline or
    /// returns nothing, so onboarding never blocks on it.
    private func runOnboardingDemo() async {
        guard localModelState.isReady else { return }
        let focus = NSEvent.mouseLocation
        guard let screen = screenContaining(focus), let id = displayID(for: screen) else { return }
        do {
            let jpeg = try await capture.capture(displayID: id)
            let guidance = try await visionProvider.ask(
                question: "Look around my screen and find one specific thing worth pointing at.",
                jpeg: jpeg,
                focus: normalizedScreenPoint(focus, in: screen.frame),
                mode: .onboarding,
                agent: learningAgent(for: "find something useful on screen", selected: selectedAgent),
                hintLevel: .guidingQuestion,
                history: [],
                onPartialAnswer: { _ in },
                progress: modelProgressHandler
            )
            guard !Task.isCancelled, let point = guidance.point else { return }
            overlay.point(
                to: guidanceLocation(point, in: screen.frame),
                on: id,
                label: point.label,
                answer: guidance.answer,
                debugText: visualDebugEnabled
                    ? String(format: "x %.3f  y %.3f  display %u", point.x, point.y, id)
                    : nil
            )
        } catch {
            // Meeting the companion matters more than the model being ready.
        }
    }

    /// Waits for the demo flight to land and return, so the invitation does not
    /// compete with the demonstration for the spot beside the cursor.
    private func waitForOnboardingDemoToFinish() async {
        var waited = 0.0
        while overlay.model.target != nil, waited < 16 {
            try? await Task.sleep(for: .milliseconds(200))
            guard !Task.isCancelled else { return }
            waited += 0.2
        }
    }

    /// Streams the invitation, then lets it sit long enough to be read and
    /// acted on before it clears itself.
    private func streamOnboardingInvitation(_ invitation: String) async {
        await typeOnCursor(invitation, icon: "keyboard")
        try? await Task.sleep(for: .seconds(10))
        guard !Task.isCancelled else { return }
        overlay.dismissOnboardingPrompt()
    }

    /// Stops the walkthrough the moment the person reaches for the shortcut.
    private func cancelOnboarding() {
        onboardingTask?.cancel()
        onboardingTask = nil
        overlay.dismissOnboardingPrompt()
    }

    var statusLabel: String {
        if !hasCompletedOnboarding || !allPermissionsGranted { return "Setup" }
        if case .failed = localModelState { return "Model unavailable" }
        if !localModelState.isReady { return "Preparing AI" }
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
        case .listening, .processing, .speaking: return DS.Colors.accentText
        case .failed: return DS.Colors.destructive
        default: return DS.Colors.success
        }
    }

    private var modelProgressHandler: @Sendable (Double) -> Void {
        { [weak self] progress in
            Task { @MainActor [weak self] in
                guard let self, !localModelState.isReady else { return }
                localModelState = .downloading(progress)
            }
        }
    }

    func prepareLocalModel() {
        guard !localModelState.isReady else { return }
        localModelState = .preparing
        Task { [weak self] in
            guard let self else { return }
            do {
                try await visionProvider.prepare(progress: modelProgressHandler)
                localModelState = .ready
            } catch {
                localModelState = .failed(error.localizedDescription)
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
        onboardingTask?.cancel()
        onboardingTask = nil
        cancelResponse()
        stopActiveScreenReading()
        interactionFocus = nil
        hotKey.unregister()
        transcriber.cancel()
        prompt.dismiss()
        overlay.stop()
        speaker.stopSpeaking(at: .immediate)
    }

    private func handleHotKeyPressed() {
        if isWorking {
            guard !transcriber.isRecording else { return }
            cancelResponse()
        }

        cancelOnboarding()
        overlay.dismissResponse()
        speaker.stopSpeaking(at: .immediate)
        let focus = NSEvent.mouseLocation
        interactionFocus = focus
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

    private func openNotes() {
        cancelInteraction()
        guard let url = URL(string: "http://127.0.0.1:3000/notes") else { return }
        NSWorkspace.shared.open(url)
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
            prompt.show(placeholder: agentHistory.isEmpty
                ? "Ask about anything on this screen"
                : "Ask a follow-up",
                showsAnswerOverride: !agentHistory.isEmpty)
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
                show(error: "Glint did not hear a question. Hold Fn–Option while you speak.")
                return
            }
            isWorking = false
            submitQuestion(question)
        }
    }

    private func submitQuestion(_ question: String) {
        if let task = agentJobTrigger(question) {
            agentJobs.start(task: task)
            showAgentJobs()
            return
        }
        let command = question.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if ["show me", "show me the answer", "just tell me", "give me the answer"].contains(command) {
            hintLadder.showAnswer()
        } else if ["hint", "another hint", "bigger hint", "i am lost", "i don't understand"].contains(command) {
            hintLadder.requestHint()
        } else if ["new problem", "new question", "start over"].contains(command) {
            hintLadder.resetForNewProblem()
            agentHistory.removeAll()
        }
        responseGeneration += 1
        let generation = responseGeneration
        responseTask?.cancel()
        speaker.stopSpeaking(at: .immediate)
        isWorking = false
        responseTask = Task { [weak self] in
            await self?.ask(question, generation: generation)
        }
    }

    private func cancelResponse() {
        responseGeneration += 1
        responseTask?.cancel()
        responseTask = nil
        speaker.stopSpeaking(at: .immediate)
        isWorking = false
    }

    private func beginActiveScreenReading() {
        stopActiveScreenReading()
        overlay.model.dictationText = "Capturing this screen"
        overlay.model.activity = .armed
        screenReadingTask = Task { [weak self] in
            guard let self, let focus = interactionFocus,
                  let screen = screenContaining(focus), let id = displayID(for: screen) else { return nil }
            guard let jpeg = try? await capture.capture(displayID: id), !Task.isCancelled else { return nil }
            let image = NSBitmapImageRep(data: jpeg)
            return ActiveScreenFrame(
                displayID: id,
                screenFrame: screen.frame,
                jpeg: jpeg,
                geometry: CaptureGeometry(
                    displayID: id,
                    displayFrame: screen.frame,
                    imageSize: CGSize(width: image?.pixelsWide ?? 0, height: image?.pixelsHigh ?? 0),
                    backingScaleFactor: screen.backingScaleFactor
                )
            )
        }
    }

    private func stopActiveScreenReading() {
        screenReadingTask?.cancel()
        screenReadingTask = nil
    }

    private func cancelInteraction() {
        stopActiveScreenReading()
        interactionFocus = nil
    }

    private func takeActiveScreenFrame() async -> ActiveScreenFrame? {
        let task = screenReadingTask
        screenReadingTask = nil
        return await task?.value
    }

    private func ask(_ question: String, generation: Int) async {
        guard generation == responseGeneration, !isWorking else { return }
        let history = agentHistory
        let agent = learningAgent(for: question, selected: selectedAgent)
        let activeFrame = await takeActiveScreenFrame()
        let focus = interactionFocus ?? NSEvent.mouseLocation
        guard let screen = screenContaining(focus), let id = displayID(for: screen) else {
            show(error: "Glint could not identify the display under the pointer.")
            return
        }

        isWorking = true
        defer {
            if generation == responseGeneration {
                interactionFocus = nil
                isWorking = false
                responseTask = nil
            }
        }
        status = "Thinking on this Mac…"
        overlay.model.activity = .processing
        overlay.model.dictationText = "Thinking on this Mac"
        overlay.model.message = nil

        do {
            let requestFrame: ActiveScreenFrame
            if let activeFrame {
                requestFrame = activeFrame
            } else {
                let jpeg = try await capture.capture(displayID: id)
                let image = NSBitmapImageRep(data: jpeg)
                requestFrame = ActiveScreenFrame(
                    displayID: id,
                    screenFrame: screen.frame,
                    jpeg: jpeg,
                    geometry: CaptureGeometry(
                        displayID: id,
                        displayFrame: screen.frame,
                        imageSize: CGSize(width: image?.pixelsWide ?? 0, height: image?.pixelsHigh ?? 0),
                        backingScaleFactor: screen.backingScaleFactor
                    )
                )
            }

            let requestedLevel = hintLadder.level
            let streamPartial: @Sendable (String) -> Void = { [weak self] partial in
                Task { @MainActor [weak self] in
                    guard let self, generation == responseGeneration else { return }
                    overlay.model.activity = .speaking
                    overlay.model.dictationText = ""
                    overlay.model.message = partial
                }
            }
            var guidance = try await visionProvider.ask(
                question: question,
                jpeg: requestFrame.jpeg,
                focus: normalizedScreenPoint(focus, in: requestFrame.screenFrame),
                mode: nil,
                agent: agent,
                hintLevel: requestedLevel,
                history: history,
                onPartialAnswer: streamPartial,
                progress: modelProgressHandler
            )
            guard generation == responseGeneration, !Task.isCancelled else { return }
            hintLadder.record(guidance.attemptOutcome)
            if requestedLevel != .fullAnswer,
               guidance.attemptOutcome == .failed,
               hintLadder.level == .fullAnswer {
                guidance = try await visionProvider.ask(
                    question: "I tried this twice and I am still stuck. Show me the full answer.",
                    jpeg: requestFrame.jpeg,
                    focus: normalizedScreenPoint(focus, in: requestFrame.screenFrame),
                    mode: nil,
                    agent: agent,
                    hintLevel: .fullAnswer,
                    history: history,
                    onPartialAnswer: streamPartial,
                    progress: modelProgressHandler
                )
            }
            agentHistory = appendingAgentExchange(
                AgentExchange(question: question, answer: guidance.answer, agent: agent),
                to: agentHistory
            )
            status = "Ready"
            overlay.model.dictationText = ""
            overlay.model.activity = .speaking

            let strokes = drawingStrokes(for: guidance, in: requestFrame.screenFrame)
            if let point = guidance.point {
                overlay.point(
                    to: guidanceLocation(point, in: requestFrame.screenFrame),
                    on: requestFrame.displayID,
                    label: point.label,
                    answer: guidance.answer,
                    strokes: strokes,
                    debugText: visualDebugEnabled
                        ? String(
                            format: "x %.3f  y %.3f  display %u",
                            point.x,
                            point.y,
                            requestFrame.displayID
                        )
                        + String(
                            format: "  %.0fx%.0f @ %.1fx",
                            requestFrame.geometry.imageSize.width,
                            requestFrame.geometry.imageSize.height,
                            requestFrame.geometry.backingScaleFactor
                        )
                        : nil
                )
            } else if let anchor = drawingAnchor(strokes) {
                // The model drew its explanation without naming a point, so the
                // start of its first stroke is where the companion travels to.
                overlay.point(
                    to: anchor,
                    on: requestFrame.displayID,
                    label: "Here",
                    answer: guidance.answer,
                    strokes: strokes
                )
            } else {
                overlay.showMessage(guidance.answer, activity: .speaking, for: .seconds(7))
            }
            if shouldSpeakResponse(guidance.answer, whenAllowed: spokenResponsesAllowed) {
                speaker.speak(AVSpeechUtterance(string: guidance.answer))
            }
        } catch where Task.isCancelled || generation != responseGeneration {
            return
        } catch {
            show(error: (error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
        }
    }

    private func show(error: String) {
        stopActiveScreenReading()
        interactionFocus = nil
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

extension Notification.Name {
    /// Posted when the menu-bar panel should close itself, so starting a
    /// walkthrough never leaves the panel sitting over the screen.
    static let glintDismissPanel = Notification.Name("glintDismissPanel")
}

@main
struct GlintApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        MenuBarExtra("Glint", systemImage: "cursorarrow.rays") {
            CompanionMenu(model: appDelegate.model)
        }
        .menuBarExtraStyle(.window)
    }
}

private struct CompanionMenu: View {
    @ObservedObject var model: AppModel
    @State private var panelWindow: NSWindow?
    @State private var emailInput = ""

    /// The first-run chain: what the panel says depends only on the persisted
    /// onboarding flags and the permission state.
    private var step: OnboardingStep {
        onboardingStep(
            hasCompletedOnboarding: model.hasCompletedOnboarding,
            hasSubmittedEmail: model.hasSubmittedEmail,
            allPermissionsGranted: model.allPermissionsGranted
        )
    }

    private var trimmedEmail: String {
        emailInput.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            panelHeader
            Divider()
                .background(DS.Colors.borderSubtle)
                .padding(.horizontal, 16)

            onboardingCopySection
                .padding(.top, 16)
                .padding(.horizontal, 16)

            Spacer().frame(height: 12)
            if step == .ready {
                agentPickerSection
                    .padding(.horizontal, 16)
                Spacer().frame(height: 12)
                modelPickerRow
                    .padding(.horizontal, 16)
            }
            // First run stays to the point: the mark, the intro, the
            // permissions, and one button. Settings arrive once it is done.
            if model.hasCompletedOnboarding {
                spokenResponsesRow
                    .padding(.horizontal, 16)
                visualDebugRow
                    .padding(.horizontal, 16)
                planCard
                    .padding(.top, 10)
                    .padding(.horizontal, 16)
            }

            if !model.allPermissionsGranted {
                Spacer().frame(height: 16)
                settingsSection
                    .padding(.horizontal, 16)
            } else if !model.hasCompletedOnboarding {
                Spacer().frame(height: 16)
                startOnboardingSection
                    .padding(.horizontal, 16)
            } else {
                Spacer().frame(height: 16)
                feedbackCard
                    .padding(.horizontal, 16)
            }

            if model.hasCompletedOnboarding {
                Spacer().frame(height: 10)
                if model.selectedAgent == .socratic || model.selectedAgent == .automatic {
                    tutorRow
                        .padding(.horizontal, 16)
                    Spacer().frame(height: 6)
                }
                agentJobsRow
                    .padding(.horizontal, 16)
                Spacer().frame(height: 6)
                replayOnboardingRow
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
        }
        .onReceive(NotificationCenter.default.publisher(for: .glintDismissPanel)) { _ in
            panelWindow?.orderOut(nil)
        }
    }

    private var panelHeader: some View {
        HStack {
            HStack(spacing: 8) {
                Circle()
                    .fill(model.statusDotColor)
                    .frame(width: 8, height: 8)
                    .shadow(color: model.statusDotColor.opacity(0.6), radius: 4)
                Text("Glint")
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
    private var onboardingCopySection: some View {
        switch step {
        case .ready:
            Text("Tap Fn+Option to type · hold to speak.")
                .font(.system(size: 12, weight: .medium))
                .foregroundColor(DS.Colors.textSecondary)
                .frame(maxWidth: .infinity, alignment: .leading)
        case .email:
            VStack(alignment: .leading, spacing: 4) {
                Text("Drop your email to get started.")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(DS.Colors.textSecondary)
                Text("Saved on this Mac only. Glint downloads and runs Qwen itself — no separate AI app or account.")
                    .font(.system(size: 11))
                    .foregroundColor(DS.Colors.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        case .start:
            VStack(alignment: .leading, spacing: 10) {
                Text("Glint can choose the right teaching agent for each question.")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(DS.Colors.textSecondary)
                agentPickerSection
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        case .permissionsRevoked:
            VStack(alignment: .leading, spacing: 6) {
                Text("Permissions needed")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundColor(DS.Colors.textSecondary)
                Text("Some permissions were revoked. Grant all four below to keep using Glint.")
                    .font(.system(size: 11))
                    .foregroundColor(DS.Colors.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        case .introduction:
            VStack(alignment: .leading, spacing: 6) {
                GlintMark(size: 56)
                    .frame(maxWidth: .infinity)
                    .padding(.bottom, 2)

                Text("Hi, I'm Glint.")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundColor(DS.Colors.textSecondary)
                Text("A little companion that sits beside your cursor and helps when something on screen gets in the way.")
                    .font(.system(size: 11))
                    .foregroundColor(DS.Colors.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
                Text("Nothing runs in the background. Glint captures once when summoned and processes that frame locally with its built-in Qwen model. It is not saved unless you choose to save it.")
                    .font(.system(size: 11))
                    .foregroundColor(DS.Colors.mutedAside)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// The email step and the Start button are the same slot: submit first,
    /// then meet the companion.
    @ViewBuilder
    private var startOnboardingSection: some View {
        if model.hasSubmittedEmail {
            Button {
                model.startOnboarding()
            } label: {
                Text("Start")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(DS.Colors.textOnAccent)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
                    .background(
                        RoundedRectangle(cornerRadius: DS.CornerRadius.large, style: .continuous)
                            .fill(DS.Colors.accent)
                    )
            }
            .buttonStyle(.plain)
            .pointerCursor()
        } else {
            VStack(spacing: 8) {
                TextField("Enter your email", text: $emailInput)
                    .textFieldStyle(.plain)
                    .font(.system(size: 13))
                    .foregroundColor(DS.Colors.textPrimary)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(
                        RoundedRectangle(cornerRadius: DS.CornerRadius.medium, style: .continuous)
                            .fill(DS.Colors.surface3)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: DS.CornerRadius.medium, style: .continuous)
                            .stroke(DS.Colors.borderSubtle, lineWidth: 0.5)
                    )

                Button {
                    model.submitOnboardingEmail(emailInput)
                } label: {
                    Text("Submit")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundColor(DS.Colors.textOnAccent)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                        .background(
                            RoundedRectangle(cornerRadius: DS.CornerRadius.large, style: .continuous)
                                .fill(
                                    trimmedEmail.isEmpty
                                        ? DS.Colors.accent.opacity(0.4)
                                        : DS.Colors.accent
                                )
                        )
                }
                .buttonStyle(.plain)
                .pointerCursor()
                .disabled(trimmedEmail.isEmpty)
            }
        }
    }

    private var agentPickerSection: some View {
        VStack(alignment: .leading, spacing: 7) {
            if step == .ready {
                Text("LEARNING AGENT")
                    .font(.system(size: 10, weight: .semibold, design: .rounded))
                    .foregroundColor(DS.Colors.textTertiary)
            }

            ForEach(LearningAgent.allCases) { agent in
                Button {
                    model.selectAgent(agent)
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: agent.icon)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundColor(
                                model.selectedAgent == agent
                                    ? DS.Colors.textOnAccent
                                    : DS.Colors.textSecondary
                            )
                            .frame(width: 24, height: 24)
                            .background(
                                Circle().fill(
                                    model.selectedAgent == agent
                                        ? DS.Colors.accent
                                        : DS.Colors.surface3
                                )
                            )

                        VStack(alignment: .leading, spacing: 1) {
                            Text(agent.name)
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundColor(DS.Colors.textSecondary)
                            Text(agent.summary)
                                .font(.system(size: 10))
                                .foregroundColor(DS.Colors.textTertiary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: 4)
                        if model.selectedAgent == agent {
                            Image(systemName: "checkmark")
                                .font(.system(size: 10, weight: .bold))
                                .foregroundColor(DS.Colors.accent)
                        }
                    }
                    .padding(.horizontal, 9)
                    .padding(.vertical, 7)
                    .background(
                        RoundedRectangle(cornerRadius: DS.CornerRadius.medium, style: .continuous)
                            .fill(
                                model.selectedAgent == agent
                                    ? DS.Colors.accent.opacity(0.12)
                                    : Color.white.opacity(0.035)
                            )
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: DS.CornerRadius.medium, style: .continuous)
                            .stroke(
                                model.selectedAgent == agent
                                    ? DS.Colors.accent.opacity(0.55)
                                    : DS.Colors.borderSubtle,
                                lineWidth: 0.5
                            )
                    )
                }
                .buttonStyle(.plain)
                .pointerCursor()
            }
        }
    }

    private var tutorRow: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(model.hintLevel.progressLabel)
                .font(.system(size: 11, weight: .medium))
                .foregroundColor(DS.Colors.textTertiary)
            HStack(spacing: 12) {
                tutorButton("Hint", icon: "lightbulb", action: model.tutorHint)
                    .disabled(model.hintLevel == .fullAnswer)
                tutorButton("Show answer", icon: "eye", action: model.tutorShowAnswer)
                tutorButton("New problem", icon: "arrow.counterclockwise", action: model.tutorNewProblem)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func tutorButton(_ title: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: icon)
                    .font(.system(size: 11, weight: .medium))
                Text(title)
                    .font(.system(size: 12, weight: .medium))
            }
            .foregroundColor(DS.Colors.textTertiary)
        }
        .buttonStyle(.plain)
        .pointerCursor()
    }

    private var agentJobsRow: some View {
        Button {
            model.showAgentJobs()
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "person.2.wave.2")
                    .font(.system(size: 11, weight: .medium))
                Text("Agents…")
                    .font(.system(size: 12, weight: .medium))
            }
            .foregroundColor(DS.Colors.textTertiary)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .buttonStyle(.plain)
        .pointerCursor()
    }

    private var replayOnboardingRow: some View {
        Button {
            model.replayOnboarding()
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "play.circle")
                    .font(.system(size: 11, weight: .medium))
                Text("Watch onboarding again")
                    .font(.system(size: 12, weight: .medium))
            }
            .foregroundColor(DS.Colors.textTertiary)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .buttonStyle(.plain)
        .pointerCursor()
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
        VStack(spacing: 0) {
            HStack {
                Text("Model")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundColor(DS.Colors.textSecondary)

                Spacer()

                Text(model.localModelState.label)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(
                        model.localModelState.isReady
                            ? DS.Colors.textTertiary
                            : model.statusDotColor
                    )
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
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

            if case let .failed(message) = model.localModelState {
                VStack(alignment: .trailing, spacing: 5) {
                    Text(message)
                        .font(.system(size: 10))
                        .foregroundColor(DS.Colors.textTertiary)
                        .multilineTextAlignment(.trailing)
                    Button("Try again") { model.prepareLocalModel() }
                        .font(.system(size: 10, weight: .semibold))
                        .buttonStyle(.plain)
                        .foregroundColor(DS.Colors.accent)
                        .pointerCursor()
                }
                .frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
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

    private var visualDebugRow: some View {
        Toggle(
            "Visual coordinate debug",
            isOn: Binding(
                get: { model.visualDebugEnabled },
                set: model.setVisualDebugEnabled
            )
        )
        .toggleStyle(.switch)
        .controlSize(.small)
        .font(.system(size: 12))
        .foregroundColor(DS.Colors.textSecondary)
        .accessibilityHint("Shows target coordinates and the display identifier")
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

    private var planCard: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("On-device tutor")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(DS.Colors.textSecondary)
                    Text("Unlimited offline · no weekly limit")
                        .font(.system(size: 10))
                        .foregroundColor(DS.Colors.textTertiary)
                }
                Spacer()
                Text("FREE")
                    .font(.system(size: 9, weight: .bold, design: .rounded))
                    .foregroundColor(DS.Colors.success)
            }

            Button {
                if let url = URL(string: "http://127.0.0.1:3000/pro") {
                    NSWorkspace.shared.open(url)
                }
            } label: {
                HStack {
                    Text("Hosted Pro · ₹2,000/month")
                        .font(.system(size: 11, weight: .semibold))
                    Spacer()
                    Text("15 / 5 hr · 30 / day")
                        .font(.system(size: 10))
                }
                .foregroundColor(DS.Colors.accent)
            }
            .buttonStyle(.plain)
            .pointerCursor()
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: DS.CornerRadius.medium, style: .continuous)
                .fill(Color.white.opacity(0.04))
        )
        .overlay(
            RoundedRectangle(cornerRadius: DS.CornerRadius.medium, style: .continuous)
                .stroke(DS.Colors.borderSubtle, lineWidth: 0.5)
        )
    }

    private var footerSection: some View {
        HStack {
            Button {
                NSApp.terminate(nil)
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "power")
                        .font(.system(size: 11, weight: .medium))
                    Text("Quit Glint")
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
                        Text("Relaunch Glint")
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

/// Posts "Agent finished" (or failed) to Notification Center. Needs a bundle, so `swift run` skips it.
@MainActor
func notifyAgentJobFinished(_ job: AgentJob) {
    guard Bundle.main.bundleIdentifier != nil else { return }
    let content = UNMutableNotificationContent()
    content.title = job.status == .failed ? "\(job.name) hit a problem" : "\(job.name) finished"
    content.body = String((job.result ?? job.task).prefix(200))
    let request = UNNotificationRequest(identifier: job.id.uuidString, content: content, trigger: nil)
    Task {
        let center = UNUserNotificationCenter.current()
        guard (try? await center.requestAuthorization(options: [.alert, .sound])) == true else { return }
        try? await center.add(request)
    }
}
