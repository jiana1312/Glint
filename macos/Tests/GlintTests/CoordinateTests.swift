import CoreGraphics
import Foundation
import Testing
@testable import Glint

@Test func keepsTenSharedAgentExchanges() {
    let history = (0..<12).reduce(into: [AgentExchange]()) { history, index in
        history = appendingAgentExchange(
            AgentExchange(question: "Question \(index)", answer: "Hint \(index)", agent: .socratic),
            to: history
        )
    }

    #expect(history.count == 10)
    #expect(history.first?.question == "Question 2")
    #expect(history.last?.answer == "Hint 11")
}

@Test func hintLadderAdvancesAndHonorsTheStuckOverride() {
    var ladder = HintLadder()
    #expect(ladder.level == .guidingQuestion)

    ladder.requestHint()
    #expect(ladder.level == .nudge)
    ladder.requestHint()
    #expect(ladder.level == .biggerHint)
    ladder.requestHint()
    #expect(ladder.level == .workedNextStep)

    ladder.showAnswer()
    #expect(ladder.level == .fullAnswer)
}

@Test func twoFailedAttemptsAtOneStepUnlockTheAnswer() {
    var ladder = HintLadder()
    ladder.record(.failed)
    #expect(ladder.level == .nudge)
    #expect(ladder.failedAttemptsAtLevel == 1)
    ladder.record(.failed)
    #expect(ladder.level == .fullAnswer)
}

@Test func aNewProblemResetsTheHintLadder() {
    var ladder = HintLadder()
    ladder.requestHint()
    ladder.record(.failed)
    ladder.resetForNewProblem()
    #expect(ladder.level == .guidingQuestion)
    #expect(ladder.failedAttemptsAtLevel == 0)
}

@Test func captureGeometryRoundTripsAtOneAndTwoTimesScale() {
    for scale in [CGFloat(1), CGFloat(2)] {
        let geometry = CaptureGeometry(
            displayID: 7,
            displayFrame: CGRect(x: -1000, y: 200, width: 1000, height: 800),
            imageSize: CGSize(width: 1000 * scale, height: 800 * scale),
            backingScaleFactor: scale
        )
        let original = CGPoint(x: -750, y: 600)
        let roundTrip = geometry.screenLocation(for: geometry.normalizedPoint(for: original))
        #expect(abs(roundTrip.x - original.x) <= 1)
        #expect(abs(roundTrip.y - original.y) <= 1)
        #expect(geometry.displayID == 7)
    }
}

@Test func unclearAttemptsDoNotPenalizeTheLearner() {
    var ladder = HintLadder()
    ladder.record(.unclear)
    #expect(ladder.level == .guidingQuestion)
    #expect(ladder.failedAttemptsAtLevel == 0)
}

@Test func preservesAgentIdentityAcrossHandoffs() {
    let history = appendingAgentExchange(
        AgentExchange(question: "Show the relationship", answer: "Map these two ideas.", agent: .visual),
        to: []
    )

    #expect(history.first?.agent == .visual)
}

@Test func advancesOnlyAfterACompletedTeachingStep() {
    #expect(teachingProgressionInstruction(hasHistory: false).contains("first useful step"))
    #expect(teachingProgressionInstruction(hasHistory: true).contains("exactly the next step"))
    #expect(teachingProgressionInstruction(hasHistory: true).contains("stay on the same step"))
}

@Test func exposesDistinctLearningAgentsForOnboardingAndRequests() {
    #expect(LearningAgent.allCases.map(\.rawValue) == ["automatic", "socratic", "visual", "coach", "quiz"])
    #expect(LearningAgent.automatic.name == "Glint Auto")
    #expect(LearningAgent.socratic.name == "Socratic Tutor")
    #expect(LearningAgent.visual.summary.contains("diagrams"))
    #expect(LearningAgent.coach.shortName == "Coach")
    #expect(LearningAgent.quiz.icon == "checkmark.circle")
}

@Test func automaticAgentRoutesToTheRightSpecialist() {
    #expect(learningAgent(for: "quiz me on this", selected: .automatic) == .quiz)
    #expect(learningAgent(for: "draw a diagram of the relationship", selected: .automatic) == .visual)
    #expect(learningAgent(for: "i am stuck, guide me", selected: .automatic) == .coach)
    #expect(learningAgent(for: "why does this work?", selected: .automatic) == .socratic)
    #expect(learningAgent(for: "draw this", selected: .coach) == .coach)
}

