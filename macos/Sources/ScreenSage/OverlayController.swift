import AppKit
import Combine
import SwiftUI

@MainActor
final class OverlayModel: ObservableObject {
    enum Activity: Equatable {
        case idle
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
            global = CGPoint(x: model.cursor.x + 34, y: model.cursor.y - 24)
        }
        return CGPoint(
            x: min(max(global.x - screenFrame.minX, 24), screenFrame.width - 24),
            y: min(max(screenFrame.maxY - global.y, 24), screenFrame.height - 24)
        )
    }

    var body: some View {
        GeometryReader { _ in
            if shouldShow {
                HStack(alignment: .top, spacing: 10) {
                    buddy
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
                            .transition(.scale(scale: 0.85, anchor: .topLeading).combined(with: .opacity))
                    }
                }
                .position(position)
                .animation(.spring(response: model.target == nil ? 0.16 : 0.7, dampingFraction: 0.72), value: position)
                .animation(.spring(response: 0.25, dampingFraction: 0.78), value: model.message)
            }
        }
        .ignoresSafeArea()
    }

    @ViewBuilder
    private var buddy: some View {
        ZStack {
            Circle()
                .fill(Color(red: 0.27, green: 0.33, blue: 0.78))
                .frame(width: 34, height: 34)
                .shadow(color: Color(red: 0.27, green: 0.33, blue: 0.78).opacity(0.5), radius: 12)

            switch model.activity {
            case .idle:
                Image(systemName: "sparkles")
                    .font(.system(size: 15, weight: .bold))
            case .processing:
                ProgressView()
                    .controlSize(.small)
                    .tint(.white)
            case .speaking:
                Image(systemName: "waveform")
                    .font(.system(size: 15, weight: .bold))
            case .failed:
                Image(systemName: "exclamationmark")
                    .font(.system(size: 16, weight: .bold))
            }
        }
        .foregroundStyle(.white)
        .accessibilityLabel("ScreenSage companion")
    }
}
