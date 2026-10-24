import AppKit
import Combine
import SwiftUI

@MainActor
final class OverlayModel: ObservableObject {
    enum Activity: Equatable {
        case idle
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

    func point(to location: CGPoint, on displayID: CGDirectDisplayID, label: String) {
        clearTask?.cancel()
        model.target = OverlayTarget(displayID: displayID, location: location, label: label)
        model.message = label
        model.activity = .idle
        clearTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled else { return }
            self?.model.target = nil
            self?.model.message = nil
        }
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

private struct BuddyView: View {
    @ObservedObject var model: OverlayModel
    let screenFrame: CGRect
    let displayID: CGDirectDisplayID

    private var isCursorScreen: Bool { screenFrame.contains(model.cursor) }
    private var isTargetScreen: Bool { model.target?.displayID == displayID }
    private var shouldShow: Bool { isTargetScreen || (model.target == nil && isCursorScreen) }

    private var position: CGPoint {
        let global: CGPoint
        if let target = model.target, target.displayID == displayID {
            global = target.location
        } else {
            global = CGPoint(x: model.cursor.x + 35, y: model.cursor.y - 25)
        }
        return CGPoint(
            x: min(max(global.x - screenFrame.minX, 12), screenFrame.width - 12),
            y: min(max(screenFrame.maxY - global.y, 12), screenFrame.height - 12)
        )
    }

    var body: some View {
        GeometryReader { geometry in
            if shouldShow {
                buddy
                    .overlay(alignment: .topLeading) {
                        if let message = model.message {
                            Text(message)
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
                                .transition(.scale(scale: 0.85, anchor: .topLeading).combined(with: .opacity))
                        }
                    }
                    .position(position)
                    .animation(
                        .spring(
                            response: model.target == nil ? 0.2 : 0.7,
                            dampingFraction: model.target == nil ? 0.6 : 0.72,
                            blendDuration: 0
                        ),
                        value: position
                    )
                    .animation(.spring(response: 0.25, dampingFraction: 0.78), value: model.message)

                if model.activity == .listening || model.activity == .processing {
                    DictationHUD(
                        activity: model.activity,
                        audioPowerLevel: model.audioPowerLevel,
                        text: model.dictationText
                    )
                    .position(x: geometry.size.width / 2, y: geometry.size.height - 52)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
        }
        .animation(.spring(response: 0.3, dampingFraction: 0.82), value: model.activity)
        .ignoresSafeArea()
    }

    private var buddy: some View {
        ZStack {
            CursorTriangle()
                .fill(Color.cursorBlue)
                .frame(width: 16, height: 16)
                .rotationEffect(.degrees(-35))
                .shadow(color: .cursorBlue, radius: 8)
                .opacity(model.activity == .idle || model.activity == .speaking ? 1 : 0)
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
}

private struct DictationHUD: View {
    let activity: OverlayModel.Activity
    let audioPowerLevel: CGFloat
    let text: String

    private var isListening: Bool { activity == .listening }

    var body: some View {
        HStack(spacing: 12) {
            ZStack {
                Circle()
                    .fill(Color.cursorBlue.opacity(0.18))
                    .frame(width: 34, height: 34)

                if isListening {
                    CursorWaveform(audioPowerLevel: audioPowerLevel)
                } else {
                    CursorSpinner()
                }
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(isListening ? "Listening" : "Working")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.white)

                Text(text.isEmpty ? (isListening ? "Ask about anything on screen" : "Finishing your question") : text)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.white.opacity(0.66))
                    .lineLimit(1)
                    .truncationMode(.head)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if isListening {
                Text("⌃⌥")
                    .font(.system(size: 11, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white.opacity(0.52))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 4)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(.white.opacity(0.08))
                    )
            }
        }
        .padding(.horizontal, 10)
        .frame(width: 300, height: 54)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(Color.black.opacity(0.88))
                .overlay {
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .stroke(.white.opacity(0.12), lineWidth: 1)
                }
                .shadow(color: .black.opacity(0.32), radius: 18, y: 8)
        )
        .accessibilityElement(children: .combine)
        .accessibilityLabel(isListening ? "Listening for your question" : "Processing your question")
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
