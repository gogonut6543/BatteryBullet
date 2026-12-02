import Foundation
import Darwin
import BatteryBulletCore

/// Parses `pmset -g log` (sleep / dark-wake / wake history) and `pmset -g assertions`
/// into a privacy-sanitized `SleepForensicsReport` (Overnight Vampire-Drain Detective).
public final class SleepForensicsReader: @unchecked Sendable {
    /// When the Mac last went to sleep and last woke, as reported by the kernel.
    /// The power log only gains sleep/wake entries across a sleep cycle, so two equal stamps
    /// mean a previously read log is still complete.
    public struct PowerCycleStamp: Equatable, Sendable {
        public let sleepMicros: Int64
        public let wakeMicros: Int64

        public init(sleepMicros: Int64, wakeMicros: Int64) {
            self.sleepMicros = sleepMicros
            self.wakeMicros = wakeMicros
        }
    }

    private let lock = NSLock()
    /// Serializes cache-miss refreshes so concurrent callers coalesce instead of spawning
    /// duplicate `pmset -g log` subprocesses or overwriting newer post-wake caches.
    private let refreshLock = NSLock()
    private let cacheTTL: TimeInterval
    private let maxLogAge: TimeInterval
    private let readSleepLog: @Sendable () -> String?
    private let readAssertions: @Sendable () -> String?
    private let readPowerCycleStamp: @Sendable () -> PowerCycleStamp?

    private var cachedReport: SleepForensicsReport?
    private var cachedReportStamp: PowerCycleStamp?
    private var lastFetchUptime: TimeInterval?

    // `pmset -g log` prints weeks of history: about 15 MB and over 2 s of CPU in the pmset
    // process per run. Its sleep/wake lines cannot change while the Mac stays awake, so the
    // filtered lines are kept and only re-read after a sleep cycle (or `maxLogAge` as a backstop).
    private var cachedLogText: String?
    private var cachedLogStamp: PowerCycleStamp?
    private var cachedLogReadUptime: TimeInterval?

    private static let logSubprocessTimeoutSeconds: TimeInterval = 10.0
    private static let assertionsSubprocessTimeoutSeconds: TimeInterval = 5.0

    public init(
        cacheTTL: TimeInterval = 60.0,
        maxLogAge: TimeInterval = 3600.0,
        readSleepLog: (@Sendable () -> String?)? = nil,
        readAssertions: (@Sendable () -> String?)? = nil,
        readPowerCycleStamp: (@Sendable () -> PowerCycleStamp?)? = nil
    ) {
        self.cacheTTL = cacheTTL
        self.maxLogAge = maxLogAge
        self.readSleepLog = readSleepLog ?? { Self.streamFilteredSleepLog(maxMatchingLines: 2000) }
        self.readAssertions = readAssertions ?? { Self.runPmset(["-g", "assertions"]) }
        self.readPowerCycleStamp = readPowerCycleStamp ?? { Self.currentPowerCycleStamp() }
    }

    private func validCachedReportLocked(
        currentStamp: PowerCycleStamp?,
        uptimeNow: TimeInterval
    ) -> SleepForensicsReport? {
        guard let cached = cachedReport,
              let lastUptime = lastFetchUptime,
              let cachedStamp = cachedReportStamp,
              let currentStamp,
              currentStamp == cachedStamp else {
            return nil
        }
        let elapsed = uptimeNow - lastUptime
        guard elapsed >= 0, elapsed < cacheTTL else { return nil }
        return cached
    }

