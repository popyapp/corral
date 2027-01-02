import XCTest
@testable import Corral

/// The chart above the command list: five-minute columns for how many ran,
/// and under the line how long the longest of each took.
final class CommandTimelineTests: XCTestCase {

    private var folder: URL!
    /// On a five-minute boundary: 1_800_000_000 / 300 is whole.
    private let base: TimeInterval = 1_800_000_000

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("corral-timeline-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    private func store() throws -> CommandStore {
        try XCTUnwrap(CommandStore(url: folder.appendingPathComponent("commands.sqlite")))
    }

    private func command(
        _ call: String,
        at offset: TimeInterval,
        ran seconds: TimeInterval? = nil,
        outcome: CommandRecord.Outcome = .succeeded,
        project: String = "/work/app",
        text: String = "make test"
    ) -> (CommandRecord, CommandResult?) {
        let started = Date(timeIntervalSince1970: base + offset)
        let record = CommandRecord(
            call: call, tool: .claudeCode, session: "s", project: project, cwd: project, branch: nil,
            started: started, command: text, summary: nil
        )
        let result = seconds.map {
            CommandResult(call: call, ended: started.addingTimeInterval($0), outcome: outcome, exitCode: nil)
        }
        return (record, result)
    }

    private func write(_ store: CommandStore, _ items: [(CommandRecord, CommandResult?)]) {
        store.write(CommandBatch(records: items.map(\.0), results: items.compactMap(\.1)))
    }

    func testColumnsCountFiveMinutesEachWithTheFailedShareAndTheFiltersApplied() throws {
        let store = try store()
        write(store, [
            command("a", at: 10, ran: 2),
            command("b", at: 200, ran: 2, outcome: .failed),
            command("c", at: 299, ran: 2, outcome: .interrupted),
            command("d", at: 300, ran: 2),                           // the next column
            command("e", at: 3 * 300 + 5, ran: 2),
            command("f", at: -1, ran: 2),                            // before the window
            command("g", at: 4 * 300, ran: 2),                       // after it
            command("h", at: 20, ran: 2, project: "/work/other"),
        ])

        let start = Date(timeIntervalSince1970: base)
        let all = store.timeline(CommandQuery(), from: start, slices: 4)
        XCTAssertEqual(all.counts, [4, 1, 0, 1])
        XCTAssertEqual(all.failed, [2, 0, 0, 0])
        XCTAssertEqual(all.end, Date(timeIntervalSince1970: base + 1_200))

        let one = store.timeline(CommandQuery(project: "/work/app"), from: start, slices: 4)
        XCTAssertEqual(one.counts, [3, 1, 0, 1])

        let failed = store.timeline(CommandQuery(failedOnly: true), from: start, slices: 4)
        XCTAssertEqual(failed.counts, [2, 0, 0, 0])

        let searched = store.timeline(CommandQuery(text: "nothing like this"), from: start, slices: 4)
        XCTAssertEqual(searched.total, 0)
    }

    func testEachColumnKeepsItsLongestFinishedRun() throws {
        let store = try store()
        write(store, [
            command("quick", at: 0, ran: 9),                              // under `shortest`
            command("minute", at: 60, ran: 60),
            command("long", at: 120, ran: 1_500, outcome: .failed),
            command("background", at: 180, ran: 3_000, outcome: .background),
            command("waiting", at: 240),                                  // no result yet
            command("twelve", at: 300, ran: 12),                          // the next column
            command("instant", at: 600, ran: 0.4),                        // the one after
            command("earlier", at: -600, ran: 900),                       // before the window
            command("elsewhere", at: 900, ran: 120, project: "/work/other"),
        ])

        let start = Date(timeIntervalSince1970: base)
        let timeline = store.timeline(CommandQuery(), from: start, slices: 4)
        XCTAssertEqual(timeline.longest.map { $0?.call }, ["long", "twelve", nil, "elsewhere"])
        XCTAssertEqual(timeline.longest[0]?.duration, 1_500)
        XCTAssertEqual(timeline.longest[0]?.outcome, .failed)
        XCTAssertEqual(timeline.longest[0]?.command, "make test")
        XCTAssertEqual(timeline.longestRun?.call, "long")
        // Counted where it started, whether or not it is the one drawn.
        XCTAssertEqual(timeline.counts[0], 5)

        let filtered = store.timeline(CommandQuery(project: "/work/app"), from: start, slices: 4)
        XCTAssertEqual(filtered.longest.map { $0?.call }, ["long", "twelve", nil, nil])
        XCTAssertNil(CommandTimeline(start: start, slices: 4).longestRun)
    }

