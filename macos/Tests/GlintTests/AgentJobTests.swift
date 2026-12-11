import Foundation
import Testing
@testable import Glint

private struct FakeProvider: VisionTutorProvider {
    let answer: @Sendable () throws -> String

    func prepare(progress: @escaping @Sendable (Double) -> Void) async throws {}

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
    ) async throws -> Guidance {
        Guidance(answer: try answer(), point: nil, strokes: [])
    }
}

private struct FakeError: Error {}

private func tempStore() -> AgentJobStore {
    AgentJobStore(directory: FileManager.default.temporaryDirectory
        .appendingPathComponent("AgentJobTests-\(UUID().uuidString)", isDirectory: true))
}

/// Polls until the job finishes or ~2s pass.
@MainActor
private func finishedJob(_ runner: AgentJobRunner, _ id: AgentJob.ID) async -> AgentJob? {
    for _ in 0..<200 {
        if let job = runner.jobs.first(where: { $0.id == id }), job.status.isFinished { return job }
        try? await Task.sleep(for: .milliseconds(10))
    }
    return runner.jobs.first(where: { $0.id == id })
}

@Test func agentJobNameIsDeterministicAndNeverEmpty() {
    let name = agentJobName(for: "Find the unread invoice in my inbox")
    #expect(name.hasPrefix("Inbox "))
    #expect(name == agentJobName(for: "Find the unread invoice in my inbox"))
    #expect(!agentJobName(for: "").isEmpty)
}

@Test func storeRoundTripsAndStopsRunningJobs() throws {
    let store = tempStore()
    defer { try? FileManager.default.removeItem(at: store.fileURL.deletingLastPathComponent()) }

    var running = AgentJob(task: "watch the build")
    running.status = .running
    var done = AgentJob(task: "find the invoice")
    done.status = .done
    done.result = "found it"
    try store.save([running, done])

    let loaded = store.load()
    #expect(loaded.count == 2)
    #expect(loaded[0].id == running.id && loaded[0].status == .stopped)
    #expect(loaded[1] == done)
}

@MainActor
@Test func runnerFinishesOnDone() async {
    let runner = AgentJobRunner(
        provider: FakeProvider { "DONE: found it" },
        capture: { Data([0xFF, 0xD8]) },
        store: tempStore()
    )
    let id = runner.start(task: "find the invoice")
    let job = await finishedJob(runner, id)
    #expect(job?.status == .done)
    #expect(job?.result?.contains("found it") == true)
}

@MainActor
@Test func runnerFailsWhenProviderThrows() async {
    let runner = AgentJobRunner(
        provider: FakeProvider { throw FakeError() },
        capture: { Data([0xFF, 0xD8]) },
        store: tempStore()
    )
    let id = runner.start(task: "find the invoice")
    #expect(await finishedJob(runner, id)?.status == .failed)
}

@Test func parsesAgentActions() {
    let note = agentJobAction("Sure.\nACTION: Notes.create | Groceries | eggs, milk")
    #expect(note?.kind == .note)
    #expect(note?.title == "Groceries")
    #expect(note?.detail == "eggs, milk")
    #expect(agentJobAction("ACTION: reminders.create | Call mom")?.kind == .reminder)
    #expect(agentJobAction("ACTION: calendar.create | Standup | 2026-12-12 09:30")?.kind == .event)
    #expect(agentJobAction("ACTION: calendar.create | Standup | tomorrow") == nil)
    #expect(agentJobAction("ACTION: notes.create |  ") == nil)
    #expect(agentJobAction("ACTION: mail.send | hi") == nil)
    #expect(agentJobAction("DONE: nothing to do") == nil)
}

@Test func parsesAgentTrigger() {
    #expect(agentJobTrigger("agent find my invoice") == "find my invoice")
    #expect(agentJobTrigger("Glint agent, watch the build") == "watch the build")
    #expect(agentJobTrigger("agent:") == nil)
    #expect(agentJobTrigger("agents are cool") == nil)
    #expect(agentJobTrigger("what is an agent") == nil)
}

@Test func hintLevelLabels() {
    #expect(HintLevel.guidingQuestion.progressLabel == "Hint 1 of 5 · Guiding question")
    #expect(HintLevel.fullAnswer.label == "Full answer")
}

@MainActor
@Test func runnerPerformsApprovedActionsAndSkipsDenied() async {
    let store = tempStore()
    defer { try? FileManager.default.removeItem(at: store.fileURL.deletingLastPathComponent()) }
    let answers = AnswerQueue(["ACTION: reminders.create | Pay rent", "ACTION: notes.create | Todo | x", "DONE: ok"])
    var performed: [String] = []
    var finishedCount = 0
    let runner = AgentJobRunner(
        provider: FakeProvider { answers.next() },
        capture: { Data() },
        store: store,
        approve: { action, _ in action.kind == .reminder },
        perform: { action in performed.append(action.title); return "Done: \(action.summary)." }
    )
    runner.onFinish = { _ in finishedCount += 1 }
    let id = runner.start(task: "remind me to pay rent")
    let job = await finishedJob(runner, id)
    #expect(job?.status == .done)
    #expect(job?.result == "ok")
    #expect(performed == ["Pay rent"])
    #expect(job?.steps.contains { $0.text.hasPrefix("Not allowed") } == true)
    #expect(finishedCount == 1)
}

/// Hands out canned answers in order, last one repeating.
private final class AnswerQueue: @unchecked Sendable {
    private var items: [String]
    private let lock = NSLock()
    init(_ items: [String]) { self.items = items }
    func next() -> String {
        lock.withLock { items.count > 1 ? items.removeFirst() : items[0] }
    }
}
