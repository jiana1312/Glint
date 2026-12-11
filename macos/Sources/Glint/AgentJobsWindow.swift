import AppKit
import SwiftUI

/// The "Agents" window: hand Glint a background task and watch it work.
struct AgentJobsView: View {
    @ObservedObject var runner: AgentJobRunner
    @State private var selection: AgentJob.ID?
    @State private var newTask = ""

    var body: some View {
        NavigationSplitView {
            VStack(spacing: 0) {
                HStack(spacing: DS.Spacing.sm) {
                    TextField("New job", text: $newTask)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit(startJob)
                    Button(action: startJob) {
                        Image(systemName: "plus")
                    }
                    .accessibilityLabel("Start job")
                    .help("Start job")
                    .disabled(trimmedTask.isEmpty)
                }
                .padding(DS.Spacing.sm)

                if runner.jobs.isEmpty {
                    ContentUnavailableView(
                        "No jobs yet", systemImage: "sparkles",
                        description: Text("Describe a task above and Glint will work on it in the background."))
                } else {
                    List(runner.jobs, selection: $selection) { job in
                        VStack(alignment: .leading, spacing: DS.Spacing.xs) {
                            HStack {
                                Text(job.name).font(.headline)
                                Spacer()
                                StatusBadge(status: job.status)
                            }
                            Text(job.task)
                                .font(.caption)
                                .foregroundStyle(DS.Colors.textSecondary)
                                .lineLimit(1)
                        }
                        .padding(.vertical, 2)
                        .tag(job.id)
                    }
                }
            }
            .navigationSplitViewColumnWidth(min: 220, ideal: 260)
        } detail: {
            if let job = runner.jobs.first(where: { $0.id == selection }) {
                AgentJobDetail(job: job, runner: runner, selection: $selection)
            } else {
                ContentUnavailableView("No job selected", systemImage: "tray")
            }
        }
    }

    private var trimmedTask: String { newTask.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func startJob() {
        guard !trimmedTask.isEmpty else { return }
        selection = runner.start(task: trimmedTask)
        newTask = ""
    }
}

private struct AgentJobDetail: View {
    let job: AgentJob
    @ObservedObject var runner: AgentJobRunner
    @Binding var selection: AgentJob.ID?
    @State private var followUp = ""

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.md) {
            HStack(alignment: .firstTextBaseline) {
                Text(job.name).font(.title2.weight(.semibold))
                StatusBadge(status: job.status)
                Spacer()
                if !job.status.isFinished {
                    Button("Stop") { runner.stop(job.id) }
                } else {
                    Button("Retry") { runner.retry(job.id) }
                }
                Button(role: .destructive) {
                    runner.remove(job.id)
                    selection = nil
                } label: {
                    Image(systemName: "trash")
                }
                .accessibilityLabel("Delete job")
                .help("Delete job")
            }
            Text(job.task)
                .foregroundStyle(DS.Colors.textSecondary)
                .textSelection(.enabled)

            ScrollView {
                VStack(alignment: .leading, spacing: DS.Spacing.sm) {
                    ForEach(Array(job.steps.enumerated()), id: \.offset) { _, step in
                        HStack(alignment: .firstTextBaseline, spacing: DS.Spacing.sm) {
                            Text(step.date, format: .dateTime.hour().minute().second())
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(DS.Colors.textTertiary)
                            Text(step.text).textSelection(.enabled)
                        }
                    }
                    if let result = job.result {
                        Divider()
                        Text("Result").font(.headline)
                        Text(result).textSelection(.enabled)
                    }
                    if !job.followUps.isEmpty {
                        Divider()
                        Text("Follow-ups").font(.headline)
                        ForEach(Array(job.followUps.enumerated()), id: \.offset) { _, text in
                            Text(text).foregroundStyle(DS.Colors.textSecondary)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(DS.Spacing.md)
            }
            .background(DS.Colors.surface1, in: RoundedRectangle(cornerRadius: DS.CornerRadius.medium))

            if job.status.isFinished {
                HStack(spacing: DS.Spacing.sm) {
                    TextField("Follow up", text: $followUp)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit(send)
                    Button("Send", action: send)
                        .disabled(followUp.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
        .padding(DS.Spacing.lg)
    }

    private func send() {
        let text = followUp.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        runner.followUp(job.id, text: text)
        followUp = ""
    }
}

private struct StatusBadge: View {
    let status: AgentJob.Status

    var body: some View {
        Text(status.rawValue.capitalized)
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .foregroundStyle(color)
            .background(color.opacity(0.15), in: Capsule())
    }

    private var color: Color {
        switch status {
        case .queued: DS.Colors.textSecondary
        case .running: DS.Colors.accent
        case .done: DS.Colors.success
        case .failed: DS.Colors.destructive
        case .stopped: DS.Colors.warning
        }
    }
}

@MainActor
final class AgentJobsWindowController {
    private var window: NSWindow?

    func show(runner: AgentJobRunner) {
        if window == nil {
            let window = NSWindow(contentViewController: NSHostingController(rootView: AgentJobsView(runner: runner)))
            window.title = "Agents"
            window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
            window.setContentSize(NSSize(width: 720, height: 480))
            window.isReleasedWhenClosed = false
            window.center()
            self.window = window
        }
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }
}
