import AppKit
import Foundation

enum AskMode: String, Encodable, Sendable {
    case onboarding
}

enum HintLevel: Int, CaseIterable, Equatable, Sendable {
    case guidingQuestion = 1
    case nudge
    case biggerHint
    case workedNextStep
    case fullAnswer

    var label: String {
        switch self {
        case .guidingQuestion: "Guiding question"
        case .nudge: "Nudge"
        case .biggerHint: "Bigger hint"
        case .workedNextStep: "Next step worked"
        case .fullAnswer: "Full answer"
        }
    }

    /// "Hint 2 of 5 · Nudge"
    var progressLabel: String { "Hint \(rawValue) of \(Self.allCases.count) · \(label)" }
}

enum AttemptOutcome: String, Codable, Equatable, Sendable {
    case unclear
    case failed
    case succeeded
}

struct HintLadder: Equatable, Sendable {
    private(set) var level: HintLevel = .guidingQuestion
    private(set) var failedAttemptsAtLevel = 0

    mutating func requestHint() {
        guard level != .fullAnswer else { return }
        level = HintLevel(rawValue: level.rawValue + 1) ?? .fullAnswer
        failedAttemptsAtLevel = 0
    }

    mutating func record(_ outcome: AttemptOutcome) {
        switch outcome {
        case .unclear:
            break
        case .succeeded:
            level = .guidingQuestion
            failedAttemptsAtLevel = 0
        case .failed:
            failedAttemptsAtLevel += 1
            if failedAttemptsAtLevel >= 2 {
                level = .fullAnswer
            } else {
                level = HintLevel(rawValue: level.rawValue + 1) ?? .fullAnswer
            }
        }
    }

    mutating func showAnswer() {
        level = .fullAnswer
        failedAttemptsAtLevel = 0
    }

    mutating func resetForNewProblem() {
        level = .guidingQuestion
        failedAttemptsAtLevel = 0
    }
}

/// The teaching stance Glint should take. Agents share the same screen-aware
/// companion, but each one changes how it moves the learner forward.
enum LearningAgent: String, CaseIterable, Codable, Equatable, Sendable, Identifiable {
    case automatic
    case socratic
    case visual
    case coach
    case quiz

    var id: String { rawValue }

    var name: String {
        switch self {
        case .automatic: "Glint Auto"
        case .socratic: "Socratic Tutor"
        case .visual: "Visual Mapper"
        case .coach: "Study Coach"
        case .quiz: "Quiz Master"
        }
    }

    var shortName: String {
        switch self {
        case .automatic: "Companion"
        case .socratic: "Tutor"
        case .visual: "Mapper"
        case .coach: "Coach"
        case .quiz: "Quiz"
        }
    }

    var icon: String {
        switch self {
        case .automatic: "sparkles"
        case .socratic: "questionmark.bubble"
        case .visual: "point.3.connected.trianglepath.dotted"
        case .coach: "figure.walk.motion"
        case .quiz: "checkmark.circle"
        }
    }

    var summary: String {
        switch self {
        case .automatic: "Chooses the right teaching agent for each question."
        case .socratic: "Guides your thinking with one useful hint at a time."
        case .visual: "Turns what is on screen into diagrams and relationships."
        case .coach: "Breaks a task into steps and stays with you until it is done."
        case .quiz: "Tests what you learned, one question at a time."
        }
    }
}

func learningAgent(for question: String, selected: LearningAgent) -> LearningAgent {
    guard selected == .automatic else { return selected }
    let question = question.lowercased()
    if ["quiz", "test me", "practice question", "flashcard"].contains(where: question.contains) {
        return .quiz
    }
    if ["diagram", "draw", "map", "visual", "relationship"].contains(where: question.contains) {
        return .visual
    }
    if ["step", "stuck", "guide me", "what next", "how do i"].contains(where: question.contains) {
        return .coach
    }
    return .socratic
}

struct ScreenPoint: Codable, Equatable, Sendable {
    let x: Double
    let y: Double
}

struct CaptureGeometry: Equatable, Sendable {
    let displayID: CGDirectDisplayID
    let displayFrame: CGRect
    let imageSize: CGSize
    let backingScaleFactor: CGFloat

