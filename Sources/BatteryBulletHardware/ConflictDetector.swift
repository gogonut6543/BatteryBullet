import Foundation
import AppKit
import CSMCKit
import BatteryBulletCore

/// Detects conflicting third-party battery managers (AlDente, BatFi, batt) and active macOS / SMC charge limits.
public final class ConflictDetector: @unchecked Sendable {
    private let smcController: SMCHardwareController
    private let iokitReader: IOKitBatteryReader

    public init(
        smcController: SMCHardwareController = SMCHardwareController(),
        iokitReader: IOKitBatteryReader = IOKitBatteryReader()
    ) {
        self.smcController = smcController
        self.iokitReader = iokitReader
    }

    public func detectConflicts() -> [ConflictItem] {
        var items: [ConflictItem] = []
        let runningNames = Self.collectRunningProcessNames()
        let fm = FileManager.default

        // 1. AlDente / AlDente Pro
        let aldentePlists = [
            "/Library/LaunchDaemons/com.apphousekitchen.aldente-pro.helper.plist",
            "/Library/LaunchDaemons/com.davidwernhart.Helper.plist"
        ]
        let aldenteHelpers = [
            "/Library/PrivilegedHelperTools/com.apphousekitchen.aldente-pro.helper",
            "/Library/PrivilegedHelperTools/com.davidwernhart.Helper"
        ]
        let aldenteApps = [
            "/Applications/AlDente.app",
            "\(NSHomeDirectory())/Applications/AlDente.app"
        ]
        let foundAldentePlists = aldentePlists.filter { fm.fileExists(atPath: $0) }
        let foundAldenteHelpers = aldenteHelpers.filter { fm.fileExists(atPath: $0) }
        let foundAldenteApps = aldenteApps.filter { fm.fileExists(atPath: $0) }
        let aldenteRunning = runningNames.contains { name in
            let lower = name.lowercased()
            return lower.contains("aldente") || lower.contains("com.apphousekitchen") || lower.contains("davidwernhart.helper")
        }

        if aldenteRunning || !foundAldentePlists.isEmpty || !foundAldenteHelpers.isEmpty || !foundAldenteApps.isEmpty {
            var details: [String] = []
            if aldenteRunning { details.append("process currently running") }
            if !foundAldentePlists.isEmpty { details.append("helper LaunchDaemon installed (\(foundAldentePlists.joined(separator: ", ")))") }
            if !foundAldenteApps.isEmpty { details.append("app installed (\(foundAldenteApps.joined(separator: ", ")))") }

            let primaryPlist = foundAldentePlists.first ?? "/Library/LaunchDaemons/com.apphousekitchen.aldente-pro.helper.plist"
            let severity: ConflictSeverity = (aldenteRunning || !foundAldentePlists.isEmpty) ? .high : .medium
            items.append(ConflictItem(
                id: "conflict.aldente",
                name: "AlDente / AlDente Pro",
                detail: "AlDente detected: \(details.joined(separator: "; ")). Competing SMC charge-limit helpers can overwrite BatteryBullet's settings.",
                remediation: "Quit AlDente and unload its privileged helper: sudo launchctl bootout system \(primaryPlist)",
                severity: severity,
                isRunning: aldenteRunning
            ))
        }

        // 2. BatFi
        let batfiPlists = [
            "/Library/LaunchDaemons/software.micropixels.BatFi.Helper.plist"
        ]
        let batfiApps = [
            "/Applications/BatFi.app",
            "\(NSHomeDirectory())/Applications/BatFi.app"
        ]
        let foundBatfiPlists = batfiPlists.filter { fm.fileExists(atPath: $0) }
        let foundBatfiApps = batfiApps.filter { fm.fileExists(atPath: $0) }
        let batfiRunning = runningNames.contains { $0.lowercased().contains("batfi") }

        if batfiRunning || !foundBatfiPlists.isEmpty || !foundBatfiApps.isEmpty {
            items.append(ConflictItem(
                id: "conflict.batfi",
                name: "BatFi",
                detail: "BatFi battery controller detected (\(batfiRunning ? "running" : "installed")). Concurrent SMC writes will conflict with BatteryBullet.",
                remediation: "Quit BatFi and disable its background helper in BatFi Settings or System Settings → Login Items.",
                severity: (batfiRunning || !foundBatfiPlists.isEmpty) ? .high : .medium,
                isRunning: batfiRunning
            ))
        }

        // 3. batt CLI daemon
        let battPaths = [
            "/Library/LaunchDaemons/cc.chlc.batt.plist",
            "/Library/LaunchDaemons/com.charlie0129.batt.plist",
            "/opt/homebrew/var/run/batt.sock",
            "/var/run/batt.sock"
        ]
        let foundBattPaths = battPaths.filter { fm.fileExists(atPath: $0) }
        let battRunning = runningNames.contains { $0.lowercased() == "batt" }

        if battRunning || !foundBattPaths.isEmpty {
            items.append(ConflictItem(
                id: "conflict.batt",
                name: "batt CLI Daemon",
                detail: "batt CLI daemon detected (\(battRunning ? "running" : foundBattPaths.joined(separator: ", "))).",
                remediation: "Stop batt daemon before enabling BatteryBullet control: sudo brew services stop batt (or sudo batt uninstall).",
                severity: .high,
                isRunning: battRunning
            ))
        }

        // 4. Active hardware SMC charge limit (CHLT) / macOS Optimized Battery Charging
        let chltLimit = smcController.readHardwareChargeLimit()
        let iokit = iokitReader.readBattery()
        let ncr = iokit?.notChargingReasonRaw ?? 0
        let macOSOptimizedActive = (ncr & 0x0000_1000) != 0 || Self.isMacOSOptimizedChargingEnabled()

        // When BatteryBullet drives the macOS limiter itself, an active limit is ours, not a conflict.
        let limitIsOurs = smcController.capabilities().chargeInhibitBackend == .nativeLimit

        if let limit = chltLimit, limit < 100, !limitIsOurs {
            items.append(ConflictItem(
                id: "conflict.smc_chlt_limit",
                name: "Active SMC Hardware Charge Limit (\(limit)%)",
                detail: "AppleSMC key CHLT currently enforces a \(limit)% charge limit (NotChargingReason=0x\(String(format: "%llx", ncr))). This is set by macOS Battery Health / Optimized Charging or an external helper.",
                remediation: "Disable macOS Optimized Battery Charging in System Settings → Battery → Battery Health (ⓘ) if you want BatteryBullet to control limits exclusively.",
                severity: .medium,
                isRunning: true
            ))
        } else if macOSOptimizedActive {
            items.append(ConflictItem(
                id: "conflict.macos_optimized_charging",
                name: "macOS Optimized Battery Charging",
                detail: "macOS Optimized Battery Charging is enabled and may pause charging at 80% independently of BatteryBullet.",
                remediation: "Open System Settings → Battery → Battery Health (ⓘ) and turn off Optimized Battery Charging.",
                severity: .info,
                isRunning: (ncr & 0x0000_1000) != 0
            ))
        }

        // Sort high -> medium -> info
        items.sort { severityRank($0.severity) < severityRank($1.severity) }
        return items
    }

