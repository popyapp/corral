import AppKit
import SwiftUI

/// The Commands tab: every command the agents ran, newest first, searchable.
struct CommandsView: View {
    @ObservedObject private var history = CommandHistoryModel.shared
    @State private var expanded: String?

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider().opacity(0.5)
            if history.isEnabled {
                filters
                content
            } else {
                CommandHistoryOffer { history.setEnabled(true) }
            }
        }
        .onAppear { if history.isEnabled { history.search() } }
    }

    // ─ Header ───────────────────────────────────────────────────────────────

    private var header: some View {
        HStack(spacing: 22) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Commands")
                    .font(.system(size: 15, weight: .semibold, design: .rounded))
                Text(subtitle)
                    .font(.system(size: 10.5))
                    .foregroundStyle(Theme.faint)
            }
            if history.isEnabled && history.total > 0 {
                Divider().frame(height: 26).opacity(0.4)
                Stat(value: history.total.formatted(), label: "commands")
                Stat(value: "\(history.projects.count)", label: "projects")
            }
            Spacer(minLength: 8)
            if let importing = history.importing {
                ProgressView(value: Double(importing.done), total: Double(max(1, importing.of)))
                    .frame(width: 90)
                    .help("Reading transcripts: \(importing.done) of \(importing.of)")
            }
            if history.isEnabled {
                SearchField(text: $history.query, placeholder: "Command, project, branch…")
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
    }

    private var subtitle: String {
        guard history.isEnabled else { return "off" }
        if let importing = history.importing {
            return "reading transcripts — \(importing.done) of \(importing.of)"
        }
        guard history.total > 0 else { return "nothing kept yet" }
        var parts: [String] = []
        if let oldest = history.oldest {
            parts.append("since \(oldest.formatted(date: .abbreviated, time: .omitted))")
        }
        parts.append(history.bytesOnDisk.byteString)
        return parts.joined(separator: " · ")
    }

    // ─ Filters ──────────────────────────────────────────────────────────────

    private var filters: some View {
        HStack(spacing: 8) {
            Menu {
                Button("All projects") { history.project = nil }
                Divider()
                ForEach(history.projects) { project in
                    Button("\(project.name)  (\(project.count))") { history.project = project.path }
                }
            } label: {
                Label(projectTitle, systemImage: "folder")
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .help(history.project ?? "Only commands from one project")

            Menu {
                Button("All agents") { history.tool = nil }
                Divider()
                ForEach(history.tools) { tool in
                    Button(tool.displayName) { history.tool = tool }
                }
            } label: {
                Label(history.tool?.displayName ?? "All agents", systemImage: "person.2")
            }
            .menuStyle(.borderlessButton)
            .fixedSize()

            Toggle(isOn: $history.failedOnly) {
                Label("Failed", systemImage: "xmark.octagon")
            }
            .toggleStyle(.button)
            .controlSize(.small)
            .help("Only commands that exited with an error or were stopped")

            if history.isFiltered {
                Button("Clear") { history.clearFilters() }
                    .buttonStyle(.plain)
                    .font(.system(size: 11))
                    .foregroundStyle(Color.accentColor)
            }
            Spacer(minLength: 12)
            // In the room the filters leave, so it always shows what they
            // chose — and stays out of the way of the list under it.
            CommandTimelineCard()
                .frame(minWidth: 180, maxWidth: 520)
                .frame(height: 68)
                .layoutPriority(-1)
        }
        .font(.system(size: 11.5))
        .padding(.horizontal, 18)
        .padding(.vertical, 8)
    }

    private var projectTitle: String {
        guard let path = history.project else { return "All projects" }
        return (path as NSString).lastPathComponent
    }

    // ─ Content ──────────────────────────────────────────────────────────────

    @ViewBuilder
    private var content: some View {
        if history.storeFailed {
            message(
                symbol: "exclamationmark.triangle",
                title: "The history could not be opened",
                detail: CommandStore.defaultURL.path
            )
        } else if history.results.isEmpty && history.importing != nil {
            VStack(spacing: 10) {
                Spacer()
                ProgressView()
                Text("Reading the transcripts still on disk…")
                    .font(.system(size: 11.5))
                    .foregroundStyle(Theme.faint)
                Spacer()
            }
            .frame(maxWidth: .infinity)
        } else if history.results.isEmpty && history.isFiltered {
            NoMatches(query: history.query.isEmpty ? "these filters" : history.query) {
                history.clearFilters()
            }
        } else if history.results.isEmpty {
            message(
                symbol: "terminal",
                title: "No commands yet",
                detail: "Commands appear here within half a minute of an agent running them."
            )
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 4, pinnedViews: [.sectionHeaders]) {
                    ForEach(CommandDay.sections(of: history.results)) { day in
                        Section {
                            ForEach(day.records) { record in
                                CommandHistoryRow(
                                    record: record,
                                    expanded: expanded == record.call
                                ) {
                                    withAnimation(.easeOut(duration: 0.15)) {
                                        expanded = expanded == record.call ? nil : record.call
                                    }
                                }
                            }
                        } header: {
                            Text(day.title)
                                .font(.system(size: 10.5, weight: .semibold))
                                .tracking(0.6)
                                .foregroundStyle(Theme.faint)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, 4)
                                .padding(.top, 10)
                                .padding(.bottom, 4)
                                .background(Theme.windowBackground)
                        }
                    }
                    if history.results.count >= CommandHistoryModel.pageSize {
                        Text("The newest \(CommandHistoryModel.pageSize) are shown. Search, or pick a "
                            + "project, to go further back.")
                            .font(.system(size: 10.5))
                            .foregroundStyle(Theme.faint)
                            .frame(maxWidth: .infinity)
                            .padding(.top, 10)
                    }
                }
                .padding(.horizontal, 14)
                .padding(.bottom, 14)
            }
        }
    }

    private func message(symbol: String, title: String, detail: String) -> some View {
        VStack(spacing: 8) {
            Spacer()
            Image(systemName: symbol)
                .font(.system(size: 28, weight: .light))
                .foregroundStyle(Theme.faint)
            Text(title).font(.system(size: 14, weight: .medium))
            Text(detail)
                .font(.system(size: 11.5))
                .foregroundStyle(Theme.faint)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 420)
            Spacer()
        }
        .frame(maxWidth: .infinity)
    }
}