    func screenLocation(for point: ScreenPoint) -> CGPoint {
        let x = min(max(point.x, 0), 1)
        let y = min(max(point.y, 0), 1)
        return CGPoint(
            x: displayFrame.minX + x * displayFrame.width,
            y: displayFrame.maxY - y * displayFrame.height
        )
    }

    func normalizedPoint(for location: CGPoint) -> ScreenPoint {
        normalizedScreenPoint(location, in: displayFrame)
    }
}

struct GuidancePoint: Codable, Equatable, Sendable {
    let x: Double
    let y: Double
    let label: String
}

/// One continuous pen path the model traced over the frame to explain
/// something visually, in normalized image coordinates.
struct GuidanceStroke: Codable, Equatable, Sendable {
    let points: [ScreenPoint]
}

enum GuidanceMarkKind: String, Codable, Equatable, Sendable {
    case arrow
    case circle
    case underline
    case highlight
}

struct GuidanceMark: Codable, Equatable, Sendable {
    let kind: GuidanceMarkKind
    /// Start/end for arrows and underlines; opposite bounding corners for circles and highlights.
    let points: [ScreenPoint]
}

struct Guidance: Decodable, Equatable, Sendable {
    let answer: String
    let point: GuidancePoint?
    let attemptOutcome: AttemptOutcome
    let marks: [GuidanceMark]
    /// Empty for an answer that only needs words. Decoded as empty when a
    /// server does not return the field at all.
    let strokes: [GuidanceStroke]

    private enum CodingKeys: String, CodingKey {
        case answer
        case reply
        case message
        case text
        case point
        case strokes
        case attemptOutcome
        case marks
    }

    init(
        answer: String,
        point: GuidancePoint?,
        strokes: [GuidanceStroke],
        attemptOutcome: AttemptOutcome = .unclear,
        marks: [GuidanceMark] = []
    ) {
        self.answer = answer
        self.point = point
        self.strokes = strokes
        self.attemptOutcome = attemptOutcome
        self.marks = marks
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        answer = try [.answer, .reply, .message, .text]
            .compactMap { try container.decodeIfPresent(String.self, forKey: $0) }
            .first ?? ""
        guard !answer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw DecodingError.valueNotFound(
                String.self,
                .init(codingPath: decoder.codingPath, debugDescription: "Missing teaching response")
            )
        }
        point = (try? container.decodeIfPresent(GuidancePoint.self, forKey: .point)) ?? nil
        strokes = (try? container.decodeIfPresent([GuidanceStroke].self, forKey: .strokes)) ?? []
        attemptOutcome = (try? container.decodeIfPresent(AttemptOutcome.self, forKey: .attemptOutcome)) ?? .unclear
        marks = (try? container.decodeIfPresent([GuidanceMark].self, forKey: .marks)) ?? []
    }
}

enum LocalModelState: Equatable, Sendable {
    case preparing
    case downloading(Double)
    case ready
    case failed(String)

    var label: String {
        switch self {
        case .preparing: "Loading Qwen…"
        case let .downloading(progress): "Downloading \(Int(progress * 100))%"
        case .ready: "Qwen3-VL 4B · On device"
        case .failed: "Needs attention"
        }
    }

    var isReady: Bool {
        if case .ready = self { return true }
        return false
    }
}

struct AgentExchange: Equatable, Sendable {
    let question: String
    let answer: String
    let agent: LearningAgent
}

func appendingAgentExchange(
    _ exchange: AgentExchange,
    to history: [AgentExchange],
    limit: Int = 10
) -> [AgentExchange] {
    Array((history + [exchange]).suffix(max(0, limit)))
}

func teachingProgressionInstruction(hasHistory: Bool) -> String {
    if hasHistory {
        return "Treat this as a follow-up: check the learner's latest reply and the new screen. If the previous step worked, acknowledge it and teach exactly the next step. If it did not, stay on the same step and give a smaller hint. Never restart the procedure or repeat completed steps."
    }
    return "Teach only the first useful step. Do not preview or complete later steps yet."
}