@Test func storesManagedModelsInsideGlintApplicationSupport() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }

    let directory = try glintModelDirectory(applicationSupport: root)

    #expect(directory == root.appending(path: "Glint/Models", directoryHint: .isDirectory))
    #expect(FileManager.default.fileExists(atPath: directory.path))
}

@Test func extractsStructuredGuidanceFromModelFormatting() throws {
    let output = """
    ```json
    {"answer":"look at the first term","point":null,"strokes":[]}
    ```
    """
    let guidance = try JSONDecoder().decode(Guidance.self, from: glintJSONObject(from: output))

    #expect(guidance.answer == "look at the first term")
    #expect(guidance.point == nil)
    #expect(guidance.strokes.isEmpty)
}

@Test func keepsReadableGuidanceWhenOptionalVisualsAreMalformed() throws {
    let guidance = try decodeGuidance(from: #"{"reply":"try the first smaller step","point":"not coordinates","strokes":"not paths"}"#)

    #expect(guidance.answer == "try the first smaller step")
    #expect(guidance.point == nil)
    #expect(guidance.strokes.isEmpty)
}

@Test func salvagesTheAnswerFromTruncatedJson() throws {
    let guidance = try decodeGuidance(from: #"{"answer":"what does the exponent do?","strokes":[{"points":[{"x":0.1,"y":"#)

    #expect(guidance.answer == "what does the exponent do?")
}

@Test func acceptsPlainTextWhenTheLocalModelSkipsJson() throws {
    let guidance = try decodeGuidance(from: "look at the highlighted term, then tell me what changes.")

    #expect(guidance.answer.contains("highlighted term"))
    #expect(guidance.point == nil)
}

@Test func extractsAStreamingAnswerBeforeTheJsonIsComplete() {
    #expect(partialGuidanceAnswer(from: #"{"answer":"look at the first"#) == "look at the first")
    #expect(partialGuidanceAnswer(from: #"{"answer":"line one\nline two","point":null}"#) == "line one\nline two")
    #expect(partialGuidanceAnswer(from: #"{"point":null}"#) == nil)
}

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

@Test func followsTheFirstRunChainBeforeOnboardingIsDone() {
    // Permissions come first: the introduction explains the trust boundary
    // before any grant, so the panel never skips ahead to the email step.
    #expect(
        onboardingStep(
            hasCompletedOnboarding: false,
            hasSubmittedEmail: false,
            allPermissionsGranted: false
        ) == .introduction
    )
    #expect(
        onboardingStep(
            hasCompletedOnboarding: false,
            hasSubmittedEmail: false,
            allPermissionsGranted: true
        ) == .email
    )
    #expect(
        onboardingStep(
            hasCompletedOnboarding: false,
            hasSubmittedEmail: true,
            allPermissionsGranted: true
        ) == .start
    )
}

@Test func reportsRevokedPermissionsAfterOnboarding() {
    #expect(
        onboardingStep(
            hasCompletedOnboarding: true,
            hasSubmittedEmail: true,
            allPermissionsGranted: true
        ) == .ready
    )
    // Onboarding is remembered locally, so a later revocation asks the person
    // to re-grant instead of replaying the whole first run.
    #expect(
        onboardingStep(
            hasCompletedOnboarding: true,
            hasSubmittedEmail: true,
            allPermissionsGranted: false
        ) == .permissionsRevoked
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

