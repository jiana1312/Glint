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

/// The region a hand-drawn pointer circle encloses, expressed as a normalized
/// rectangle with `(0, 0)` at the image's top-left, padded so the close-up
/// keeps a little context around the stroke and clamped to the display.
/// Returns nil when the path is too small or the display is degenerate.
func drawnRegion(for path: [CGPoint], in frame: CGRect, padding: CGFloat = 40) -> CGRect? {
    guard path.count >= 4, frame.width > 0, frame.height > 0 else { return nil }

    var minX = path[0].x
    var maxX = path[0].x
    var minY = path[0].y
    var maxY = path[0].y
    for point in path {
        minX = min(minX, point.x)
        maxX = max(maxX, point.x)
        minY = min(minY, point.y)
        maxY = max(maxY, point.y)
    }

    minX = max(minX - padding, frame.minX)
    maxX = min(maxX + padding, frame.maxX)
    minY = max(minY - padding, frame.minY)
    maxY = min(maxY + padding, frame.maxY)
    guard maxX > minX, maxY > minY else { return nil }

    return CGRect(
        x: (minX - frame.minX) / frame.width,
        y: (frame.maxY - maxY) / frame.height,
        width: (maxX - minX) / frame.width,
        height: (maxY - minY) / frame.height
    )
}

/// Maps a normalized top-left region onto whole pixels of the captured image,
/// clamped to the image bounds so a close-up crop can never run off the frame.
func imageCropRect(for region: CGRect, imageWidth: Int, imageHeight: Int) -> CGRect {
    let imageBounds = CGRect(x: 0, y: 0, width: imageWidth, height: imageHeight)
    guard imageWidth > 0, imageHeight > 0 else { return .zero }

    let scaled = CGRect(
        x: region.minX * CGFloat(imageWidth),
        y: region.minY * CGFloat(imageHeight),
        width: region.width * CGFloat(imageWidth),
        height: region.height * CGFloat(imageHeight)
    ).integral

    let clamped = scaled.intersection(imageBounds)
    guard clamped.width >= 1, clamped.height >= 1 else {
        return CGRect(x: 0, y: 0, width: min(1, imageWidth), height: min(1, imageHeight))
    }
    return clamped
}
