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
        cursorTimer = Timer.scheduledTimer(withTimeInterval: 1 / 60, repeats: true) { [weak model] _ in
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
        GeometryReader { _ in
            if shouldShow {
                buddy
                    .overlay(alignment: .topLeading) {
                        if let message = model.message {
                            Text(message)
                                .font(.system(size: 14, weight: .medium, design: .rounded))
                                .foregroundStyle(.primary)
                                .lineLimit(5)
                                .frame(maxWidth: 320, alignment: .leading)
                                .padding(.horizontal, 14)
                                .padding(.vertical, 10)
                                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                                .overlay {
                                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                                        .strokeBorder(.white.opacity(0.22))
                                }
                                .shadow(color: .black.opacity(0.2), radius: 18, y: 8)
                                .fixedSize(horizontal: true, vertical: false)
                                .offset(x: 24, y: -2)
                                .transition(.scale(scale: 0.85, anchor: .topLeading).combined(with: .opacity))
                        }
                    }
                    .position(position)
                    .animation(.spring(response: model.target == nil ? 0.2 : 0.7, dampingFraction: model.target == nil ? 0.6 : 0.72), value: position)
                    .animation(.spring(response: 0.25, dampingFraction: 0.78), value: model.message)
            }
        }
        .ignoresSafeArea()
    }

    @ViewBuilder
    private var buddy: some View {
        let blue = Color(red: 0.27, green: 0.33, blue: 0.78)

        switch model.activity {
        case .idle, .speaking:
            CursorTriangle()
                .fill(blue)
                .frame(width: 16, height: 16)
                .rotationEffect(.degrees(-35))
                .shadow(color: blue.opacity(0.72), radius: 8)
        case .listening:
            Image(systemName: "waveform")
                .font(.system(size: 15, weight: .bold))
                .foregroundStyle(blue)
                .shadow(color: blue.opacity(0.72), radius: 8)
        case .processing:
            ProgressView()
                .controlSize(.small)
                .tint(blue)
        case .failed:
            Image(systemName: "exclamationmark.circle.fill")
                .font(.system(size: 16, weight: .bold))
                .foregroundStyle(blue)
        }
    }
}

private struct CursorTriangle: Shape {
    func path(in rect: CGRect) -> Path {
        Path { path in
            path.move(to: CGPoint(x: rect.midX, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
            path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
            path.closeSubpath()
        }
    }
}
