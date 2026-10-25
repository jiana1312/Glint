import AppKit
import Foundation

struct ScreenPoint: Codable, Equatable, Sendable {
    let x: Double
    let y: Double
}

struct GuidancePoint: Codable, Equatable, Sendable {
    let x: Double
    let y: Double
    let label: String
    /// Optional radius, as a fraction of the frame's shorter side, describing
    /// how tightly the drawn circle should wrap the target element.
    var radius: Double? = nil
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
    /// Diameter, in display points, of the circle drawn around the target.
    let circleDiameter: CGFloat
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

func normalizedScreenPoint(_ point: CGPoint, in frame: CGRect) -> ScreenPoint {
    ScreenPoint(
        x: min(max((point.x - frame.minX) / frame.width, 0), 1),
        y: min(max((frame.maxY - point.y) / frame.height, 0), 1)
    )
}

func guidanceLocation(_ point: GuidancePoint, in frame: CGRect) -> CGPoint {
    let x = min(max(point.x, 0), 1)
    let y = min(max(point.y, 0), 1)
    return CGPoint(
        x: frame.minX + (x * frame.width),
        y: frame.maxY - (y * frame.height)
    )
}

/// Providers describe the circle radius as a fraction of the frame's shorter
/// side, so the same value hugs the same element on a laptop or an external
/// display. Points without a radius keep the fixed reticle size.
func guidanceCircleDiameter(_ point: GuidancePoint, in frame: CGRect) -> CGFloat {
    let shortestSide = min(frame.width, frame.height)
    guard let radius = point.radius else { return 44 }
    let diameter = CGFloat(radius) * shortestSide * 2
    return min(max(diameter, 36), shortestSide * 0.9)
}
