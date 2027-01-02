import SwiftUI

/// The commands in the list, over time: how many each five minutes, and how
/// long the longest of them ran.
///
/// Two readings on one clock, either side of one line. Above it, columns
/// answer "when were the agents busy"; below it, "what held them up" — a test
/// run that took eleven minutes is one command in one column, and only its
/// depth says it kept the agent waiting.
struct CommandTimeline: Equatable {

    static let slice: TimeInterval = 300
    /// Quicker than this and a command is counted, and draws nothing under
    /// the line: most commands take under a second, and a mark for each would
    /// bury the few that kept an agent waiting.
    static let shortest: TimeInterval = 10
    /// The foot of the scale: an hour or more reaches all the way down.
    static let longestDrawn: TimeInterval = 3_600
    /// Where the scale's guides sit, with the words beside them.
    static let marks: [(duration: TimeInterval, label: String)] = [(60, "1m"), (600, "10m")]

    enum Range: String, CaseIterable {
        case threeHours, sixHours, twelveHours, day

        var hours: Int {
            switch self {
            case .threeHours: return 3
            case .sixHours: return 6
            case .twelveHours: return 12
            case .day: return 24
            }
        }

        var label: String { "\(hours)h" }

        /// Five minutes a column whatever the range: the slice is what makes
        /// two columns comparable.
        var slices: Int { hours * 3_600 / Int(CommandTimeline.slice) }

        var next: Range {
            let all = Self.allCases
            return all[(all.firstIndex(of: self)! + 1) % all.count]
        }
    }

    /// One finished command, with how long it took.
    struct Run: Equatable {
        let call: String
        let started: Date
        let ended: Date
        let outcome: CommandRecord.Outcome
        let command: String

        var duration: TimeInterval { ended.timeIntervalSince(started) }
    }

    /// The left edge, on a five-minute boundary of the clock.
    let start: Date
    let slice: TimeInterval
    /// Commands started in each slice, oldest first.
    var counts: [Int]
    /// Of those, the ones that failed or were stopped.
    var failed: [Int]
    /// The longest of them that has finished and took `shortest` or more; nil
    /// where none did.
    var longest: [Run?]

    init(start: Date, slice: TimeInterval = Self.slice, slices: Int) {
        self.start = start
        self.slice = slice
        counts = Array(repeating: 0, count: max(0, slices))
        failed = Array(repeating: 0, count: max(0, slices))
        longest = Array(repeating: nil, count: max(0, slices))
    }

    var end: Date { start.addingTimeInterval(slice * Double(counts.count)) }
    var total: Int { counts.reduce(0, +) }
    var peak: Int { counts.max() ?? 0 }
    /// The longest run in the whole window.
    var longestRun: Run? { longest.compactMap { $0 }.max { $0.duration < $1.duration } }

    /// How far below the line a run of `duration` reaches, from 0 to 1.
    ///
    /// On a log scale: commands run from seconds to hours, and on a straight
    /// one a single dev server would flatten every test run to nothing.
    /// Here ten seconds is the line, a minute about a third of the way down,
    /// ten minutes two thirds and an hour the foot — the same on every range
    /// and filter, so a depth always means the same wait.
    static func depth(_ duration: TimeInterval) -> Double {
        guard duration > shortest else { return 0 }
        return min(1, log(duration / shortest) / log(longestDrawn / shortest))
    }

    /// Where a window of `range` starts so that its last column is the five
    /// minutes `now` falls in — on the clock's boundaries, so a column is
    /// 14:05–14:10 and not whenever the chart happened to be drawn.
    static func window(_ range: Range, now: Date = Date(), slice: TimeInterval = Self.slice) -> Date {
        let current = (now.timeIntervalSince1970 / slice).rounded(.down) * slice
        return Date(timeIntervalSince1970: current - slice * Double(range.slices - 1))
    }

    /// When a column starts.
    func start(of slot: Int) -> Date {
        start.addingTimeInterval(slice * Double(slot))
    }
}

// ─ The card ─────────────────────────────────────────────────────────────────

/// The chart above the list, in the same frame as the Agents tab's graph: a
/// label and a reading on top, the plot under it, and a click to change how
/// far back it looks.
struct CommandTimelineCard: View {
    @ObservedObject private var history = CommandHistoryModel.shared
    /// What is under the pointer, said in words.
    @State private var probe: CommandTimelineChart.Reading?

