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
}

@MainActor
final class OverlayController {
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

    func point(
        to location: CGPoint,
        on displayID: CGDirectDisplayID,
        label: String,
        answer: String
    ) {
        clearTask?.cancel()
        model.message = nil
        model.activity = .idle
        model.target = OverlayTarget(
            displayID: displayID,
            location: location,
            label: label,
            answer: answer
        )
    }

    private func rebuildPanels() {
        panels.forEach { $0.orderOut(nil) }
        panels = NSScreen.screens.compactMap { screen in
            guard let id = displayID(for: screen) else { return nil }
            let panel = NSPanel(
                contentRect: screen.frame,
                styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered,
                defer: false,
                screen: screen
            )
            panel.level = .screenSaver
            panel.backgroundColor = .clear
            panel.isOpaque = false
            panel.hasShadow = false
            panel.ignoresMouseEvents = true
            panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary]
            panel.hidesOnDeactivate = false
            panel.contentView = NSHostingView(rootView: BuddyView(model: model, screenFrame: screen.frame, displayID: id))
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

    private var guidanceTargetPosition: CGPoint? {
        guard let target = model.target, target.displayID == displayID else { return nil }
        return localPosition(for: target.location, margin: 20)
    }

    private var displayedRotation: Double {
        navigationPhase == .following ? -35 : flightRotation
    }

    private var bubbleText: String? {
        if !navigationText.isEmpty { return navigationText }
        return model.message
    }

    var body: some View {
        GeometryReader { proxy in
            if shouldShow {
                ZStack(alignment: .topLeading) {
                    if let target = guidanceTargetPosition {
                        GuidanceDrawing(from: trackingPosition, to: target)
                    }

                    buddy
                        .overlay(alignment: .topLeading) {
                            if let bubbleText {
                                Text(bubbleText)
                                    .font(.system(size: 11, weight: .medium))
                                    .foregroundStyle(.white)
                                    .lineLimit(5)
                                    .frame(maxWidth: 320, alignment: .leading)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 4)
                                    .background(
                                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                                            .fill(Color.cursorBlue)
                                            .shadow(color: Color.cursorBlue.opacity(0.5), radius: 6)
                                    )
                                    .fixedSize(horizontal: true, vertical: false)
                                    .offset(x: 18, y: 16)
                                    .scaleEffect(navigationText.isEmpty ? 1 : 0.9 + navigationLabelOpacity * 0.1, anchor: .topLeading)
                                    .opacity(navigationText.isEmpty ? 1 : navigationLabelOpacity)
                                    .transition(.scale(scale: 0.85, anchor: .topLeading).combined(with: .opacity))
                            }

                            if isPromptActivity {
                                DictationHUD(
                                    activity: model.activity,
                                    audioPowerLevel: model.audioPowerLevel,
                                    text: model.dictationText
                                )
                                .offset(x: 20, y: 14)
                                .transition(.scale(scale: 0.88, anchor: .topLeading).combined(with: .opacity))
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
                .frame(width: proxy.size.width, height: proxy.size.height)
            }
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

            if !target.answer.isEmpty {
                navigationText += "\n\(target.answer)"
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
                Color.cursorBlue.opacity(0.82),
                style: StrokeStyle(lineWidth: 3, lineCap: .round, dash: [8, 7])
            )
            .shadow(color: Color.cursorBlue.opacity(0.45), radius: 5)

            Circle()
                .stroke(Color.cursorBlue, lineWidth: 4)
                .frame(width: 40, height: 40)
                .background(Circle().fill(Color.cursorBlue.opacity(0.15)))
                .shadow(color: Color.cursorBlue.opacity(0.65), radius: 10)
                .position(to)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

private struct DictationHUD: View {
    let activity: OverlayModel.Activity
    let audioPowerLevel: CGFloat
    let text: String

    var body: some View {
        HStack(spacing: 9) {
            Group {
                if activity == .armed {
                    Image(systemName: "keyboard")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Color.cursorBlue)
                } else if activity == .listening {
                    CursorWaveform(audioPowerLevel: audioPowerLevel)
                } else {
                    CursorSpinner()
                }
            }
            .frame(width: 24, height: 24)
            .background(Color.cursorBlue.opacity(0.14), in: Circle())

            Text(displayText)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.white.opacity(0.84))
                .lineLimit(1)
                .truncationMode(.head)
                .frame(maxWidth: .infinity, alignment: .leading)

            if activity == .listening {
                Text("release")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.44))
            }
        }
        .padding(.horizontal, 8)
        .frame(width: 248, height: 42)
        .background(
            Capsule()
                .fill(Color.black.opacity(0.9))
                .overlay {
                    Capsule().stroke(.white.opacity(0.12), lineWidth: 1)
                }
                .shadow(color: .black.opacity(0.3), radius: 14, y: 6)
        )
        .accessibilityElement(children: .combine)
        .accessibilityLabel(accessibilityText)
    }

    private var displayText: String {
        if !text.isEmpty { return text }
        switch activity {
        case .armed:
            return "Tap to type · hold to talk"
        case .listening:
            return "Listening…"
        default:
            return "Working…"
        }
    }

    private var accessibilityText: String {
        switch activity {
        case .armed:
            return "Tap Control Option to type, or keep holding to speak"
        case .listening:
            return "Listening for your question"
        default:
            return "Processing your question"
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
