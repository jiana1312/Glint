import AppKit

enum ModifierChordTransition: Equatable {
    case none
    case pressed
    case released
}

func controlOptionTransition(wasPressed: Bool, flags: CGEventFlags) -> ModifierChordTransition {
    let relevant = flags.intersection([.maskControl, .maskAlternate, .maskCommand, .maskShift])
    let isPressed = relevant == [.maskControl, .maskAlternate]
    if isPressed && !wasPressed { return .pressed }
    if !isPressed && wasPressed { return .released }
    return .none
}

@MainActor
final class GlobalHotKey {
    private var eventTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private(set) var isPressed = false

    private let onPressed: () -> Void
    private let onReleased: () -> Void

    init(onPressed: @escaping () -> Void, onReleased: @escaping () -> Void) {
        self.onPressed = onPressed
        self.onReleased = onReleased
    }

    @discardableResult
    func register() -> Bool {
        guard eventTap == nil else { return true }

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
            return false
        }

        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        eventTap = tap
        runLoopSource = source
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
    }

    private func handle(flags: CGEventFlags) {
        switch controlOptionTransition(wasPressed: isPressed, flags: flags) {
        case .pressed:
            isPressed = true
            onPressed()
        case .released:
            isPressed = false
            onReleased()
        case .none:
            break
        }
    }

    private func enableTap() {
        if let eventTap {
            CGEvent.tapEnable(tap: eventTap, enable: true)
        }
    }
}