    private func severityRank(_ s: ConflictSeverity) -> Int {
        switch s {
        case .high: return 0
        case .medium: return 1
        case .info: return 2
        }
    }

    private static func collectRunningProcessNames() -> Set<String> {
        var names = Set<String>()
        for app in NSWorkspace.shared.runningApplications {
            if let name = app.localizedName { names.insert(name) }
            if let bid = app.bundleIdentifier { names.insert(bid) }
            if let exec = app.executableURL?.lastPathComponent { names.insert(exec) }
        }

        var rawPtr: UnsafeMutablePointer<BBProcUsageSample>?
        let count = bb_proc_sample_all(&rawPtr)
        if count > 0, let ptr = rawPtr {
            defer { bb_proc_free_samples(ptr) }
            for i in 0..<count {
                let s = withUnsafeBytes(of: ptr[i].name) { buf -> String in
                    let bytes = buf.prefix { $0 != 0 }
                    return String(bytes: bytes, encoding: .utf8) ?? ""
                }
                if !s.isEmpty { names.insert(s) }
            }
        }
        return names
    }

    private static func isMacOSOptimizedChargingEnabled() -> Bool {
        // Check macOS SmartCharging preference domain if readable
        if let defaults = UserDefaults(suiteName: "com.apple.smartcharging.topoffprotection") {
            if defaults.object(forKey: "enabled") != nil {
                return defaults.bool(forKey: "enabled")
            }
        }
        return false
    }
}