struct OverlayTarget: Equatable {
    let displayID: CGDirectDisplayID
    let location: CGPoint
    let label: String
    let answer: String
    var debugText: String?
    /// Pen paths in global display coordinates, drawn once the companion
    /// lands on `location`.
    var strokes: [[CGPoint]] = []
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

func screenLocation(for point: ScreenPoint, in frame: CGRect) -> CGPoint {
    let x = min(max(point.x, 0), 1)
    let y = min(max(point.y, 0), 1)
    return CGPoint(
        x: frame.minX + (x * frame.width),
        y: frame.maxY - (y * frame.height)
    )
}

func guidanceLocation(_ point: GuidancePoint, in frame: CGRect) -> CGPoint {
    screenLocation(for: ScreenPoint(x: point.x, y: point.y), in: frame)
}

/// Resolves the model's pen paths into global display coordinates, dropping
/// anything that is not a stroke: a lone point has no length to draw.
func drawingStrokes(_ strokes: [GuidanceStroke], in frame: CGRect) -> [[CGPoint]] {
    strokes.compactMap { stroke in
        guard stroke.points.count >= 2 else { return nil }
        return stroke.points.map { screenLocation(for: $0, in: frame) }
    }
}

func drawingStrokes(for guidance: Guidance, in frame: CGRect) -> [[CGPoint]] {
    drawingStrokes(guidance.strokes, in: frame) + guidance.marks.flatMap { mark in
        guard mark.points.count == 2 else { return [[CGPoint]]() }
        let start = screenLocation(for: mark.points[0], in: frame)
        let end = screenLocation(for: mark.points[1], in: frame)
        switch mark.kind {
        case .underline:
            return [[start, end]]
        case .highlight:
            return [[
                start,
                CGPoint(x: end.x, y: start.y),
                end,
                CGPoint(x: start.x, y: end.y),
                start,
            ]]
        case .circle:
            let center = CGPoint(x: (start.x + end.x) / 2, y: (start.y + end.y) / 2)
            let radiusX = abs(end.x - start.x) / 2
            let radiusY = abs(end.y - start.y) / 2
            return [stride(from: 0.0, through: 2 * Double.pi, by: Double.pi / 12).map { angle in
                CGPoint(
                    x: center.x + radiusX * CGFloat(cos(angle)),
                    y: center.y + radiusY * CGFloat(sin(angle))
                )
            }]
        case .arrow:
            let angle = atan2(end.y - start.y, end.x - start.x)
            let head: CGFloat = 12
            return [
                [start, end],
                [
                    CGPoint(x: end.x - head * cos(angle - .pi / 6), y: end.y - head * sin(angle - .pi / 6)),
                    end,
                    CGPoint(x: end.x - head * cos(angle + .pi / 6), y: end.y - head * sin(angle + .pi / 6)),
                ],
            ]
        }
    }
}

/// Where the companion flies before it draws: the start of the first stroke,
/// which is also where its pen would have begun.
func drawingAnchor(_ strokes: [[CGPoint]]) -> CGPoint? {
    strokes.first?.first
}

/// Which first-run panel the menu should show. Keeping this a pure function of
/// the three persisted flags gives the panel's copy a single deterministic
/// source, and lets the first-run chain be tested without a running app.
enum OnboardingStep: Equatable {
    /// First launch: the introduction and privacy explanation, before every grant.
    case introduction
    /// Every permission is granted, but the person has not shared an email yet.
    case email
    /// The email step is done and the person is ready to meet Glint.
    case start
    /// Onboarded with every permission still in place.
    case ready
    /// Onboarded, but a permission was revoked after the first run.
    case permissionsRevoked
}

func onboardingStep(
    hasCompletedOnboarding: Bool,
    hasSubmittedEmail: Bool,
    allPermissionsGranted: Bool
) -> OnboardingStep {
    if hasCompletedOnboarding {
        return allPermissionsGranted ? .ready : .permissionsRevoked
    }
    guard allPermissionsGranted else { return .introduction }
    return hasSubmittedEmail ? .start : .email
}
