import Darwin
import Foundation

/// Raw process facts, read straight from the kernel.
///
/// Everything here works for the current user's own processes with no root and
/// no entitlements: `sysctl` for the table and the argument vector,
/// `proc_pidinfo` for the working directory, `proc_pid_rusage` for memory and
/// CPU. We never shell out to `ps` — it can't give us the working directory,
/// which is the one fact that makes this app worth having.
enum ProcessScanner {

    struct Raw {
        let pid: pid_t
        let ppid: pid_t
        let comm: String
        let executablePath: String?
        let arguments: [String]
        let workingDirectory: String?
        let residentBytes: UInt64
        let cpuSeconds: Double
        let startedAt: Date
        let tty: String?
        let lastTerminalActivity: Date?
    }

    /// The cheap facts: everything the kernel already handed us in the process
    /// table, plus the executable path.
    ///
    /// This exists because the expensive facts are *very* expensive at scale.
    /// `KERN_PROCARGS2` allocates a buffer of `KERN_ARGMAX` bytes — a megabyte
    /// on macOS — per process. Doing that for 550 processes every two seconds
    /// is half a gigabyte of allocation churn a tick, and it cost 12% of a core
    /// in the first version of this app. A process monitor that is itself among
    /// the top consumers is a bad joke.
    ///
    /// So identification runs on these cheap facts, and only the handful of
    /// processes that might be agents get the full treatment.
    struct Lightweight {
        let pid: pid_t
        let ppid: pid_t
        let comm: String
        let executablePath: String?
        let tty: String?
        /// Start time from the kernel table. Paired with the pid it identifies
        /// a process uniquely — pids get recycled, start times do not repeat
        /// for the same pid in any realistic window — so it is what makes the
        /// caches below safe.
        let startTime: time_t
    }

    /// A process cannot change its executable, so its path is worth caching for
    /// as long as the pid lives. Without this we paid for `proc_pidpath` on
    /// every process on every tick, for an answer that never changes.
    ///
    /// Keyed by pid *and* start time: pids are recycled, and a stale path on a
    /// recycled pid would mislabel an unrelated process as an agent.
    private static var pathCache: [pid_t: (startTime: time_t, path: String?)] = [:]
    /// Same reasoning for the controlling terminal: a process keeps the one it
    /// was born with, and `devname` is a lookup we would otherwise repeat for
    /// every process on every tick.
    private static var ttyCache: [pid_t: (startTime: time_t, tty: String?)] = [:]
    private static let pathCacheLock = NSLock()

    static func scanLightweight() -> [Lightweight] {
        let uid = getuid()
        let table = kernelProcessTable()
            .filter { $0.kp_proc.p_pid > 0 && $0.kp_eproc.e_ucred.cr_uid == uid }

        pathCacheLock.lock()
        defer { pathCacheLock.unlock() }

        var live = Set<pid_t>()
        let result = table.map { kp -> Lightweight in
            let pid = kp.kp_proc.p_pid
            let started = kp.kp_proc.p_starttime.tv_sec
            live.insert(pid)

            let path: String?
            if let cached = pathCache[pid], cached.startTime == started {
                path = cached.path
            } else {
                path = executablePath(of: pid)
                pathCache[pid] = (started, path)
            }

            let tty: String?
            if let cached = ttyCache[pid], cached.startTime == started {
                tty = cached.tty
            } else {
                tty = terminal(of: kp)
                ttyCache[pid] = (started, tty)
            }

            return Lightweight(
                pid: pid,
                ppid: kp.kp_eproc.e_ppid,
                comm: comm(of: kp),
                executablePath: path,
                tty: tty,
                startTime: started
            )
        }

        pathCache = pathCache.filter { live.contains($0.key) }
        argumentsCache = argumentsCache.filter { live.contains($0.key) }
        ttyCache = ttyCache.filter { live.contains($0.key) }
        return result
    }

