import AppKit
import Combine
import SwiftUI

func navigationDuration(for distance: CGFloat) -> TimeInterval {
    min(max(TimeInterval(distance / 4_000), 0.15), 0.25)
}

func navigationBezierPoint(from start: CGPoint, to end: CGPoint, progress: CGFloat) -> CGPoint {
    let linear = min(max(progress, 0), 1)
    let t = linear * linear * (3 - 2 * linear)
    let distance = hypot(end.x - start.x, end.y - start.y)
    let control = CGPoint(
        x: (start.x + end.x) / 2,
        y: (start.y + end.y) / 2 - min(distance * 0.2, 80)
    )
    let inverse = 1 - t
    return CGPoint(
        x: inverse * inverse * start.x + 2 * inverse * t * control.x + t * t * end.x,
        y: inverse * inverse * start.y + 2 * inverse * t * control.y + t * t * end.y
    )
}

enum FloatingOverlayPlacement: Equatable {
    case belowRight
    case belowLeft
    case aboveRight
    case aboveLeft
}

func floatingOverlayPlacement(at point: CGPoint, in size: CGSize) -> FloatingOverlayPlacement {
    switch (point.x < size.width / 2, point.y < size.height / 2) {
    case (true, true): .belowRight
    case (false, true): .belowLeft
    case (true, false): .aboveRight
    case (false, false): .aboveLeft
    }
}

private func navigationTangentAngle(from start: CGPoint, to end: CGPoint, progress: CGFloat) -> Double {
    let linear = min(max(progress, 0), 1)
    let t = linear * linear * (3 - 2 * linear)
    let distance = hypot(end.x - start.x, end.y - start.y)
    let control = CGPoint(
        x: (start.x + end.x) / 2,
        y: (start.y + end.y) / 2 - min(distance * 0.2, 80)
    )
    let dx = 2 * ((1 - t) * (control.x - start.x) + t * (end.x - control.x))
    let dy = 2 * ((1 - t) * (control.y - start.y) + t * (end.y - control.y))
    return atan2(dy, dx) * 180 / .pi + 90
}

@MainActor
final class OverlayModel: ObservableObject {
    enum Activity: Equatable {
        case idle
        case armed
        case listening
        case processing
        case speaking
        case failed
    }

    @Published var cursor = NSEvent.mouseLocation
    @Published var activity: Activity = .idle
    @Published var audioPowerLevel: CGFloat = 0
    @Published var dictationText = ""
    @Published var target: OverlayTarget?
    @Published var message: String?
    /// The line streamed onto the cursor during the first-run walkthrough.
    /// Nil whenever the walkthrough is not running.
    @Published var onboardingPrompt: String?
    /// Icon shown beside that line: the shortcut reminder belongs on the
    /// invitation, not on the greeting.
    @Published var onboardingPromptIcon: String?
}

@MainActor
final class OverlayController {
    /// Overlay panels sit at screen-saver level so they float over every app;
    /// the prompt panel places itself one level above so typing still works.
    static let overlayLevel = NSWindow.Level.screenSaver

    let model = OverlayModel()

    private var panels: [NSPanel] = []
    private var cursorTimer: Timer?
    private var clearTask: Task<Void, Never>?
    private var screenObserver: NSObjectProtocol?

