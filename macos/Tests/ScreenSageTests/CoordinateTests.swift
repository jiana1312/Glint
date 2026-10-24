import CoreGraphics
import Testing
@testable import ScreenSage

@Test func mapsNormalizedGuidanceFromImageToGlobalDisplayCoordinates() {
    let frame = CGRect(x: -1440, y: 0, width: 1440, height: 900)
    let point = GuidancePoint(x: 0.25, y: 0.75, label: "Settings")

    #expect(guidanceLocation(point, in: frame) == CGPoint(x: -1080, y: 225))
}

@Test func clampsGuidanceCoordinatesToDisplayBounds() {
    let frame = CGRect(x: 100, y: 200, width: 1000, height: 800)
    let point = GuidancePoint(x: -0.2, y: 1.4, label: "Edge")

    #expect(guidanceLocation(point, in: frame) == CGPoint(x: 100, y: 200))
}
