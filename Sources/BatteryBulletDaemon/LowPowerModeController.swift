import Foundation
import Darwin
import BatteryBulletCore
import BatteryBulletIPC

/// Reads and toggles macOS Low Power Mode via `/usr/bin/pmset`.
/// Reading works unprivileged; toggling requires root (`geteuid() == 0`).
final class LowPowerModeController: @unchecked Sendable {
    private let lock = NSLock()
    private var cachedActive: Bool = false
    private var lastReadAt: Date = .distantPast
    private let cacheTTL: TimeInterval = 5.0

    func readSystemLowPowerMode(forceRefresh: Bool = false) -> Bool {
        lock.lock()
        let now = Date()
        if !forceRefresh && now.timeIntervalSince(lastReadAt) < cacheTTL {
            let value = cachedActive
            lock.unlock()
            return value
        }
        lock.unlock()

        let parsed = runPmset(arguments: ["-g"]).flatMap { output in
            LowPowerModeEngine.parsePmsetLowPowerMode(output: output)
        }

        lock.lock()
        if let parsed {
            cachedActive = parsed
        }
        lastReadAt = Date()
        let result = cachedActive
        lock.unlock()
        return result
    }

    func setSystemLowPowerMode(_ enabled: Bool) -> Result<String, Error> {
        guard geteuid() == 0 else {
            return .failure(LowPowerModeError.notPrivileged)
        }
        let flag = enabled ? "1" : "0"
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
        process.arguments = ["-a", "lowpowermode", flag]

        let stderrPipe = Pipe()
        process.standardOutput = FileHandle.nullDevice
        process.standardError = stderrPipe

        do {
            try process.run()
            process.waitUntilExit()
        } catch {
            return .failure(LowPowerModeError.executionFailed(error.localizedDescription))
        }

        if process.terminationStatus == 0 {
            lock.lock()
            cachedActive = enabled
            lastReadAt = Date()
            lock.unlock()
            return .success("pmset -a lowpowermode \(flag)")
        }

        let errData = stderrPipe.fileHandleForReading.readDataToEndOfFile()
        let errText = String(data: errData, encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? "exit \(process.terminationStatus)"
        return .failure(LowPowerModeError.executionFailed(errText))
    }

    private func runPmset(arguments: [String]) -> String? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
        process.arguments = arguments

        let stdoutPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = FileHandle.nullDevice

        do {
            try process.run()
            let data = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            guard process.terminationStatus == 0 else { return nil }
            return String(data: data, encoding: .utf8)
        } catch {
            return nil
        }
    }
}

enum LowPowerModeError: Error, LocalizedError {
    case notPrivileged
    case executionFailed(String)

    var errorDescription: String? {
        switch self {
        case .notPrivileged:
            return "Toggling macOS Low Power Mode requires the privileged daemon (root)"
        case .executionFailed(let detail):
            return "pmset lowpowermode failed: \(detail)"
        }
    }
}
