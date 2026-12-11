import AppKit
import Foundation

/// Something an agent job wants to do in another app. The model asks for one with a line like
/// `ACTION: reminders.create | Buy milk`.
struct AgentAction: Equatable, Sendable {
    enum Kind: String, CaseIterable, Sendable {
        case note = "notes.create"
        case reminder = "reminders.create"
        case event = "calendar.create"

        var appName: String {
            switch self {
            case .note: "Notes"
            case .reminder: "Reminders"
            case .event: "Calendar"
            }
        }
    }

    let kind: Kind
    let title: String
    /// Note body, or the event start as "yyyy-MM-dd HH:mm".
    let detail: String

    var summary: String {
        switch kind {
        case .note: "Create a note “\(title)” in Notes"
        case .reminder: "Add the reminder “\(title)” to Reminders"
        case .event: "Add “\(title)” to Calendar at \(detail)"
        }
    }
}

/// The action in a model reply, or nil if the reply asks for none (or for an unknown one).
func agentJobAction(_ answer: String) -> AgentAction? {
    // The model often says a sentence first, so take the first line that starts with ACTION:.
    guard let line = answer.split(separator: "\n")
        .map({ $0.trimmingCharacters(in: .whitespaces) })
        .first(where: { $0.uppercased().hasPrefix("ACTION:") }) else { return nil }
    let parts = line.dropFirst(7).split(separator: "|", omittingEmptySubsequences: false)
        .map { $0.trimmingCharacters(in: .whitespaces) }
    guard let kind = parts.first.flatMap({ AgentAction.Kind(rawValue: $0.lowercased()) }),
          parts.count > 1, !parts[1].isEmpty else { return nil }
    let detail = parts.count > 2 ? parts[2...].joined(separator: " | ") : ""
    if kind == .event, agentEventDate(detail) == nil { return nil }
    return AgentAction(kind: kind, title: parts[1], detail: detail)
}

func agentEventDate(_ text: String) -> DateComponents? {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.dateFormat = "yyyy-MM-dd HH:mm"
    guard let date = formatter.date(from: text) else { return nil }
    return Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: date)
}

/// Asks before any app is touched: Allow once / Always allow / Not now. "Always" is remembered per app.
@MainActor
func approveAgentAction(_ action: AgentAction, jobName: String) -> Bool {
    let key = "agentAlwaysAllow.\(action.kind.rawValue)"
    if UserDefaults.standard.bool(forKey: key) { return true }
    let alert = NSAlert()
    alert.messageText = "\(jobName) wants to use \(action.kind.appName)"
    alert.informativeText = action.summary
    alert.addButton(withTitle: "Allow Once")
    alert.addButton(withTitle: "Always Allow")
    alert.addButton(withTitle: "Not Now")
    NSApp.activate(ignoringOtherApps: true)
    switch alert.runModal() {
    case .alertFirstButtonReturn: return true
    case .alertSecondButtonReturn:
        UserDefaults.standard.set(true, forKey: key)
        return true
    default: return false
    }
}

/// Runs the action through AppleScript. macOS asks the user once per app for Automation access.
@MainActor
func performAgentAction(_ action: AgentAction) throws -> String {
    let title = appleScriptString(action.title)
    let source: String
    switch action.kind {
    case .note:
        source = """
        tell application "Notes" to make new note with properties {name:\(title), body:\(appleScriptString(action.detail))}
        """
    case .reminder:
        source = """
        tell application "Reminders" to make new reminder with properties {name:\(title)}
        """
    case .event:
        guard let c = agentEventDate(action.detail) else { throw AgentActionError("Bad event date \(action.detail)") }
        // Built field by field: AppleScript's date "..." parsing depends on the user's locale.
        source = """
        set d to current date
        set day of d to 1
        set year of d to \(c.year!)
        set month of d to \(c.month!)
        set day of d to \(c.day!)
        set time of d to \(c.hour! * 3600 + c.minute! * 60)
        tell application "Calendar"
            tell first calendar whose writable is true
                make new event with properties {summary:\(title), start date:d, end date:d + 3600}
            end tell
        end tell
        """
    }
    var error: NSDictionary?
    NSAppleScript(source: source)?.executeAndReturnError(&error)
    if let error {
        throw AgentActionError(error[NSAppleScript.errorMessage] as? String ?? "\(action.kind.appName) refused the action.")
    }
    return "Done: \(action.summary)."
}

struct AgentActionError: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

func appleScriptString(_ text: String) -> String {
    "\"" + text.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
}

/// "agent find my unread invoices" → "find my unread invoices".
func agentJobTrigger(_ question: String) -> String? {
    let trimmed = question.trimmingCharacters(in: .whitespacesAndNewlines)
    for prefix in ["glint agent", "agent"] {
        guard trimmed.lowercased().hasPrefix(prefix) else { continue }
        let rest = trimmed.dropFirst(prefix.count)
        guard let first = rest.first, first == " " || first == ":" || first == "," else { continue }
        let task = rest.drop { " :,".contains($0) }.trimmingCharacters(in: .whitespaces)
        return task.isEmpty ? nil : task
    }
    return nil
}
