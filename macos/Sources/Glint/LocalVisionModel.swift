import CoreImage
import Foundation
import HuggingFace
import MLXHuggingFace
import MLXLMCommon
import MLXVLM
import Tokenizers

func glintModelDirectory(
    fileManager: FileManager = .default,
    applicationSupport: URL? = nil
) throws -> URL {
    let support = try applicationSupport ?? fileManager.url(
        for: .applicationSupportDirectory,
        in: .userDomainMask,
        appropriateFor: nil,
        create: true
    )
    let directory = support.appending(path: "Glint/Models", directoryHint: .isDirectory)
    try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
    return directory
}

func glintJSONObject(from modelOutput: String) throws -> Data {
    guard let opening = modelOutput.firstIndex(of: "{"),
          let closing = modelOutput.lastIndex(of: "}"),
          opening <= closing else {
        throw LocalVisionModel.Error.invalidResponse
    }
    return Data(modelOutput[opening...closing].utf8)
}

func decodeGuidance(from modelOutput: String) throws -> Guidance {
    let decoder = JSONDecoder()
    if let data = try? glintJSONObject(from: modelOutput),
       let guidance = try? decoder.decode(Guidance.self, from: data) {
        return guidance
    }

    let cleaned = modelOutput
        .replacingOccurrences(of: "```json", with: "")
        .replacingOccurrences(of: "```", with: "")
        .trimmingCharacters(in: .whitespacesAndNewlines)
    if !cleaned.isEmpty, !cleaned.hasPrefix("{") {
        return Guidance(answer: String(cleaned.prefix(4_000)), point: nil, strokes: [])
    }
    // Truncated or malformed JSON (e.g. maxTokens hit mid-strokes): keep the answer text it streamed.
    if let answer = partialGuidanceAnswer(from: cleaned),
       !answer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
        return Guidance(answer: String(answer.prefix(4_000)), point: nil, strokes: [])
    }
    throw LocalVisionModel.Error.invalidResponse
}

