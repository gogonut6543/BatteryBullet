import Foundation
import UserNotifications
import BatteryBulletCore

/// Rate-limited native macOS UserNotifications manager for BatteryBullet v2.0.
/// Safely no-ops when executed outside an `.app` bundle (e.g. headless CLI/snapshot rendering)
/// and fast-paths with zero heap allocations when alerts are disabled or inside cooldown.
public final class SmartNotificationManager: NSObject, @unchecked Sendable, UNUserNotificationCenterDelegate {
    public static let shared = SmartNotificationManager()

    private enum CooldownKey: Hashable {
        case throttledCable(String)
        case heatGuard
        case runawayHog(String)
        case travelTopUp(UUID)
        case lowDeviceBattery(String)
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
    private let isNotificationCenterAvailable: Bool
    private var lastAlertTimes: [CooldownKey: CFAbsoluteTime] = [:]
    private var lastHeatGuardTime: CFAbsoluteTime = 0
    private var lastAnyCableTime: CFAbsoluteTime = 0
    private var hasRequestedAuthorization: Bool = false
    private var hasConfiguredDelegate: Bool = false

    private override init() {
        let bundleID = Bundle.main.bundleIdentifier
        self.isNotificationCenterAvailable = (bundleID != nil && !(bundleID?.isEmpty ?? true))
            && Bundle.main.bundlePath.hasSuffix(".app")
        super.init()
    }

    // MARK: - Safe Bundle Guard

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
    /// Zero-allocation fast-path when disabled, no trigger applies, or cooldowns are active.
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

        // Cheap O(1) pre-checks before touching clocks, locks, or strings
        let checkCable = prefs.throttledCableAlert && snapshot.isExternalConnected && snapshot.adapter.isConnected
        let checkHeat = prefs.heatGuardAlert && controlState == .heatPaused
        let checkHog = prefs.runawayHogAlert && !snapshot.isExternalConnected && !hogs.isEmpty
        let checkTravel = prefs.travelTopUpAlert && (matchedProfile?.topUpOnMatch == true)
        let checkDevices = prefs.lowDeviceBatteryAlert && !devices.isEmpty

        guard checkCable || checkHeat || checkHog || checkTravel || checkDevices else { return }

        let now = CFAbsoluteTimeGetCurrent()

        if checkCable {
            evaluateThrottledCable(snapshot: snapshot, charger: charger, now: now)
        }
        if checkHeat {
            evaluateHeatGuard(snapshot: snapshot, now: now)
        }
        if checkHog {
            evaluateRunawayHog(hogs: hogs, now: now)
        }
        if checkTravel, let profile = matchedProfile {
            evaluateTravelTopUp(controlState: controlState, profile: profile, now: now)
        }
        if checkDevices {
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
            identifier: "com.batterybullet.test-alert.\(UUID().uuidString)",
            content: content,
            trigger: nil
        )
        center.add(request, withCompletionHandler: nil)
    }

    /// Clears internal per-category cooldown timestamps.
    public func resetCooldowns() {
        lock.lock()
        lastAlertTimes.removeAll(keepingCapacity: false)
        lastHeatGuardTime = 0
        lastAnyCableTime = 0
        lock.unlock()
    }

    // MARK: - Alert Evaluators

