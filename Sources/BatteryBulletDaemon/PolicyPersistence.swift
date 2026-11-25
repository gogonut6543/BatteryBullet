import Foundation
import Darwin
import BatteryBulletCore

/// Persists active `ChargePolicy`, `CoolChargeFanConfig`, and `LowPowerModePolicy`
/// to disk so settings survive daemon restarts and reboots.
final class PolicyPersistence: @unchecked Sendable {
    static let rootDirectory = URL(fileURLWithPath: "/Library/Application Support/BatteryBullet", isDirectory: true)
    static let rootPolicyURL = rootDirectory.appendingPathComponent("policy.json")
    static var userPolicyURL: URL {
        BatteryBulletPaths.appSupportDirectory.appendingPathComponent("policy.json")
    }

    let fileURL: URL
    let fanConfigURL: URL
    let lowPowerPolicyURL: URL
    private let lock = NSLock()

    init(userMode: Bool = false, customURL: URL? = nil) {
        if let customURL {
            self.fileURL = customURL
            let dir = customURL.deletingLastPathComponent()
            self.fanConfigURL = dir.appendingPathComponent("fan_control.json")
            self.lowPowerPolicyURL = dir.appendingPathComponent("low_power_policy.json")
        } else if !userMode && geteuid() == 0 {
            self.fileURL = Self.rootPolicyURL
            self.fanConfigURL = Self.rootDirectory.appendingPathComponent("fan_control.json")
            self.lowPowerPolicyURL = Self.rootDirectory.appendingPathComponent("low_power_policy.json")
        } else {
            self.fileURL = Self.userPolicyURL
            self.fanConfigURL = BatteryBulletPaths.appSupportDirectory.appendingPathComponent("fan_control.json")
            self.lowPowerPolicyURL = BatteryBulletPaths.appSupportDirectory.appendingPathComponent("low_power_policy.json")
        }
    }

    func load() -> ChargePolicy {
        lock.lock()
        defer { lock.unlock() }

        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            return ChargePolicy()
        }

        do {
            let data = try Data(contentsOf: fileURL)
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            var policy = try decoder.decode(ChargePolicy.self, from: data)
            // Sanitize persisted bounds & clear ephemeral active discharge on cold boot so
            // a reboot never starts with wall power isolated unexpectedly.
            policy.chargeLimit = min(100, max(20, policy.chargeLimit))
            policy.sailing.dropPercent = min(30, max(1, policy.sailing.dropPercent))
            policy.activeDischargeEnabled = false
            policy.dischargeTargetPercent = nil
            return policy
        } catch {
            DaemonLog.warn("Failed to decode policy at \(fileURL.path), using defaults: \(error.localizedDescription)")
            return ChargePolicy()
        }
    }

    func save(_ policy: ChargePolicy) {
        saveJSON(policy, to: fileURL, label: "policy")
    }

    func loadFanConfig() -> CoolChargeFanConfig {
        lock.lock()
        defer { lock.unlock() }

        guard FileManager.default.fileExists(atPath: fanConfigURL.path) else {
            return CoolChargeFanConfig()
        }

        do {
            let data = try Data(contentsOf: fanConfigURL)
            let decoder = JSONDecoder()
            let config = try decoder.decode(CoolChargeFanConfig.self, from: data)
            return sanitizeFanConfig(config)
        } catch {
            DaemonLog.warn("Failed to decode fan config at \(fanConfigURL.path), using defaults: \(error.localizedDescription)")
            return CoolChargeFanConfig()
        }
    }

    func saveFanConfig(_ config: CoolChargeFanConfig) {
        saveJSON(sanitizeFanConfig(config), to: fanConfigURL, label: "fan config")
    }

    func loadLowPowerPolicy() -> LowPowerModePolicy {
        lock.lock()
        defer { lock.unlock() }

        guard FileManager.default.fileExists(atPath: lowPowerPolicyURL.path) else {
            return LowPowerModePolicy()
        }

        do {
            let data = try Data(contentsOf: lowPowerPolicyURL)
            let decoder = JSONDecoder()
            let policy = try decoder.decode(LowPowerModePolicy.self, from: data)
            return LowPowerModePolicy(
                autoEnableOnBattery: policy.autoEnableOnBattery,
                batteryThresholdPercent: min(100, max(5, policy.batteryThresholdPercent)),
                autoRestoreOnAC: policy.autoRestoreOnAC
            )
        } catch {
            DaemonLog.warn("Failed to decode low power policy at \(lowPowerPolicyURL.path), using defaults: \(error.localizedDescription)")
            return LowPowerModePolicy()
        }
    }

    func saveLowPowerPolicy(_ policy: LowPowerModePolicy) {
        saveJSON(policy, to: lowPowerPolicyURL, label: "low power policy")
    }

    private func sanitizeFanConfig(_ config: CoolChargeFanConfig) -> CoolChargeFanConfig {
        var out = config
        out.targetRPM = min(7500, max(1000, out.targetRPM))
        out.triggerTempC = min(55.0, max(25.0, out.triggerTempC))
        out.releaseTempC = min(out.triggerTempC - 0.5, max(18.0, out.releaseTempC))
        out.fastChargeThresholdWatts = min(150.0, max(5.0, out.fastChargeThresholdWatts))
        return out
    }

    private func saveJSON<T: Encodable>(_ value: T, to url: URL, label: String) {
        lock.lock()
        defer { lock.unlock() }

        let parent = url.deletingLastPathComponent()
        do {
            try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true, attributes: nil)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            encoder.dateEncodingStrategy = .iso8601
            let data = try encoder.encode(value)
            try data.write(to: url, options: [.atomic])
        } catch {
            DaemonLog.warn("Failed to persist \(label) to \(url.path): \(error.localizedDescription)")
        }
    }
}
