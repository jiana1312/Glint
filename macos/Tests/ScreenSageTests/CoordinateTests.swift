import CoreGraphics
import Testing
@testable import ScreenSage

@Test func mapsNormalizedGuidanceFromImageToGlobalDisplayCoordinates() {
    let frame = CGRect(x: -1440, y: 0, width: 1440, height: 900)
    let point = GuidancePoint(x: 0.25, y: 0.75, label: "Settings")

    #expect(guidanceLocation(point, in: frame) == CGPoint(x: -1080, y: 225))
}

@Test func mapsGlobalFocusToNormalizedImageCoordinates() {
    let frame = CGRect(x: -1440, y: 100, width: 1440, height: 900)

    #expect(normalizedScreenPoint(CGPoint(x: -1440, y: 1000), in: frame) == ScreenPoint(x: 0, y: 0))
    #expect(normalizedScreenPoint(CGPoint(x: 0, y: 100), in: frame) == ScreenPoint(x: 1, y: 1))
    #expect(normalizedScreenPoint(CGPoint(x: -1800, y: 0), in: frame) == ScreenPoint(x: 0, y: 1))
}

@Test func scalesGuidanceCircleRadiusToDisplayPoints() {
    let frame = CGRect(x: -1440, y: 0, width: 1440, height: 900)
    let unlabeled = GuidancePoint(x: 0.25, y: 0.75, label: "Settings")
    let smallTarget = GuidancePoint(x: 0.25, y: 0.75, label: "Button", radius: 0.05)
    let largeTarget = GuidancePoint(x: 0.25, y: 0.75, label: "Panel", radius: 2)
    let tinyTarget = GuidancePoint(x: 0.25, y: 0.75, label: "Icon", radius: -1)

    // The frame's shorter side is 900pt, so radius 0.05 → 0.05 * 900 * 2.
    #expect(guidanceCircleDiameter(unlabeled, in: frame) == 44)
    #expect(guidanceCircleDiameter(smallTarget, in: frame) == 90)
    // Clamps runaway provider radii so the loop stays on the display.
    #expect(guidanceCircleDiameter(largeTarget, in: frame) == 810)
    #expect(guidanceCircleDiameter(tinyTarget, in: frame) == 36)
}

@Test func convertsADrawnCircleIntoANormalizedCloseUpRegion() {
    let frame = CGRect(x: 0, y: 0, width: 1_000, height: 800)
    let path = [
        CGPoint(x: 100, y: 100),
        CGPoint(x: 300, y: 100),
        CGPoint(x: 300, y: 200),
        CGPoint(x: 100, y: 200),
    ]

    #expect(
        drawnRegion(for: path, in: frame, padding: 0)
            == CGRect(x: 0.1, y: 0.75, width: 0.2, height: 0.125)
    )
    // A path too short to be a deliberate circle falls back to the point.
    #expect(drawnRegion(for: Array(path.prefix(3)), in: frame, padding: 0) == nil)
}

@Test func padsTheDrawnRegionAndKeepsItOnTheDisplay() {
    let frame = CGRect(x: -1_440, y: 0, width: 1_440, height: 900)
    let path = [
        CGPoint(x: -1_440, y: 0),
        CGPoint(x: -1_400, y: 0),
        CGPoint(x: -1_400, y: 40),
        CGPoint(x: -1_440, y: 40),
    ]

    // 40pt of padding is clamped at the display edge, and the region flips
    // into image space: y is measured down from the top of the display.
    #expect(
        drawnRegion(for: path, in: frame, padding: 40)
            == CGRect(x: 0, y: 820.0 / 900.0, width: 80.0 / 1_440.0, height: 80.0 / 900.0)
    )
}

@Test func mapsTheCloseUpRegionOntoWholeImagePixels() {
    #expect(
        imageCropRect(
            for: CGRect(x: 0.1, y: 0.75, width: 0.2, height: 0.125),
            imageWidth: 1_280,
            imageHeight: 800
        ) == CGRect(x: 128, y: 600, width: 256, height: 100)
    )
    // Regions reaching past the frame are clamped instead of failing.
    #expect(
        imageCropRect(
            for: CGRect(x: 0.9, y: 0.9, width: 0.5, height: 0.5),
            imageWidth: 100,
            imageHeight: 100
        ) == CGRect(x: 90, y: 90, width: 10, height: 10)
    )
}

@Test func clampsGuidanceCoordinatesToDisplayBounds() {
    let frame = CGRect(x: 100, y: 200, width: 1000, height: 800)
    let point = GuidancePoint(x: -0.2, y: 1.4, label: "Edge")

    #expect(guidanceLocation(point, in: frame) == CGPoint(x: 100, y: 200))
}

@Test func detectsFunctionOptionPressHoldAndRelease() {
    let chord: CGEventFlags = [.maskSecondaryFn, .maskAlternate]

    #expect(functionOptionTransition(wasPressed: false, flags: chord) == .pressed)
    #expect(functionOptionTransition(wasPressed: true, flags: chord) == .none)
    #expect(functionOptionTransition(wasPressed: true, flags: [.maskSecondaryFn]) == .released)
    #expect(functionOptionTransition(wasPressed: false, flags: [.maskSecondaryFn, .maskAlternate, .maskShift]) == .none)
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
