import Foundation
import UserNotifications
import BatteryBulletCore

/// Rate-limited native macOS UserNotifications manager for BatteryBullet v2.0.
/// Safely no-ops when executed outside an `.app` bundle (e.g. headless CLI/snapshot rendering).
public final class SmartNotificationManager: NSObject, @unchecked Sendable, UNUserNotificationCenterDelegate {
    public static let shared = SmartNotificationManager()

    private enum CategoryKey {
        static let throttledCable = "throttled-cable"
        static let heatGuard = "heat-guard"
        static let runawayHog = "runaway-hog"
        static let travelTopUp = "travel-topup"
        static let lowDeviceBattery = "low-device-battery"
        static let testAlert = "test-alert"
    }

    /// Cooldown durations per alert category to guarantee BatteryBullet never spams the user.
    private enum Cooldown {
        static let throttledCable: TimeInterval = 30 * 60   // 30 minutes
        static let heatGuard: TimeInterval = 20 * 60        // 20 minutes
        static let runawayHog: TimeInterval = 20 * 60       // 20 minutes
        static let travelTopUp: TimeInterval = 30 * 60      // 30 minutes
        static let lowDeviceBattery: TimeInterval = 30 * 60 // 30 minutes
    }

    private let lock = NSLock()
    private var lastAlertTimestamps: [String: Date] = [:]
    private var hasRequestedAuthorization: Bool = false
    private var hasConfiguredDelegate: Bool = false

    private override init() {
        super.init()
    }

    // MARK: - Safe Bundle Guard

    /// Only access `UNUserNotificationCenter.current()` when running inside a real `.app` bundle
    /// with a valid bundle identifier — otherwise macOS throws an uncatchable Objective-C exception.
    private var isNotificationCenterAvailable: Bool {
        guard let bundleID = Bundle.main.bundleIdentifier, !bundleID.isEmpty else {
            return false
        }
        return Bundle.main.bundlePath.hasSuffix(".app")
    }

    private func notificationCenterIfAvailable() -> UNUserNotificationCenter? {
        guard isNotificationCenterAvailable else { return nil }
        let center = UNUserNotificationCenter.current()
        lock.lock()
        let needsDelegate = !hasConfiguredDelegate
        if needsDelegate {
            hasConfiguredDelegate = true
        }
        lock.unlock()
        if needsDelegate {
            center.delegate = self
        }
        return center
    }

    // MARK: - Public API

    /// Requests banner + sound notification permission once when running inside `BatteryBullet.app`.
    public func requestAuthorizationIfNeeded() {
        guard let center = notificationCenterIfAvailable() else { return }

        lock.lock()
        let alreadyRequested = hasRequestedAuthorization
        if !alreadyRequested {
            hasRequestedAuthorization = true
        }
        lock.unlock()

        guard !alreadyRequested else { return }
        center.requestAuthorization(options: [.alert, .sound]) { _, _ in
            // Authorization outcome is evaluated dynamically by macOS when notifications are scheduled.
        }
    }

    /// Evaluates current telemetry, energy hogs, peripherals, control state, and matched profile
    /// against `prefs`, firing rate-limited native notifications when actionable anomalies occur.
    public func evaluate(
        snapshot: BatteryTelemetrySnapshot,
        hogs: [AppEnergyUsage],
        devices: [ConnectedDeviceBattery],
        prefs: NotificationPreferences,
        controlState: DaemonControlState,
        matchedProfile: AutomationProfile?,
        charger: ChargerFingerprint? = nil
    ) {
        guard prefs.enabled else { return }
        let now = Date()

        // 1. Throttled USB-C Cable / Charger Detected
        if prefs.throttledCableAlert {
            evaluateThrottledCable(snapshot: snapshot, charger: charger, now: now)
        }

        // 2. Heat Guard Paused Charging
        if prefs.heatGuardAlert {
            evaluateHeatGuard(snapshot: snapshot, controlState: controlState, now: now)
        }

        // 3. Runaway Energy Hog While On Battery
        if prefs.runawayHogAlert {
            evaluateRunawayHog(snapshot: snapshot, hogs: hogs, now: now)
        }

        // 4. Travel Ready Auto-Top-Up Triggered
        if prefs.travelTopUpAlert {
            evaluateTravelTopUp(controlState: controlState, matchedProfile: matchedProfile, now: now)
        }

        // 5. Connected Bluetooth / HID Accessory Low Battery
        if prefs.lowDeviceBatteryAlert {
            evaluateLowDeviceBattery(devices: devices, now: now)
        }
    }