    public func readSleepForensics(forceRefresh: Bool = false) -> SleepForensicsReport {
        if !forceRefresh {
            let quickStamp = readPowerCycleStamp()
            let quickUptime = ProcessInfo.processInfo.systemUptime
            lock.lock()
            if let cached = validCachedReportLocked(currentStamp: quickStamp, uptimeNow: quickUptime) {
                lock.unlock()
                return cached
            }
            lock.unlock()
        }

        // Single-flight refresh: serialize misses so concurrent callers coalesce onto the fresh
        // report instead of running parallel `pmset -g log` processes or racing cache write-backs.
        refreshLock.lock()
        defer { refreshLock.unlock() }

        return autoreleasepool {
            let now = Date()
            let uptimeNow = ProcessInfo.processInfo.systemUptime

            // Read the stamp BEFORE the log, so a sleep that happens mid-read forces a re-read next time.
            let stamp = readPowerCycleStamp()

            lock.lock()
            if !forceRefresh, let cached = validCachedReportLocked(currentStamp: stamp, uptimeNow: uptimeNow) {
                lock.unlock()
                return cached
            }

            var reusableLog: String? = nil
            if !forceRefresh,
               let text = cachedLogText,
               let cachedStamp = cachedLogStamp,
               let readUptime = cachedLogReadUptime,
               let stamp, stamp == cachedStamp {
                let logAge = uptimeNow - readUptime
                if logAge >= 0, logAge < maxLogAge {
                    reusableLog = text
                }
            }
            let priorLogText = cachedLogText
            lock.unlock()

            let logText: String
            let logReadSucceeded: Bool
            if let reusableLog {
                logText = reusableLog
                logReadSucceeded = true
            } else if let fresh = readSleepLog() {
                logText = fresh
                logReadSucceeded = true
                lock.lock()
                cachedLogText = fresh
                cachedLogStamp = stamp
                cachedLogReadUptime = uptimeNow
                lock.unlock()
            } else {
                // Transient `pmset -g log` failure: preserve prior cached log lines for this return
                // value, and do not poison `cachedReport` with a failure-derived result.
                logText = priorLogText ?? ""
                logReadSucceeded = false
            }

            let assertionsOpt = readAssertions()
            let assertionsText = assertionsOpt ?? ""

            // The 24h/48h windows slide with `now`, so the rollups are recomputed on every refresh
            // even when the log text itself is reused.
            let parsedLog = Self.parseSleepLog(logText, now: now, windowHours: 48.0)
            let assertions = Self.parseAssertions(assertionsText)

            let report = SleepForensicsReport(
                sessions: parsedLog.sessions,
                activeAssertions: assertions,
                totalDarkWakes24h: parsedLog.totalDarkWakes24h,
                totalPercentLostAsleep24h: parsedLog.totalPercentLostAsleep24h,
                topWakeReason: parsedLog.topWakeReason,
                generatedAt: now
            )

            if logReadSucceeded && assertionsOpt != nil {
                lock.lock()
                cachedReport = report
                cachedReportStamp = stamp
                lastFetchUptime = uptimeNow
                lock.unlock()
            }
            return report
        }
    }

    // MARK: - Pure Parsers (100% Unit-Testable)

    public struct ParsedSleepLog: Sendable {
        public let sessions: [SleepSession]
        public let totalDarkWakes24h: Int
        public let totalPercentLostAsleep24h: Int
        public let topWakeReason: String?
    }

