import Foundation
import BatteryBulletCore

/// Handles charge commands inside the app or CLI when no privileged daemon is running.
///
/// It works by driving macOS's own charge limiter, which needs no root for the limits the
/// System Settings slider offers (80-100%). Anything that needs more than a target percentage
/// (sailing, heat pause, calibration, MagSafe LED, limits below 80%) still needs the daemon.
public final class LocalNativeControl: @unchecked Sendable {
    public static let shared = LocalNativeControl()

    private static let previousLimitKey = "BatteryBullet.local.limitBeforeTopUp"
    private static let needsDaemon = "needs the privileged daemon (BatteryBullet Settings -> General, Dashboard -> System & Daemon, or 'bb daemon install')"

    private let limiter: NativeLimiting
    private let defaults: UserDefaults
    private let readTelemetry: @Sendable () -> BatteryTelemetrySnapshot?
    private let readCapabilities: @Sendable () -> SMCCapabilities
    private let lock = NSLock()
    private var lastAction = "Using the macOS charge limit (no daemon)"

    public init(
        limiter: NativeLimiting = NativeChargeLimit.shared,
        defaults: UserDefaults = .standard,
        readTelemetry: (@Sendable () -> BatteryTelemetrySnapshot?)? = nil,
        readCapabilities: (@Sendable () -> SMCCapabilities)? = nil
    ) {
        self.limiter = limiter
        self.defaults = defaults
        if let readTelemetry, let readCapabilities {
            self.readTelemetry = readTelemetry
            self.readCapabilities = readCapabilities
        } else {
            let provider = HardwareTelemetryProvider()
            let controller = SMCHardwareController()
            self.readTelemetry = readTelemetry ?? { provider.readSnapshot() }
            self.readCapabilities = readCapabilities ?? { controller.capabilities() }
        }
    }

    public var isAvailable: Bool { limiter.isSupported }

    /// Returns nil when this Mac has no built-in limiter, so the caller reports "daemon not running".
    public func handle(_ command: DaemonCommand) -> DaemonResponse? {
        guard limiter.isSupported else { return nil }
        lock.lock()
        defer { lock.unlock() }

        switch command {
        case .ping:
            return DaemonResponse(ok: true, message: "pong (macOS charge limit, no daemon)")

        case .getStatus:
            finishTopUpIfFull()
            return DaemonResponse(ok: true, message: "ok", status: status())

        case .setLimit(let percent):
            return applyTarget(percent, clearPreviousLimitOnSuccess: true)

        case .setPolicy(let policy):
            return applyTarget(policy.isEnabled ? policy.chargeLimit : 100, clearPreviousLimitOnSuccess: true)

        case .startTopUp:
            let current = limiter.currentState()?.effectiveLimit ?? 100
            if current < 100 {
                defaults.set(current, forKey: Self.previousLimitKey)
            }
            return applyTarget(100, successPrefix: "Top-Up started")

        case .cancelTopUp:
            let previous = defaults.integer(forKey: Self.previousLimitKey)
            guard previous > 0 else {
                defaults.removeObject(forKey: Self.previousLimitKey)
                return DaemonResponse(ok: true, message: "No Top-Up in progress", status: status())
            }
            return applyTarget(previous, successPrefix: "Top-Up cancelled", clearPreviousLimitOnSuccess: true)

        case .startDischarge(let targetPercent):
            // macOS drains down to a lowered limit by itself, so a discharge is just a lower target.
            let current = limiter.currentState()?.effectiveLimit ?? 100
            return applyTarget(targetPercent ?? current, successPrefix: "Draining to target")

        case .restoreDefaults:
            return applyTarget(100, successPrefix: "Restored normal charging", clearPreviousLimitOnSuccess: true)

        case .stopDischarge:
            return DaemonResponse(ok: true, message: "Nothing to stop: macOS holds the limit itself", status: status())

        case .setSailing(let enabled, _):
            return enabled ? unsupported("Sailing") : DaemonResponse(ok: true, message: "Sailing is off", status: status())

        case .setHeatProtection(let enabled, _, _):
            return enabled ? unsupported("Heat Guard") : DaemonResponse(ok: true, message: "Heat Guard is off", status: status())

        case .setManualPause(let paused):
            return paused ? unsupported("Pause Charge") : DaemonResponse(ok: true, message: "Charging is not paused", status: status())

        case .setMagSafeLED(let mode):
            return mode == .auto
                ? DaemonResponse(ok: true, message: "MagSafe LED is automatic", status: status())
                : unsupported("MagSafe LED control")

        case .startCalibration:
            return unsupported("Calibration")

        case .cancelCalibration:
            return DaemonResponse(ok: true, message: "No calibration running", status: status())

        case .setFanControl(let config):
            return config.enabled
                ? unsupported("Cool-Charge fan control")
                : DaemonResponse(ok: true, message: "Cool-Charge fan control is off", status: status())

        case .setLowPowerPolicy(let policy):
            return policy.autoEnableOnBattery
                ? unsupported("Automatic Low Power Mode")
                : DaemonResponse(ok: true, message: "Auto Low Power Mode is off", status: status())
        }
    }