@Test func detectsDoubleOptionTapWhileFunctionIsHeld() {
    var detector = FunctionOptionDoubleTapDetector(maximumInterval: 0.42)

    let firstPress = detector.update(flags: [.maskSecondaryFn, .maskAlternate], timestamp: 1.0)
    let firstRelease = detector.update(flags: [.maskSecondaryFn], timestamp: 1.1)
    let secondPress = detector.update(flags: [.maskSecondaryFn, .maskAlternate], timestamp: 1.3)
    #expect(!firstPress)
    #expect(!firstRelease)
    #expect(secondPress)

    let reset = detector.update(flags: [.maskSecondaryFn], timestamp: 2.0)
    let lateFirstPress = detector.update(flags: [.maskSecondaryFn, .maskAlternate], timestamp: 2.1)
    let lateRelease = detector.update(flags: [.maskSecondaryFn], timestamp: 2.2)
    let tooLateSecondPress = detector.update(flags: [.maskSecondaryFn, .maskAlternate], timestamp: 2.7)
    #expect(!reset)
    #expect(!lateFirstPress)
    #expect(!lateRelease)
    #expect(!tooLateSecondPress)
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
    #expect(navigationDuration(for: 0) == 0.15)
    #expect(navigationDuration(for: 800) == 0.2)
    #expect(navigationDuration(for: 2_000) == 0.25)
}

@Test func mapsDrawnStrokesIntoDisplayCoordinates() {
    let frame = CGRect(x: -1440, y: 0, width: 1440, height: 900)
    let strokes = [
        GuidanceStroke(points: [
            ScreenPoint(x: 0.25, y: 0.75),
            ScreenPoint(x: 0.5, y: 0.5),
        ])
    ]

    #expect(
        drawingStrokes(strokes, in: frame) == [
            [CGPoint(x: -1080, y: 225), CGPoint(x: -720, y: 450)]
        ]
    )
}

@Test func dropsDrawnStrokesWithNothingToDraw() {
    let frame = CGRect(x: 0, y: 0, width: 100, height: 100)

    #expect(drawingStrokes([], in: frame).isEmpty)
    // A lone point has no length, so there is no mark to stroke in.
    #expect(drawingStrokes([GuidanceStroke(points: [ScreenPoint(x: 0.5, y: 0.5)])], in: frame).isEmpty)
}

@Test func travelsToTheStartOfTheFirstDrawnStroke() {
    let frame = CGRect(x: 0, y: 0, width: 200, height: 100)
    let strokes = drawingStrokes(
        [
            GuidanceStroke(points: [ScreenPoint(x: 0.1, y: 0.2), ScreenPoint(x: 0.3, y: 0.4)]),
            GuidanceStroke(points: [ScreenPoint(x: 0.8, y: 0.9), ScreenPoint(x: 0.9, y: 0.9)]),
        ],
        in: frame
    )

    #expect(drawingAnchor(strokes) == CGPoint(x: 20, y: 80))
    #expect(drawingAnchor([]) == nil)
}

@Test func decodesTheStrokesAnAnswerWasDrawnWith() throws {
    let json = Data(
        #"{"answer":"This one.","point":{"x":0.5,"y":0.5,"label":"Continue"},"strokes":[{"points":[{"x":0.1,"y":0.1},{"x":0.2,"y":0.2}]}]}"#.utf8
    )
    let guidance = try JSONDecoder().decode(Guidance.self, from: json)

    #expect(guidance.strokes.count == 1)
    #expect(guidance.strokes.first?.points.count == 2)
}

@Test func mapsSemanticDrawingMarksToScreenPaths() {
    let guidance = Guidance(
        answer: "compare these",
        point: nil,
        strokes: [],
        marks: [
            GuidanceMark(
                kind: .highlight,
                points: [ScreenPoint(x: 0.1, y: 0.2), ScreenPoint(x: 0.4, y: 0.5)]
            ),
            GuidanceMark(
                kind: .arrow,
                points: [ScreenPoint(x: 0.5, y: 0.5), ScreenPoint(x: 0.8, y: 0.5)]
            ),
        ]
    )
    let paths = drawingStrokes(for: guidance, in: CGRect(x: 0, y: 0, width: 1000, height: 800))

    #expect(paths.count == 3)
    #expect(paths[0].first == CGPoint(x: 100, y: 640))
    #expect(paths[0].last == paths[0].first)
    #expect(paths[1] == [CGPoint(x: 500, y: 400), CGPoint(x: 800, y: 400)])
}

@Test func readsAnAnswerFromAServerThatDoesNotDraw() throws {
    let json = Data(#"{"answer":"Select Privacy & Security.","point":null}"#.utf8)
    let guidance = try JSONDecoder().decode(Guidance.self, from: json)

    #expect(guidance.strokes.isEmpty)
    #expect(guidance.point == nil)
}
