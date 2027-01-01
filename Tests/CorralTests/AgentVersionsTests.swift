import XCTest
@testable import Corral

final class AgentVersionsTests: XCTestCase {

    // ─ The rule ─────────────────────────────────────────────────────────────

    func testTheLatestReleaseIsGreen() {
        XCTAssertEqual(
            AgentVersions.freshness(running: "2.1.358", installed: ["2.1.354", "2.1.358"], released: "2.1.358"),
            .latest)
    }

    func testNewerThanTheReleaseIsStillLatest() {
        // A `next` build, or a registry a few minutes behind the installer.
        XCTAssertEqual(
            AgentVersions.freshness(running: "2.1.359", installed: ["2.1.359"], released: "2.1.358"),
            .latest)
    }

    func testNewestOnThisMacButBehindTheReleaseIsAmber() {
        XCTAssertEqual(
            AgentVersions.freshness(running: "2.1.354", installed: ["2.1.352", "2.1.354"], released: "2.1.358"),
            .newestInstalled)
    }

    func testANewerCopyOnThisMacKeepsTheOldColour() {
        XCTAssertEqual(
            AgentVersions.freshness(running: "2.1.352", installed: ["2.1.352", "2.1.358"], released: "2.1.360"),
            .older)
    }

    func testARunningCopyAlreadyPrunedCountsAsTheNewestWhenNothingNewerIsLeft() {
        XCTAssertEqual(
            AgentVersions.freshness(running: "2.1.354", installed: ["2.1.340"], released: "2.1.358"),
            .newestInstalled)
    }

    func testWithoutAReleaseNothingIsClaimed() {
        XCTAssertNil(AgentVersions.freshness(running: "2.1.358", installed: ["2.1.358"], released: nil))
        XCTAssertNil(AgentVersions.freshness(running: "dev", installed: [], released: "2.1.358"))
    }

    func testCursorBuildsFollowTheSameRule() {
        let installed = ["2026.08.25-3e8eec8", "2026.08.31-4057e58"]
        XCTAssertEqual(
            AgentVersions.freshness(running: "2026.08.31-4057e58", installed: installed, released: "2026.12.23-045d656"),
            .newestInstalled)
        XCTAssertEqual(
            AgentVersions.freshness(running: "2026.08.25-3e8eec8", installed: installed, released: "2026.12.23-045d656"),
            .older)
        XCTAssertEqual(
            AgentVersions.freshness(running: "2026.12.23-045d656", installed: installed, released: "2026.12.23-045d656"),
            .latest)
    }

    // ─ Ordering ─────────────────────────────────────────────────────────────

    func testVersionsCompareAsNumbers() {
        XCTAssertEqual(AgentVersions.compare("2.1.10", "2.1.9"), .orderedDescending)
        XCTAssertEqual(AgentVersions.compare("2.1.9", "2.1.10"), .orderedAscending)
        XCTAssertEqual(AgentVersions.compare("2.1", "2.1.0"), .orderedSame)
        XCTAssertEqual(AgentVersions.compare("v2.1.358", "2.1.358"), .orderedSame)
    }

    func testCursorBuildsOrderByDayNotByMonth() {
        // A plain split on dots reads "31-4057e58" as no number at all, which
        // would make every build of a month the same.
        XCTAssertEqual(AgentVersions.compare("2026.08.31-4057e58", "2026.08.25-3e8eec8"), .orderedDescending)
        XCTAssertEqual(AgentVersions.compare("2026.08.31-4057e58", "2026.08.31-4057e58"), .orderedSame)
    }

    func testWhatCannotBeOrderedIsNil() {
        XCTAssertNil(AgentVersions.compare("2026.08.31-aaaaaaa", "2026.08.31-bbbbbbb"))
        XCTAssertNil(AgentVersions.compare("latest", "2.1.358"))
        XCTAssertNil(AgentVersions.compare("2.1.x", "2.1.358"))
        XCTAssertFalse(AgentVersions.isVersion(".lock"))
        XCTAssertFalse(AgentVersions.isVersion(""))
    }

