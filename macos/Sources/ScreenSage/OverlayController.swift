import AppKit
import Combine
import SwiftUI

func navigationDuration(for distance: CGFloat) -> TimeInterval {
    min(max(TimeInterval(distance / 800), 0.6), 1.4)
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
    @Published var focusLocation: CGPoint?
    @Published var target: OverlayTarget?
    @Published var message: String?
    /// Global (AppKit) points of the circle the person is drawing with the
    /// pointer during an active interaction, oldest first.
    @Published var drawnPath: [CGPoint] = []
    @Published var isDrawingPath = false
    /// 1 while the drawn circle should be visible, animating to 0 when it
    /// fades away on its own the way a marker stroke lifts off the screen.
    @Published var drawnPathOpacity: Double = 1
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
    private var strokeFadeTask: Task<Void, Never>?
    private var screenObserver: NSObjectProtocol?
    private var captureEnabled = false
    private var drawScreenFrame: CGRect?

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
        strokeFadeTask?.cancel()
        cursorTimer?.invalidate()
        cursorTimer = nil
        captureEnabled = false
        drawScreenFrame = nil
        if let screenObserver {
            NotificationCenter.default.removeObserver(screenObserver)
            self.screenObserver = nil
        }
        panels.forEach { $0.orderOut(nil) }
        panels.removeAll()
    }

    /// While an interaction is open, the overlay takes over the pointer on the
    /// selected display so a circle can be drawn without the click and drag
    /// reaching the app underneath. The menu bar, Dock, and other displays
    /// keep passing events through.
    func beginDrawSession(on screenFrame: CGRect) {
        drawScreenFrame = screenFrame
        captureEnabled = true
        strokeFadeTask?.cancel()
        model.drawnPath = []
        model.isDrawingPath = false
        model.drawnPathOpacity = 1
        applyCaptureState()
    }

    /// Stops recording pointer input — called as soon as a question is
    /// submitted or an interaction is cancelled. The drawn circle fades out
    /// on its own shortly after the stroke ends; its path data is kept until
    /// the answer arrives so the close-up stays accurate.
    func stopDrawCapture() {
        captureEnabled = false
        drawScreenFrame = nil
        model.isDrawingPath = false
        applyCaptureState()
    }

    private func applyCaptureState() {
        for panel in panels {
            panel.ignoresMouseEvents = !captureEnabled
            guard let capture = panel.contentView as? DrawCaptureView else { continue }
            capture.isEnabled = captureEnabled
            capture.sessionFrame = drawScreenFrame
        }
    }

    fileprivate func handleDraw(_ phase: DrawPathPhase, at point: CGPoint) {
        guard captureEnabled else { return }
        switch phase {
        case .started:
            guard let frame = drawScreenFrame, frame.contains(point) else { return }
            strokeFadeTask?.cancel()
            model.drawnPathOpacity = 1
            model.drawnPath = [point]
            model.isDrawingPath = true
        case .moved:
            guard model.isDrawingPath, model.drawnPath.count < 600,
                  let last = model.drawnPath.last,
                  hypot(point.x - last.x, point.y - last.y) > 1.5 else { return }
            model.drawnPath.append(point)
        case .ended:
            guard model.isDrawingPath else { return }
            model.isDrawingPath = false
            // A plain click is not a circle: drop it and keep the frozen focus.
            if model.drawnPath.count < 4 || drawnPathLength(model.drawnPath) < 80 {
                model.drawnPath = []
                return
            }
            // Like Clicky's marker, the circle lifts off the screen on its
            // own after a beat. The path data survives until the question is
            // submitted so the close-up still captures the circled area.
            scheduleStrokeFade()
        }
    }

    /// Fades the drawn circle out shortly after the stroke ends, the way a
    /// temporary marker annotation lifts off the screen in Clicky. The path
    /// itself is kept; only its visibility animates away.
    private func scheduleStrokeFade() {
        strokeFadeTask?.cancel()
        strokeFadeTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.4))
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.5)) {
                self?.model.drawnPathOpacity = 0
            }
        }
    }

    private func drawnPathLength(_ path: [CGPoint]) -> CGFloat {
        zip(path, path.dropFirst()).reduce(0) { total, pair in
            total + hypot(pair.1.x - pair.0.x, pair.1.y - pair.0.y)
        }
    }

    func showMessage(_ message: String, activity: OverlayModel.Activity, for duration: Duration = .seconds(4)) {
        clearTask?.cancel()
        strokeFadeTask?.cancel()
        model.focusLocation = nil
        model.drawnPath = []
        model.drawnPathOpacity = 1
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
        strokeFadeTask?.cancel()
        model.focusLocation = nil
        model.drawnPath = []
        model.drawnPathOpacity = 1
        model.target = nil
        model.message = nil
        model.activity = .idle
    }

    func focus(at location: CGPoint) {
        model.focusLocation = location
    }

    func clearFocus() {
        strokeFadeTask?.cancel()
        model.focusLocation = nil
        model.drawnPath = []
        model.isDrawingPath = false
        model.drawnPathOpacity = 1
    }

    func point(
        to location: CGPoint,
        on displayID: CGDirectDisplayID,
        label: String,
        circleDiameter: CGFloat,
        answer: String
    ) {
        clearTask?.cancel()
        strokeFadeTask?.cancel()
        model.focusLocation = nil
        model.drawnPath = []
        model.drawnPathOpacity = 1
        model.message = nil
        model.activity = .idle
        model.target = OverlayTarget(
            displayID: displayID,
            location: location,
            label: label,
            answer: answer,
            circleDiameter: circleDiameter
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
            panel.ignoresMouseEvents = !captureEnabled
            panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary]
            panel.hidesOnDeactivate = false

            let capture = DrawCaptureView(frame: CGRect(origin: .zero, size: screen.frame.size))
            capture.isEnabled = captureEnabled
            capture.sessionFrame = drawScreenFrame
            capture.onGesture = { [weak self] phase, point in
                self?.handleDraw(phase, at: point)
            }
            let hosting = NSHostingView(rootView: BuddyView(model: model, screenFrame: screen.frame, displayID: id))
            hosting.frame = capture.bounds
            hosting.autoresizingMask = [.width, .height]
            capture.addSubview(hosting)
            panel.contentView = capture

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

/// Phases of the pointer gesture that draws a circle during an interaction.
private enum DrawPathPhase {
    case started
    case moved
    case ended
}

/// Overlay panel that can never become key, so a pointer-down taken for
/// drawing never steals key status from the prompt panel.
private final class OverlayPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// Hosts the overlay content and, while an interaction is open, takes the
/// pointer on the selected display so a drawn circle never reaches the app
/// underneath. Outside `sessionFrame` (other displays, menu bar, Dock) hit
/// testing returns nil and events keep flowing to whatever is below.
private final class DrawCaptureView: NSView {
    var isEnabled = false
    var sessionFrame: CGRect?
    var onGesture: ((DrawPathPhase, CGPoint) -> Void)?

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard isEnabled, let sessionFrame, let window else { return nil }
        let screenPoint = window.convertToScreen(NSRect(origin: point, size: .zero)).origin
        guard sessionFrame.contains(screenPoint),
              let screen = window.screen,
              screen.visibleFrame.contains(screenPoint) else { return nil }
        return self
    }

    override func mouseDown(with event: NSEvent) {
        emit(.started, with: event)
    }

    override func mouseDragged(with event: NSEvent) {
        emit(.moved, with: event)
    }

    override func mouseUp(with event: NSEvent) {
        emit(.ended, with: event)
    }

    private func emit(_ phase: DrawPathPhase, with event: NSEvent) {
        guard let window else { return }
        let screenPoint = window.convertToScreen(
            NSRect(origin: event.locationInWindow, size: .zero)
        ).origin
        onGesture?(phase, screenPoint)
    }
}

