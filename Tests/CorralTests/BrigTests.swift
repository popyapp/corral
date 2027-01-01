import XCTest
@testable import Corral

/// brig's processes on the Mac, read from their argument vectors. The fixtures
/// are the real command lines of a running sandbox, with the home shortened.
final class BrigHostProcessTests: XCTestCase {

    private let vmArgs = [
        "/usr/local/bin/hvi", "boot",
        "--kernel", "/Users/me/.hull/store/instances/brig-claude-code/boot-kernel",
        "--mem-mib", "4096", "--cpus", "4",
        "--initramfs", "/Users/me/.hull/store/instances/brig-claude-code/boot-initrd",
        "--cmdline",
        "panic=-1 console=ttyAMA0 ip=198.18.1.2::198.18.1.1:255.255.255.252:urunc:eth0:off:198.18.1.1 rdinit=/vz-init",
        "--fs", "tag=rootfs,path=/Users/me/.hull/store/instances/brig-claude-code/bundle/rootfs",
        "--fs", "tag=share0,path=/Users/me/.brig/homes/brig-claude-code",
        "--fs", "tag=share1,path=/Users/me/code/api,with,commas",
        "--net-gateway", "/Users/me/.brig/sandbox-brig-claude-code.sock.qemu",
        "--net-mac", "52:54:00:bb:b0:63",
        "--agent-sock", "/Users/me/.hull/store/instances/brig-claude-code/agent.sock",
        "--sandbox-id", "brig-claude-code",
    ]

    func testTheVMNamesItsSandboxAndItsMachine() throws {
        let vm = try XCTUnwrap(BrigHostProcess.identify(executableName: "hvi", arguments: vmArgs))
        XCTAssertEqual(vm.kind, .vm)
        XCTAssertEqual(vm.sandbox, "brig-claude-code")
        XCTAssertEqual(vm.memoryMiB, 4096)
        XCTAssertEqual(vm.cpus, 4)
        XCTAssertEqual(vm.ip, "198.18.1.2")
        // The root filesystem is the VM's own, not a folder of yours.
        XCTAssertEqual(vm.shares.map(\.tag), ["share0", "share1"])
        XCTAssertEqual(vm.shares.last?.path, "/Users/me/code/api,with,commas")
    }

    func testAVMWithoutAnExplicitIdIsFoundByItsInstanceDirectory() throws {
        let args = Array(vmArgs.dropLast(2))
        let vm = try XCTUnwrap(BrigHostProcess.identify(executableName: "hvi", arguments: args))
        XCTAssertEqual(vm.sandbox, "brig-claude-code")
    }

    func testTheGatewayIsFoundByItsSocket() throws {
        let args = [
            "/usr/local/bin/hull", "network-gateway",
            "--socket", "/Users/me/.brig/sandbox-brig-claude-code.sock",
            "--qemu-socket", "/Users/me/.brig/sandbox-brig-claude-code.sock.qemu",
            "--subnet", "198.18.1.0/30", "--gateway-ip", "198.18.1.1",
        ]
        let gateway = try XCTUnwrap(BrigHostProcess.identify(executableName: "hull", arguments: args))
        XCTAssertEqual(gateway.kind, .gateway)
        XCTAssertEqual(gateway.sandbox, "brig-claude-code")
    }

    /// Every flag that takes a value has to be stepped over whole, or the
    /// instance id comes out as `/root` or `HOME=/root`.
    func testAnAttachedTerminalIsFoundPastItsFlags() throws {
        let args = [
            "/usr/local/bin/hull", "exec", "-t", "--cwd", "/root",
            "--env", "HOME=/root", "--env", "IS_SANDBOX", "-e", "CLAUDE_CONFIG_DIR",
            "--env=GIT_AUTHOR_NAME", "brig-claude-code", "--", "claude", "--resume",
        ]
        let session = try XCTUnwrap(BrigHostProcess.identify(executableName: "hull", arguments: args))
        XCTAssertEqual(session.sandbox, "brig-claude-code")
        XCTAssertEqual(session.kind, .session(command: ["claude", "--resume"]))
    }

