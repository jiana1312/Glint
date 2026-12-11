import Foundation
import os

/// Runs `AgentJob`s in the background: look at the screen, ask the model, repeat until it says DONE.
@MainActor
final class AgentJobRunner: ObservableObject {
    private static let logger = Logger(subsystem: "com.screensage.companion", category: "agent-jobs")

    @Published private(set) var jobs: [AgentJob]   // newest first

    private let provider: any VisionTutorProvider
    private let capture: @Sendable () async throws -> Data
    private let store: AgentJobStore
    private let maxSteps: Int
    private let approve: @MainActor (AgentAction, String) async -> Bool
    private let perform: @MainActor (AgentAction) async throws -> String
    /// Called once a job ends as done or failed (not when stopped).
    var onFinish: (AgentJob) -> Void = { _ in }
    private var tasks: [AgentJob.ID: Task<Void, Never>] = [:]

    init(
        provider: any VisionTutorProvider,
        capture: @escaping @Sendable () async throws -> Data,
        store: AgentJobStore = AgentJobStore(),
        maxSteps: Int = 6,
        approve: @escaping @MainActor (AgentAction, String) async -> Bool = { approveAgentAction($0, jobName: $1) },
        perform: @escaping @MainActor (AgentAction) async throws -> String = { try performAgentAction($0) }
    ) {
        self.approve = approve
        self.perform = perform
        self.provider = provider
        self.capture = capture
        self.store = store
        self.maxSteps = maxSteps
        self.jobs = store.load().sorted { $0.created > $1.created }
    }

    @discardableResult
    func start(task: String) -> AgentJob.ID {
        let job = AgentJob(task: task)
        jobs.insert(job, at: 0)
        persist()
        run(job.id)
        return job.id
    }

    func stop(_ id: AgentJob.ID) {
        tasks.removeValue(forKey: id)?.cancel()
        update(id) { if !$0.status.isFinished { $0.status = .stopped } }
    }

    func retry(_ id: AgentJob.ID) {
        guard let job = jobs.first(where: { $0.id == id }), job.status.isFinished else { return }
        update(id) {
            $0.steps = []
            $0.result = nil
        }
        run(id)
    }

    func followUp(_ id: AgentJob.ID, text: String) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, jobs.contains(where: { $0.id == id }) else { return }
        tasks.removeValue(forKey: id)?.cancel()
        update(id) {
            $0.followUps.append(text)
            $0.result = nil
        }
        run(id)
    }

    func remove(_ id: AgentJob.ID) {
        tasks.removeValue(forKey: id)?.cancel()
        jobs.removeAll { $0.id == id }
        persist()
    }

    // MARK: - Loop

    private func run(_ id: AgentJob.ID) {
        update(id) { $0.status = .running }
        tasks[id] = Task { [weak self] in
            await self?.loop(id)
        }
    }

    private func loop(_ id: AgentJob.ID) async {
        // A cancelled run must not write: stop() already set .stopped, and followUp() may have started a newer run.
        defer { if !Task.isCancelled { tasks[id] = nil } }
        var lastAnswer = ""
        do {
            for step in 1...max(1, maxSteps) {
                try Task.checkCancellation()
                guard let job = jobs.first(where: { $0.id == id }) else { return }
                let jpeg = try await capture()
                let prompt = agentJobPrompt(for: job, step: step, maxSteps: maxSteps)
                let history = job.steps.map {
                    AgentExchange(question: job.task, answer: $0.text, agent: .automatic)
                }
                let guidance = try await provider.ask(
                    question: prompt,
                    jpeg: jpeg,
                    focus: ScreenPoint(x: 0.5, y: 0.5),
                    mode: nil,
                    agent: .automatic,
                    hintLevel: .fullAnswer,
                    history: history,
                    onPartialAnswer: { _ in },
                    progress: { _ in }
                )
                try Task.checkCancellation()
                let answer = guidance.answer.trimmingCharacters(in: .whitespacesAndNewlines)
                lastAnswer = answer
                update(id) { $0.steps.append(.init(date: Date(), text: answer)) }
                if let action = agentJobAction(answer) {
                    let outcome: String
                    if await approve(action, job.name) {
                        do { outcome = try await perform(action) } catch { outcome = "Failed: \(error.localizedDescription)" }
                    } else {
                        outcome = "Not allowed by the user: \(action.summary)."
                    }
                    try Task.checkCancellation()
                    update(id) { $0.steps.append(.init(date: Date(), text: outcome)) }
                    continue
                }
                if let final = agentJobFinalAnswer(answer) {
                    update(id) {
                        $0.result = final
                        $0.status = .done
                    }
                    finished(id)
                    return
                }
            }
            update(id) {
                $0.result = lastAnswer
                $0.status = .done
            }
            finished(id)
        } catch {
            guard !(error is CancellationError), !Task.isCancelled else { return }
            update(id) {
                $0.result = error.localizedDescription
                $0.status = .failed
            }
            finished(id)
        }
    }

    private func finished(_ id: AgentJob.ID) {
        if let job = jobs.first(where: { $0.id == id }) { onFinish(job) }
    }

    private func update(_ id: AgentJob.ID, _ change: (inout AgentJob) -> Void) {
        guard let index = jobs.firstIndex(where: { $0.id == id }) else { return }
        change(&jobs[index])
        jobs[index].updated = Date()
        persist()
    }

    private func persist() {
        do {
            try store.save(jobs)
        } catch {
            Self.logger.error("Could not save agent jobs: \(error.localizedDescription, privacy: .public)")
        }
    }
}

func agentJobPrompt(for job: AgentJob, step: Int, maxSteps: Int) -> String {
    var lines = ["Task: \(job.task)"]
    for followUp in job.followUps {
        lines.append("Follow-up: \(followUp)")
    }
    lines.append("""
    This is step \(step) of \(maxSteps). Look at the screen.
    If the task is complete, reply starting with "DONE:" followed by the final answer.
    To act in an app, reply with exactly one line (the user approves it first):
    ACTION: notes.create | title | body
    ACTION: reminders.create | title
    ACTION: calendar.create | title | yyyy-MM-dd HH:mm
    Otherwise, describe what you see and the next thing to check.
    """)
    return lines.joined(separator: "\n")
}

/// The text after a leading "DONE:", or nil if the model isn't finished.
func agentJobFinalAnswer(_ answer: String) -> String? {
    let trimmed = answer.trimmingCharacters(in: .whitespacesAndNewlines)
    guard trimmed.uppercased().hasPrefix("DONE:") else { return nil }
    return String(trimmed.dropFirst(5)).trimmingCharacters(in: .whitespacesAndNewlines)
}
