import Foundation
import Darwin
import CSMCKit
import BatteryBulletCore

/// What macOS's built-in charge limiter currently reports.
public struct NativeLimitState: Sendable, Equatable {
    /// Limit shown by the System Settings slider.
    public var limit: Int
    public var enabled: Bool
    /// Limits the slider offers (80-100 in 5% steps on macOS 27).
    public var available: [Int]

    public init(limit: Int, enabled: Bool, available: [Int]) {
        self.limit = limit
        self.enabled = enabled
        self.available = available
    }

    /// The limit actually in force; 100 means "no limit".
    public var effectiveLimit: Int { enabled ? limit : 100 }
}

/// What happened to a limit that was requested without waiting for macOS to act on it.
public enum NativeLimitRequestOutcome: Sendable, Equatable {
    /// macOS shows the limit in force (or has accepted it while no charger is connected).
    case confirmed(String)
    /// The limit was written, but macOS does not show it yet. Ask again later.
    case pending(String)
}

/// Anything that can hold the battery at a target percentage on its own.
public protocol NativeLimiting: Sendable {
    var isSupported: Bool { get }
    func currentState() -> NativeLimitState?
    /// Asks the limiter to hold `target` percent (100 = no limit). Succeeds only once macOS confirms it,
    /// which can block for several seconds.
    func apply(target: Int) -> Result<String, HardwareError>
    /// Writes `target` and returns at once. A `.pending` result means the write went through but
    /// macOS has not applied it yet; poll `checkConfirmation(target:)` later to find out.
    func request(target: Int) -> Result<NativeLimitRequestOutcome, HardwareError>
    /// Checks whether macOS has confirmed `target` without issuing another write or notification.
    func checkConfirmation(target: Int) -> Result<NativeLimitRequestOutcome, HardwareError>
}

public extension NativeLimiting {
    /// Limiters that confirm immediately can rely on `apply`.
    func request(target: Int) -> Result<NativeLimitRequestOutcome, HardwareError> {
        apply(target: target).map { .confirmed($0) }
    }

    /// Default read-only confirmation check inspects `currentState()` without mutating hardware.
    func checkConfirmation(target: Int) -> Result<NativeLimitRequestOutcome, HardwareError> {
        guard isSupported else {
            return .failure(.unsupportedOnThisHardware("macOS charge limit service is unavailable"))
        }
        guard let state = currentState() else {
            return .success(.pending("macOS charge limit state is currently unavailable"))
        }
        let effective = NativeChargeLimit.resolve(target: target, available: state.available, exact: false)
        if state.effectiveLimit == effective {
            return .success(.confirmed("macOS limit confirmed at \(NativeChargeLimit.describe(effective))"))
        }
        return .success(.pending("macOS did not confirm the \(effective)% limit (slider: \(state.effectiveLimit)%)"))
    }
}

/// Drives macOS's own charge limiter (System Settings > Battery > Charge Limit).
///
/// macOS 27 locked the SMC charge-inhibit keys even for root, so this is the only way to hold a
/// limit without switching the adapter on and off. macOS enforces it itself, so it keeps working
/// through sleep, restarts, and when BatteryBullet is not running.
public final class NativeChargeLimit: NativeLimiting, @unchecked Sendable {
    public static let shared = NativeChargeLimit()

    static let fallbackAvailableLimits = [80, 85, 90, 95, 100]
    private static let confirmAttempts = 8
    private static let confirmInterval: TimeInterval = 0.4

    public init() {}

    public var isSupported: Bool { bb_native_limit_supported() }

    /// Exact targets (below 80%, or not a multiple of 5) need the root daemon on macOS 27.
    public var supportsExactTargets: Bool { bb_native_limit_exact_supported() }

    public func availableLimits() -> [Int] {
        var buffer = [Int32](repeating: 0, count: 16)
        let count = bb_native_limit_available(&buffer, Int32(buffer.count))
        guard count > 0 else { return Self.fallbackAvailableLimits }
        return buffer.prefix(Int(count)).map(Int.init).sorted()
    }