    func testGlobalFlagsBeforeTheCommandAreSkipped() throws {
        let args = ["hull", "--store-dir", "/tmp/store", "--debug", "exec", "box", "ls"]
        let session = try XCTUnwrap(BrigHostProcess.identify(executableName: "hull", arguments: args))
        XCTAssertEqual(session.sandbox, "box")
        XCTAssertEqual(session.kind, .session(command: ["ls"]))
    }

    func testOtherHullCommandsAndOtherProgramsAreNotSandboxes() {
        XCTAssertNil(BrigHostProcess.identify(executableName: "hull", arguments: ["hull", "ps"]))
        XCTAssertNil(BrigHostProcess.identify(executableName: "hull", arguments: ["hull", "exec"]))
        XCTAssertNil(BrigHostProcess.identify(executableName: "hull", arguments: ["hull"]))
        XCTAssertNil(BrigHostProcess.identify(executableName: "hvi", arguments: ["hvi", "version"]))
        XCTAssertNil(BrigHostProcess.identify(executableName: "claude", arguments: vmArgs))
        XCTAssertNil(BrigHostProcess.identify(
            executableName: "hull",
            arguments: ["hull", "network-gateway", "--socket", "/tmp/other.sock"]
        ))
    }
}

final class BrigStateTests: XCTestCase {

    func testRefsAreCheckedBeforeTheyReachACommandLine() {
        for ref in ["claude", "claude-code", "claude@refactor", "codex_2", "brig-claude-code"] {
            XCTAssertTrue(Brig.isValidRef(ref), ref)
        }
        for ref in ["", "-rm", "--all", "a b", "a'b", "a;b", "a/b", "$(x)"] {
            XCTAssertFalse(Brig.isValidRef(ref), ref)
        }
    }

    func testAgentsMapToCorralsTools() {
        XCTAssertEqual(Brig.agent(ofRef: "claude@refactor"), "claude")
        XCTAssertEqual(Brig.tool(forAgent: "claude-code"), .claudeCode)
        XCTAssertEqual(Brig.tool(forAgent: "claude"), .claudeCode)
        XCTAssertEqual(Brig.tool(forAgent: "codex"), .codex)
        XCTAssertNil(Brig.tool(forAgent: "gemini"))
        XCTAssertEqual(Brig.displayName(forAgent: "gemini"), "Gemini CLI")
        XCTAssertEqual(Brig.displayName(forAgent: "something-new"), "something-new")
    }

    func testTheSessionRegistry() {
        let json = """
        {"claude-code": {"home": "/Users/me/.brig/homes/brig-claude-code",
                         "sandbox": "brig-claude-code", "ephemeral": true, "runtime": "hull"},
         "codex@work": {"sandbox": "brig-codex-work"},
         "broken": "not an object"}
        """
        let entries = BrigRegistry.parse(Data(json.utf8))
        XCTAssertEqual(entries.map(\.ref), ["claude-code", "codex@work"])
        XCTAssertEqual(entries.first?.home, "/Users/me/.brig/homes/brig-claude-code")
        XCTAssertEqual(entries.first?.ephemeral, true)
        XCTAssertNil(entries.last?.home)
    }