    /// A process cannot rewrite its own argument vector either, so this is
    /// cached the same way. It matters more than the path cache: reading argv
    /// allocates a megabyte, and without this the cost recurs every tick for
    /// every `node` on the machine.
    private static var argumentsCache: [pid_t: (startTime: time_t, arguments: [String])] = [:]

    static func cachedArguments(of light: Lightweight) -> [String] {
        pathCacheLock.lock()
        defer { pathCacheLock.unlock() }
        if let cached = argumentsCache[light.pid], cached.startTime == light.startTime {
            return cached.arguments
        }
        let args = arguments(of: light.pid) ?? []
        argumentsCache[light.pid] = (light.startTime, args)
        return args
    }

    /// Fill in the expensive facts for one process.
    static func enrich(_ light: Lightweight) -> Raw? {
        // A process can exit between the table read and these lookups; rusage
        // is the one we cannot do without, so it gates the row.
        guard let usage = usage(of: light.pid) else { return nil }
        return Raw(
            pid: light.pid,
            ppid: light.ppid,
            comm: light.comm,
            executablePath: light.executablePath,
            arguments: cachedArguments(of: light),
            workingDirectory: workingDirectory(of: light.pid),
            residentBytes: usage.resident,
            cpuSeconds: usage.cpuSeconds,
            startedAt: Date(timeIntervalSince1970: Double(light.startTime)),
            tty: light.tty,
            lastTerminalActivity: light.tty.flatMap(lastWrite(toTerminal:))
        )
    }

    /// Every process owned by the current user, fully populated. Used by the
    /// tests and by anything that genuinely needs the lot.
    static func scan() -> [Raw] {
        let uid = getuid()
        return kernelProcessTable()
            .filter { $0.kp_proc.p_pid > 0 && $0.kp_eproc.e_ucred.cr_uid == uid }
            .compactMap { kp in
                let pid = kp.kp_proc.p_pid
                // A process can exit between the table read and these lookups;
                // rusage is the one we can't do without, so it gates the row.
                guard let usage = usage(of: pid) else { return nil }
                let tty = terminal(of: kp)
                return Raw(
                    pid: pid,
                    ppid: kp.kp_eproc.e_ppid,
                    comm: comm(of: kp),
                    executablePath: executablePath(of: pid),
                    arguments: arguments(of: pid) ?? [],
                    workingDirectory: workingDirectory(of: pid),
                    residentBytes: usage.resident,
                    cpuSeconds: usage.cpuSeconds,
                    startedAt: startTime(of: kp),
                    tty: tty,
                    lastTerminalActivity: tty.flatMap(lastWrite(toTerminal:))
                )
            }
    }

    // ─ Kernel process table ─────────────────────────────────────────────────

    private static func kernelProcessTable() -> [kinfo_proc] {
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_ALL, 0]
        var size = 0
        guard sysctl(&mib, 4, nil, &size, nil, 0) == 0, size > 0 else { return [] }

