import Foundation
import Darwin
import BatteryBulletCore

/// Persists active `ChargePolicy` to disk so settings survive daemon restarts and reboots.
final class PolicyPersistence: @unchecked Sendable {
    static let rootPolicyURL = URL(fileURLWithPath: "/Library/Application Support/BatteryBullet/policy.json")
    static var userPolicyURL: URL {
        BatteryBulletPaths.appSupportDirectory.appendingPathComponent("policy.json")
    }

    let fileURL: URL
    private let lock = NSLock()

    init(userMode: Bool = false, customURL: URL? = nil) {
        if let customURL {
            self.fileURL = customURL
        } else if !userMode && geteuid() == 0 {
            self.fileURL = Self.rootPolicyURL
        } else {
            self.fileURL = Self.userPolicyURL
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
        lock.lock()
        defer { lock.unlock() }

        let parent = fileURL.deletingLastPathComponent()
        do {
            try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true, attributes: nil)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            encoder.dateEncodingStrategy = .iso8601
            let data = try encoder.encode(policy)
            try data.write(to: fileURL, options: [.atomic])
        } catch {
            DaemonLog.warn("Failed to persist policy to \(fileURL.path): \(error.localizedDescription)")
        }
    }
}
