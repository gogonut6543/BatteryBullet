import Foundation
import BatteryBulletCore

public enum DaemonInstallerError: Error, LocalizedError {
    case binaryNotFound(String)
    case userCancelled
    case privilegedScriptFailed(Int32, String)
    case processLaunchFailed(String)

    public var errorDescription: String? {
        switch self {
        case .binaryNotFound(let path):
            return "batterybulletd binary not found or not executable at: \(path)"
        case .userCancelled:
            return "Administrator authentication was cancelled."
        case .privilegedScriptFailed(let code, let detail):
            return "Privileged operation failed (exit \(code)): \(detail)"
        case .processLaunchFailed(let detail):
            return "Failed to launch osascript: \(detail)"
        }
    }
}

public enum DaemonInstaller {
    public static func isInstalled() -> Bool {
        FileManager.default.fileExists(atPath: BatteryBulletPaths.daemonPlistPath)
            && FileManager.default.fileExists(atPath: BatteryBulletPaths.daemonBinaryPath)
    }

    /// Generates the canonical LaunchDaemon plist XML for `com.batterybullet.daemon`.
    public static func generateLaunchDaemonPlist() -> String {
        """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0">
        <dict>
            <key>Label</key>
            <string>\(BatteryBulletPaths.daemonLabel)</string>
            <key>ProgramArguments</key>
            <array>
                <string>\(BatteryBulletPaths.daemonBinaryPath)</string>
            </array>
            <key>RunAtLoad</key>
            <true/>
            <key>KeepAlive</key>
            <true/>
            <key>ThrottleInterval</key>
            <integer>5</integer>
            <key>ProcessType</key>
            <string>Standard</string>
            <key>StandardOutPath</key>
            <string>/var/log/batterybulletd.log</string>
            <key>StandardErrorPath</key>
            <string>/var/log/batterybulletd.log</string>
        </dict>
        </plist>
        """
    }

    public static func installWithAdminPrompt(daemonBinarySource: URL) -> Result<String, Error> {
        let srcPath = daemonBinarySource.path
        guard FileManager.default.isExecutableFile(atPath: srcPath) else {
            return .failure(DaemonInstallerError.binaryNotFound(srcPath))
        }

        let stagingPlistURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("com.batterybullet.daemon.\(UUID().uuidString).plist")
        do {
            try generateLaunchDaemonPlist().write(to: stagingPlistURL, atomically: true, encoding: .utf8)
        } catch {
            return .failure(error)
        }
        defer { try? FileManager.default.removeItem(at: stagingPlistURL) }

        let label = BatteryBulletPaths.daemonLabel
        let binDst = BatteryBulletPaths.daemonBinaryPath
        let plistDst = BatteryBulletPaths.daemonPlistPath
        let sockPath = BatteryBulletPaths.privilegedSocketPath

        let shellScript = [
            "set -e",
            "mkdir -p /Library/PrivilegedHelperTools '/Library/Application Support/BatteryBullet'",
            "launchctl bootout system/\(label) 2>/dev/null || launchctl bootout system \(shellQuote(plistDst)) 2>/dev/null || true",
            "rm -f \(shellQuote(sockPath))",
            "install -m 0755 -o root -g wheel \(shellQuote(srcPath)) \(shellQuote(binDst))",
            "install -m 0644 -o root -g wheel \(shellQuote(stagingPlistURL.path)) \(shellQuote(plistDst))",
            "launchctl enable system/\(label) 2>/dev/null || true",
            "launchctl bootstrap system \(shellQuote(plistDst))",
            "launchctl kickstart -k system/\(label) 2>/dev/null || true"
        ].joined(separator: "; ")

        return runPrivilegedShellScript(
            shellScript,
            prompt: "BatteryBullet requires administrator privileges to install its privileged power-control daemon (batterybulletd)."
        ).map { _ in
            "Installed and started \(label) at \(binDst)"
        }
    }

    public static func uninstallWithAdminPrompt() -> Result<String, Error> {
        // Best-effort IPC restore before stopping the daemon so normal charging is restored immediately.
        let client = BatteryBulletIPCClient(socketPath: BatteryBulletPaths.privilegedSocketPath)
        if client.isDaemonReachable() {
            _ = client.send(.restoreDefaults, timeout: 1.5)
        }

        let label = BatteryBulletPaths.daemonLabel
        let binDst = BatteryBulletPaths.daemonBinaryPath
        let plistDst = BatteryBulletPaths.daemonPlistPath
        let sockPath = BatteryBulletPaths.privilegedSocketPath

        // Always invoke `--restore-hardware` as root before deleting the binary so normal macOS
        // charging and MagSafe LED auto mode are guaranteed restored even if IPC was unreachable.
        let shellScript = [
            "set -e",
            "launchctl bootout system/\(label) 2>/dev/null || launchctl bootout system \(shellQuote(plistDst)) 2>/dev/null || true",
            "if [ -x \(shellQuote(binDst)) ]; then \(shellQuote(binDst)) --restore-hardware 2>/dev/null || true; fi",
            "rm -f \(shellQuote(plistDst)) \(shellQuote(binDst)) \(shellQuote(sockPath))"
        ].joined(separator: "; ")

        return runPrivilegedShellScript(
            shellScript,
            prompt: "BatteryBullet requires administrator privileges to restore normal charging and uninstall batterybulletd."
        ).map { _ in
            "Restored normal charging and uninstalled \(label)"
        }
    }

    // MARK: - Helpers

    static func shellQuote(_ raw: String) -> String {
        "'" + raw.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    static func appleScriptEscape(_ raw: String) -> String {
        raw
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
    }

    private static func runPrivilegedShellScript(_ shellScript: String, prompt: String) -> Result<String, Error> {
        let escapedCmd = appleScriptEscape(shellScript)
        let escapedPrompt = appleScriptEscape(prompt)
        let script = "do shell script \"\(escapedCmd)\" with administrator privileges with prompt \"\(escapedPrompt)\""

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-e", script]

        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        do {
            try process.run()
        } catch {
            return .failure(DaemonInstallerError.processLaunchFailed(error.localizedDescription))
        }

        // Drain stdout and stderr concurrently BEFORE waitUntilExit() to prevent pipe-buffer deadlock.
        final class PipeDataBox: @unchecked Sendable {
            var data = Data()
        }
        let stderrBox = PipeDataBox()
        let errGroup = DispatchGroup()
        errGroup.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            stderrBox.data = stderrPipe.fileHandleForReading.readDataToEndOfFile()
            errGroup.leave()
        }
        let outData = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
        errGroup.wait()
        let errData = stderrBox.data

        process.waitUntilExit()

        let outStr = String(data: outData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let errStr = String(data: errData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

        if process.terminationStatus == 0 {
            return .success(outStr)
        }

        if errStr.localizedCaseInsensitiveContains("User canceled") || errStr.contains("-128") {
            return .failure(DaemonInstallerError.userCancelled)
        }

        return .failure(
            DaemonInstallerError.privilegedScriptFailed(
                process.terminationStatus,
                errStr.isEmpty ? "Unknown error" : errStr
            )
        )
    }
}