    func start() {
        guard cursorTimer == nil else { return }
        rebuildPanels()
        cursorTimer = Timer.scheduledTimer(withTimeInterval: 0.016, repeats: true) { [weak model] _ in
            MainActor.assumeIsolated {
                model?.cursor = NSEvent.mouseLocation
            }
        }
        RunLoop.main.add(cursorTimer!, forMode: .common)
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.rebuildPanels() }
        }
    }

    func stop() {
        clearTask?.cancel()
        cursorTimer?.invalidate()
        cursorTimer = nil
        if let screenObserver {
            NotificationCenter.default.removeObserver(screenObserver)
            self.screenObserver = nil
        }
        panels.forEach { $0.orderOut(nil) }
        panels.removeAll()
    }

    /// Starts a first-run line on the cursor that `appendOnboardingPrompt`
    /// then fills in a character at a time, so the companion reads as if it is
    /// talking.
    func presentOnboardingPrompt(icon: String? = "keyboard") {
        model.onboardingPromptIcon = icon
        model.onboardingPrompt = ""
    }

    func appendOnboardingPrompt(_ text: String) {
        model.onboardingPrompt = (model.onboardingPrompt ?? "") + text
    }

    func dismissOnboardingPrompt() {
        model.onboardingPrompt = nil
    }

    func showMessage(_ message: String, activity: OverlayModel.Activity, for duration: Duration = .seconds(4)) {
        clearTask?.cancel()
        model.target = nil
        model.message = message
        model.activity = activity
        clearTask = Task { [weak self] in
            try? await Task.sleep(for: duration)
            guard !Task.isCancelled else { return }
            self?.model.message = nil
            self?.model.activity = .idle
        }
    }

    func dismissResponse() {
        clearTask?.cancel()
        clearTask = nil
        model.target = nil
        model.message = nil
        model.activity = .idle
    }

    /// Draws the companion to a point the model chose and shows the label with
    /// the answer. When the model also returned pen paths, the companion
    /// strokes those paths on screen once it lands, so the mark itself carries
    /// the explanation.
    func point(
        to location: CGPoint,
        on displayID: CGDirectDisplayID,
        label: String,
        answer: String,
        strokes: [[CGPoint]] = [],
        debugText: String? = nil
    ) {
        clearTask?.cancel()
        model.message = nil
        model.activity = .idle
        model.target = OverlayTarget(
            displayID: displayID,
            location: location,
            label: label,
            answer: answer,
            debugText: debugText,
            strokes: strokes
        )
    }

    private func rebuildPanels() {
        panels.forEach { $0.orderOut(nil) }
        panels = NSScreen.screens.compactMap { screen in
            guard let id = displayID(for: screen) else { return nil }
            let panel = OverlayPanel(
                contentRect: screen.frame,
                styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered,
                defer: false,
                screen: screen
            )
            panel.level = OverlayController.overlayLevel
            panel.backgroundColor = .clear
            panel.isOpaque = false
            panel.hasShadow = false
            // The overlay is a pure drawing surface: it never takes the
            // pointer, so clicks and drags always reach the app underneath.
            panel.ignoresMouseEvents = true
            panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary]
            panel.hidesOnDeactivate = false

            let hosting = NSHostingView(rootView: BuddyView(model: model, screenFrame: screen.frame, displayID: id))
            hosting.frame = CGRect(origin: .zero, size: screen.frame.size)
            hosting.autoresizingMask = [.width, .height]
            panel.contentView = hosting

            panel.orderFrontRegardless()
            return panel
        }
    }
}

private enum NavigationPhase: Equatable {
    case following
    case outward
    case pointing
    case returning
}

/// Overlay panel that can never become key, so the overlay never interrupts
/// typing in whatever the person is actually working in.
private final class OverlayPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

private struct BuddyView: View {
    @ObservedObject var model: OverlayModel
    let screenFrame: CGRect
    let displayID: CGDirectDisplayID

    @State private var navigationPhase = NavigationPhase.following
    @State private var flightPosition = CGPoint.zero
    @State private var flightRotation = -35.0
    @State private var flightScale: CGFloat = 1
    @State private var navigationText = ""
    @State private var navigationLabelOpacity = 0.0
    @State private var navigationTask: Task<Void, Never>?
    /// The pen paths for the answer being pointed at, in this screen's
    /// coordinates, and how far each one has been stroked in. Held locally so
    /// the drawing can fade with the label before the companion flies back.
    @State private var drawnPaths: [[CGPoint]] = []
    @State private var strokeProgress: [CGFloat] = []
    @State private var drawingOpacity = 1.0

    private var isCursorScreen: Bool { screenFrame.contains(model.cursor) }
    private var isTargetScreen: Bool { model.target?.displayID == displayID }
    private var shouldShow: Bool { isTargetScreen || (model.target == nil && isCursorScreen) }
    private var isPromptActivity: Bool {
        model.activity == .armed || model.activity == .listening || model.activity == .processing
    }

    private var trackingPosition: CGPoint {
        localPosition(
            for: CGPoint(
                x: model.cursor.x + 26,
                y: model.cursor.y - 18
            ),
            margin: 12
        )
    }