    /// Parses `pmset -g log` lines over the last `windowHours` (default 48h), computing 24h dark-wake & drain rollups.
    public static func parseSleepLog(
        _ text: String,
        now: Date = Date(),
        windowHours: Double = 48.0
    ) -> ParsedSleepLog {
        let cutoffWindow = now.addingTimeInterval(-windowHours * 3600.0)
        let cutoff24h = now.addingTimeInterval(-24.0 * 3600.0)

        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss Z"

        struct ActiveEpisode {
            var startDate: Date
            var lastEventDate: Date
            var startPercent: Int
            var lastPercent: Int
            var darkWakeCount: Int
            var wakeReasons: [String]
            var wasOnBattery: Bool
        }

        var episodes: [SleepSession] = []
        var current: ActiveEpisode?
        var darkWakes24h = 0
        var wakeReasonCounts24h: [String: Int] = [:]

        func finishCurrent(endDate: Date, endPercent: Int?) {
            guard let ep = current else { return }
            current = nil
            let finalEnd = max(ep.startDate, endDate)
            let durMin = Int((finalEnd.timeIntervalSince(ep.startDate) / 60.0).rounded())
            let finalPct = endPercent ?? ep.lastPercent
            let lost = max(0, ep.startPercent - finalPct)

            // Skip sub-minute trivial glitches unless there were dark wakes or charge loss
            guard durMin >= 1 || ep.darkWakeCount > 0 || lost > 0 else { return }

            let uniqueReasons = deduplicatePreservingOrder(ep.wakeReasons)
            let sessionID = "sleep-\(Int(ep.startDate.timeIntervalSince1970))"
            episodes.append(SleepSession(
                id: sessionID,
                startDate: ep.startDate,
                endDate: finalEnd,
                durationMinutes: max(1, durMin),
                startPercent: ep.startPercent,
                endPercent: finalPct,
                percentLost: lost,
                darkWakeCount: ep.darkWakeCount,
                wakeReasons: uniqueReasons,
                wasOnBattery: ep.wasOnBattery
            ))
        }

        for rawLine in text.split(separator: "\n", omittingEmptySubsequences: true) {
            let line = String(rawLine)
            guard line.count > 26 else { continue }
            // Fast pre-check: line starts with YYYY-MM-DD
            let prefix25 = String(line.prefix(25))
            guard prefix25.utf8.count == 25,
                  prefix25.first?.isNumber == true,
                  let ts = formatter.date(from: prefix25) else {
                continue
            }
            guard ts >= cutoffWindow else { continue }

            let body = String(line.dropFirst(25)).trimmingCharacters(in: .whitespaces)
            let isSleepLine = body.hasPrefix("Sleep") && body.contains("Entering Sleep state")
            let isDarkWakeLine = body.hasPrefix("DarkWake")
            let isFullWakeLine = body.hasPrefix("Wake") && !isDarkWakeLine && body.contains("Wake from")

            guard isSleepLine || isDarkWakeLine || isFullWakeLine else { continue }

            let charge = extractChargePercent(from: body)
            let onBattery = body.range(of: "Using Batt", options: .caseInsensitive) != nil

            if isSleepLine {
                let isMaintenance = body.contains("Maintenance Sleep")
                if var ep = current, isMaintenance {
                    // Continuing the same overnight sleep episode after a DarkWake
                    ep.lastEventDate = ts
                    if let c = charge { ep.lastPercent = c }
                    if onBattery { ep.wasOnBattery = true }
                    current = ep
                } else {
                    if let ep = current {
                        finishCurrent(endDate: ep.lastEventDate, endPercent: ep.lastPercent)
                    }
                    let startPct = charge ?? 0
                    current = ActiveEpisode(
                        startDate: ts,
                        lastEventDate: ts,
                        startPercent: startPct,
                        lastPercent: startPct,
                        darkWakeCount: 0,
                        wakeReasons: [],
                        wasOnBattery: onBattery
                    )
                }
            } else if isDarkWakeLine {
                let reason = extractWakeReason(from: body)
                if ts >= cutoff24h {
                    darkWakes24h += 1
                    if let r = reason {
                        wakeReasonCounts24h[r, default: 0] += 1
                    }
                }
                if var ep = current {
                    ep.darkWakeCount += 1
                    ep.lastEventDate = ts
                    if let c = charge { ep.lastPercent = c }
                    if onBattery { ep.wasOnBattery = true }
                    if let r = reason { ep.wakeReasons.append(r) }
                    current = ep
                } else {
                    let startPct = charge ?? 0
                    current = ActiveEpisode(
                        startDate: ts,
                        lastEventDate: ts,
                        startPercent: startPct,
                        lastPercent: startPct,
                        darkWakeCount: 1,
                        wakeReasons: reason.map { [$0] } ?? [],
                        wasOnBattery: onBattery
                    )
                }
            } else if isFullWakeLine {
                if current != nil {
                    finishCurrent(endDate: ts, endPercent: charge)
                }
            }
        }

        if let ep = current {
            finishCurrent(endDate: ep.lastEventDate, endPercent: ep.lastPercent)
        }

        let sortedSessions = episodes.sorted { $0.startDate > $1.startDate }
        let lost24h = sortedSessions
            .filter { $0.endDate >= cutoff24h && $0.wasOnBattery }
            .reduce(0) { $0 + $1.percentLost }

        let topReason = wakeReasonCounts24h.max { lhs, rhs in
            if lhs.value != rhs.value { return lhs.value < rhs.value }
            return lhs.key > rhs.key
        }?.key

        return ParsedSleepLog(
            sessions: Array(sortedSessions.prefix(20)),
            totalDarkWakes24h: darkWakes24h,
            totalPercentLostAsleep24h: lost24h,
            topWakeReason: topReason
        )
    }