    func testThePlan() throws {
        let json = """
        {"apiVersion": "brig.sh/v1alpha1", "kind": "Plan", "data": {
          "profile": "claude-code", "sandbox": "brig-claude-code",
          "runtime": {"kind": "hull", "backend": "hvi"},
          "isolation": "microVM (hull, hvi backend, rootfs hull default)",
          "home": {"host": "/Users/me/.brig/homes/brig-claude-code", "guest": "/root", "mode": "read-write"},
          "project": {"host": "/Users/me/code/api", "guest": "/work/api", "mode": "read-write"},
          "image": {"ref": "ghcr.io/brig-sh/claude-code-stock:root", "pull": "missing"},
          "verify": {"mode": "warn", "policy": "brig"},
          "network": "isolated (a network of this sandbox's own)", "posture": "isolated",
          "ports": [{"host": 8080, "guest": 3000, "proto": "tcp"}],
          "policies": [], "noPolicy": true,
          "credentials": [
            {"name": "GH_TOKEN", "delivery": "env", "secret": "gh-token", "required": false,
             "state": "unresolved", "reason": "the secret gh-token is not in the store"},
            {"name": ".claude/.credentials.json", "delivery": "file", "secret": "claude-credentials",
             "required": true, "state": "resolved"}
          ],
          "limits": {"mem": 4096, "cpus": 4}
        }}
        """
        let plan = try XCTUnwrap(BrigPlan.parse(Data(json.utf8)))
        XCTAssertEqual(plan.backend, "hvi")
        XCTAssertEqual(plan.home?.guest, "/root")
        XCTAssertEqual(plan.project?.guest, "/work/api")
        XCTAssertEqual(plan.posture, "isolated")
        XCTAssertEqual(plan.ports, ["8080 → 3000/tcp"])
        XCTAssertTrue(plan.noPolicy)
        XCTAssertEqual(plan.memoryMiB, 4096)
        XCTAssertEqual(plan.cpus, 4)
        XCTAssertEqual(plan.credentials.map(\.name), ["GH_TOKEN", ".claude/.credentials.json"])
        XCTAssertFalse(plan.credentials[0].isResolved)
        XCTAssertTrue(plan.credentials[1].isResolved)
        XCTAssertTrue(plan.credentials[1].required)
    }

    /// A field brig renames, or one it has not thought of yet, costs a line.
    func testAPlanOfAnUnexpectedShapeStillReads() throws {
        let json = #"{"data": {"ports": ["3000"], "policies": [{"name": "egress-github"}], "limits": "big"}}"#
        let plan = try XCTUnwrap(BrigPlan.parse(Data(json.utf8)))
        XCTAssertEqual(plan.ports, ["3000"])
        XCTAssertEqual(plan.policies, ["egress-github"])
        XCTAssertFalse(plan.noPolicy)
        XCTAssertNil(plan.memoryMiB)
        XCTAssertNil(BrigPlan.parse(Data("not json".utf8)))
    }

    func testHullsInstanceRecord() throws {
        let json = """
        {"id": "brig-claude-code", "pid": 67349, "status": "running",
         "startTime": "2026-12-01T04:35:20.828131+03:00",
         "cmdLine": ["/usr/local/bin/hvi", "boot", "--mem-mib", "4096", "--cpus", "4"],
         "mac": "52:54:00:bb:b0:63", "ip": "198.18.1.2",
         "exitedAt": "0001-01-01T00:00:00Z", "backend": "hvi",
         "imageDigest": "sha256:f5b733fbce5a"}
        """
        let instance = try XCTUnwrap(HullInstance.parse(Data(json.utf8), id: "x"))
        XCTAssertEqual(instance.id, "brig-claude-code")
        XCTAssertEqual(instance.pid, 67349)
        XCTAssertEqual(instance.memoryMiB, 4096)
        XCTAssertEqual(instance.cpus, 4)
        XCTAssertNotNil(instance.startTime)
        XCTAssertEqual(instance.backend, "hvi")
    }

    func testAPulledImage() throws {
        let json = """
        {"ref": "ghcr.io/brig-sh/claude-code-stock@sha256:f6bf", "digest": "sha256:f5b733fbce5aaf38edcd",
         "pulledAt": "2026-12-01T04:33:30.820057+03:00",
         "labels": {"org.opencontainers.image.version": "24.04"},
         "size": 682114344, "platform": "linux/arm64"}
        """
        let image = try XCTUnwrap(HullImage.parse(Data(json.utf8)))
        XCTAssertEqual(image.repository, "ghcr.io/brig-sh/claude-code-stock")
        XCTAssertEqual(image.shortDigest, "f5b733fbce5a")
        XCTAssertEqual(image.version, "24.04")
        XCTAssertEqual(image.size, 682_114_344)

        let tagged = HullImage(
            ref: "localhost:5000/agents/claude:root", digest: "d", size: nil,
            pulledAt: nil, version: nil, platform: nil, source: nil
        )
        XCTAssertEqual(tagged.repository, "localhost:5000/agents/claude", "a registry port is not a tag")
    }