    private var displayPosition: CGPoint {
        navigationPhase == .following ? trackingPosition : flightPosition
    }

    private var guidanceTargetPosition: CGPoint? {
        guard let target = model.target, target.displayID == displayID else { return nil }
        return localPosition(for: target.location, margin: 20)
    }

    private var displayedRotation: Double {
        navigationPhase == .following ? -35 : flightRotation
    }

    private var responseTitle: String? {
        navigationText.isEmpty ? nil : navigationText
    }

    private var responseMessage: String? {
        if !navigationText.isEmpty { return model.target?.answer }
        return model.message
    }

    private var floatingPlacement: FloatingOverlayPlacement {
        floatingOverlayPlacement(at: displayPosition, in: screenFrame.size)
    }

    private var floatingContentAlignment: Alignment {
        switch floatingPlacement {
        case .belowRight: .topLeading
        case .belowLeft: .topTrailing
        case .aboveRight: .bottomLeading
        case .aboveLeft: .bottomTrailing
        }
    }

    private var floatingContentOffset: CGSize {
        switch floatingPlacement {
        case .belowRight: CGSize(width: 22, height: 18)
        case .belowLeft: CGSize(width: -22, height: 18)
        case .aboveRight: CGSize(width: 22, height: -18)
        case .aboveLeft: CGSize(width: -22, height: -18)
        }
    }