    /// Sends an immediate non-rate-limited test notification so the user can verify macOS banners.
    public func sendTestAlert() {
        guard let center = notificationCenterIfAvailable() else { return }
        requestAuthorizationIfNeeded()

        let content = UNMutableNotificationContent()
        content.title = "BatteryBullet Alerts Active"
        content.subtitle = "Precision Telemetry Guard"
        content.body = "Smart alerts for throttled USB-C cables, Heat Guard, energy hogs, travel top-ups, and accessories are ready."
        content.sound = .default

        let request = UNNotificationRequest(
            identifier: "com.batterybullet.\(CategoryKey.testAlert).\(UUID().uuidString)",
            content: content,
            trigger: nil
        )
        center.add(request, withCompletionHandler: nil)
    }

    /// Clears internal per-category cooldown timestamps.
    public func resetCooldowns() {
        lock.lock()
        lastAlertTimestamps.removeAll()
        lock.unlock()
    }

    // MARK: - Alert Evaluators

    private func evaluateThrottledCable(
        snapshot: BatteryTelemetrySnapshot,
        charger: ChargerFingerprint?,
        now: Date
    ) {
        guard snapshot.isExternalConnected, snapshot.adapter.isConnected else { return }

        let ratedWatts = charger?.ratedWatts ?? snapshot.adapter.ratedWatts
        let negotiatedWatts: Double = {
            if let c = charger, c.negotiatedWatts > 0.1 {
                return c.negotiatedWatts
            }
            return snapshot.adapter.negotiatedVoltageVolts * snapshot.adapter.negotiatedCurrentAmps
        }()

        let isThrottledByMetrics = ratedWatts >= 45
            && negotiatedWatts > 0.5
            && negotiatedWatts < Double(ratedWatts) * 0.5
        let isThrottled = (charger?.isCableThrottled == true) || isThrottledByMetrics

        guard isThrottled else { return }

        let signatureKey = charger?.signature ?? "\(snapshot.adapter.adapterID)-\(ratedWatts)"
        let cooldownKey = "\(CategoryKey.throttledCable):\(signatureKey)"
        guard shouldFire(key: cooldownKey, cooldown: Cooldown.throttledCable, now: now) else { return }

        let chargerName = (charger?.customName.isEmpty == false)
            ? charger!.customName
            : (snapshot.adapter.description.isEmpty ? "\(ratedWatts)W USB-C PD" : snapshot.adapter.description)
        let detail: String
        if let reason = charger?.throttleReason, !reason.isEmpty {
            detail = "\(chargerName): \(reason). Try an e-marked 5A USB-C cable for full wattage."
        } else {
            detail = String(
                format: "%@ (%dW rated) is only negotiating %.0fW. Swap to an e-marked USB-C cable for full speed.",
                chargerName,
                ratedWatts,
                negotiatedWatts
            )
        }

        postNotification(
            identifier: "com.batterybullet.\(CategoryKey.throttledCable)",
            title: "Throttled USB-C Cable Detected",
            subtitle: String(format: "%.0fW / %dW Negotiated", negotiatedWatts, ratedWatts),
            body: detail
        )
    }

    private func evaluateHeatGuard(
        snapshot: BatteryTelemetrySnapshot,
        controlState: DaemonControlState,
        now: Date
    ) {
        guard controlState == .heatPaused else { return }
        guard shouldFire(key: CategoryKey.heatGuard, cooldown: Cooldown.heatGuard, now: now) else { return }

        let body = String(
            format: "Battery temperature reached %.1f°C. Charging is paused to protect cell longevity and will resume once cooled.",
            snapshot.thermals.batteryTempC
        )
        postNotification(
            identifier: "com.batterybullet.\(CategoryKey.heatGuard)",
            title: "Heat Guard Paused Charging",
            subtitle: String(format: "Battery at %.1f°C", snapshot.thermals.batteryTempC),
            body: body
        )
    }