    func testTheNetworkSpec() {
        let spec = NetworkSpec.parse("subnet=198.18.1.0/30\ngateway=198.18.1.1\nunfiltered\n")
        XCTAssertEqual(spec.subnet, "198.18.1.0/30")
        XCTAssertEqual(spec.gateway, "198.18.1.1")
        XCTAssertEqual(spec.egress, "unfiltered")
    }

    func testTheMachineSummary() {
        let tag = SandboxTag(
            id: "brig-claude-code", ref: "claude-code", agent: "claude-code",
            home: nil, projects: [], memoryMiB: 4096, cpus: 4, ip: "198.18.1.2", vmMissing: false
        )
        XCTAssertEqual(tag.name, "claude-code")
        XCTAssertEqual(tag.agentName, "Claude Code")
        XCTAssertTrue(tag.machineSummary.hasPrefix("microVM · 4 vCPU · "))
        XCTAssertTrue(tag.machineSummary.hasSuffix(" · 198.18.1.2"))
    }
}

final class GuestReportTests: XCTestCase {

    /// What the probe printed in a real sandbox, kernel threads and all.
    private let output = """
    @self 22184
        1     0  501182   244  0.0 S    ?        /vz-init
        2     0  501182     0  0.0 S    ?        [kthreadd]
       14     2  501182     0  0.0 S    ?        [ksoftirqd/0]
       71     1  501182   292  0.0 S    ?        /vz-init
       72     1  501182  3836  0.0 Ss+  ttyAMA0  /bin/bash
     9004    71  111460 415576  1.6 Ssl+ pts/0    claude --model opus
     9120  9004    3600 88000 12.5 Sl   ?        /usr/bin/node /root/.npm/some-mcp/index.js
    22184    71       0  1592  0.0 S    ?        sh -c echo "@self $$"; ps -eo pid=
    22185 22184       0  3424  0.0 R    ?        ps -eo pid=,ppid=,etimes=,rss=,pcpu=,stat=,tty=,args=
    @mem
    MemTotal:        4018188 kB
    MemFree:         2617780 kB
    MemAvailable:    3528652 kB
    @load
    0.08 0.05 0.01 1/85 22187
    @uptime
    501182.57 2000184.60
    @kernel
    6.18.64
    """

    func testTheGuestsOwnProcessesAreListedAndNothingElse() {
        let report = GuestReport.parse(output)
        // No kernel threads, and not the probe itself.
        XCTAssertEqual(report.processes.map(\.pid), [1, 71, 72, 9004, 9120])
        let claude = report.processes.first { $0.pid == 9004 }
        XCTAssertEqual(claude?.name, "claude")
        XCTAssertEqual(claude?.commandLine, "claude --model opus")
        XCTAssertEqual(claude?.residentBytes, 415_576 * 1024)
        XCTAssertEqual(claude?.tty, "pts/0")
        XCTAssertEqual(claude?.elapsed, 111_460)
        let mcp = report.processes.first { $0.pid == 9120 }
        XCTAssertEqual(mcp?.name, "node")
        XCTAssertEqual(mcp?.cpuPercent, 12.5)
        XCTAssertNil(mcp?.tty)
    }

    func testTheGuestsMemoryLoadAndKernel() {
        let report = GuestReport.parse(output)
        XCTAssertEqual(report.memoryTotal, 4_018_188 * 1024)
        XCTAssertEqual(report.memoryAvailable, 3_528_652 * 1024)
        XCTAssertEqual(report.memoryUsed, (4_018_188 - 3_528_652) * 1024)
        XCTAssertEqual(report.load?.one, 0.08)
        XCTAssertEqual(report.uptime, 501_182.57)
        XCTAssertEqual(report.kernel, "6.18.64")
        XCTAssertFalse(report.processesUnavailable)
    }