    private var transitionAnchor: UnitPoint {
        switch floatingPlacement {
        case .belowRight: .topLeading
        case .belowLeft: .topTrailing
        case .aboveRight: .bottomLeading
        case .aboveLeft: .bottomTrailing
        }
    }

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .topLeading) {
                if shouldShow {
                    if model.target?.debugText != nil {
                        CoordinateDebugGrid()
                    }
                    if let target = guidanceTargetPosition {
                        GuidanceDrawing(from: trackingPosition, to: target)
                        if let debugText = model.target?.debugText {
                            VisualDebugMarker(text: debugText)
                                .position(target)
                        }
                    }

                    if !drawnPaths.isEmpty {
                        DrawingStrokes(paths: drawnPaths, progress: strokeProgress)
                            .opacity(drawingOpacity)
                    }

                    buddy
                        .overlay(alignment: floatingContentAlignment) {
                            if let responseMessage, !responseMessage.isEmpty {
                                ResponseCard(
                                    title: responseTitle,
                                    message: responseMessage,
                                    isError: model.activity == .failed
                                )
                                .offset(floatingContentOffset)
                                .scaleEffect(
                                    navigationText.isEmpty ? 1 : 0.94 + navigationLabelOpacity * 0.06,
                                    anchor: transitionAnchor
                                )
                                .opacity(navigationText.isEmpty ? 1 : navigationLabelOpacity)
                                .transition(.scale(scale: 0.92, anchor: transitionAnchor).combined(with: .opacity))
                            }

                            if isPromptActivity {
                                DictationHUD(
                                    activity: model.activity,
                                    audioPowerLevel: model.audioPowerLevel
                                )
                                .offset(floatingContentOffset)
                                .transition(.scale(scale: 0.92, anchor: transitionAnchor).combined(with: .opacity))
                            }

                            if let prompt = model.onboardingPrompt, !prompt.isEmpty {
                                OnboardingPromptCard(text: prompt, hintIcon: model.onboardingPromptIcon)
                                    .offset(floatingContentOffset)
                                    .transition(.scale(scale: 0.92, anchor: transitionAnchor).combined(with: .opacity))
                            }
                        }
                        .position(displayPosition)
                        .animation(navigationPhase == .following ? .easeOut(duration: 0.2) : nil, value: displayPosition)
                        .animation(.easeOut(duration: 0.2), value: model.message)
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
        }
        .animation(.spring(response: 0.3, dampingFraction: 0.82), value: model.activity)
        .onAppear {
            if let target = model.target, target.displayID == displayID {
                beginNavigation(to: target)
            }
        }
        .onChange(of: model.target) { _, target in
            if let target, target.displayID == displayID {
                beginNavigation(to: target)
            } else if navigationPhase != .following {
                cancelNavigation()
            }
        }
        .onDisappear {
            navigationTask?.cancel()
        }
        .ignoresSafeArea()
    }

    private var buddy: some View {
        ZStack {
            CursorTriangle()
                .fill(Color.glintAccent)
                .frame(width: 16, height: 16)
                .rotationEffect(.degrees(displayedRotation))
                .scaleEffect(flightScale)
                .shadow(
                    color: .glintAccent,
                    radius: 8 + (flightScale - 1) * 20
                )
                .opacity(
                    model.activity == .idle
                        || model.activity == .armed
                        || model.activity == .speaking
                        ? 1
                        : 0
                )
                .animation(.easeIn(duration: 0.25), value: model.activity)

            CursorWaveform(audioPowerLevel: model.audioPowerLevel)
                .opacity(model.activity == .listening ? 1 : 0)
                .animation(.easeIn(duration: 0.15), value: model.activity)

            CursorSpinner()
                .opacity(model.activity == .processing ? 1 : 0)
                .animation(.easeIn(duration: 0.15), value: model.activity)

            Image(systemName: "exclamationmark.circle.fill")
                .font(.system(size: 16, weight: .bold))
                .foregroundStyle(Color.glintAccent)
                .opacity(model.activity == .failed ? 1 : 0)
        }
        .frame(width: 16, height: 16)
        .accessibilityHidden(true)
    }

    private func localPosition(for global: CGPoint, margin: CGFloat) -> CGPoint {
        CGPoint(
            x: min(max(global.x - screenFrame.minX, margin), screenFrame.width - margin),
            y: min(max(screenFrame.maxY - global.y, margin), screenFrame.height - margin)
        )
    }

    /// Unlike the cursor, a drawn stroke keeps its shape to the very edge of
    /// the screen: clamping its points would squash the mark.
    private func localDrawingPoint(_ global: CGPoint) -> CGPoint {
        CGPoint(x: global.x - screenFrame.minX, y: screenFrame.maxY - global.y)
    }

    private func beginNavigation(to target: OverlayTarget) {
        navigationTask?.cancel()
        navigationText = ""
        navigationLabelOpacity = 0
        flightScale = 1
        let start = trackingPosition
        let destination = localPosition(
            for: CGPoint(
                x: target.location.x + 8,
                y: target.location.y - 12
            ),
            margin: 20
        )
        flightPosition = start
        navigationPhase = .outward
        // Every stroke starts invisible so the mark is drawn on arrival, not
        // carried in with the flight.
        drawnPaths = target.strokes.map { stroke in stroke.map(localDrawingPoint) }
        strokeProgress = Array(repeating: 0, count: drawnPaths.count)
        drawingOpacity = 1

        navigationTask = Task { @MainActor in
            guard await fly(from: start, to: destination) else {
                if !Task.isCancelled { finishNavigation() }
                return
            }

            navigationPhase = .pointing
            flightRotation = -35
            flightScale = 1

            // The mark goes down before the companion names it, one stroke at
            // a time the way a pen would move, so the explanation arrives
            // drawn rather than only described.
            for index in strokeProgress.indices {
                guard !Task.isCancelled else { return }
                withAnimation(.easeOut(duration: 0.2)) {
                    strokeProgress[index] = 1
                }
                try? await Task.sleep(for: .milliseconds(200))
            }

            for character in target.label {
                guard !Task.isCancelled else { return }
                navigationText.append(character)
                if navigationText.count == 1 {
                    withAnimation(.spring(response: 0.24, dampingFraction: 0.72)) {
                        navigationLabelOpacity = 1
                    }
                }
                try? await Task.sleep(for: .milliseconds(28))
            }

            do {
                try await Task.sleep(for: .seconds(7))
            } catch {
                return
            }
            withAnimation(.easeOut(duration: 0.3)) {
                navigationLabelOpacity = 0
                drawingOpacity = 0
            }

            let returnDestination = trackingPosition
            navigationPhase = .returning
            guard await fly(
                from: flightPosition,
                to: returnDestination,
                cancelIfCursorMovesFrom: returnDestination
            ) else {
                finishNavigation()
                return
            }
            finishNavigation()
        }
    }

    private func fly(
        from start: CGPoint,
        to destination: CGPoint,
        cancelIfCursorMovesFrom returnDestination: CGPoint? = nil
    ) async -> Bool {
        let distance = hypot(destination.x - start.x, destination.y - start.y)
        let duration = navigationDuration(for: distance)
        let startedAt = Date.timeIntervalSinceReferenceDate

        while !Task.isCancelled {
            if let returnDestination,
               hypot(
                   trackingPosition.x - returnDestination.x,
                   trackingPosition.y - returnDestination.y
               ) > 100 {
                return false
            }

            let linear = min(
                CGFloat((Date.timeIntervalSinceReferenceDate - startedAt) / duration),
                1
            )
            flightPosition = navigationBezierPoint(
                from: start,
                to: destination,
                progress: linear
            )
            flightRotation = navigationTangentAngle(
                from: start,
                to: destination,
                progress: linear
            )
            flightScale = 1 + sin(linear * .pi) * 0.3

            if linear >= 1 { return true }
            try? await Task.sleep(for: .milliseconds(16))
        }
        return false
    }

    private func finishNavigation() {
        navigationTask = nil
        navigationPhase = .following
        navigationText = ""
        navigationLabelOpacity = 0
        flightScale = 1
        drawnPaths = []
        strokeProgress = []
        drawingOpacity = 1
        model.target = nil
        model.message = nil
    }

    private func cancelNavigation() {
        navigationTask?.cancel()
        navigationTask = nil
        navigationPhase = .following
        navigationText = ""
        navigationLabelOpacity = 0
        flightScale = 1
        drawnPaths = []
        strokeProgress = []
        drawingOpacity = 1
    }
}

