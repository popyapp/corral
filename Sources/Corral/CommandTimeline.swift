import SwiftUI

/// The commands in the list, over time: how many each five minutes, and the
/// ones that ran long enough to see as a line from start to end.
///
/// Two readings on one clock. The columns answer "when were the agents busy",
/// the lines "what was it waiting on" — a test run that took eleven minutes is
/// one command in one column, and only its line says it held the agent for
/// two more.
struct CommandTimeline: Equatable {

    static let slice: TimeInterval = 300
    /// Shorter than this and a command is narrower than a pixel on every range
    /// the chart offers. It is counted in its column and drawn nowhere else.
    static let minimumSpan: TimeInterval = 60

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

    /// One command that ran at least `minimumSpan`.
    struct Span: Equatable, Identifiable {
        let call: String
        let started: Date
        let ended: Date
        let outcome: CommandRecord.Outcome
        let command: String

        var id: String { call }
        var duration: TimeInterval { ended.timeIntervalSince(started) }
    }

    /// The left edge, on a five-minute boundary of the clock.
    let start: Date
    let slice: TimeInterval
    /// Commands started in each slice, oldest first.
    var counts: [Int]
    /// Of those, the ones that failed or were stopped.
    var failed: [Int]
    /// Longest first.
    var spans: [Span] = []

    init(start: Date, slice: TimeInterval = Self.slice, slices: Int) {
        self.start = start
        self.slice = slice
        counts = Array(repeating: 0, count: max(0, slices))
        failed = Array(repeating: 0, count: max(0, slices))
    }

    var end: Date { start.addingTimeInterval(slice * Double(counts.count)) }
    var total: Int { counts.reduce(0, +) }
    var peak: Int { counts.max() ?? 0 }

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

    /// The spans in rows, so no two in a row overlap, earliest first. Past
    /// `rows`, a span goes in the row that frees up soonest and is drawn over
    /// what is there: rare for commands that ran a minute or more, and the
    /// columns still count it.
    func lanes(_ rows: Int) -> [[Span]] {
        guard rows > 0 else { return [] }
        var lanes: [[Span]] = []
        var ends: [Date] = []
        for span in spans.sorted(by: { ($0.started, $0.call) < ($1.started, $1.call) }) {
            if let free = ends.firstIndex(where: { $0 <= span.started }) {
                lanes[free].append(span)
                ends[free] = span.ended
            } else if lanes.count < rows {
                lanes.append([span])
                ends.append(span.ended)
            } else if let soonest = ends.indices.min(by: { ends[$0] < ends[$1] }) {
                lanes[soonest].append(span)
                ends[soonest] = max(ends[soonest], span.ended)
            }
        }
        return lanes
    }
}

// ─ The card ─────────────────────────────────────────────────────────────────

/// The chart above the list, in the same frame as the Agents tab's graph: a
/// label and a reading on top, the plot under it, and a click to change how
/// far back it looks.
struct CommandTimelineCard: View {
    @ObservedObject private var history = CommandHistoryModel.shared
    /// What is under the pointer, said in words.
    @State private var probe: String?

    var body: some View {
        let range = history.timelineRange
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 5) {
                Text("COMMANDS")
                    .font(.system(size: 8, weight: .semibold))
                    .tracking(0.7)
                    .foregroundStyle(Theme.trend)
                Text(range.label)
                    .font(.system(size: 8, weight: .semibold))
                    .tracking(0.5)
                    .foregroundStyle(Theme.faint)
                Spacer(minLength: 4)
                // Docked rather than floating, like the Agents graph: a chip
                // following the pointer would cover the columns it describes.
                Text(probe ?? summary)
                    .font(.system(size: 9, weight: .medium, design: .monospaced))
                    .foregroundStyle(probe == nil ? Theme.subtle : Theme.trend)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            if let timeline = history.timeline, timeline.total > 0 || !timeline.spans.isEmpty {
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
            + "a column, with the filters above applied. Lines along the top are "
            + "commands that ran a minute or more, from start to end. Point at "
            + "either to read it; click to switch between 3h, 6h, 12h and 24h."
        )
    }