// ─ Days ─────────────────────────────────────────────────────────────────────

/// The list's sections: one per day, newest first, as the records come.
struct CommandDay: Identifiable, Equatable {
    var start: Date
    var title: String
    var records: [CommandRecord]

    var id: Date { start }

    static func sections(
        of records: [CommandRecord],
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> [CommandDay] {
        var days: [CommandDay] = []
        for record in records {
            let start = calendar.startOfDay(for: record.started)
            if days.last?.start == start {
                days[days.count - 1].records.append(record)
            } else {
                days.append(CommandDay(start: start, title: title(for: start, now: now, calendar: calendar), records: [record]))
            }
        }
        return days
    }

    static func title(for day: Date, now: Date, calendar: Calendar) -> String {
        if calendar.isDate(day, inSameDayAs: now) { return "TODAY" }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now),
           calendar.isDate(day, inSameDayAs: yesterday) {
            return "YESTERDAY"
        }
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = calendar.isDate(day, equalTo: now, toGranularity: .year)
            ? "EEEE d MMMM" : "EEEE d MMMM yyyy"
        return formatter.string(from: day).uppercased()
    }
}

// ─ Row ──────────────────────────────────────────────────────────────────────

struct CommandHistoryRow: View {
    let record: CommandRecord
    let expanded: Bool
    let toggle: () -> Void
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(record.started.formatted(date: .omitted, time: .shortened))
                    .font(.system(size: 10.5))
                    .monospacedDigit()
                    .foregroundStyle(Theme.faint)
                    .frame(width: 44, alignment: .leading)
                ToolGlyph(tool: record.tool, size: 13)
                    .alignmentGuide(.firstTextBaseline) { $0[.bottom] - 2 }
                VStack(alignment: .leading, spacing: 3) {
                    Text(expanded ? record.command : CommandsCLI.oneLine(record.command, limit: 220))
                        .font(.system(size: 11.5, design: .monospaced))
                        .lineLimit(expanded ? nil : 2)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                    if let summary = record.summary {
                        Text(summary)
                            .font(.system(size: 10.5))
                            .foregroundStyle(Theme.subtle)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 8)
                VStack(alignment: .trailing, spacing: 3) {
                    Text(record.projectName)
                        .font(.system(size: 10.5, weight: .medium))
                        .lineLimit(1)
                        .help(record.project ?? "")
                    HStack(spacing: 5) {
                        if record.subagent {
                            Text("subagent").font(.system(size: 9.5)).foregroundStyle(Theme.faint)
                        }
                        if let duration = record.duration, duration >= 1 {
                            Text(duration.durationString)
                                .font(.system(size: 10))
                                .monospacedDigit()
                                .foregroundStyle(Theme.faint)
                        }
                        if let label = record.outcomeLabel {
                            OutcomeBadge(label: label, color: color(for: record.outcome))
                        }
                    }
                }
            }
            if expanded { details }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: Theme.rowCorner, style: .continuous)
                .fill(Theme.rowBackground.opacity(expanded ? 1 : 0.7))
        )
        .overlay(
            RoundedRectangle(cornerRadius: Theme.rowCorner, style: .continuous)
                .strokeBorder(Theme.hairline.opacity(expanded ? 0.8 : 0.35), lineWidth: 1)
        )
        .contentShape(Rectangle())
        .onTapGesture(perform: toggle)
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 6) {
            Divider().opacity(0.5)
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 4) {
                if let cwd = record.cwd { fact("Ran in", cwd) }
                if let project = record.project, project != record.cwd { fact("Project", project) }
                if let branch = record.branch { fact("Branch", branch) }
                fact("Agent", record.tool.displayName + (record.subagent ? " (subagent)" : ""))
                fact("Started", record.started.formatted(date: .abbreviated, time: .standard))
                if let ended = record.ended, record.outcome != .background {
                    fact("Ended", ended.formatted(date: .abbreviated, time: .standard))
                }
                if let session = record.session { fact("Session", session) }
            }
            HStack(spacing: 8) {
                Button(copied ? "Copied" : "Copy Command") { copy(record.command) }
                if let cwd = record.cwd {
                    Button("Copy with cd") { copy("cd \(quoted(cwd)) && \(record.command)") }
                        .help("The command, run from the folder it ran in")
                    Button("Show in Finder") {
                        NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: cwd)
                    }
                    .disabled(!FileManager.default.fileExists(atPath: cwd))
                }
            }
            .controlSize(.small)
            .padding(.top, 2)
        }
        .padding(.leading, 54 + 13)
    }

    private func fact(_ label: String, _ value: String) -> some View {
        GridRow {
            Text(label)
                .font(.system(size: 10.5))
                .foregroundStyle(Theme.faint)
            Text(value)
                .font(.system(size: 10.5, design: .monospaced))
                .textSelection(.enabled)
                .lineLimit(2)
        }
    }

    private func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        copied = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { copied = false }
    }

    private func quoted(_ path: String) -> String {
        path.contains(where: { " '\"$`\\".contains($0) })
            ? "'" + path.replacingOccurrences(of: "'", with: "'\\''") + "'"
            : path
    }

    private func color(for outcome: CommandRecord.Outcome) -> Color {
        switch outcome {
        case .failed: return Theme.Severity.abandoned.color
        case .interrupted: return Theme.Severity.stale.color
        case .background: return Theme.waiting
        default: return Theme.faint
        }
    }
}