/// The invitation shown on the cursor at the end of the first-run walkthrough,
/// asking the person to try the shortcut for themselves.
private struct OnboardingPromptCard: View {
    let text: String
    var hintIcon: String?

    var body: some View {
        HStack(spacing: DS.Spacing.sm) {
            if let hintIcon {
                Image(systemName: hintIcon)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(DS.Colors.accentText)
            }

            Text(text)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(DS.Colors.textPrimary)
                .lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(width: 268, alignment: .leading)
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(
            RoundedRectangle(cornerRadius: DS.CornerRadius.large, style: .continuous)
                .fill(DS.Colors.surface1.opacity(0.97))
                .overlay {
                    RoundedRectangle(cornerRadius: DS.CornerRadius.large, style: .continuous)
                        .stroke(DS.Colors.borderSubtle.opacity(0.8), lineWidth: 1)
                }
                .shadow(color: .black.opacity(0.34), radius: 16, y: 7)
        )
        .accessibilityElement(children: .combine)
    }
}

/// The marks the model drew to explain its answer. Each path animates in on
/// its own, so the explanation looks drawn rather than pasted on.
private struct DrawingStrokes: View {
    let paths: [[CGPoint]]
    let progress: [CGFloat]

    var body: some View {
        ZStack(alignment: .topLeading) {
            ForEach(paths.indices, id: \.self) { index in
                PenStroke(points: paths[index])
                    .trim(from: 0, to: progress.indices.contains(index) ? progress[index] : 0)
                    .stroke(
                        Color.glintAccent,
                        style: StrokeStyle(lineWidth: 3, lineCap: .round, lineJoin: .round)
                    )
                    .shadow(color: Color.glintAccent.opacity(0.35), radius: 4)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

private struct VisualDebugMarker: View {
    let text: String

    var body: some View {
        ZStack {
            Circle().stroke(Color.glintAccent, lineWidth: 1).frame(width: 28, height: 28)
            Rectangle().fill(Color.glintAccent).frame(width: 38, height: 1)
            Rectangle().fill(Color.glintAccent).frame(width: 1, height: 38)
            Text(text)
                .font(.system(size: 10, design: .monospaced))
                .foregroundStyle(DS.Colors.textPrimary)
                .padding(5)
                .background(DS.Colors.surface1.opacity(0.95), in: RoundedRectangle(cornerRadius: 4))
                .offset(y: 34)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

private struct CoordinateDebugGrid: View {
    var body: some View {
        Canvas { context, size in
            var path = Path()
            stride(from: CGFloat.zero, through: size.width, by: 100).forEach { x in
                path.move(to: CGPoint(x: x, y: 0))
                path.addLine(to: CGPoint(x: x, y: size.height))
            }
            stride(from: CGFloat.zero, through: size.height, by: 100).forEach { y in
                path.move(to: CGPoint(x: 0, y: y))
                path.addLine(to: CGPoint(x: size.width, y: y))
            }
            context.stroke(path, with: .color(Color.glintAccent.opacity(0.28)), lineWidth: 0.5)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// A pen path rounded through the model's points, so a handful of them reads
/// as a hand-drawn mark instead of a polygon.
private struct PenStroke: Shape {
    let points: [CGPoint]

    func path(in rect: CGRect) -> Path {
        Path { path in
            guard let first = points.first, let last = points.last else { return }
            path.move(to: first)
            guard points.count > 2 else {
                path.addLine(to: last)
                return
            }
            for index in 1..<points.count {
                let previous = points[index - 1]
                let current = points[index]
                path.addQuadCurve(
                    to: CGPoint(x: (previous.x + current.x) / 2, y: (previous.y + current.y) / 2),
                    control: previous
                )
            }
            path.addLine(to: last)
        }
    }
}

/// The dashed arc the companion flies along to reach the point the model chose.
/// The arc lands exactly on the target, so the label and the companion's
/// resting position mark the location without circling it.
private struct GuidanceDrawing: View {
    let from: CGPoint
    let to: CGPoint

    var body: some View {
        ZStack(alignment: .topLeading) {
            Path { path in
                let distance = hypot(to.x - from.x, to.y - from.y)
                path.move(to: from)
                path.addQuadCurve(
                    to: to,
                    control: CGPoint(
                        x: (from.x + to.x) / 2,
                        y: (from.y + to.y) / 2 - min(distance * 0.2, 80)
                    )
                )
            }
            .trim(from: 0, to: 0.98)
            .stroke(
                Color.glintAccent.opacity(0.82),
                style: StrokeStyle(lineWidth: 3, lineCap: .round, dash: [8, 7])
            )
            .shadow(color: Color.glintAccent.opacity(0.3), radius: 4)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

private struct ResponseCard: View {
    let title: String?
    let message: String
    let isError: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if isError {
                HStack(spacing: DS.Spacing.sm) {
                    Image(systemName: "exclamationmark.circle.fill")
                    Text("Couldn’t guide this step")
                }
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(DS.Colors.destructiveText)
            } else {
                HStack(spacing: 8) {
                    Text("Think with Glint")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(DS.Colors.textPrimary)

                    Spacer(minLength: 8)

                    Text("GUIDED")
                        .font(.system(size: 8, weight: .bold))
                        .tracking(0.7)
                        .foregroundStyle(DS.Colors.accentText)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 4)
                        .background(DS.Colors.accent.opacity(0.13), in: Capsule())
                }

                if let title, !title.isEmpty {
                    HStack(spacing: 6) {
                        Image(systemName: "scope")
                        Text(title)
                    }
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(DS.Colors.textSecondary)
                }
            }

            Text(message)
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(DS.Colors.textPrimary)
                .lineSpacing(4)
                .fixedSize(horizontal: false, vertical: true)

            if !isError {
                Divider()
                    .overlay(DS.Colors.borderSubtle.opacity(0.75))

                HStack(spacing: 7) {
                    Image(systemName: "arrow.turn.down.right")
                    Text("Your turn — answer it, then press Fn–Option")
                }
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(DS.Colors.textSecondary)
            }
        }
        .frame(width: 360, alignment: .leading)
        .padding(.horizontal, 17)
        .padding(.vertical, 15)
        .background(
            RoundedRectangle(cornerRadius: DS.CornerRadius.large, style: .continuous)
                .fill(DS.Colors.surface1.opacity(0.97))
                .overlay {
                    RoundedRectangle(cornerRadius: DS.CornerRadius.large, style: .continuous)
                        .stroke(DS.Colors.borderSubtle.opacity(0.8), lineWidth: 1)
                }
                .shadow(color: .black.opacity(0.32), radius: 24, y: 10)
        )
        .accessibilityElement(children: .combine)
    }
}

private struct DictationHUD: View {
    let activity: OverlayModel.Activity
    let audioPowerLevel: CGFloat

    var body: some View {
        HStack(spacing: DS.Spacing.sm) {
            Group {
                if activity == .armed {
                    Image(systemName: "keyboard")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(DS.Colors.accentText)
                } else if activity == .listening {
                    CursorWaveform(audioPowerLevel: audioPowerLevel)
                } else {
                    CursorSpinner()
                }
            }
            .frame(width: 26, height: 26)
            .background(DS.Colors.accent.opacity(0.16), in: Circle())

            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(DS.Colors.textPrimary)

                Text(detail)
                    .font(.system(size: 10, weight: .regular))
                    .foregroundStyle(DS.Colors.textSecondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 10)
        .frame(width: 248, height: 48)
        .background(
            RoundedRectangle(cornerRadius: DS.CornerRadius.extraLarge, style: .continuous)
                .fill(DS.Colors.surface1.opacity(0.97))
                .overlay {
                    RoundedRectangle(cornerRadius: DS.CornerRadius.extraLarge, style: .continuous)
                        .stroke(DS.Colors.borderSubtle.opacity(0.8), lineWidth: 1)
                }
                .shadow(color: .black.opacity(0.34), radius: 16, y: 7)
        )
        .accessibilityElement(children: .combine)
        .accessibilityLabel(accessibilityText)
    }

    private var title: String {
        switch activity {
        case .armed:
            return "Keep holding to speak"
        case .listening:
            return "Listening"
        default:
            return "Reading this screen"
        }
    }

    private var detail: String {
        switch activity {
        case .armed:
            return "Release now to type"
        case .listening:
            return "Release to ask"
        default:
            return "Preparing your answer…"
        }
    }

    private var accessibilityText: String {
        switch activity {
        case .armed:
            return "Release Fn Option to type, or keep holding to speak"
        case .listening:
            return "Listening. Release Fn Option to ask"
        default:
            return "Reading this screen and preparing your answer"
        }
    }
}

private extension Color {
    static let glintAccent = DS.Colors.overlayAccent
}

private struct CursorTriangle: Shape {
    func path(in rect: CGRect) -> Path {
        let size = min(rect.width, rect.height)
        let height = size * sqrt(3) / 2

        return Path { path in
            path.move(to: CGPoint(x: rect.midX, y: rect.midY - height / 1.5))
            path.addLine(to: CGPoint(x: rect.midX - size / 2, y: rect.midY + height / 3))
            path.addLine(to: CGPoint(x: rect.midX + size / 2, y: rect.midY + height / 3))
            path.closeSubpath()
        }
    }
}

private struct CursorWaveform: View {
    let audioPowerLevel: CGFloat
    private let profile: [CGFloat] = [0.4, 0.7, 1, 0.7, 0.4]

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 36)) { context in
            HStack(alignment: .center, spacing: 2) {
                ForEach(profile.indices, id: \.self) { index in
                    RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                        .fill(Color.glintAccent)
                        .frame(width: 2, height: barHeight(index, at: context.date))
                }
            }
            .shadow(color: Color.glintAccent.opacity(0.35), radius: 4)
            .animation(.linear(duration: 0.08), value: audioPowerLevel)
        }
    }

    private func barHeight(_ index: Int, at date: Date) -> CGFloat {
        let phase = CGFloat(date.timeIntervalSinceReferenceDate * 3.6) + CGFloat(index) * 0.35
        let normalizedLevel = max(audioPowerLevel - 0.008, 0)
        let easedLevel = pow(min(normalizedLevel * 2.85, 1), 0.76)
        return 3 + easedLevel * 10 * profile[index] + (sin(phase) + 1) / 2 * 1.5
    }
}

private struct CursorSpinner: View {
    @State private var isSpinning = false

    var body: some View {
        Circle()
            .trim(from: 0.15, to: 0.85)
            .stroke(
                Color.glintAccent,
                style: StrokeStyle(lineWidth: 2.5, lineCap: .round)
            )
            .frame(width: 14, height: 14)
            .rotationEffect(.degrees(isSpinning ? 360 : 0))
            .shadow(color: Color.glintAccent.opacity(0.35), radius: 4)
            .onAppear {
                withAnimation(.linear(duration: 0.8).repeatForever(autoreverses: false)) {
                    isSpinning = true
                }
            }
    }
}