    private var summary: String {
        guard let timeline = history.timeline, timeline.total > 0 else { return "" }
        var parts = ["\(timeline.total.formatted())"]
        parts.append("peak \(timeline.peak)/5m")
        if let longest = timeline.spans.first {
            parts.append("longest \(longest.duration.durationString)")
        }
        return parts.joined(separator: " · ")
    }
}

// ─ The plot ─────────────────────────────────────────────────────────────────

/// Columns for the count, lines above them for the long commands, one clock
/// under both.
struct CommandTimelineChart: View {
    let timeline: CommandTimeline
    /// Hears a sentence about whatever is under the pointer, and nil when it
    /// leaves.
    var onProbe: (String?) -> Void = { _ in }

    @State private var hoveredSlot: Int?
    @State private var hoveredSpan: String?

    static let rows = 3
    static let rowHeight: CGFloat = 2.5
    static let rowGap: CGFloat = 1.5

    var body: some View {
        let lanes = timeline.lanes(Self.rows)
        GeometryReader { geometry in
            Canvas(opaque: false, rendersAsynchronously: false) { context, size in
                draw(in: context, size: size, lanes: lanes)
            }
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                switch phase {
                case .active(let location):
                    probe(at: location, size: geometry.size, lanes: lanes)
                case .ended:
                    hoveredSlot = nil
                    hoveredSpan = nil
                    onProbe(nil)
                }
            }
        }
    }

    // ─ Geometry ─────────────────────────────────────────────────────────────

    /// The height the lines take at the top, gap included; none without any.
    private func stripHeight(_ lanes: [[CommandTimeline.Span]]) -> CGFloat {
        lanes.isEmpty ? 0 : CGFloat(lanes.count) * (Self.rowHeight + Self.rowGap) + 1.5
    }

    private func x(_ date: Date, width: CGFloat) -> CGFloat {
        let whole = timeline.end.timeIntervalSince(timeline.start)
        guard whole > 0 else { return 0 }
        let fraction = date.timeIntervalSince(timeline.start) / whole
        return min(max(CGFloat(fraction) * width, 0), width)
    }

    private func rowTop(_ row: Int) -> CGFloat {
        CGFloat(row) * (Self.rowHeight + Self.rowGap)
    }

    // ─ Pointer ──────────────────────────────────────────────────────────────

    private func probe(at location: CGPoint, size: CGSize, lanes: [[CommandTimeline.Span]]) {
        guard size.width > 0, !timeline.counts.isEmpty else { return }

        // In the strip, a line under the pointer wins over the column: it is
        // the smaller target, and the reason to point there.
        if location.y < stripHeight(lanes) {
            let row = min(Int(location.y / (Self.rowHeight + Self.rowGap)), lanes.count - 1)
            let tolerance: CGFloat = 3
            let hit = lanes[row].last { span in
                x(span.started, width: size.width) - tolerance <= location.x
                    && location.x <= x(span.ended, width: size.width) + tolerance
            }
            if let hit {
                hoveredSpan = hit.id
                hoveredSlot = nil
                onProbe(Self.describe(hit))
                return
            }
        }

        hoveredSpan = nil
        let slot = min(max(Int(location.x / (size.width / CGFloat(timeline.counts.count))), 0),
                       timeline.counts.count - 1)
        hoveredSlot = slot
        onProbe(Self.describe(slot: slot, in: timeline))
    }

    /// "14:05 · 23 commands · 2 failed".
    static func describe(slot: Int, in timeline: CommandTimeline) -> String {
        let when = timeline.start(of: slot).formatted(date: .omitted, time: .shortened)
        let count = timeline.counts[slot]
        var parts = [when, count == 0 ? "none" : "\(count) command\(count == 1 ? "" : "s")"]
        if timeline.failed[slot] > 0 { parts.append("\(timeline.failed[slot]) failed") }
        return parts.joined(separator: " · ")
    }

    /// "2.1h · flutter run -d booted".
    static func describe(_ span: CommandTimeline.Span) -> String {
        var parts = [span.duration.durationString]
        if span.outcome == .failed { parts.append("failed") }
        if span.outcome == .interrupted { parts.append("stopped") }
        parts.append(CommandsCLI.oneLine(span.command, limit: 60))
        return parts.joined(separator: " · ")
    }

    // ─ Drawing ──────────────────────────────────────────────────────────────

    private func draw(in context: GraphicsContext, size: CGSize, lanes: [[CommandTimeline.Span]]) {
        let ink = Color.primary.opacity(0.10)
        let top = stripHeight(lanes)
        let plotHeight = max(1, size.height - top - 1)
        let slices = timeline.counts.count
        guard slices > 0 else { return }
        let slot = size.width / CGFloat(slices)
        let barWidth = max(1, slot - 1)
        let peak = Double(max(1, timeline.peak))

        var baseline = Path()
        baseline.move(to: CGPoint(x: 0, y: size.height - 0.25))
        baseline.addLine(to: CGPoint(x: size.width, y: size.height - 0.25))
        context.stroke(baseline, with: .color(ink), lineWidth: 0.5)

        // Hour ticks on the baseline, so a column can be placed without
        // pointing at it.
        let hour: TimeInterval = 3_600
        var tick = (timeline.start.timeIntervalSince1970 / hour).rounded(.up) * hour
        while tick < timeline.end.timeIntervalSince1970 {
            let tx = x(Date(timeIntervalSince1970: tick), width: size.width)
            context.fill(Path(CGRect(x: tx, y: size.height - 3, width: 0.5, height: 3)), with: .color(ink))
            tick += hour
        }

        for index in 0..<slices {
            let left = CGFloat(index) * slot
            if index == hoveredSlot {
                context.fill(
                    Path(CGRect(x: left, y: 0, width: max(barWidth, 1.5), height: size.height)),
                    with: .color(Color.primary.opacity(0.10))
                )
            }
            let count = timeline.counts[index]
            guard count > 0 else { continue }
            // A minimum of a pixel, so one command is not nothing.
            let tall = max(1, CGFloat(Double(count) / peak) * plotHeight)
            let emphasised = index == slices - 1 || index == hoveredSlot
            context.fill(
                Path(CGRect(x: left, y: top + plotHeight - tall, width: barWidth, height: tall)),
                with: .color(Theme.trend.opacity(emphasised ? 1.0 : 0.55))
            )
            let failed = timeline.failed[index]
            if failed > 0 {
                // The failed share sits at the foot of its column, so the red
                // reads as a part of it rather than a column of its own.
                let red = max(1, CGFloat(Double(failed) / peak) * plotHeight)
                context.fill(
                    Path(CGRect(x: left, y: top + plotHeight - red, width: barWidth, height: red)),
                    with: .color(Theme.Severity.abandoned.color.opacity(emphasised ? 1.0 : 0.8))
                )
            }
        }

        for (row, spans) in lanes.enumerated() {
            for span in spans {
                let from = x(span.started, width: size.width)
                let to = x(span.ended, width: size.width)
                let hovered = span.id == hoveredSpan
                let rect = CGRect(
                    x: from, y: rowTop(row) - (hovered ? 0.5 : 0),
                    width: max(2, to - from), height: Self.rowHeight + (hovered ? 1 : 0)
                )
                context.fill(
                    Path(roundedRect: rect, cornerRadius: Self.rowHeight / 2),
                    with: .color(color(for: span.outcome).opacity(hovered || hoveredSpan == nil ? 1 : 0.45))
                )
            }
        }
    }

    private func color(for outcome: CommandRecord.Outcome) -> Color {
        switch outcome {
        case .failed: return Theme.Severity.abandoned.color
        case .interrupted: return Theme.Severity.stale.color
        default: return Theme.waiting
        }
    }
}
