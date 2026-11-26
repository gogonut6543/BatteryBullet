import Foundation
import Darwin
import BatteryBulletCore

/// Reads macOS Low Power Mode in-process via `ProcessInfo.processInfo.isLowPowerModeEnabled`
/// (zero subprocess forks, <1 µs) and invokes `/usr/bin/pmset -a lowpowermode <0|1>` ONLY
/// when an actual state transition is required and running as root.
final class LowPowerModeController: @unchecked Sendable {
    private let lock = NSLock()
    /// Brief post-write grace window so an immediate read right after `pmset -a lowpowermode`
    /// reflects the new state even before Darwin posts the ProcessInfo notification.
    private var recentWriteOverride: (active: Bool, expiresAt: Date)?
    private let writeGraceSeconds: TimeInterval = 2.0

    func readSystemLowPowerMode(forceRefresh: Bool = false) -> Bool {
        if !forceRefresh {
            lock.lock()
            if let pending = recentWriteOverride, Date() < pending.expiresAt {
                let value = pending.active
                lock.unlock()
                return value
            }
            recentWriteOverride = nil
            lock.unlock()
        }
        return ProcessInfo.processInfo.isLowPowerModeEnabled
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
            recentWriteOverride = (active: enabled, expiresAt: Date().addingTimeInterval(writeGraceSeconds))
            lock.unlock()
            return .success("pmset -a lowpowermode \(flag)")
        }

        let errData = stderrPipe.fileHandleForReading.readDataToEndOfFile()
        let errText = String(data: errData, encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? "exit \(process.terminationStatus)"
        return .failure(LowPowerModeError.executionFailed(errText))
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