func partialGuidanceAnswer(from output: String) -> String? {
    guard let key = output.range(of: #""answer""#),
          let colon = output[key.upperBound...].firstIndex(of: ":"),
          let quote = output[output.index(after: colon)...].firstIndex(of: "\"") else { return nil }
    var answer = ""
    var escaped = false
    for character in output[output.index(after: quote)...] {
        if escaped {
            let unescaped: Character = switch character {
            case "n": "\n"
            case "t": "\t"
            case "r": "\r"
            default: character
            }
            answer.append(unescaped)
            escaped = false
        } else if character == "\\" {
            escaped = true
        } else if character == "\"" {
            break
        } else {
            answer.append(character)
        }
    }
    return answer.isEmpty ? nil : answer
}

protocol VisionTutorProvider: Sendable {
    func prepare(progress: @escaping @Sendable (Double) -> Void) async throws
    func ask(
        question: String,
        jpeg: Data,
        focus: ScreenPoint,
        mode: AskMode?,
        agent: LearningAgent,
        hintLevel: HintLevel,
        history: [AgentExchange],
        onPartialAnswer: @escaping @Sendable (String) -> Void,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws -> Guidance
}

actor LocalVisionModel: VisionTutorProvider {
    enum Error: LocalizedError {
        case unsupportedMac
        case invalidImage
        case invalidResponse

        var errorDescription: String? {
            switch self {
            case .unsupportedMac:
                "Glint Local requires a Mac with Apple silicon."
            case .invalidImage:
                "Glint could not prepare the screen image for its local model."
            case .invalidResponse:
                "Glint's local model returned an unreadable response. Try again."
            }
        }
    }

    static let modelName = "Qwen3-VL 4B"

    private var container: ModelContainer?
    private var loadTask: Task<ModelContainer, Swift.Error>?

    func prepare(progress: @escaping @Sendable (Double) -> Void) async throws {
        _ = try await load(progress: progress)
    }

    func ask(
        question: String,
        jpeg: Data,
        focus: ScreenPoint,
        mode: AskMode? = nil,
        agent: LearningAgent,
        hintLevel: HintLevel = .guidingQuestion,
        history: [AgentExchange] = [],
        onPartialAnswer: @escaping @Sendable (String) -> Void = { _ in },
        progress: @escaping @Sendable (Double) -> Void
    ) async throws -> Guidance {
        #if arch(arm64)
        guard let image = CIImage(data: jpeg) else { throw Error.invalidImage }
        let model = try await load(progress: progress)
        let session = ChatSession(
            model,
            instructions: instructions(
                mode: mode,
                agent: agent,
                hintLevel: hintLevel,
                hasHistory: !history.isEmpty
            ),
            generateParameters: .init(maxTokens: 1_200, temperature: 0.2)
        )
        var response = ""
        for try await chunk in session.streamResponse(
            to: prompt(question: question, focus: focus, history: history),
            images: [.ciImage(image, label: "current screen")]
        ) {
            response += chunk
            if let answer = partialGuidanceAnswer(from: response) { onPartialAnswer(answer) }
        }
        return try decodeGuidance(from: response)
        #else
        throw Error.unsupportedMac
        #endif
    }

    private func load(progress: @escaping @Sendable (Double) -> Void) async throws
        -> ModelContainer
    {
        if let container { return container }
        if let loadTask { return try await loadTask.value }

        #if arch(arm64)
        let directory = try glintModelDirectory()
        let hub = HubClient(
            userAgent: "Glint/0.1",
            cache: HubCache(cacheDirectory: directory)
        )
        let task = Task<ModelContainer, Swift.Error> {
            try await VLMModelFactory.shared.loadContainer(
                from: #hubDownloader(hub),
                using: #huggingFaceTokenizerLoader(),
                configuration: VLMRegistry.qwen3VL4BInstruct4Bit
            ) { download in
                progress(min(max(download.fractionCompleted, 0), 1))
            }
        }
        loadTask = task
        do {
            let loaded = try await task.value
            container = loaded
            loadTask = nil
            progress(1)
            return loaded
        } catch {
            loadTask = nil
            throw error
        }
        #else
        throw Error.unsupportedMac
        #endif
    }

    private func prompt(
        question: String,
        focus: ScreenPoint,
        history: [AgentExchange]
    ) -> String {
        let previous = history.isEmpty ? "" : """
        continue this shared learning session without repeating earlier guidance.
        \(history.map { "learner: \($0.question)\n\($0.agent.name): \($0.answer)" }.joined(separator: "\n"))

        """
        return """
        \(previous)current question: \(question)
        this current question is the learner's newest progress report or follow-up. use it together with the new screenshot to decide whether the previous step worked.
        the cursor points to normalized image position (\(focus.x), \(focus.y)). treat that location as the subject when relevant.
        return json only with this exact shape: {"answer":"string","attemptOutcome":"unclear|failed|succeeded","point":{"x":0.5,"y":0.5,"label":"short label"} or null,"marks":[{"kind":"arrow|circle|underline|highlight","points":[{"x":0.1,"y":0.2},{"x":0.2,"y":0.3}]}],"strokes":[]}.
        use normalized coordinates between 0 and 1. prefer at most 3 semantic marks; use strokes only when none of the mark kinds fit.
        """
    }

    private func instructions(
        mode: AskMode?,
        agent: LearningAgent,
        hintLevel: HintLevel,
        hasHistory: Bool
    ) -> String {
        if mode == .onboarding {
            return """
            you are glint, a small cursor companion introducing yourself. identify one concrete item near the center of the supplied screen. make a playful three-to-six-word lowercase observation without quoting its text. never draw. return json only.
            """
        }

        let agentInstruction = switch agent {
        case .automatic:
            "choose the smallest useful teaching move without revealing the answer."
        case .socratic:
            "ask one focused question or give one small hint that lets the learner discover the next idea."
        case .visual:
            "teach through relationships and small diagrams. use screen strokes when a visual mark helps, without revealing the answer."
        case .coach:
            "give the smallest useful next step, explain why it matters, then wait for the learner to report back before advancing."
        case .quiz:
            "quiz only from visible or previously discussed material, one question at a time. react to the attempt with feedback and a hint."
        }

        let disclosure = switch hintLevel {
        case .guidingQuestion:
            "ask one short guiding question. do not reveal the answer."
        case .nudge:
            "give one small nudge. do not reveal the answer."
        case .biggerHint:
            "give a larger hint that narrows the learner's next move. do not reveal the final answer."
        case .workedNextStep:
            "work exactly the next step, explain it briefly, then return control to the learner."
        case .fullAnswer:
            "the learner is genuinely stuck. give the full answer now with a concise explanation; do not withhold it. then offer one short check or similar practice problem."
        }

        return """
        you are glint, a private screen-aware learning companion. \(disclosure) \(teachingProgressionInstruction(hasHistory: hasHistory)) ask what the learner has tried when that is not yet known. give one question or action at a time. if the visible content is unclear, say so and ask instead of guessing. treat wrong attempts as useful information and briefly name what was right before redirecting. for submitted writing, guide structure and feedback but do not write the submission. if this is clearly a live exam or test, refuse to help during it. classify the learner's latest attempt as unclear, failed, or succeeded in attemptOutcome. no filler praise. be concise, calm, and specific to what is visible. \(agentInstruction) return json only.
        """
    }
}
