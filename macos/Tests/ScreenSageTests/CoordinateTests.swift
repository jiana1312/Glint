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

@Test func detectsControlOptionPressHoldAndRelease() {
    let chord: CGEventFlags = [.maskControl, .maskAlternate]

    #expect(controlOptionTransition(wasPressed: false, flags: chord) == .pressed)
    #expect(controlOptionTransition(wasPressed: true, flags: chord) == .none)
    #expect(controlOptionTransition(wasPressed: true, flags: [.maskControl]) == .released)
    #expect(controlOptionTransition(wasPressed: false, flags: [.maskControl, .maskAlternate, .maskShift]) == .none)
}

@Test func speaksOnlyAfterExplicitConsent() {
    #expect(!shouldSpeakResponse("Open Settings", whenAllowed: false))
    #expect(shouldSpeakResponse("Open Settings", whenAllowed: true))
    #expect(!shouldSpeakResponse("  \n", whenAllowed: true))
}

@Test func placesFloatingUIAwayFromScreenEdges() {
    let size = CGSize(width: 1_000, height: 800)

    #expect(floatingOverlayPlacement(at: CGPoint(x: 100, y: 100), in: size) == .belowRight)
    #expect(floatingOverlayPlacement(at: CGPoint(x: 900, y: 100), in: size) == .belowLeft)
    #expect(floatingOverlayPlacement(at: CGPoint(x: 100, y: 700), in: size) == .aboveRight)
    #expect(floatingOverlayPlacement(at: CGPoint(x: 900, y: 700), in: size) == .aboveLeft)
}

@Test func followsReferenceNavigationArcAndTiming() {
    let start = CGPoint(x: 0, y: 0)
    let end = CGPoint(x: 100, y: 0)

    #expect(navigationBezierPoint(from: start, to: end, progress: 0) == start)
    #expect(navigationBezierPoint(from: start, to: end, progress: 0.5) == CGPoint(x: 50, y: -10))
    #expect(navigationBezierPoint(from: start, to: end, progress: 1) == end)
    #expect(navigationDuration(for: 0) == 0.6)
    #expect(navigationDuration(for: 800) == 1)
    #expect(navigationDuration(for: 2_000) == 1.4)
}