    func testAnImageWithoutPsSaysSo() {
        let report = GuestReport.parse("@self 5\n@nops\n@mem\nMemTotal: 100 kB\n")
        XCTAssertTrue(report.processesUnavailable)
        XCTAssertTrue(report.processes.isEmpty)
        XCTAssertEqual(report.memoryTotal, 102_400)
    }

    func testTheProbeIsOneReadOnlyScript() {
        XCTAssertTrue(GuestReport.probeScript.hasPrefix("echo \"@self $$\""))
        for word in ["rm ", "kill", "> /", "curl", "wget"] {
            XCTAssertFalse(GuestReport.probeScript.contains(word), word)
        }
    }
}

final class AgentAccountTests: XCTestCase {

    func testOnlyTheNamesAreTakenFromClaudeCodesConfig() throws {
        let json = """
        {"numStartups": 3, "userID": "abc",
         "oauthAccount": {"accountUuid": "u", "emailAddress": "dev@example.com",
           "organizationUuid": "o", "organizationName": "Example", "organizationType": "claude_team",
           "displayName": "Dev", "billingType": "stripe_subscription"}}
        """
        let account = try XCTUnwrap(AgentAccount.claude(from: Data(json.utf8)))
        XCTAssertEqual(account.email, "dev@example.com")
        XCTAssertEqual(account.organization, "Example")
        XCTAssertEqual(account.plan, "claude_team")
        XCTAssertEqual(account.detail, "Example · Team")
        XCTAssertNil(AgentAccount.claude(from: Data(#"{"numStartups": 1}"#.utf8)))
    }

    func testPlanLabels() {
        XCTAssertEqual(AgentAccount.planLabel("claude_max"), "Max")
        XCTAssertEqual(AgentAccount.planLabel("plus"), "Plus")
        XCTAssertEqual(AgentAccount.planLabel("claude_some_new_tier"), "Some new tier")
    }

    func testCodexsEmailComesFromItsIdentityToken() {
        let claims = #"{"email":"dev@example.com","https://api.openai.com/auth":{"chatgpt_plan_type":"plus"}}"#
        let payload = Data(claims.utf8).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        let token = "e30.\(payload).sig"
        XCTAssertEqual(CodexAccount.email(inIdentityToken: token), "dev@example.com")
        XCTAssertEqual(CodexAccount.plan(inIdentityToken: token), "plus")
        XCTAssertNil(CodexAccount.email(inIdentityToken: "not.a-token"))
    }

    func testTheAccountIsReadFromTheSandboxesHome() throws {
        let home = FileManager.default.temporaryDirectory
            .appendingPathComponent("corral-brig-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: home) }
        let config = home.appendingPathComponent(".claude")
        try FileManager.default.createDirectory(at: config, withIntermediateDirectories: true)
        try Data(#"{"oauthAccount": {"emailAddress": "work@example.com"}}"#.utf8)
            .write(to: config.appendingPathComponent(".claude.json"))

        let account = AgentAccount.read(agent: "claude-code", home: home.path)
        XCTAssertEqual(account?.email, "work@example.com")
        XCTAssertNil(AgentAccount.read(agent: "codex", home: home.path), "Codex keeps its own sign-in")
    }

    func testGuestSessionsAreReadWithoutTheirKeys() throws {
        let json = """
        {"pid": 9004, "sessionId": "fd22", "cwd": "/root", "startedAt": 1796478643231,
         "version": "2.1.318", "status": "idle", "name": "root-d6", "updatedAt": 1796589224652,
         "peerToken": "must-not-matter"}
        """
        let session = try XCTUnwrap(GuestSession.parse(Data(json.utf8)))
        XCTAssertEqual(session.pid, 9004)
        XCTAssertEqual(session.version, "2.1.318")
        XCTAssertEqual(session.status, "idle")
        XCTAssertEqual(session.cwd, "/root")
        XCTAssertNotNil(session.updatedAt)
    }
}

@MainActor
final class SandboxGroupTests: XCTestCase {

    private func sandboxGroup(idleFor: TimeInterval) -> AgentGroup {
        let vm = AgentProcess(
            pid: 67349, ppid: 1, tool: .brig, role: .agent, comm: "hvi",
            executablePath: "/usr/local/bin/hvi", arguments: ["hvi", "boot"],
            workingDirectory: nil, residentBytes: 3_000_000_000, cpuSeconds: 0,
            startedAt: Date().addingTimeInterval(-86_400 * 9), version: nil,
            tty: "/dev/ttys002", lastTerminalActivity: Date().addingTimeInterval(-idleFor)
        )
        return AgentGroup(root: vm, children: [], sandbox: SandboxTag(
            id: "brig-claude-code", ref: "claude-code", agent: "claude-code",
            home: "/Users/me/.brig/homes/brig-claude-code", projects: [],
            memoryMiB: 4096, cpus: 4, ip: "198.18.1.2", vmMissing: false
        ))
    }

    func testASandboxIsNamedByItsRef() {
        let model = CorralViewModel(groupsForTesting: [sandboxGroup(idleFor: 10)])
        XCTAssertEqual(model.label(for: model.groups[0]), "claude-code")
    }

    /// Reclaim signals processes. A sandbox is stopped only through brig, so
    /// however long it has been quiet it is never in that total.
    func testAQuietSandboxIsNeverOfferedToReclaim() {
        let threeDays = Date().addingTimeInterval(-86_400 * 3)
        let quiet = GroupActivity(
            root: Activity(cpuLoad: 0, quietSince: threeDays, lastTerminalActivity: threeDays),
            busiestChild: nil,
            state: .abandoned
        )
        let sandbox = sandboxGroup(idleFor: 86_400 * 3)
        XCTAssertFalse(CorralViewModel.isReclaimable(sandbox, activity: quiet))

        // The same group, were it an agent on the Mac, would be: the rule
        // excludes the sandbox, not the idleness.
        let agent = AgentGroup(root: sandbox.root, children: [])
        XCTAssertTrue(CorralViewModel.isReclaimable(agent, activity: quiet))
    }

    func testSearchFindsASandboxByWhatItIs() {
        let model = CorralViewModel(groupsForTesting: [sandboxGroup(idleFor: 10)])
        for needle in ["sandbox", "claude-code", "198.18.1.2", "brig"] {
            model.query = needle
            XCTAssertEqual(model.visibleGroups.count, 1, needle)
        }
    }

    func testTheSandboxesTabComesAfterTheExistingOnes() {
        // ⌘1–⌘4 are documented and in people's fingers; the new tab is ⌘5,
        // and Commands, newer still, is ⌘6.
        XCTAssertEqual(
            Pane.allCases.map(\.rawValue),
            ["agents", "usage", "insights", "disk", "sandboxes", "commands"]
        )
    }
}

@MainActor
final class BrigMonitorTests: XCTestCase {

    func testWithoutBrigTheTabPointsAtItsWebsite() {
        XCTAssertEqual(Brig.website.absoluteString, "https://brig.sh")
        XCTAssertTrue(Brig.installCommand.contains("https://brig.sh/install"))
        let monitor = BrigMonitor(snapshotForTesting: BrigSnapshot(install: .missing))
        monitor.refreshNow()
        XCTAssertEqual(monitor.snapshot.install, .missing, "the seam reads nothing")
        XCTAssertFalse(monitor.snapshot.isInstalled)
        XCTAssertNil(monitor.brigPath, "nothing to run, so nothing is offered")
        XCTAssertFalse(monitor.openShell(ref: "claude"))
    }

    func testNothingIsStoppedWithoutBrig() {
        let monitor = BrigMonitor(snapshotForTesting: BrigSnapshot(install: .missing))
        let done = expectation(description: "answered")
        monitor.stop(ref: "claude") { ok, _ in
            XCTAssertFalse(ok)
            done.fulfill()
        }
        wait(for: [done], timeout: 1)
        XCTAssertTrue(monitor.stopping.isEmpty)
    }
}