    /// Parses `pmset -g assertions` into privacy-sanitized sleep-blocking `PowerAssertionItem` records.
    public static func parseAssertions(_ text: String) -> [PowerAssertionItem] {
        var items: [PowerAssertionItem] = []
        var seenKeys = Set<String>()
        var inOwnedSection = false

        // Matches: pid 1234(Process Name): [0x00001234] 01:23:45 PreventUserIdleSystemSleep named: "Reason"
        let pattern = #"pid\s+(\d+)\(([^)]+)\):\s+\[[^\]]+\]\s+(\d+:\d+:\d+)\s+(\S+)\s+named:\s+"([^"]*)""#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }

        let excludedTypes: Set<String> = ["UserIsActive"]

        for rawLine in text.split(separator: "\n") {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("Listed by owning process:") {
                inOwnedSection = true
                continue
            }
            if line.hasPrefix("No kernel assertions") || line.hasPrefix("Kernel Assertions:") {
                inOwnedSection = false
                continue
            }
            // Deliberately skip indented `Details:` / `Localized=` lines so user file paths never enter UI
            guard inOwnedSection, line.hasPrefix("pid ") else { continue }

            let nsLine = line as NSString
            guard let match = regex.firstMatch(in: line, range: NSRange(location: 0, length: nsLine.length)),
                  match.numberOfRanges >= 6 else {
                continue
            }

            let pidStr = nsLine.substring(with: match.range(at: 1))
            let procName = sanitizePathText(nsLine.substring(with: match.range(at: 2)).trimmingCharacters(in: .whitespaces))
            let duration = nsLine.substring(with: match.range(at: 3))
            let assertionType = nsLine.substring(with: match.range(at: 4))
            let assertionName = sanitizePathText(nsLine.substring(with: match.range(at: 5)).trimmingCharacters(in: .whitespaces))

            guard !excludedTypes.contains(assertionType), let pid = Int32(pidStr) else {
                continue
            }

            let dedupKey = "\(pid)|\(assertionType)|\(assertionName)"
            guard !seenKeys.contains(dedupKey) else { continue }
            seenKeys.insert(dedupKey)

            items.append(PowerAssertionItem(
                id: "assert-\(pid)-\(assertionType)-\(items.count)",
                pid: pid,
                processName: procName,
                assertionType: assertionType,
                assertionName: assertionName.isEmpty ? assertionType : assertionName,
                durationText: duration
            ))
        }

        return items
    }

    /// Strips any `/Users/<name>/...` home directory path segments from arbitrary strings.
    public static func sanitizePathText(_ input: String) -> String {
        guard input.contains("/Users/") else { return input }
        guard let regex = try? NSRegularExpression(pattern: #"/Users/[^/\s'"]+(/[^\s'"]*)?"#) else {
            return input.replacingOccurrences(of: "/Users/", with: "~/")
        }
        let range = NSRange(location: 0, length: (input as NSString).length)
        return regex.stringByReplacingMatches(in: input, range: range, withTemplate: "~$1")
    }

    // MARK: - Private Helpers