    private func evaluateRunawayHog(
        snapshot: BatteryTelemetrySnapshot,
        hogs: [AppEnergyUsage],
        now: Date
    ) {
        guard !snapshot.isExternalConnected else { return }
        guard let worst = hogs
            .filter({ $0.estimatedWatts >= 6.0 && $0.estimatedMinutesSavedIfQuit >= 25 })
            .max(by: { $0.estimatedWatts < $1.estimatedWatts }) else {
            return
        }

        let normalizedName = worst.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let cooldownKey = "\(CategoryKey.runawayHog):\(normalizedName)"
        guard shouldFire(key: cooldownKey, cooldown: Cooldown.runawayHog, now: now) else { return }

        let body = String(
            format: "%@ is drawing %.1fW on battery. Quitting it could recover ~%d min of runtime.",
            worst.name,
            worst.estimatedWatts,
            worst.estimatedMinutesSavedIfQuit
        )
        postNotification(
            identifier: "com.batterybullet.\(CategoryKey.runawayHog).\(normalizedName)",
            title: "High Battery Drain: \(worst.name)",
            subtitle: String(format: "%.1fW · +%dm recoverable", worst.estimatedWatts, worst.estimatedMinutesSavedIfQuit),
            body: body
        )
    }

    private func evaluateTravelTopUp(
        controlState: DaemonControlState,
        matchedProfile: AutomationProfile?,
        now: Date
    ) {
        guard let profile = matchedProfile, profile.topUpOnMatch else { return }
        let isTravelTrigger = controlState == .toppingUp
            || profile.trigger.kind == .calendarEvent
            || profile.name.localizedCaseInsensitiveContains("travel")
        guard isTravelTrigger else { return }

        let cooldownKey = "\(CategoryKey.travelTopUp):\(profile.id.uuidString)"
        guard shouldFire(key: cooldownKey, cooldown: Cooldown.travelTopUp, now: now) else { return }

        let body = "\(profile.name) activated an automatic 100% top-up so your Mac is fully charged before departure."
        postNotification(
            identifier: "com.batterybullet.\(CategoryKey.travelTopUp)",
            title: "Travel Ready Auto-Top-Up",
            subtitle: profile.name,
            body: body
        )
    }

    private func evaluateLowDeviceBattery(
        devices: [ConnectedDeviceBattery],
        now: Date
    ) {
        for device in devices where !device.isCharging {
            guard let alertInfo = lowBatteryDetail(for: device) else { continue }
            let cooldownKey = "\(CategoryKey.lowDeviceBattery):\(device.id)"
            guard shouldFire(key: cooldownKey, cooldown: Cooldown.lowDeviceBattery, now: now) else { continue }

            postNotification(
                identifier: "com.batterybullet.\(CategoryKey.lowDeviceBattery).\(device.id)",
                title: "Low Accessory Battery",
                subtitle: "\(device.name) · \(alertInfo.percent)%",
                body: alertInfo.message
            )
        }
    }

    private func lowBatteryDetail(for device: ConnectedDeviceBattery) -> (percent: Int, message: String)? {
        if device.category == .airPods {
            var lowParts: [(String, Int)] = []
            if let l = device.leftPercent, l <= 15 { lowParts.append(("Left", l)) }
            if let r = device.rightPercent, r <= 15 { lowParts.append(("Right", r)) }
            if let c = device.casePercent, c <= 15 { lowParts.append(("Case", c)) }
            if let lowest = lowParts.min(by: { $0.1 < $1.1 }) {
                let summary = lowParts.map { "\($0.0) \($0.1)%" }.joined(separator: ", ")
                return (lowest.1, "\(device.name) is running low (\(summary)).")
            }
        }
        guard device.percent <= 15 else { return nil }
        return (device.percent, "\(device.name) is at \(device.percent)% battery.")
    }

    // MARK: - Cooldown & Delivery

    private func shouldFire(key: String, cooldown: TimeInterval, now: Date) -> Bool {
        lock.lock()
        defer { lock.unlock() }

        if let last = lastAlertTimestamps[key], now.timeIntervalSince(last) < cooldown {
            return false
        }
        lastAlertTimestamps[key] = now
        return true
    }

    private func postNotification(
        identifier: String,
        title: String,
        subtitle: String,
        body: String
    ) {
        guard let center = notificationCenterIfAvailable() else { return }
        requestAuthorizationIfNeeded()

        let content = UNMutableNotificationContent()
        content.title = title
        content.subtitle = subtitle
        content.body = body
        content.sound = .default

        let request = UNNotificationRequest(
            identifier: identifier,
            content: content,
            trigger: nil
        )
        center.add(request, withCompletionHandler: nil)
    }

    // MARK: - UNUserNotificationCenterDelegate

    public func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .sound])
    }
}