    var body: some View {
        let range = history.timelineRange
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 5) {
                Text("COMMANDS")
                    .font(.system(size: 8, weight: .semibold))
                    .tracking(0.7)
                    .foregroundStyle(Theme.subtle)
                Text(range.label)
                    .font(.system(size: 8, weight: .semibold))
                    .tracking(0.5)
                    .foregroundStyle(Theme.faint)
                Spacer(minLength: 4)
                // Docked rather than floating, like the Agents graph: a chip
                // following the pointer would cover the columns it describes.
                if let reading = probe ?? history.timeline.flatMap(CommandTimelineChart.summary) {
                    ReadingLine(reading: reading, lit: probe != nil)
                }
            }

            if let timeline = history.timeline, timeline.total > 0 {
                CommandTimelineChart(timeline: timeline) { probe = $0 }
                    .frame(maxWidth: .infinity)
            } else {
                HStack {
                    Text(history.isFiltered
                        ? "none matching in the last \(range.label)"
                        : "no commands in the last \(range.label)")
                        .font(.system(size: 9))
                        .foregroundStyle(Theme.faint)
                    Spacer()
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(Color.primary.opacity(0.04))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .strokeBorder(Theme.hairline, lineWidth: 1)
        )
        .contentShape(Rectangle())
        .pressable(cornerRadius: 7) { history.timelineRange = range.next }
        .pointerCursor()
        .help(
            "The commands in the list over the last \(range.label), five minutes "
            + "a column, with the filters above applied. Above the line, how many "
            + "started; below it, how long the longest of them ran — a minute "
            + "reaches the first guide, ten minutes the second, an hour the foot. "
            + "Point at a column to read it; click to switch between 3h, 6h, 12h "
            + "and 24h."
        )
    }
}

/// The reading over the plot. Each half is in the colour of the marks it
/// speaks for, behind a swatch of it, so the words double as the legend.
private struct ReadingLine: View {
    let reading: CommandTimelineChart.Reading
    let lit: Bool

    var body: some View {
        HStack(spacing: 8) {
            part(reading.count, Theme.trend)
                .layoutPriority(1)
            if let wait = reading.wait {
                part(wait, Theme.waiting)
            }
        }
        .font(.system(size: 9, weight: .medium, design: .monospaced))
        .lineLimit(1)
    }

    private func part(_ words: String, _ colour: Color) -> some View {
        HStack(spacing: 3) {
            RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                .fill(colour)
                .frame(width: 6, height: 6)
            Text(words)
                .foregroundStyle(lit ? colour : Theme.subtle)
                .truncationMode(.tail)
        }
    }
}

// ─ The plot ─────────────────────────────────────────────────────────────────

/// Columns above a line for the count, columns hanging under it for the wait,
/// one clock for both.
struct CommandTimelineChart: View {
    let timeline: CommandTimeline
    /// Hears what is under the pointer, and nil when it leaves.
    var onProbe: (Reading?) -> Void = { _ in }

    @State private var hoveredSlot: Int?

    /// Of the plot's height, the share the counts get above the line.
    static let countShare: CGFloat = 0.5
    /// Room at the right for the scale's words.
    static let gutter: CGFloat = 17

    /// A column, or the window, in words: how many, and how long the longest
    /// took — each said in its own colour over the plot.
    struct Reading: Equatable {
        var count: String
        var wait: String?
    }

