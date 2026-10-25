import AppKit
import Foundation

struct GuidancePoint: Codable, Equatable, Sendable {
    let x: Double
    let y: Double
    let label: String
}

struct Guidance: Codable, Equatable, Sendable {
    let answer: String
    let point: GuidancePoint?
}

struct OverlayTarget: Equatable {
    let displayID: CGDirectDisplayID
    let location: CGPoint
    let label: String
    let answer: String
}

func shouldSpeakResponse(_ answer: String, whenAllowed isAllowed: Bool) -> Bool {
    isAllowed && !answer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
}

func displayID(for screen: NSScreen) -> CGDirectDisplayID? {
    (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)
        .map { CGDirectDisplayID($0.uint32Value) }
}

func screenContaining(_ point: CGPoint, screens: [NSScreen] = NSScreen.screens) -> NSScreen? {
    screens.first { $0.frame.contains(point) } ?? screens.first
}

func guidanceLocation(_ point: GuidancePoint, in frame: CGRect) -> CGPoint {
    let x = min(max(point.x, 0), 1)
    let y = min(max(point.y, 0), 1)
    return CGPoint(
        x: frame.minX + (x * frame.width),
        y: frame.maxY - (y * frame.height)
    )
}
