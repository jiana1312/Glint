import Foundation

/// A background task the user hands to Glint ("find the unread invoice in my inbox").
/// Separate from `LearningAgent`, which is a tutoring persona.
struct AgentJob: Codable, Equatable, Identifiable, Sendable {
    enum Status: String, Codable, Sendable {
        case queued, running, done, failed, stopped

        var isFinished: Bool { self == .done || self == .failed || self == .stopped }
    }

    struct Step: Codable, Equatable, Sendable {
        let date: Date
        let text: String
    }

    let id: UUID
    var name: String
    var task: String
    var status: Status
    var steps: [Step]
    var result: String?
    var followUps: [String]
    let created: Date
    var updated: Date

    init(task: String, id: UUID = UUID(), now: Date = Date()) {
        self.id = id
        self.name = agentJobName(for: task)
        self.task = task
        self.status = .queued
        self.steps = []
        self.result = nil
        self.followUps = []
        self.created = now
        self.updated = now
    }
}

private let jobNameStopWords: Set<String> = [
    "a", "an", "the", "my", "me", "for", "to", "of", "in", "on", "and", "or", "please",
    "find", "check", "look", "get", "show", "tell", "what", "is", "are", "all", "this", "that", "with",
]

private let jobRoles = ["Hunter", "Scout", "Runner", "Finder", "Keeper", "Tracker"]

/// "Find the unread invoice in my inbox" -> "Inbox Hunter". Deterministic per task text.
func agentJobName(for task: String) -> String {
    let words = task.lowercased()
        .components(separatedBy: CharacterSet.letters.inverted)
        .filter { $0.count > 2 && !jobNameStopWords.contains($0) }
    let subject = (words.last ?? "task").capitalized
    let hash = task.unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) & 0x7fffffff }
    return "\(subject) \(jobRoles[hash % jobRoles.count])"
}

/// Jobs persisted as one JSON file in Application Support.
struct AgentJobStore: Sendable {
    let fileURL: URL

    init(directory: URL? = nil) {
        let base = directory ?? FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Glint", isDirectory: true)
        fileURL = base.appendingPathComponent("agent-jobs.json")
    }

    func load() -> [AgentJob] {
        guard let data = try? Data(contentsOf: fileURL) else { return [] }
        var jobs = (try? JSONDecoder().decode([AgentJob].self, from: data)) ?? []
        // A job that was running when the app quit can't resume.
        for i in jobs.indices where !jobs[i].status.isFinished {
            jobs[i].status = .stopped
        }
        return jobs
    }

    func save(_ jobs: [AgentJob]) throws {
        try FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(jobs).write(to: fileURL, options: .atomic)
    }
}