    public func currentState() -> NativeLimitState? {
        guard isSupported else { return nil }
        var limit: Int32 = 0
        var enabled = false
        guard bb_native_limit_get(&limit, &enabled, nil, 0) else { return nil }
        return NativeLimitState(limit: Int(limit), enabled: enabled, available: availableLimits())
    }

    /// The manual limit macOS has actually registered, read independently of the service we set it
    /// through. 100 when no manual limit is registered; nil when the output cannot be understood.
    public func registeredLimit() -> Int? {
        guard let targets = registeredTargets() else { return nil }
        return targets.min() ?? 100
    }

    /// Manual limits macOS is enforcing right now. Empty while on battery power: macOS only
    /// registers the limit with the power system once a charger is connected.
    public func registeredTargets() -> [Int]? {
        guard let output = Self.runPmsetBattLimit() else { return nil }
        return Self.parseRegisteredManualLimits(output)
    }

    /// How sure we are that macOS took a requested limit.
    public enum Confirmation: Equatable, Sendable {
        /// macOS is enforcing exactly this limit.
        case enforced
        /// The limiter accepted it, but nothing is registered yet (normal on battery power).
        case accepted
        /// macOS shows something else.
        case mismatch
    }

    /// Pure check so it can be tested without hardware.
    public static func confirmation(
        wanted: Int,
        registered: [Int]?,
        sliderLimit: Int?,
        usedSlider: Bool
    ) -> Confirmation {
        if let registered {
            if !registered.isEmpty {
                // Multiple active rows enforce the lowest cap; require the effective cap to match ours.
                return registered.min() == wanted ? .enforced : .mismatch
            }
            // Nothing registered (on battery, or the limiter is off).
            if usedSlider {
                return sliderLimit == wanted ? .accepted : .mismatch
            }
            // Exact targets cannot be read back through the slider; trust the saved preference
            // until a charger is connected and macOS registers it.
            return .accepted
        }
        // `pmset -g battlimit` failed or returned an unrecognized format.
        if usedSlider {
            return sliderLimit == wanted ? .accepted : .mismatch
        }
        // Exact targets have no slider fallback; never guess when `pmset` is unreadable.
        return .mismatch
    }

    /// Picks the limit to request: the exact target when allowed, otherwise the nearest one on offer.
    public static func resolve(target: Int, available: [Int], exact: Bool) -> Int {
        let wanted = min(100, max(1, target))
        if wanted >= 100 { return 100 }
        let options = available.isEmpty ? fallbackAvailableLimits : available.sorted()
        if options.contains(wanted) || exact { return wanted }
        guard let lowest = options.first else { return 100 }
        if wanted < lowest { return lowest }
        // Nearest offered value; ties go to the lower (gentler on the battery) one.
        return options.min { lhs, rhs in
            let dl = abs(lhs - wanted), dr = abs(rhs - wanted)
            return dl == dr ? lhs < rhs : dl < dr
        } ?? lowest
    }

    public func apply(target: Int) -> Result<String, HardwareError> {
        switch submit(target: target, confirmAttempts: Self.confirmAttempts) {
        case .success(.confirmed(let detail)):
            return .success(detail)
        case .success(.pending(let detail)):
            return .failure(.writeFailed(detail))
        case .failure(let error):
            return .failure(error)
        }
    }

    private static let pmsetTimeoutSeconds: TimeInterval = 5.0

    private struct ObservedConfirmation {
        let confirmation: Confirmation
        let registered: [Int]?
        let state: NativeLimitState?

        func pendingDescription(effective: Int) -> String {
            let enforced = registered.map { $0.isEmpty ? "none" : $0.map { "\($0)%" }.joined(separator: ", ") } ?? "unknown"
            let slider = state.map { "\($0.effectiveLimit)%" } ?? "unknown"
            return "macOS did not confirm the \(effective)% limit (enforcing: \(enforced); slider: \(slider))"
        }
    }