    private static func extractChargePercent(from text: String) -> Int? {
        guard let regex = try? NSRegularExpression(pattern: #"Charge:\s*(\d{1,3})%?"#) else { return nil }
        let ns = text as NSString
        guard let m = regex.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)),
              m.numberOfRanges >= 2 else {
            return nil
        }
        let val = Int(ns.substring(with: m.range(at: 1)))
        if let v = val, (0...100).contains(v) { return v }
        return nil
    }

    private static func extractWakeReason(from text: String) -> String? {
        guard let dueRange = text.range(of: "due to ") else { return nil }
        var rest = String(text[dueRange.upperBound...])
        if let usingRange = rest.range(of: " Using ", options: .caseInsensitive) {
            rest = String(rest[..<usingRange.lowerBound])
        }
        // Clean trailing slashes and noisy hex addresses like smc.sysState.Wake(0x70070000)
        rest = rest.trimmingCharacters(in: CharacterSet(charactersIn: " /:\t"))
        if let regex = try? NSRegularExpression(pattern: #"\bsmc\.sysState\.Wake\([^)]*\)\s*"#) {
            let r = NSRange(location: 0, length: (rest as NSString).length)
            rest = regex.stringByReplacingMatches(in: rest, range: r, withTemplate: "")
        }
        if let regex = try? NSRegularExpression(pattern: #"\bNUB\.SPMI0\.SW\d+\s+nub-spmi0\.0x[0-9a-fA-F]+\s*"#) {
            let r = NSRange(location: 0, length: (rest as NSString).length)
            rest = regex.stringByReplacingMatches(in: rest, range: r, withTemplate: "")
        }
        rest = rest.trimmingCharacters(in: CharacterSet(charactersIn: " /:\t"))
        if rest.isEmpty { return nil }
        return sanitizePathText(rest)
    }

    private static func deduplicatePreservingOrder(_ list: [String]) -> [String] {
        var seen = Set<String>()
        var out: [String] = []
        for s in list {
            if !seen.contains(s) {
                seen.insert(s)
                out.append(s)
            }
        }
        return out
    }

    /// Streams `pmset -g log` in 32 KB chunks with a bounded wall-clock timeout, keeping ONLY the
    /// trailing `maxMatchingLines` Sleep/DarkWake/Wake lines in a bounded ring buffer so multi-week
    /// logs (10-40 MB) never spike heap or wedge the caller if `powerd` stalls.
    private static func streamFilteredSleepLog(
        maxMatchingLines: Int,
        timeout: TimeInterval = logSubprocessTimeoutSeconds
    ) -> String? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
        process.arguments = ["-g", "log"]
        var env = ProcessInfo.processInfo.environment
        env["LC_ALL"] = "C"
        process.environment = env

        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice

        do {
            try process.run()
        } catch {
            return nil
        }

        let chunkSize = 32 * 1024
        var readBuffer = [UInt8](repeating: 0, count: chunkSize)
        var remainder = Data()
        var ring = [String]()
        ring.reserveCapacity(min(maxMatchingLines, 512))

        @inline(__always)
        func consumeLineBytes(_ bytes: Data) {
            guard bytes.count > 26 else { return }
            guard let line = String(data: bytes, encoding: .utf8) else { return }
            if line.contains("Entering Sleep state") || line.contains("DarkWake") || line.contains("Wake from") {
                ring.append(line)
                if ring.count > maxMatchingLines + 256 {
                    ring.removeFirst(ring.count - maxMatchingLines)
                }
            }
        }

        let newlineByte: UInt8 = 0x0A
        let deadline = ProcessInfo.processInfo.systemUptime + max(1.0, timeout)
        var timedOut = false

        withExtendedLifetime(pipe) {
            let fd = pipe.fileHandleForReading.fileDescriptor
            while true {
                let remaining = deadline - ProcessInfo.processInfo.systemUptime
                if remaining <= 0 {
                    timedOut = true
                    break
                }
                var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
                let pollMs = max(1, Int32(min(remaining, 1.0) * 1000.0))
                let ready = Darwin.poll(&pfd, 1, pollMs)
                if ready < 0 {
                    if errno == EINTR { continue }
                    break
                }
                if ready == 0 {
                    continue
                }

                var eof = false
                var readFailed = false
                autoreleasepool {
                    let n = Darwin.read(fd, &readBuffer, chunkSize)
                    if n == 0 {
                        eof = true
                        return
                    }
                    if n < 0 {
                        if errno == EINTR { return }
                        readFailed = true
                        return
                    }
                    remainder.append(contentsOf: readBuffer[0..<n])
                    var searchStart = remainder.startIndex
                    while let nlIndex = remainder[searchStart...].firstIndex(of: newlineByte) {
                        if nlIndex > searchStart {
                            consumeLineBytes(remainder[searchStart..<nlIndex])
                        }
                        searchStart = remainder.index(after: nlIndex)
                    }
                    if searchStart > remainder.startIndex {
                        remainder.removeSubrange(remainder.startIndex..<searchStart)
                    }
                    // Guard against pathological ultra-long non-newline lines
                    if remainder.count > 256 * 1024 {
                        remainder.removeAll(keepingCapacity: false)
                    }
                }
                if eof || readFailed { break }
            }
        }

        if timedOut {
            terminateAndReap(process)
            return nil
        }
        if !remainder.isEmpty {
            consumeLineBytes(remainder)
        }

        guard waitForExit(process, deadline: max(deadline, ProcessInfo.processInfo.systemUptime + 1.0)) else {
            return nil
        }
        guard process.terminationStatus == 0 else { return nil }
        if ring.count > maxMatchingLines {
            ring.removeFirst(ring.count - maxMatchingLines)
        }
        return ring.joined(separator: "\n")
    }

    /// Reads `kern.sleeptime` / `kern.waketime`. Returns nil if either sysctl is unavailable,
    /// in which case the caller never reuses a cached log.
    static func currentPowerCycleStamp() -> PowerCycleStamp? {
        func micros(_ name: String) -> Int64? {
            var tv = timeval()
            var size = MemoryLayout<timeval>.stride
            guard sysctlbyname(name, &tv, &size, nil, 0) == 0 else { return nil }
            return Int64(tv.tv_sec) * 1_000_000 + Int64(tv.tv_usec)
        }
        guard let sleep = micros("kern.sleeptime"), let wake = micros("kern.waketime") else { return nil }
        return PowerCycleStamp(sleepMicros: sleep, wakeMicros: wake)
    }

    private static func runPmset(
        _ args: [String],
        timeout: TimeInterval = assertionsSubprocessTimeoutSeconds
    ) -> String? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
        process.arguments = args
        var env = ProcessInfo.processInfo.environment
        env["LC_ALL"] = "C"
        process.environment = env

        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice

        do {
            try process.run()
        } catch {
            return nil
        }

        let deadline = ProcessInfo.processInfo.systemUptime + max(1.0, timeout)
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        var timedOut = false

        withExtendedLifetime(pipe) {
            let fd = pipe.fileHandleForReading.fileDescriptor
            while true {
                let remaining = deadline - ProcessInfo.processInfo.systemUptime
                if remaining <= 0 {
                    timedOut = true
                    break
                }
                var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
                let pollMs = max(1, Int32(min(remaining, 1.0) * 1000.0))
                let ready = Darwin.poll(&pfd, 1, pollMs)
                if ready < 0 {
                    if errno == EINTR { continue }
                    break
                }
                if ready == 0 {
                    continue
                }
                let n = Darwin.read(fd, &buffer, buffer.count)
                if n > 0 {
                    data.append(contentsOf: buffer[0..<n])
                    if data.count > 2 * 1024 * 1024 { break }
                } else if n == 0 {
                    break
                } else if errno == EINTR {
                    continue
                } else {
                    break
                }
            }
        }

        if timedOut {
            terminateAndReap(process)
            return nil
        }
        guard waitForExit(process, deadline: max(deadline, ProcessInfo.processInfo.systemUptime + 1.0)) else {
            return nil
        }
        guard process.terminationStatus == 0 else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private static func waitForExit(_ process: Process, deadline: TimeInterval) -> Bool {
        while process.isRunning && ProcessInfo.processInfo.systemUptime < deadline {
            usleep(10_000)
        }
        if process.isRunning {
            terminateAndReap(process)
            return false
        }
        process.waitUntilExit()
        return true
    }

    private static func terminateAndReap(_ process: Process) {
        if process.isRunning {
            process.terminate()
            let killDeadline = ProcessInfo.processInfo.systemUptime + 0.5
            while process.isRunning && ProcessInfo.processInfo.systemUptime < killDeadline {
                usleep(20_000)
            }
            if process.isRunning {
                _ = Darwin.kill(process.processIdentifier, SIGKILL)
            }
        }
        process.waitUntilExit()
    }
}