        // Processes can appear between sizing and reading, so ask for headroom
        // and trust the size the second call reports back.
        let slack = 32
        var buffer = [kinfo_proc](
            repeating: kinfo_proc(),
            count: size / MemoryLayout<kinfo_proc>.stride + slack
        )
        size = buffer.count * MemoryLayout<kinfo_proc>.stride
        guard sysctl(&mib, 4, &buffer, &size, nil, 0) == 0 else { return [] }
        return Array(buffer.prefix(size / MemoryLayout<kinfo_proc>.stride))
    }

    private static func comm(of kp: kinfo_proc) -> String {
        withUnsafePointer(to: kp.kp_proc.p_comm) {
            $0.withMemoryRebound(to: CChar.self, capacity: Int(MAXCOMLEN)) {
                String(cString: $0)
            }
        }
    }

    // ─ Executable path ──────────────────────────────────────────────────────

    static func executablePath(of pid: pid_t) -> String? {
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
        let written = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        return written > 0 ? String(cString: buffer) : nil
    }

    // ─ Argument vector ──────────────────────────────────────────────────────

    /// `KERN_PROCARGS2` returns, in order: `argc` as an Int32, the executable
    /// path, NUL padding, then `argc` NUL-terminated arguments, then the
    /// environment. We stop at `argc` so the environment — which holds tokens
    /// and API keys — is never read into memory we then display.
    /// `KERN_ARGMAX` never changes while the system is up, so ask once.
    private static let argmax: Int32 = {
        var value: Int32 = 0
        var size = MemoryLayout<Int32>.size
        var mib: [Int32] = [CTL_KERN, KERN_ARGMAX]
        guard sysctl(&mib, 2, &value, &size, nil, 0) == 0, value > 0 else { return 0 }
        return value
    }()

    static func arguments(of pid: pid_t) -> [String]? {
        let argmax = Self.argmax
        guard argmax > 0 else { return nil }

        var buffer = [CChar](repeating: 0, count: Int(argmax))
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = Int(argmax)
        guard sysctl(&mib, 3, &buffer, &size, nil, 0) == 0,
              size > MemoryLayout<Int32>.size
        else { return nil }

        var argc: Int32 = 0
        memcpy(&argc, buffer, MemoryLayout<Int32>.size)
        guard argc > 0 else { return [] }

        var index = MemoryLayout<Int32>.size
        while index < size, buffer[index] != 0 { index += 1 }   // exec path
        while index < size, buffer[index] == 0 { index += 1 }   // padding

        var args: [String] = []
        var current: [CChar] = []
        while index < size, args.count < Int(argc) {
            if buffer[index] == 0 {
                current.append(0)
                args.append(String(cString: current))
                current.removeAll(keepingCapacity: true)
            } else {
                current.append(buffer[index])
            }
            index += 1
        }
        return args
    }

    // ─ One environment variable, by name ────────────────────────────────────

    /// The value of a single environment variable of another process.
    ///
    /// The warning on `arguments(of:)` is the whole reason this has the shape
    /// it does. The environment sits in the same buffer, and an environment
    /// routinely holds API keys, session tokens and passwords — so this never
    /// returns one. It answers a question about one name the caller wrote down
    /// by hand, and every other entry is compared as bytes and discarded
    /// without ever becoming a String.
    static func environmentValue(_ name: String, of pid: pid_t) -> String? {
        let argmax = Self.argmax
        guard argmax > 0 else { return nil }

        var buffer = [CChar](repeating: 0, count: Int(argmax))
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = Int(argmax)
        guard sysctl(&mib, 3, &buffer, &size, nil, 0) == 0,
              size > MemoryLayout<Int32>.size
        else { return nil }

        var argc: Int32 = 0
        memcpy(&argc, buffer, MemoryLayout<Int32>.size)

        var index = MemoryLayout<Int32>.size
        while index < size, buffer[index] != 0 { index += 1 }   // exec path
        while index < size, buffer[index] == 0 { index += 1 }   // padding

        // Step over the arguments. The environment begins after them.
        var stepped: Int32 = 0
        while index < size, stepped < argc {
            if buffer[index] == 0 { stepped += 1 }
            index += 1
        }

        let needle = Array("\(name)=".utf8).map { CChar(bitPattern: $0) }
        while index < size {
            let start = index
            while index < size, buffer[index] != 0 { index += 1 }
            let end = index
            index += 1

            guard end - start > needle.count else { continue }
            var matches = true
            for offset in 0..<needle.count where buffer[start + offset] != needle[offset] {
                matches = false
                break
            }
            guard matches else { continue }

            var value = Array(buffer[(start + needle.count)..<end])
            value.append(0)
            return String(cString: value)
        }
        return nil
    }

    // ─ Working directory ────────────────────────────────────────────────────

    /// The process's cwd. This is what turns an anonymous `2.1.235` into
    /// "the agent you left running in ~/code/api".
    static func workingDirectory(of pid: pid_t) -> String? {
        var info = proc_vnodepathinfo()
        let size = MemoryLayout<proc_vnodepathinfo>.size
        let written = withUnsafeMutablePointer(to: &info) {
            proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, $0, Int32(size))
        }
        guard written == Int32(size) else { return nil }

        let path = withUnsafePointer(to: &info.pvi_cdir.vip_path) {
            $0.withMemoryRebound(to: CChar.self, capacity: Int(MAXPATHLEN)) {
                String(cString: $0)
            }
        }
        return path.isEmpty ? nil : path
    }

    // ─ Controlling terminal ─────────────────────────────────────────────────

    /// The controlling terminal, as a device path. `e_tdev` is a raw `dev_t`;
    /// `devname` is the libc call that turns one back into `ttys004`.
    static func terminal(of kp: kinfo_proc) -> String? {
        let dev = kp.kp_eproc.e_tdev
        // NODEV (-1) means no controlling terminal — a GUI app, or a daemon.
        guard dev != -1, dev != 0 else { return nil }
        guard let name = devname(dev, S_IFCHR) else { return nil }
        let base = String(cString: name)
        return base.isEmpty ? nil : "/dev/" + base
    }

    /// When the terminal was last written to.
    ///
    /// This is the one activity signal that predates Corral: the kernel has
    /// been stamping it all along, so an agent abandoned three days ago reads
    /// as three days idle the very first time we look, instead of "idle 1s"
    /// because that is how long we have been watching.
    static func lastWrite(toTerminal path: String) -> Date? {
        var st = stat()
        guard stat(path, &st) == 0 else { return nil }
        let m = st.st_mtimespec
        let interval = Double(m.tv_sec) + Double(m.tv_nsec) / 1e9
        guard interval > 0 else { return nil }
        return Date(timeIntervalSince1970: interval)
    }

    // ─ Memory and CPU ───────────────────────────────────────────────────────

    struct Usage {
        let resident: UInt64
        let cpuSeconds: Double
        /// What the process costs the machine, as Activity Monitor's Memory
        /// column counts it. For an agent it tracks the resident size; for a
        /// VM it is the only honest figure, because guest memory is wired to
        /// the process without ever being counted as resident.
        var footprint: UInt64 = 0
    }

    static func usage(of pid: pid_t) -> Usage? {
        var info = rusage_info_v4()
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                proc_pid_rusage(pid, RUSAGE_INFO_V4, $0)
            }
        }
        guard result == 0 else { return nil }

        let cpuNanos = Double(info.ri_user_time &+ info.ri_system_time)
        return Usage(
            resident: info.ri_resident_size,
            cpuSeconds: cpuNanos / 1e9,
            footprint: info.ri_phys_footprint
        )
    }

    /// When a process actually started, in wall-clock time.
    ///
    /// From `p_starttime` in the kernel process table, which is a real
    /// `timeval` — the same field `ps` prints and the only one that means the
    /// same thing after the Mac has been asleep.
    ///
    /// This used to be derived from `ri_proc_start_abstime` against
    /// `mach_absolute_time()`, on the belief that the pair survives sleep. It
    /// is the other way round: that clock stops while the machine is suspended,
    /// so every process was reported younger than it was by however long the
    /// Mac had slept since it started. On the machine this was found on, agents
    /// launched five days earlier were dated to two days ago — and because an
    /// agent's start time is what rules out session logs older than the process
    /// that would be reading them, a correct transcript was being rejected and
    /// a *different* session's transcript accepted in its place. A clock that
    /// runs slow does not fail quietly here; it fails by attributing one
    /// conversation to another agent.
    ///
    /// Truncating to the second is deliberate and safe: it can only move the
    /// answer earlier, which is the permissive direction for that comparison.
    static func startTime(of kp: kinfo_proc) -> Date {
        Date(timeIntervalSince1970: Double(kp.kp_proc.p_starttime.tv_sec))
    }

    /// Whether a pid is still alive — `kill(pid, 0)` signals nothing, it only
    /// checks that we could.
    static func isAlive(_ pid: pid_t) -> Bool {
        kill(pid, 0) == 0 || errno == EPERM
    }
}