    // ─ Publishers' answers ──────────────────────────────────────────────────

    func testReadsClaudeCodesDistTagsForTheChosenChannel() {
        let data = Data(#"{"stable":"2.1.352","latest":"2.1.358","next":"2.1.358"}"#.utf8)
        XCTAssertEqual(AgentVersions.claudeRelease(fromDistTags: data, channel: "latest"), "2.1.358")
        XCTAssertEqual(AgentVersions.claudeRelease(fromDistTags: data, channel: "stable"), "2.1.352")
        XCTAssertEqual(AgentVersions.claudeRelease(fromDistTags: data, channel: "nightly"), "2.1.358")
    }

    func testRefusesDistTagsThatAreNotVersions() {
        XCTAssertNil(AgentVersions.claudeRelease(fromDistTags: Data(#"{"latest":"soon"}"#.utf8), channel: "latest"))
        XCTAssertNil(AgentVersions.claudeRelease(fromDistTags: Data("not json".utf8), channel: "latest"))
        XCTAssertNil(AgentVersions.claudeRelease(fromDistTags: Data(#"{"other":"1.0.0"}"#.utf8), channel: "latest"))
    }

    func testTheChannelComesFromClaudeCodesSettings() {
        XCTAssertEqual(AgentVersions.claudeChannel(settings: Data(#"{"autoUpdatesChannel":"stable"}"#.utf8)), "stable")
        XCTAssertEqual(AgentVersions.claudeChannel(settings: Data(#"{"autoUpdatesChannel":"latest"}"#.utf8)), "latest")
        XCTAssertEqual(AgentVersions.claudeChannel(settings: Data(#"{"model":"opus"}"#.utf8)), "latest")
        XCTAssertEqual(AgentVersions.claudeChannel(settings: nil), "latest")
        // Only a channel npm publishes is passed on.
        XCTAssertEqual(AgentVersions.claudeChannel(settings: Data(#"{"autoUpdatesChannel":"../x"}"#.utf8)), "latest")
    }

    func testReadsTheBuildCursorsInstallScriptDownloads() {
        let script = """
            #!/usr/bin/env bash
            DOWNLOAD_URL="https://downloads.cursor.com/lab/2026.12.23-045d656/${OS}/${ARCH}/agent-cli-package.tar.gz"
            echo "Installing"
            """
        XCTAssertEqual(AgentVersions.cursorRelease(fromInstallScript: script), "2026.12.23-045d656")
    }

    func testAnInstallScriptNamingNoBuildGivesNothing() {
        XCTAssertNil(AgentVersions.cursorRelease(fromInstallScript: "<html>Not found</html>"))
        XCTAssertNil(AgentVersions.cursorRelease(
            fromInstallScript: "https://downloads.cursor.com/lab/latest/darwin/arm64/x.tar.gz"))
    }

    func testTwoBuildsInOneScriptGiveTheNewer() {
        let script = """
            OLD=https://downloads.cursor.com/lab/2026.12.01-1111111/x
            NEW=https://downloads.cursor.com/lab/2026.12.23-045d656/x
            """
        XCTAssertEqual(AgentVersions.cursorRelease(fromInstallScript: script), "2026.12.23-045d656")
    }

    func testReadsWhatCodexsOwnUpdateCheckFound() throws {
        // chrono writes nine digits of fractional seconds.
        let data = Data(#"""
            {"latest_version":"0.180.0","last_checked_at":"2026-12-24T10:15:30.123456789Z","dismissed_version":null}
            """#.utf8)
        let release = try XCTUnwrap(AgentVersions.codexRelease(fromVersionFile: data))
        XCTAssertEqual(release.version, "0.180.0")
        XCTAssertEqual(release.at, ISO8601DateFormatter().date(from: "2026-12-24T10:15:30Z"))
    }

    func testACodexVersionFileWithoutADateOrVersionIsNotTrusted() {
        XCTAssertNil(AgentVersions.codexRelease(fromVersionFile: Data(#"{"latest_version":"0.180.0"}"#.utf8)))
        XCTAssertNil(AgentVersions.codexRelease(fromVersionFile: Data(
            #"{"latest_version":"soon","last_checked_at":"2026-12-24T10:15:30Z"}"#.utf8)))
        XCTAssertNil(AgentVersions.codexRelease(fromVersionFile: Data("".utf8)))
    }

    func testReadsKirosManifestWhenItHasAMacBuildOnStable() {
        let manifest = Data(#"""
            {"version":"3.14.0","packages":[
              {"os":"linux","channel":"stable","variant":"headless"},
              {"os":"macos","channel":"stable","variant":"standalone","download":"3.14.0/kirocli-universal-darwin.tar.gz"}
            ]}
            """#.utf8)
        XCTAssertEqual(AgentVersions.kiroRelease(fromManifest: manifest), "3.14.0")
    }

    func testAKiroManifestWithoutAMacBuildOnStableGivesNothing() {
        let linuxOnly = Data(#"{"version":"3.14.0","packages":[{"os":"linux","channel":"stable"}]}"#.utf8)
        let beta = Data(#"{"version":"3.15.0","packages":[{"os":"macos","channel":"beta"}]}"#.utf8)
        XCTAssertNil(AgentVersions.kiroRelease(fromManifest: linuxOnly))
        XCTAssertNil(AgentVersions.kiroRelease(fromManifest: beta))
        XCTAssertNil(AgentVersions.kiroRelease(fromManifest: Data(#"{"version":"3.14.0"}"#.utf8)))
    }

    func testKiroBehindAMajorReleaseIsAmber() {
        XCTAssertEqual(
            AgentVersions.freshness(running: "2.21.2", installed: ["2.21.2"], released: "3.14.0"),
            .newestInstalled)
    }

    // ─ Pre-releases ─────────────────────────────────────────────────────────

    func testAPreReleaseComesBeforeItsRelease() {
        XCTAssertEqual(AgentVersions.compare("0.181.0-alpha.22", "0.181.0"), .orderedAscending)
        XCTAssertEqual(AgentVersions.compare("0.181.0", "0.181.0-alpha.22"), .orderedDescending)
        XCTAssertEqual(AgentVersions.compare("0.181.0-alpha.22", "0.180.0"), .orderedDescending)
        XCTAssertEqual(
            AgentVersions.freshness(running: "0.181.0-alpha.22", installed: [], released: "0.180.0"),
            .latest)
        XCTAssertEqual(
            AgentVersions.freshness(running: "0.181.0-alpha.22", installed: [], released: "0.181.0"),
            .newestInstalled)
    }

    // ─ What is on this Mac ──────────────────────────────────────────────────

    private func temporaryHome() throws -> URL {
        let home = FileManager.default.temporaryDirectory
            .appendingPathComponent("corral-agentversions-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: home) }
        return home
    }

    private func makeDirectories(_ paths: [String], under root: URL) throws {
        for path in paths {
            try FileManager.default.createDirectory(
                at: root.appendingPathComponent(path), withIntermediateDirectories: true)
        }
    }

    private func writePackage(_ version: String, at directory: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data(#"{"name":"@openai/codex","version":"\#(version)"}"#.utf8)
            .write(to: directory.appendingPathComponent("package.json"))
    }

    func testInstalledVersionsSkipWhatIsNotAVersion() throws {
        let home = try temporaryHome()
        let dir = home.appendingPathComponent(".local/share/claude/versions")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for name in ["2.1.354", "2.1.358", ".lock", "staging"] {
            FileManager.default.createFile(atPath: dir.appendingPathComponent(name).path, contents: Data())
        }
        let source = try XCTUnwrap(AgentVersions.source(for: .claudeCode))
        XCTAssertEqual(Set(source.installed(home)), ["2.1.354", "2.1.358"])
        XCTAssertTrue(source.isInstalled(home: home))
    }

    func testEveryCodexInstallCounts() throws {
        let home = try temporaryHome()
        let prefix = home.appendingPathComponent("homebrew")
        try makeDirectories([
            ".codex/packages/standalone/releases/0.179.0-aarch64-apple-darwin",
            ".codex/packages/standalone/releases/.staging",
            "homebrew/Caskroom/codex/0.178.0",
            "homebrew/Cellar/codex/0.177.0_1",
        ], under: home)
        try writePackage("0.180.0", at: prefix.appendingPathComponent("lib/node_modules/@openai/codex"))
        try writePackage("0.176.1", at: home.appendingPathComponent(
            ".nvm/versions/node/v22.11.0/lib/node_modules/@openai/codex"))

        let found = AgentVersions.codexInstalled(home: home, prefixes: [prefix.path])
        XCTAssertEqual(Set(found), ["0.179.0", "0.178.0", "0.177.0", "0.180.0", "0.176.1"])
    }

    func testNoCodexMeansNothingInstalled() throws {
        let home = try temporaryHome()
        XCTAssertEqual(AgentVersions.codexInstalled(home: home, prefixes: [home.path]), [])
    }

    func testTheNpmPlatformPackagesSuffixIsNotTheVersion() throws {
        let home = try temporaryHome()
        let package = home.appendingPathComponent("@openai/codex-darwin-arm64")
        try writePackage("0.180.0-darwin-arm64", at: package)
        XCTAssertEqual(AgentVersions.npmPackageVersion(atDirectory: package.path), "0.180.0")
    }

    func testFolderNamesLoseTheirTargetAndRevision() {
        XCTAssertEqual(AgentVersions.strippingTargetTriple("0.180.0-aarch64-apple-darwin"), "0.180.0")
        XCTAssertEqual(AgentVersions.strippingTargetTriple("0.181.0-alpha.22-x86_64-apple-darwin"), "0.181.0-alpha.22")
        XCTAssertEqual(AgentVersions.strippingTargetTriple("0.111.0-x86_64-unknown-linux-musl"), "0.111.0")
        XCTAssertEqual(AgentVersions.strippingHomebrewRevision("0.177.0_1"), "0.177.0")
        XCTAssertEqual(AgentVersions.strippingHomebrewRevision("0.177.0"), "0.177.0")
    }

    func testKiroIsWhateverItsBundleSaysNow() throws {
        let home = try temporaryHome()
        let app = home.appendingPathComponent("Applications/Kiro CLI.app")
        try makeDirectories(["Applications/Kiro CLI.app/Contents"], under: home)
        let plist = try PropertyListSerialization.data(
            fromPropertyList: ["CFBundleShortVersionString": "2.21.2"], format: .xml, options: 0)
        try plist.write(to: app.appendingPathComponent("Contents/Info.plist"))

        XCTAssertEqual(AgentVersions.kiroInstalled(apps: [app.path, home.appendingPathComponent("none.app").path]),
                       ["2.21.2"])
    }

    func testWhichAgentsAreMeasuredAndHow() throws {
        func isRemote(_ tool: Tool) throws -> Bool { try XCTUnwrap(AgentVersions.source(for: tool)).isRemote }
        XCTAssertTrue(try isRemote(.claudeCode))
        XCTAssertTrue(try isRemote(.cursorAgent))
        XCTAssertTrue(try isRemote(.kiroCLI))
        // Codex leaves its own answer on disk: nothing to ask, nothing sent.
        XCTAssertFalse(try isRemote(.codex))
        XCTAssertEqual(AgentVersions.source(for: .kiroCLI)?.host, "desktop-release.q.us-east-1.amazonaws.com")
        XCTAssertNil(AgentVersions.source(for: .cursor))
        XCTAssertNil(AgentVersions.source(for: .claudeDesktop))
    }
}