/// Smooths a hand-drawn polyline the way a marker stroke reads on screen:
/// quadratic curves through the midpoints keep the person's own wobble
/// instead of rendering a jagged mouse trail.
private func smoothedStrokePath(_ points: [CGPoint]) -> Path {
    var path = Path()
    guard let first = points.first else { return path }
    path.move(to: first)
    guard points.count > 2 else {
        for point in points.dropFirst() { path.addLine(to: point) }
        return path
    }
    for index in 1..<(points.count - 1) {
        let current = points[index]
        let next = points[index + 1]
        let midpoint = CGPoint(x: (current.x + next.x) / 2, y: (current.y + next.y) / 2)
        path.addQuadCurve(to: midpoint, control: current)
    }
    path.addLine(to: points[points.count - 1])
    return path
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

    private var focusPosition: CGPoint? {
        guard let focus = model.focusLocation, screenFrame.contains(focus) else { return nil }
        return localPosition(for: focus, margin: 24)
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
                if !model.drawnPath.isEmpty,
                   model.drawnPath.contains(where: { screenFrame.contains($0) }) {
                    DrawnPathView(points: model.drawnPath.map(localPoint))
                        .opacity(model.drawnPathOpacity)
                }

                if let focus = focusPosition, model.drawnPath.isEmpty {
                    FocusReticle()
                        .position(focus)
                        .transition(.scale(scale: 0.72).combined(with: .opacity))
                }

                if shouldShow {
                    if let target = guidanceTargetPosition {
                        GuidanceDrawing(
                            from: trackingPosition,
                            to: target,
                            diameter: model.target?.circleDiameter ?? 44
                        )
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
                        }
                        .position(displayPosition)
                        .animation(
                            navigationPhase == .following
                                ? .spring(response: 0.2, dampingFraction: 0.6, blendDuration: 0)
                                : nil,
                            value: displayPosition
                        )
                        .animation(.spring(response: 0.25, dampingFraction: 0.78), value: model.message)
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
                .fill(Color.cursorBlue)
                .frame(width: 16, height: 16)
                .rotationEffect(.degrees(displayedRotation))
                .scaleEffect(flightScale)
                .shadow(
                    color: .cursorBlue,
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
                .foregroundStyle(Color.cursorBlue)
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

    /// Raw global-to-local conversion without clamping, so a hand-drawn path
    /// keeps its exact shape.
    private func localPoint(_ global: CGPoint) -> CGPoint {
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

        navigationTask = Task { @MainActor in
            guard await fly(from: start, to: destination) else {
                if !Task.isCancelled { finishNavigation() }
                return
            }

            navigationPhase = .pointing
            flightRotation = -35
            flightScale = 1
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
    }
}

private struct FocusReticle: View {
    var body: some View {
        ZStack {
            Circle()
                .fill(Color.cursorBlue.opacity(0.12))
            Circle()
                .stroke(Color.white.opacity(0.9), lineWidth: 4)
            Circle()
                .stroke(Color.cursorBlue, lineWidth: 2)
        }
        .frame(width: 44, height: 44)
        .shadow(color: Color.cursorBlue.opacity(0.65), radius: 10)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}    /// The circle the person drew with the pointer, rendered as a marker stroke:
    /// a translucent fill marks the enclosed area, a white underlay keeps it
    /// legible on any background, and the blue line glows like the rest of Glint.
    /// Like a temporary marker annotation, it fades away on its own shortly
    /// after the stroke ends while the path data is kept for the close-up.
private struct DrawnPathView: View {
    let points: [CGPoint]

    var body: some View {
        let stroke = smoothedStrokePath(points)
        ZStack {
            stroke
                .fill(Color.cursorBlue.opacity(0.10))
            stroke
                .stroke(
                    Color.white.opacity(0.88),
                    style: StrokeStyle(lineWidth: 6.5, lineCap: .round, lineJoin: .round)
                )
            stroke
                .stroke(
                    Color.cursorBlue,
                    style: StrokeStyle(lineWidth: 3.5, lineCap: .round, lineJoin: .round)
                )
                .shadow(color: Color.cursorBlue.opacity(0.55), radius: 6)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

private struct GuidanceDrawing: View {
    let from: CGPoint
    let to: CGPoint
    let diameter: CGFloat

    @State private var drawProgress: CGFloat = 0
    @State private var loopProgress: CGFloat = 0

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
                Color.cursorBlue.opacity(0.82),
                style: StrokeStyle(lineWidth: 3, lineCap: .round, dash: [8, 7])
            )
            .shadow(color: Color.cursorBlue.opacity(0.45), radius: 5)

            TargetCircle(
                diameter: diameter,
                drawProgress: drawProgress,
                loopProgress: loopProgress
            )
            .position(to)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .onAppear {
            // Draw the circle on the screen the way a marker would: the main
            // ring first, then the lighter overshoot pass that makes it read
            // as a loop around the exact element rather than a fixed badge.
            withAnimation(.easeOut(duration: 0.5)) { drawProgress = 1 }
            withAnimation(.easeOut(duration: 0.6).delay(0.08)) { loopProgress = 1 }
        }
    }
}

/// The circle itself, drawn on around the guidance target. The second, larger
/// pass trails the first like a hand-drawn loop, so the annotation reads as
/// something circled on the screen rather than a static marker.
private struct TargetCircle: View {
    let diameter: CGFloat
    let drawProgress: CGFloat
    let loopProgress: CGFloat

    var body: some View {
        ZStack {
            Circle()
                .fill(Color.cursorBlue.opacity(0.12))
                .frame(width: diameter, height: diameter)
                .opacity(drawProgress)

            Circle()
                .trim(from: 0, to: drawProgress)
                .stroke(
                    Color.white.opacity(0.9),
                    style: StrokeStyle(lineWidth: 4, lineCap: .round)
                )
                .frame(width: diameter, height: diameter)
                .rotationEffect(.degrees(-10))

            Circle()
                .trim(from: 0, to: drawProgress)
                .stroke(
                    Color.cursorBlue,
                    style: StrokeStyle(lineWidth: 2, lineCap: .round)
                )
                .frame(width: diameter, height: diameter)
                .rotationEffect(.degrees(-10))
                .shadow(color: Color.cursorBlue.opacity(0.65), radius: 10)

            Circle()
                .trim(from: 0.12, to: 0.12 + 0.88 * loopProgress)
                .stroke(
                    Color.cursorBlue.opacity(0.55),
                    style: StrokeStyle(lineWidth: 2.5, lineCap: .round)
                )
                .frame(width: diameter * 1.12, height: diameter * 1.12)
                .rotationEffect(.degrees(16))
        }
        .allowsHitTesting(false)
    }
}

private struct ResponseCard: View {
    let title: String?
    let message: String
    let isError: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.sm) {
            if let title, !title.isEmpty {
                HStack(spacing: DS.Spacing.sm) {
                    Image(systemName: "scope")
                    Text(title)
                }
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(DS.Colors.accentText)
            } else if isError {
                HStack(spacing: DS.Spacing.sm) {
                    Image(systemName: "exclamationmark.circle.fill")
                    Text("Couldn’t answer")
                }
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(DS.Colors.destructiveText)
            }

            Text(message)
                .font(.system(size: 13, weight: .regular))
                .foregroundStyle(DS.Colors.textPrimary)
                .lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(width: 316, alignment: .leading)
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background(
            RoundedRectangle(cornerRadius: DS.CornerRadius.large, style: .continuous)
                .fill(DS.Colors.surface1.opacity(0.97))
                .overlay {
                    RoundedRectangle(cornerRadius: DS.CornerRadius.large, style: .continuous)
                        .stroke(DS.Colors.borderSubtle.opacity(0.8), lineWidth: 1)
                }
                .shadow(color: .black.opacity(0.38), radius: 18, y: 8)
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
    static let cursorBlue = Color(red: 51 / 255, green: 128 / 255, blue: 1)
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
                        .fill(Color.cursorBlue)
                        .frame(width: 2, height: barHeight(index, at: context.date))
                }
            }
            .shadow(color: Color.cursorBlue.opacity(0.6), radius: 6)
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
                AngularGradient(
                    colors: [Color.cursorBlue.opacity(0), Color.cursorBlue],
                    center: .center
                ),
                style: StrokeStyle(lineWidth: 2.5, lineCap: .round)
            )
            .frame(width: 14, height: 14)
            .rotationEffect(.degrees(isSpinning ? 360 : 0))
            .shadow(color: Color.cursorBlue.opacity(0.6), radius: 6)
            .onAppear {
                withAnimation(.linear(duration: 0.8).repeatForever(autoreverses: false)) {
                    isSpinning = true
                }
            }
    }
}