    func testTheWindowEndsWithTheFiveMinutesNowIsIn() {
        let now = Date(timeIntervalSince1970: base + 7 * 60 + 13)      // 7m13s past a boundary
        let start = CommandTimeline.window(.threeHours, now: now)
        var timeline = CommandTimeline(start: start, slices: CommandTimeline.Range.threeHours.slices)
        XCTAssertEqual(timeline.counts.count, 36)
        XCTAssertEqual(timeline.start(of: 35), Date(timeIntervalSince1970: base + 300))
        XCTAssertGreaterThan(timeline.end, now)
        XCTAssertLessThanOrEqual(timeline.end.timeIntervalSince(now), 300)
        timeline.counts[35] = 1
        XCTAssertEqual(timeline.total, 1)
    }

    func testRangesStepThroughAndWrapAround() {
        XCTAssertEqual(CommandTimeline.Range.allCases.map(\.label), ["3h", "6h", "12h", "24h"])
        XCTAssertEqual(CommandTimeline.Range.day.slices, 288)
        XCTAssertEqual(CommandTimeline.Range.sixHours.next, .twelveHours)
        XCTAssertEqual(CommandTimeline.Range.day.next, .threeHours)
    }

    func testTheWaitIsOnALogScaleFromTenSecondsToAnHour() {
        XCTAssertEqual(CommandTimeline.depth(0), 0)
        XCTAssertEqual(CommandTimeline.depth(CommandTimeline.shortest), 0)
        XCTAssertEqual(CommandTimeline.depth(60), 0.30, accuracy: 0.01)
        XCTAssertEqual(CommandTimeline.depth(600), 0.70, accuracy: 0.01)
        XCTAssertEqual(CommandTimeline.depth(3_600), 1)
        XCTAssertEqual(CommandTimeline.depth(7 * 3_600), 1)
        let steps: [TimeInterval] = [11, 30, 60, 180, 600, 1_800, 3_599]
        XCTAssertEqual(steps.map(CommandTimeline.depth), steps.map(CommandTimeline.depth).sorted())
        XCTAssertEqual(CommandTimeline.marks.map(\.label), ["1m", "10m"])
    }

    func testThePointerReadsAColumnAndTheCardTheWindow() {
        var timeline = CommandTimeline(start: Date(timeIntervalSince1970: base), slices: 2)
        timeline.counts = [23, 1]
        timeline.failed = [2, 0]
        timeline.longest[0] = CommandTimeline.Run(
            call: "x", started: Date(timeIntervalSince1970: base),
            ended: Date(timeIntervalSince1970: base + 7_560), outcome: .interrupted,
            command: "flutter run -d booted\nsecond line"
        )

        let busy = CommandTimelineChart.describe(slot: 0, in: timeline)
        XCTAssertTrue(busy.count.hasSuffix("· 23 commands · 2 failed"))
        XCTAssertEqual(busy.wait, "longest 2.1h · stopped · flutter run -d booted …")

        let quiet = CommandTimelineChart.describe(slot: 1, in: timeline)
        XCTAssertTrue(quiet.count.hasSuffix("· 1 command"))
        XCTAssertNil(quiet.wait)

        XCTAssertEqual(
            CommandTimelineChart.summary(timeline),
            .init(count: "24 commands · peak 23/5m", wait: "longest 2.1h · stopped")
        )
        XCTAssertNil(CommandTimelineChart.summary(CommandTimeline(start: timeline.start, slices: 2)))
    }
}