    // MARK: - Helpers

    private func applyTarget(
        _ target: Int,
        successPrefix: String? = nil,
        clearPreviousLimitOnSuccess: Bool = false
    ) -> DaemonResponse {
        let result = limiter.apply(target: target)
        cachedState = nil
        switch result {
        case .success(let detail):
            if clearPreviousLimitOnSuccess {
                defaults.removeObject(forKey: Self.previousLimitKey)
            }
            let message = successPrefix.map { "\($0): \(detail)" } ?? detail
            lastAction = message
            return DaemonResponse(ok: true, message: message, status: status())
        case .failure(let error):
            lastAction = "Failed: \(error.localizedDescription)"
            return DaemonResponse(ok: false, message: error.localizedDescription, status: status())
        }
    }

    private func unsupported(_ feature: String) -> DaemonResponse {
        DaemonResponse(ok: false, message: "\(feature) \(Self.needsDaemon)", status: status())
    }

    /// Without a daemon nothing else ends a Top-Up, so put the old limit back once the battery is full.
    private func finishTopUpIfFull() {
        let previous = defaults.integer(forKey: Self.previousLimitKey)
        guard previous > 0, let telemetry = freshTelemetry() else { return }
        guard telemetry.isFullyCharged || telemetry.stateOfCharge >= 100 else { return }
        if case .success(let detail) = limiter.apply(target: previous) {
            defaults.removeObject(forKey: Self.previousLimitKey)
            cachedState = nil
            lastAction = "Top-Up finished: \(detail)"
        }
    }

    /// Status is polled about once a second; avoid re-reading the hardware that often.
    private var cachedTelemetry: (value: BatteryTelemetrySnapshot?, at: Date)?
    private var cachedState: (value: NativeLimitState?, at: Date)?
    private static let cacheLifetime: TimeInterval = 2.0

    private func freshTelemetry() -> BatteryTelemetrySnapshot? {
        if let cached = cachedTelemetry, Date().timeIntervalSince(cached.at) < Self.cacheLifetime {
            return cached.value
        }
        let value = readTelemetry()
        cachedTelemetry = (value, Date())
        return value
    }

    private func freshState() -> NativeLimitState? {
        if let cached = cachedState, Date().timeIntervalSince(cached.at) < Self.cacheLifetime {
            return cached.value
        }
        let value = limiter.currentState()
        cachedState = (value, Date())
        return value
    }

    private func status() -> DaemonStatus {
        let native = freshState()
        let limit = native?.effectiveLimit ?? 100
        let telemetry = freshTelemetry()
        let toppingUp = defaults.integer(forKey: Self.previousLimitKey) > 0 && limit >= 100

        // Only what is really in force: a limit. Everything else needs the daemon.
        var policy = ChargePolicy()
        policy.isEnabled = limit < 100 || toppingUp
        policy.chargeLimit = toppingUp ? defaults.integer(forKey: Self.previousLimitKey) : limit
        policy.sailing.enabled = false
        policy.heatProtection.enabled = false
        policy.topUpActive = toppingUp
        policy.activeDischargeEnabled = false
        policy.dischargeTargetPercent = nil
        policy.manualChargePaused = false
        policy.magSafeLED = .auto

        return DaemonStatus(
            daemonVersion: "2.0.0 (no daemon)",
            isRunningAsRoot: false,
            isConnectedToHardware: true,
            uptimeSeconds: 0,
            controlState: Self.controlState(limit: limit, toppingUp: toppingUp, telemetry: telemetry),
            activePolicy: policy,
            calibration: CalibrationState(),
            lastHardwareAction: lastAction,
            lastError: nil,
            latestTelemetry: telemetry,
            smcCapabilities: readCapabilities()
        )
    }

    public static func controlState(
        limit: Int,
        toppingUp: Bool,
        telemetry: BatteryTelemetrySnapshot?
    ) -> DaemonControlState {
        guard let battery = telemetry else { return .monitoringOnly }
        if !battery.isExternalConnected { return .onBattery }
        if toppingUp { return .toppingUp }
        if battery.isCharging { return .chargingToLimit }
        if limit < 100 && battery.stateOfCharge > limit + 1 { return .discharging }
        return limit < 100 ? .holdingAtLimit : .chargingToLimit
    }
}