private struct OutcomeBadge: View {
    let label: String
    let color: Color

    var body: some View {
        Text(label)
            .font(.system(size: 9.5, weight: .semibold))
            .foregroundStyle(color)
            .padding(.horizontal, 5)
            .padding(.vertical, 1.5)
            .background(Capsule().fill(color.opacity(0.13)))
    }
}

// ─ Off ──────────────────────────────────────────────────────────────────────

/// What the tab says before the history is on: what it keeps, what it does
/// not, and the one button.
private struct CommandHistoryOffer: View {
    let turnOn: () -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Image(systemName: "terminal")
                    .font(.system(size: 30, weight: .light))
                    .foregroundStyle(Theme.accent(for: .claudeCode))
                Text("Keep a history of the commands your agents run")
                    .font(.system(size: 17, weight: .semibold, design: .rounded))
                Text("Agents write every command they run into their transcripts, where nothing "
                    + "lets you search them, and Claude Code deletes its transcripts after 30 days. "
                    + "Corral can keep the commands, in a file on this Mac, and find any of them "
                    + "here or with corral --commands.")
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.subtle)
                    .fixedSize(horizontal: false, vertical: true)
                VStack(alignment: .leading, spacing: 7) {
                    point("checkmark", "The command, where and when it ran, the agent's note on it, "
                        + "and whether it worked.")
                    point("xmark", "Never your prompts, the agent's replies or the command's output.")
                    point("eye.slash", "Tokens and passwords that announce themselves — API_KEY=…, "
                        + "Authorization: Bearer …, known key prefixes — are masked before anything "
                        + "is kept.")
                    point("clock.arrow.circlepath", "Starts with the Claude Code and Codex transcripts "
                        + "still on disk, then adds new commands every 30 seconds while Corral runs.")
                    point("trash", "Kept for a year unless you change it in Settings ▸ History (⌘,), where "
                        + "you can also delete all of it.")
                }
                Button(action: turnOn) {
                    Text("Keep Command History").padding(.horizontal, 6)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .tint(Theme.accent(for: .claudeCode))
                .padding(.top, 4)
            }
            .frame(maxWidth: 520, alignment: .leading)
            .padding(.vertical, 40)
            .padding(.horizontal, 24)
            .frame(maxWidth: .infinity)
        }
    }

    private func point(_ symbol: String, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 9) {
            Image(systemName: symbol)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Theme.faint)
                .frame(width: 16)
            Text(text)
                .font(.system(size: 11.5))
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