    private func evaluateThrottledCable(
        snapshot: BatteryTelemetrySnapshot,
        charger: ChargerFingerprint?,
        now: CFAbsoluteTime
    ) {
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

        // Fast-path skip if we already alerted for a throttled cable and no distinct charger signature changed
        let signatureKey: String
        if let sig = charger?.signature {
            signatureKey = sig
        } else {
            lock.lock()
            let recentUnnamed = (lastAnyCableTime > 0 && (now - lastAnyCableTime) < Cooldown.throttledCable)
            lock.unlock()
            if recentUnnamed { return }
            signatureKey = "\(snapshot.adapter.adapterID)-\(ratedWatts)"
        }

        guard shouldFire(key: .throttledCable(signatureKey), cooldown: Cooldown.throttledCable, now: now) else {
            return
        }
        lock.lock()
        lastAnyCableTime = now
        lock.unlock()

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
            identifier: "com.batterybullet.throttled-cable",
            title: "Throttled USB-C Cable Detected",
            subtitle: String(format: "%.0fW / %dW Negotiated", negotiatedWatts, ratedWatts),
            body: detail
        )
    }

    private func evaluateHeatGuard(
        snapshot: BatteryTelemetrySnapshot,
        now: CFAbsoluteTime
    ) {
        lock.lock()
        if lastHeatGuardTime > 0 && (now - lastHeatGuardTime) < Cooldown.heatGuard {
            lock.unlock()
            return
        }
        lastHeatGuardTime = now
        lock.unlock()

        let body = String(
            format: "Battery temperature reached %.1f°C. Charging is paused to protect cell longevity and will resume once cooled.",
            snapshot.thermals.batteryTempC
        )
        postNotification(
            identifier: "com.batterybullet.heat-guard",
            title: "Heat Guard Paused Charging",
            subtitle: String(format: "Battery at %.1f°C", snapshot.thermals.batteryTempC),
            body: body
        )
    }

    private func evaluateRunawayHog(
        hogs: [AppEnergyUsage],
        now: CFAbsoluteTime
    ) {
        // Zero-allocation single linear scan for worst qualifying energy hog
        var worst: AppEnergyUsage? = nil
        for hog in hogs {
            if hog.estimatedWatts >= 6.0 && hog.estimatedMinutesSavedIfQuit >= 25 {
                if let current = worst {
                    if hog.estimatedWatts > current.estimatedWatts {
                        worst = hog
                    }
                } else {
                    worst = hog
                }
            }
        }
        guard let worst else { return }

        let normalizedName = worst.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard shouldFire(key: .runawayHog(normalizedName), cooldown: Cooldown.runawayHog, now: now) else {
            return
        }

        let body = String(
            format: "%@ is drawing %.1fW on battery. Quitting it could recover ~%d min of runtime.",
            worst.name,
            worst.estimatedWatts,
            worst.estimatedMinutesSavedIfQuit
        )
        postNotification(
            identifier: "com.batterybullet.runaway-hog.\(normalizedName)",
            title: "High Battery Drain: \(worst.name)",
            subtitle: String(format: "%.1fW · +%dm recoverable", worst.estimatedWatts, worst.estimatedMinutesSavedIfQuit),
            body: body
        )
    }

    private func evaluateTravelTopUp(
        controlState: DaemonControlState,
        profile: AutomationProfile,
        now: CFAbsoluteTime
    ) {
        let isTravelTrigger = controlState == .toppingUp
            || profile.trigger.kind == .calendarEvent
            || profile.name.localizedCaseInsensitiveContains("travel")
        guard isTravelTrigger else { return }

        guard shouldFire(key: .travelTopUp(profile.id), cooldown: Cooldown.travelTopUp, now: now) else {
            return
        }

        let body = "\(profile.name) activated an automatic 100% top-up so your Mac is fully charged before departure."
        postNotification(
            identifier: "com.batterybullet.travel-topup",
            title: "Travel Ready Auto-Top-Up",
            subtitle: profile.name,
            body: body
        )
    }

    private func evaluateLowDeviceBattery(
        devices: [ConnectedDeviceBattery],
        now: CFAbsoluteTime
    ) {
        for device in devices where !device.isCharging {
            // Fast O(1) numeric check before checking cooldown or building strings
            let hasLowLevel: Bool
            if device.category == .airPods {
                let lowLeft = (device.leftPercent ?? 100) <= 15
                let lowRight = (device.rightPercent ?? 100) <= 15
                let lowCase = (device.casePercent ?? 100) <= 15
                hasLowLevel = lowLeft || lowRight || lowCase || device.percent <= 15
            } else {
                hasLowLevel = device.percent <= 15
            }
            guard hasLowLevel else { continue }

            guard shouldFire(key: .lowDeviceBattery(device.id), cooldown: Cooldown.lowDeviceBattery, now: now) else {
                continue
            }

            let alertInfo = lowBatteryDetail(for: device)
            postNotification(
                identifier: "com.batterybullet.low-device-battery.\(device.id)",
                title: "Low Accessory Battery",
                subtitle: "\(device.name) · \(alertInfo.percent)%",
                body: alertInfo.message
            )
        }
    }

    private func lowBatteryDetail(for device: ConnectedDeviceBattery) -> (percent: Int, message: String) {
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
        return (device.percent, "\(device.name) is at \(device.percent)% battery.")
    }

    // MARK: - Cooldown & Delivery

    private func shouldFire(key: CooldownKey, cooldown: TimeInterval, now: CFAbsoluteTime) -> Bool {
        lock.lock()
        defer { lock.unlock() }

        if let last = lastAlertTimes[key], (now - last) < cooldown {
            return false
        }
        lastAlertTimes[key] = now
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