    private func observeState(wanted: Int, usesSlider: Bool) -> ObservedConfirmation {
        let registered = registeredTargets()
        let state = currentState()
        let status = Self.confirmation(
            wanted: wanted,
            registered: registered,
            sliderLimit: state?.effectiveLimit,
            usedSlider: usesSlider
        )
        return ObservedConfirmation(confirmation: status, registered: registered, state: state)
    }

    /// macOS applies an exact target on its own schedule, often ten seconds or more after it is
    /// written, and the only call that forces an immediate update resets the limit to 80%. So this
    /// writes the target, looks once, and reports `.pending` instead of waiting.
    public func request(target: Int) -> Result<NativeLimitRequestOutcome, HardwareError> {
        submit(target: target, confirmAttempts: 1)
    }

    /// Read-only confirmation check: inspects macOS's current state once without writing or
    /// posting a Darwin reload notification.
    public func checkConfirmation(target: Int) -> Result<NativeLimitRequestOutcome, HardwareError> {
        guard isSupported else {
            return .failure(.unsupportedOnThisHardware("macOS charge limit service is unavailable"))
        }
        let available = availableLimits()
        let exact = supportsExactTargets
        let effective = Self.resolve(target: target, available: available, exact: exact)
        let roundedNote = effective == min(100, max(1, target))
            ? ""
            : " (asked for \(target)%; below \(available.first ?? 80)% needs the privileged daemon)"

        let usesSlider = available.contains(effective)
        let observed = observeState(wanted: effective, usesSlider: usesSlider)
        switch observed.confirmation {
        case .enforced:
            return .success(.confirmed("macOS limit set to \(Self.describe(effective))\(roundedNote)"))
        case .accepted:
            let pending = effective < 100 ? "; it takes effect when a charger is connected" : ""
            return .success(.confirmed("macOS limit set to \(Self.describe(effective))\(pending)\(roundedNote)"))
        case .mismatch:
            return .success(.pending(observed.pendingDescription(effective: effective)))
        }
    }

    private func submit(target: Int, confirmAttempts: Int) -> Result<NativeLimitRequestOutcome, HardwareError> {
        guard isSupported else {
            return .failure(.unsupportedOnThisHardware("macOS charge limit service is unavailable"))
        }
        let available = availableLimits()
        let exact = supportsExactTargets
        let effective = Self.resolve(target: target, available: available, exact: exact)
        let roundedNote = effective == min(100, max(1, target))
            ? ""
            : " (asked for \(target)%; below \(available.first ?? 80)% needs the privileged daemon)"

        let usesSlider = available.contains(effective)

        // Nothing to do when the limit is already in place. Exact targets are only skipped once
        // macOS is visibly enforcing them, because they cannot be read back any other way.
        let before = observeState(wanted: effective, usesSlider: usesSlider)
        if before.confirmation == .enforced || (before.confirmation == .accepted && usesSlider) {
            return .success(.confirmed("macOS limit already \(Self.describe(effective))\(roundedNote)"))
        }

        var errorBuffer = [CChar](repeating: 0, count: 256)
        func failure(_ fallback: String) -> Result<NativeLimitRequestOutcome, HardwareError> {
            let detail = String(cString: errorBuffer)
            return .failure(.writeFailed(detail.isEmpty ? fallback : detail))
        }

        if usesSlider {
            // Same path the System Settings slider uses.
            if !bb_native_limit_set(Int32(effective), &errorBuffer, errorBuffer.count) {
                // Switching the limiter off is an equivalent way to reach "no limit".
                guard effective == 100, bb_native_limit_disable(&errorBuffer, errorBuffer.count) else {
                    return failure("macOS refused the \(effective)% limit")
                }
            }
        } else {
            // Only call `enableMCL:` when macOS explicitly reports the limiter is disabled;
            // on transient XPC failure (`state == nil`), avoid calling `enableMCL:` since it
            // resets the active limit to 80%.
            if before.state?.enabled == false,
               !bb_native_limit_enable(&errorBuffer, errorBuffer.count) {
                return failure("macOS refused to switch its charge limit on")
            }
            if !bb_native_limit_write_exact(Int32(effective), &errorBuffer, errorBuffer.count) {
                return failure("could not write the \(effective)% target")
            }
        }

        // Only report success once macOS itself shows the new limit.
        let attempts = max(1, confirmAttempts)
        var lastObserved: ObservedConfirmation?
        for attempt in 0..<attempts {
            let observed = observeState(wanted: effective, usesSlider: usesSlider)
            lastObserved = observed
            switch observed.confirmation {
            case .enforced:
                return .success(.confirmed("macOS limit set to \(Self.describe(effective))\(roundedNote)"))
            case .accepted:
                let pending = effective < 100 ? "; it takes effect when a charger is connected" : ""
                return .success(.confirmed("macOS limit set to \(Self.describe(effective))\(pending)\(roundedNote)"))
            case .mismatch:
                break
            }
            if attempt < attempts - 1 {
                Thread.sleep(forTimeInterval: Self.confirmInterval)
            }
        }
        let detail = lastObserved?.pendingDescription(effective: effective)
            ?? "macOS did not confirm the \(effective)% limit"
        return .success(.pending(detail))
    }

