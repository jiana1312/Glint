import AppKit
import os

enum ModifierChordTransition: Equatable {
    case none
    case pressed
    case released
}

func functionOptionTransition(wasPressed: Bool, flags: CGEventFlags) -> ModifierChordTransition {
    let relevant = flags.intersection([.maskSecondaryFn, .maskAlternate, .maskControl, .maskCommand, .maskShift])
    let isPressed = relevant == [.maskSecondaryFn, .maskAlternate]
    if isPressed && !wasPressed { return .pressed }
    if !isPressed && wasPressed { return .released }
    return .none
}

struct FunctionOptionDoubleTapDetector {
    private(set) var optionWasDown = false
    private var firstTapAt: TimeInterval?
    let maximumInterval: TimeInterval

    init(maximumInterval: TimeInterval = 0.42) {
        self.maximumInterval = maximumInterval
    }

    mutating func update(flags: CGEventFlags, timestamp: TimeInterval) -> Bool {
        let relevant = flags.intersection([.maskSecondaryFn, .maskAlternate, .maskControl, .maskCommand, .maskShift])
        let functionHeld = relevant.contains(.maskSecondaryFn)
        let optionDown = relevant.contains(.maskAlternate)
        let hasOtherModifiers = relevant.contains(.maskControl) || relevant.contains(.maskCommand) || relevant.contains(.maskShift)

        defer { optionWasDown = optionDown }

        guard functionHeld, !hasOtherModifiers else {
            firstTapAt = nil
            return false
        }
        guard optionDown, !optionWasDown else { return false }

        if let firstTapAt, timestamp - firstTapAt <= maximumInterval {
            self.firstTapAt = nil
            return true
        }

        firstTapAt = timestamp
        return false
    }
}

@MainActor
final class GlobalHotKey {
    private static let logger = Logger(subsystem: "com.screensage.companion", category: "hotkey")

    private var eventTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var globalMonitor: Any?
    private var localMonitor: Any?
    private var notesGesture = FunctionOptionDoubleTapDetector()
    private var suppressChordUntilOptionRelease = false
    private(set) var isPressed = false
    var isRegistered: Bool { eventTap != nil || globalMonitor != nil }

    private let onPressed: () -> Void
    private let onReleased: () -> Void
    private let onNotesRequested: () -> Void

    init(
        onPressed: @escaping () -> Void,
        onReleased: @escaping () -> Void,
        onNotesRequested: @escaping () -> Void
    ) {
        self.onPressed = onPressed
        self.onReleased = onReleased
        self.onNotesRequested = onNotesRequested
    }

    @discardableResult
    func register() -> Bool {
        // Monitors are cheap and catch hardware modifier changes even when the
        // session tap is refused or silently disabled by the system.
        installMonitors()

        // If we already have a tap, just make sure it is live again (e.g. the
        // grant landed after a previous launch).
        if let eventTap {
            CGEvent.tapEnable(tap: eventTap, enable: true)
            return true
        }

        let mask = [CGEventType.flagsChanged, .keyDown, .keyUp].reduce(CGEventMask(0)) {
            $0 | (1 << $1.rawValue)
        }
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .listenOnly,
            eventsOfInterest: mask,
            callback: { _, type, event, context in
                guard let context else { return Unmanaged.passUnretained(event) }
                let owner = Unmanaged<GlobalHotKey>.fromOpaque(context).takeUnretainedValue()
                MainActor.assumeIsolated {
                    if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                        owner.enableTap()
                    } else if type == .flagsChanged || type == .keyDown || type == .keyUp {
                        owner.handle(flags: event.flags)
                    }
                }
                return Unmanaged.passUnretained(event)
            },
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else {
            // Monitors are still installed, so the hot key keeps working.
            Self.logger.notice("event tap unavailable, relying on NSEvent monitors")
            return globalMonitor != nil
        }

        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        eventTap = tap
        runLoopSource = source
        Self.logger.notice("event tap installed")
        return true
    }

    func unregister() {
        if isPressed {
            isPressed = false
            onReleased()
        }
        if let source = runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
        }
        if let tap = eventTap {
            CFMachPortInvalidate(tap)
        }
        runLoopSource = nil
        eventTap = nil
        removeMonitors()
    }

    private func installMonitors() {
        guard globalMonitor == nil else { return }

        let matching: NSEvent.EventTypeMask = [.flagsChanged, .keyDown, .keyUp]

        // Events delivered to other apps require Input Monitoring.
        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: matching) { [weak self] event in
            MainActor.assumeIsolated {
                self?.handle(flags: event.cgEvent?.flags ?? [])
            }
        }

        // Events delivered to this app (menu bar panel, prompt composer).
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: matching) { [weak self] event in
            MainActor.assumeIsolated {
                self?.handle(flags: event.cgEvent?.flags ?? [])
            }
            return event
        }

        Self.logger.notice("NSEvent monitors installed")
    }

    private func removeMonitors() {
        if let globalMonitor {
            NSEvent.removeMonitor(globalMonitor)
            self.globalMonitor = nil
        }
        if let localMonitor {
            NSEvent.removeMonitor(localMonitor)
            self.localMonitor = nil
        }
    }

    private func handle(flags: CGEventFlags) {
        if notesGesture.update(flags: flags, timestamp: Date.timeIntervalSinceReferenceDate) {
            Self.logger.notice("notes gesture detected")
            suppressChordUntilOptionRelease = true
            onNotesRequested()
            return
        }

        if suppressChordUntilOptionRelease {
            if !flags.contains(.maskAlternate) {
                suppressChordUntilOptionRelease = false
            }
            return
        }

        switch functionOptionTransition(wasPressed: isPressed, flags: flags) {
        case .pressed:
            Self.logger.notice("chord pressed")
            isPressed = true
            onPressed()
        case .released:
            Self.logger.notice("chord released")
            isPressed = false
            onReleased()
        case .none:
            break
        }
    }

    private func enableTap() {
        Self.logger.notice("tap was disabled by the system, re-enabling")
        if let eventTap {
            CGEvent.tapEnable(tap: eventTap, enable: true)
        }
    }
}
