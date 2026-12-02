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
        } catch {
            return .failure(LowPowerModeError.executionFailed(error.localizedDescription))
        }

        // Drain stderr BEFORE waitUntilExit() with a bounded monotonic timeout so a full pipe
        // buffer or wedged `pmset` process can never deadlock the daemon.
        let deadline = ProcessInfo.processInfo.systemUptime + 5.0
        var errData = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        var timedOut = false

        withExtendedLifetime(stderrPipe) {
            let fd = stderrPipe.fileHandleForReading.fileDescriptor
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
                    errData.append(contentsOf: buffer[0..<n])
                    if errData.count > 64 * 1024 { break }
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
            Self.terminateAndReap(process)
            return .failure(LowPowerModeError.executionFailed("pmset lowpowermode timed out"))
        }

        let exitDeadline = max(deadline, ProcessInfo.processInfo.systemUptime + 1.0)
        while process.isRunning && ProcessInfo.processInfo.systemUptime < exitDeadline {
            usleep(10_000)
        }
        if process.isRunning {
            Self.terminateAndReap(process)
            return .failure(LowPowerModeError.executionFailed("pmset lowpowermode hung on exit"))
        }
        process.waitUntilExit()

        if process.terminationStatus == 0 {
            lock.lock()
            recentWriteOverride = (active: enabled, expiresAt: Date().addingTimeInterval(writeGraceSeconds))
            lock.unlock()
            return .success("pmset -a lowpowermode \(flag)")
        }

        let errText = String(data: errData, encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? "exit \(process.terminationStatus)"
        return .failure(LowPowerModeError.executionFailed(errText.isEmpty ? "exit \(process.terminationStatus)" : errText))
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