    static func describe(_ limit: Int) -> String {
        limit >= 100 ? "100% (no limit)" : "\(limit)%"
    }

    // MARK: - Reading what macOS registered

    private static func runPmsetBattLimit(timeout: TimeInterval = pmsetTimeoutSeconds) -> String? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
        process.arguments = ["-g", "battlimit"]
        var environment = ProcessInfo.processInfo.environment
        environment["LC_ALL"] = "C"
        process.environment = environment
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            return nil
        }

        let deadline = ProcessInfo.processInfo.systemUptime + max(0.5, timeout)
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
                let waitMs = max(1, Int32(min(remaining, 1.0) * 1000.0))
                let ready = Darwin.poll(&pfd, 1, waitMs)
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
                    if data.count > 256 * 1024 { break }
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

        let exitDeadline = max(deadline, ProcessInfo.processInfo.systemUptime + 1.0)
        while process.isRunning && ProcessInfo.processInfo.systemUptime < exitDeadline {
            usleep(10_000)
        }
        if process.isRunning {
            terminateAndReap(process)
            return nil
        }
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { return nil }
        return String(data: data, encoding: .utf8)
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

    /// Parses `pmset -g battlimit`. Returns the active manual limits, an empty list when none are
    /// set, or nil when the format is not recognised (never guess in that case).
    public static func parseRegisteredManualLimits(_ output: String) -> [Int]? {
        let text = output.trimmingCharacters(in: .whitespacesAndNewlines)
        if text == "No battery level limits set" { return [] }
        guard text.hasPrefix("Battery level limits:") else { return nil }

        var limits: [Int] = []
        var remainder = Substring(text)
        var sawRow = false
        while let open = remainder.firstIndex(of: "{"),
              let close = remainder[open...].firstIndex(of: "}") {
            sawRow = true
            let row = remainder[remainder.index(after: open)..<close]
            remainder = remainder[remainder.index(after: close)...]

            var fields: [String: String] = [:]
            for field in row.split(separator: ";") {
                let parts = field.split(separator: "=", maxSplits: 1)
                guard parts.count == 2 else { continue }
                let key = parts[0].trimmingCharacters(in: .whitespacesAndNewlines)
                let value = parts[1].trimmingCharacters(in: CharacterSet(charactersIn: " \t\n\""))
                fields[key] = value
            }
            guard let reason = fields["chargeSocLimitReason"],
                  let socText = fields["chargeSocLimitSoc"], let soc = Int(socText),
                  (1...100).contains(soc) else {
                return nil
            }
            if reason == "manualChargeLimit" && fields["Terminated"] == "0" {
                limits.append(soc)
            }
        }
        // "Battery level limits: ()" is a valid empty list; anything else without rows is unknown.
        if !sawRow {
            let body = text.dropFirst("Battery level limits:".count)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return body == "()" || body == "(\n)" ? [] : nil
        }
        return limits
    }
}