    var body: some View {
        GeometryReader { geometry in
            Canvas(opaque: false, rendersAsynchronously: false) { context, size in
                draw(in: context, size: size)
            }
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                switch phase {
                case .active(let location):
                    probe(at: location, size: geometry.size)
                case .ended:
                    hoveredSlot = nil
                    onProbe(nil)
                }
            }
        }
    }

    // ─ Pointer ──────────────────────────────────────────────────────────────

    private func probe(at location: CGPoint, size: CGSize) {
        let width = size.width - Self.gutter
        guard width > 0, !timeline.counts.isEmpty else { return }
        let slot = min(max(Int(location.x / (width / CGFloat(timeline.counts.count))), 0),
                       timeline.counts.count - 1)
        hoveredSlot = slot
        onProbe(Self.describe(slot: slot, in: timeline))
    }

    /// "14:05 · 23 commands · 2 failed", and "longest 3m · swift test".
    static func describe(slot: Int, in timeline: CommandTimeline) -> Reading {
        let when = timeline.start(of: slot).formatted(date: .omitted, time: .shortened)
        let count = timeline.counts[slot]
        var parts = [when, count == 0 ? "none" : "\(count) command\(count == 1 ? "" : "s")"]
        if timeline.failed[slot] > 0 { parts.append("\(timeline.failed[slot]) failed") }
        return Reading(
            count: parts.joined(separator: " · "),
            wait: timeline.longest[slot].map { describe($0, naming: true) }
        )
    }

    /// The whole window: "968 commands · peak 54/5m", and "longest 10m".
    static func summary(_ timeline: CommandTimeline) -> Reading? {
        guard timeline.total > 0 else { return nil }
        return Reading(
            count: "\(timeline.total.formatted()) command\(timeline.total == 1 ? "" : "s") · peak \(timeline.peak)/5m",
            wait: timeline.longestRun.map { describe($0, naming: false) }
        )
    }

    /// "longest 2.1h · stopped · flutter run -d booted".
    static func describe(_ run: CommandTimeline.Run, naming: Bool) -> String {
        var parts = ["longest \(run.duration.durationString)"]
        if run.outcome == .failed { parts.append("failed") }
        if run.outcome == .interrupted { parts.append("stopped") }
        if naming { parts.append(CommandsCLI.oneLine(run.command, limit: 60)) }
        return parts.joined(separator: " · ")
    }

    // ─ Drawing ──────────────────────────────────────────────────────────────

    private func draw(in context: GraphicsContext, size: CGSize) {
        let slices = timeline.counts.count
        let width = size.width - Self.gutter
        guard slices > 0, width > 0 else { return }

        // The line, on a whole point so it stays crisp; counts above it,
        // runs below.
        let line = (max(2, size.height - 1) * Self.countShare).rounded()
        let above = line - 1
        let below = size.height - line - 1
        let slot = width / CGFloat(slices)
        let barWidth = max(1, slot - 1)
        let peak = Double(max(1, timeline.peak))

        // The scale's guides, dotted, with their words in the gutter: without
        // them a depth is only deeper or shallower than its neighbours.
        for mark in CommandTimeline.marks {
            let y = line + 1 + CGFloat(CommandTimeline.depth(mark.duration)) * below
            var guide = Path()
            guide.move(to: CGPoint(x: 0, y: y))
            guide.addLine(to: CGPoint(x: width, y: y))
            context.stroke(guide, with: .color(Color.primary.opacity(0.16)), style: StrokeStyle(lineWidth: 0.5, dash: [1.5, 2]))
            context.draw(
                Text(mark.label)
                    .font(.system(size: 7, weight: .medium, design: .rounded))
                    .foregroundColor(Theme.faint),
                at: CGPoint(x: width + 3, y: y),
                anchor: .leading
            )
        }

        for index in 0..<slices {
            let left = CGFloat(index) * slot
            if index == hoveredSlot {
                context.fill(
                    Path(CGRect(x: left, y: 0, width: max(barWidth, 1.5), height: size.height)),
                    with: .color(Color.primary.opacity(0.10))
                )
            }
            let emphasised = index == slices - 1 || index == hoveredSlot

            let count = timeline.counts[index]
            if count > 0 {
                // A minimum of a pixel, so one command is not nothing.
                let tall = max(1, CGFloat(Double(count) / peak) * above)
                context.fill(
                    Path(CGRect(x: left, y: line - tall, width: barWidth, height: tall)),
                    with: .color(Theme.trend.opacity(emphasised ? 1.0 : 0.55))
                )
                let failed = timeline.failed[index]
                if failed > 0 {
                    // The failed share sits at the foot of its column, so the
                    // red reads as a part of it rather than a column of its own.
                    let red = max(1, CGFloat(Double(failed) / peak) * above)
                    context.fill(
                        Path(CGRect(x: left, y: line - red, width: barWidth, height: red)),
                        with: .color(Theme.Severity.abandoned.color.opacity(emphasised ? 1.0 : 0.8))
                    )
                }
            }

            if let run = timeline.longest[index] {
                let deep = max(1, CGFloat(CommandTimeline.depth(run.duration)) * below)
                let colour = run.outcome == .failed || run.outcome == .interrupted
                    ? Theme.Severity.abandoned.color : Theme.waiting
                context.fill(
                    Path(CGRect(x: left, y: line + 1, width: barWidth, height: deep)),
                    with: .color(colour.opacity(emphasised ? 1.0 : 0.7))
                )
            }
        }

        var axis = Path()
        axis.move(to: CGPoint(x: 0, y: line + 0.5))
        axis.addLine(to: CGPoint(x: width, y: line + 0.5))
        context.stroke(axis, with: .color(Color.primary.opacity(0.22)), lineWidth: 1)

        // Hour ticks across the line, so a column can be placed without
        // pointing at it.
        let hour: TimeInterval = 3_600
        var tick = (timeline.start.timeIntervalSince1970 / hour).rounded(.up) * hour
        while tick < timeline.end.timeIntervalSince1970 {
            let fraction = (tick - timeline.start.timeIntervalSince1970)
                / timeline.end.timeIntervalSince(timeline.start)
            let tx = CGFloat(fraction) * width
            context.fill(Path(CGRect(x: tx, y: line - 1.5, width: 0.5, height: 4)), with: .color(Color.primary.opacity(0.3)))
            tick += hour
        }
    }
}
