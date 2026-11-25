import Foundation
import Darwin
import BatteryBulletCore
import BatteryBulletHardware
import BatteryBulletIPC

/// Daemon-side coordinator bridging the pure deterministic `BatteryBulletIPC.ControlEngine`
/// with live `HardwareTelemetryProvider`, `SMCHardwareController`, `PolicyPersistence`, and `SleepWatcher`.
final class DaemonController: @unchecked Sendable {
    static let daemonVersion = "1.0.0"

    private let lock = NSLock()
    private let telemetryProvider: HardwareTelemetryProvider
    private let hardwareController: SMCHardwareController
    private let policyStore: PolicyPersistence
    private let startTime = Date()
    private let isRunningAsRoot: Bool = (geteuid() == 0)

    private var sleepWatcher: SleepWatcher?
    private var engine = ControlEngine()
    private var policy: ChargePolicy
    private var calibration = CalibrationState()
    private var capabilities: SMCCapabilities
    private var latestTelemetry: BatteryTelemetrySnapshot?
    private var controlState: DaemonControlState = .monitoringOnly
    private var lastHardwareAction: String = "Initialized"
    private var lastError: String?

    // Track last applied hardware state to avoid redundant SMC writes while still periodically refreshing.
    private var lastAppliedInhibit: Bool?
    private var lastAppliedDisableAdapter: Bool?
    private var lastAppliedLED: MagSafeLEDMode?
    /// Last target handed to macOS's own limiter (only used with the `.nativeLimit` backend).
    private var lastAppliedNativeTarget: Int?
    private var lastLoggedLEDError: String?
    private var ticksSinceRefresh: Int = 0
    private let refreshIntervalTicks: Int = 30

    init(
        userMode: Bool,
        telemetryProvider: HardwareTelemetryProvider = HardwareTelemetryProvider(),
        hardwareController: SMCHardwareController = SMCHardwareController()
    ) {
        self.telemetryProvider = telemetryProvider
        self.hardwareController = hardwareController
        self.policyStore = PolicyPersistence(userMode: userMode)
        self.policy = policyStore.load()
        self.capabilities = hardwareController.capabilities()
    }

    func attachSleepWatcher(_ watcher: SleepWatcher) {
        lock.lock()
        self.sleepWatcher = watcher
        lock.unlock()
    }

    /// Runs a single control loop evaluation and actuates SMC hardware when writable.
    func tick(forceHardwareRefresh: Bool = false) {
        let snapshot = telemetryProvider.readSnapshot()
        let freshCapabilities = hardwareController.capabilities()
        let now = Date()

        lock.lock()
        defer { lock.unlock() }

        self.latestTelemetry = snapshot
        self.capabilities = freshCapabilities

        let previousPolicy = self.policy
        let decision = engine.evaluate(
            policy: previousPolicy,
            telemetry: snapshot,
            calibration: self.calibration,
            now: now
        )

        self.policy = decision.updatedPolicy
        self.calibration = decision.updatedCalibration
        if self.policy != previousPolicy {
            policyStore.save(self.policy)
        }

        // Manage sleep-prevention assertion for Active Discharge & Calibration.
        sleepWatcher?.setPreventSleep(
            decision.preventSleep,
            reason: decision.actionDescription
        )

        ticksSinceRefresh += 1
        let needsRefresh = forceHardwareRefresh || ticksSinceRefresh >= refreshIntervalTicks
        if needsRefresh {
            ticksSinceRefresh = 0
        }

        let applied = applyHardwareDirectives(decision: decision, telemetry: snapshot, force: needsRefresh)
        if applied.hasWriteCapability {
            self.controlState = decision.controlState
            self.lastHardwareAction = decision.actionDescription
            self.lastError = applied.error
        } else {
            self.controlState = snapshot.isExternalConnected ? .monitoringOnly : .onBattery
            self.lastHardwareAction = "\(decision.actionDescription) [monitoring-only]"
            self.lastError = applied.error
        }
    }

    /// Handles incoming IPC commands synchronously and triggers an immediate control tick on mutations.
    func handleCommand(_ command: DaemonCommand) -> DaemonResponse {
        switch command {
        case .ping:
            return DaemonResponse(ok: true, message: "pong")

        case .getStatus:
            return DaemonResponse(ok: true, message: "ok", status: currentStatus())

        case .setPolicy(let incoming):
            mutatePolicy { policy in
                var sanitized = incoming
                sanitized.chargeLimit = min(100, max(20, sanitized.chargeLimit))
                sanitized.sailing.dropPercent = min(30, max(1, sanitized.sailing.dropPercent))
                sanitized.heatProtection.maxTempC = min(50.0, max(25.0, sanitized.heatProtection.maxTempC))
                sanitized.heatProtection.resumeTempC = min(
                    sanitized.heatProtection.maxTempC - 0.5,
                    max(18.0, sanitized.heatProtection.resumeTempC)
                )
                policy = sanitized
            }
            tick(forceHardwareRefresh: true)
            return mutationResponse("Policy updated")

        case .setLimit(let percent):
            let clamped = min(100, max(20, percent))
            mutatePolicy { policy in
                policy.isEnabled = true
                policy.chargeLimit = clamped
                if clamped < 100 {
                    policy.topUpActive = false
                }
            }
            tick(forceHardwareRefresh: true)
            return mutationResponse("Charge limit set to \(clamped)%")

        case .setSailing(let enabled, let dropPercent):
            let clampedDrop = min(30, max(1, dropPercent))
            mutatePolicy { policy in
                policy.sailing = SailingConfig(enabled: enabled, dropPercent: clampedDrop)
            }
            tick(forceHardwareRefresh: true)
            return mutationResponse(enabled ? "Sailing enabled (\(clampedDrop)% drop)" : "Sailing disabled")

        case .setHeatProtection(let enabled, let maxTempC, let resumeTempC):
            let clampedMax = min(50.0, max(25.0, maxTempC))
            let clampedResume = min(clampedMax - 0.5, max(18.0, resumeTempC))
            mutatePolicy { policy in
                policy.heatProtection = HeatProtectionConfig(
                    enabled: enabled,
                    maxTempC: clampedMax,
                    resumeTempC: clampedResume
                )
            }
            tick(forceHardwareRefresh: true)
            return mutationResponse(
                enabled
                    ? String(format: "Heat Protection enabled (pause %.1f°C / resume %.1f°C)", clampedMax, clampedResume)
                    : "Heat Protection disabled"
            )

        case .startTopUp:
            mutatePolicy { policy in
                policy.isEnabled = true
                policy.topUpActive = true
                policy.manualChargePaused = false
                policy.activeDischargeEnabled = false
                policy.dischargeTargetPercent = nil
            }
            tick(forceHardwareRefresh: true)
            return mutationResponse("One-Shot Top-Up to 100% started")

        case .cancelTopUp:
            mutatePolicy { policy in
                policy.topUpActive = false
            }
            tick(forceHardwareRefresh: true)
            return mutationResponse("Top-Up cancelled")

        case .startDischarge(let targetPercent):
            let effectiveTarget: Int
            lock.lock()
            let fallback = policy.chargeLimit
            effectiveTarget = max(ControlEngine.hardDischargeFloorPercent, min(100, targetPercent ?? fallback))
            policy.isEnabled = true
            policy.activeDischargeEnabled = true
            policy.dischargeTargetPercent = effectiveTarget
            policy.topUpActive = false
            policy.manualChargePaused = false
            policyStore.save(policy)
            lock.unlock()
            tick(forceHardwareRefresh: true)
            return mutationResponse("Active Discharge started (target \(effectiveTarget)%)")

        case .stopDischarge:
            mutatePolicy { policy in
                policy.activeDischargeEnabled = false
                policy.dischargeTargetPercent = nil
            }
            tick(forceHardwareRefresh: true)
            return mutationResponse("Active Discharge stopped")

        case .setManualPause(let paused):
            mutatePolicy { policy in
                policy.manualChargePaused = paused
                if paused {
                    policy.activeDischargeEnabled = false
                    policy.dischargeTargetPercent = nil
                    policy.topUpActive = false
                }
            }
            tick(forceHardwareRefresh: true)
            return mutationResponse(paused ? "Charging manually paused" : "Charging resumed")

        case .setMagSafeLED(let mode):
            mutatePolicy { policy in
                policy.magSafeLED = mode
            }
            tick(forceHardwareRefresh: true)
            return mutationResponse("MagSafe LED set to \(mode.displayName)")

        case .startCalibration(let lowTargetPercent, let holdMinutesAtFull, let restMinutesAtLow):
            let clampedLow = max(ControlEngine.hardDischargeFloorPercent, min(30, lowTargetPercent))
            lock.lock()
            policy.isEnabled = true
            policy.topUpActive = false
            policy.manualChargePaused = false
            policy.activeDischargeEnabled = false
            policy.dischargeTargetPercent = nil
            calibration = ControlEngine.startCalibration(
                lowTargetPercent: clampedLow,
                holdMinutesAtFull: holdMinutesAtFull,
                restMinutesAtLow: restMinutesAtLow,
                now: Date()
            )
            policyStore.save(policy)
            lock.unlock()
            tick(forceHardwareRefresh: true)
            return mutationResponse("Guided Calibration started (low target \(clampedLow)%)")

        case .cancelCalibration:
            lock.lock()
            calibration.phase = .cancelled
            calibration.progressPercent = 0
            calibration.statusMessage = "Calibration cancelled"
            lock.unlock()
            tick(forceHardwareRefresh: true)
            return mutationResponse("Guided Calibration cancelled")

        case .restoreDefaults:
            lock.lock()
            policy = ChargePolicy()
            calibration = CalibrationState()
            engine = ControlEngine()
            lastAppliedInhibit = nil
            lastAppliedDisableAdapter = nil
            lastAppliedLED = nil
            lastAppliedNativeTarget = nil
            policyStore.save(policy)
            lock.unlock()
            let restoreMsg = restoreNormalHardwareCharging()
            tick(forceHardwareRefresh: true)
            return DaemonResponse(ok: true, message: restoreMsg, status: currentStatus())
        }
    }

    func handleWillSleep() {
        lock.lock()
        engine.setSystemSleeping(true)
        let shouldInhibit = policy.isEnabled && policy.sleepPolicy.stopChargingWhenSleeping
        let allowClamshellDischarge = policy.sleepPolicy.allowDischargeInClamshell
        let usesNativeLimit = capabilities.chargeInhibitBackend == .nativeLimit
        lock.unlock()

        // macOS keeps enforcing its own limit while asleep, so there is nothing to write.
        if usesNativeLimit { return }

        if shouldInhibit {
            if !allowClamshellDischarge {
                _ = hardwareController.setAdapterDisabled(false)
            }
            _ = hardwareController.setChargingInhibited(true)
        }
    }

    func handleDidWake() {
        lock.lock()
        engine.setSystemSleeping(false)
        // Force unconditional re-apply after wake since macOS may reset SMC keys.
        lastAppliedInhibit = nil
        lastAppliedDisableAdapter = nil
        lastAppliedLED = nil
        lastAppliedNativeTarget = nil
        lock.unlock()

        tick(forceHardwareRefresh: true)
    }

    /// Always called on daemon shutdown so the user is NEVER stranded with adapter isolation active.
    func shutdown(restoreNormalCharging: Bool) {
        sleepWatcher?.setPreventSleep(false)
        if capabilities.chargeInhibitBackend == .nativeLimit {
            // The macOS limit keeps working without us; only lift it when asked to restore.
            if restoreNormalCharging {
                _ = restoreNormalHardwareCharging()
            }
            return
        }
        if restoreNormalCharging {
            _ = restoreNormalHardwareCharging()
        } else {
            // Even when keeping charge limit across daemon restart, always release adapter isolation!
            _ = hardwareController.setAdapterDisabled(false)
        }
    }

    @discardableResult
    func restoreNormalHardwareCharging() -> String {
        var errors: [String] = []
        if capabilities.chargeInhibitBackend == .nativeLimit {
            if case .failure(let e) = hardwareController.nativeLimit.apply(target: 100) {
                errors.append("macOS limit: \(e.localizedDescription)")
            }
            lastAppliedNativeTarget = nil
        } else {
            if case .failure(let e) = hardwareController.setAdapterDisabled(false) {
                errors.append("adapter: \(e.localizedDescription)")
            }
            if case .failure(let e) = hardwareController.setChargingInhibited(false) {
                errors.append("inhibit: \(e.localizedDescription)")
            }
        }
        if case .failure(let e) = hardwareController.setMagSafeLED(.auto, isCharging: false, isHolding: false, isDischarging: false) {
            // MagSafe LED is optional (not all Macs have MagSafe)
            if capabilities.supportsMagSafeLED {
                errors.append("led: \(e.localizedDescription)")
            }
        }
        if errors.isEmpty {
            return "Restored defaults and normal macOS charging"
        }
        return "Restored defaults (hardware note: \(errors.joined(separator: "; ")))"
    }

    func currentStatus() -> DaemonStatus {
        lock.lock()
        defer { lock.unlock() }
        let connected = capabilities.chargeInhibitBackend != .unavailable || capabilities.dischargeBackend != .unavailable
        return DaemonStatus(
            daemonVersion: Self.daemonVersion,
            isRunningAsRoot: isRunningAsRoot,
            isConnectedToHardware: connected,
            uptimeSeconds: max(0, Date().timeIntervalSince(startTime)),
            controlState: controlState,
            activePolicy: policy,
            calibration: calibration,
            lastHardwareAction: lastHardwareAction,
            lastError: lastError,
            latestTelemetry: latestTelemetry,
            smcCapabilities: capabilities
        )
    }

    // MARK: - Private Helpers

    /// Reports hardware failures truthfully back to IPC clients instead of returning `ok: true`
    /// when a requested charge target or SMC write was rejected by macOS.
    private func mutationResponse(_ successMessage: String) -> DaemonResponse {
        let status = currentStatus()
        if let err = status.lastError, !err.isEmpty {
            return DaemonResponse(ok: false, message: err, status: status)
        }
        return DaemonResponse(ok: true, message: successMessage, status: status)
    }

    private func mutatePolicy(_ update: (inout ChargePolicy) -> Void) {
        lock.lock()
        update(&policy)
        policyStore.save(policy)
        lock.unlock()
    }

    private func applyHardwareDirectives(
        decision: ControlDecision,
        telemetry: BatteryTelemetrySnapshot,
        force: Bool
    ) -> (hasWriteCapability: Bool, error: String?) {
        let canInhibit = capabilities.chargeInhibitBackend != .unavailable
        let canDischarge = capabilities.dischargeBackend != .unavailable
        let canLED = capabilities.supportsMagSafeLED

        var anyWriteSucceeded = false
        var firstError: String?

        let inhibitChanged = force || (lastAppliedInhibit != decision.inhibitCharging)
        let adapterChanged = force || (lastAppliedDisableAdapter != decision.disableAdapter)
        let ledChanged = force || (lastAppliedLED != decision.ledMode)

        func applyInhibit() {
            guard canInhibit else {
                if firstError == nil {
                    firstError = isRunningAsRoot
                        ? "No writable SMC charge-inhibit backend detected"
                        : "Running unprivileged (monitoring-only); install privileged daemon for hardware charge control"
                }
                return
            }
            if inhibitChanged {
                switch hardwareController.setChargingInhibited(decision.inhibitCharging) {
                case .success:
                    lastAppliedInhibit = decision.inhibitCharging
                    anyWriteSucceeded = true
                case .failure(let err):
                    if firstError == nil { firstError = err.localizedDescription }
                }
            } else {
                anyWriteSucceeded = true
            }
        }

        func applyAdapter() {
            guard canDischarge else {
                if decision.disableAdapter && firstError == nil {
                    firstError = "Active Discharge unsupported on this SMC backend"
                }
                return
            }
            if adapterChanged {
                switch hardwareController.setAdapterDisabled(decision.disableAdapter) {
                case .success:
                    lastAppliedDisableAdapter = decision.disableAdapter
                    anyWriteSucceeded = true
                case .failure(let err):
                    if firstError == nil { firstError = err.localizedDescription }
                }
            } else if decision.disableAdapter {
                anyWriteSucceeded = true
            }
        }

        /// macOS 27 path: hand macOS one target and let it hold it, instead of toggling SMC keys.
        func applyNativeTarget() {
            let target = NativeLimitPlanner.target(decision: decision, stateOfCharge: telemetry.stateOfCharge)
            guard force || lastAppliedNativeTarget != target else {
                anyWriteSucceeded = true
                return
            }
            switch hardwareController.nativeLimit.apply(target: target) {
            case .success(let detail):
                if lastAppliedNativeTarget != target {
                    DaemonLog.info(detail)
                }
                lastAppliedNativeTarget = target
                anyWriteSucceeded = true
            case .failure(let err):
                if firstError == nil { firstError = err.localizedDescription }
            }
        }

        if capabilities.chargeInhibitBackend == .nativeLimit {
            applyNativeTarget()
        } else if decision.inhibitCharging {
            // Safe ordering:
            // - If enabling inhibit (including before enabling or releasing adapter isolation), inhibit FIRST
            //   so wall power never causes a momentary charging spike.
            // - If resuming normal charging (both false), re-enable adapter FIRST, then release inhibit.
            applyInhibit()
            applyAdapter()
        } else {
            applyAdapter()
            applyInhibit()
        }

        if canLED && ledChanged && (isRunningAsRoot || anyWriteSucceeded) {
            let isCharging = !decision.inhibitCharging && !decision.disableAdapter && telemetry.isExternalConnected
            let isHolding = decision.inhibitCharging && !decision.disableAdapter && telemetry.isExternalConnected
            let isDischarging = decision.disableAdapter
            switch hardwareController.setMagSafeLED(
                decision.ledMode,
                isCharging: isCharging,
                isHolding: isHolding,
                isDischarging: isDischarging
            ) {
            case .success:
                lastAppliedLED = decision.ledMode
                lastLoggedLEDError = nil
            case .failure(let err):
                let msg = err.localizedDescription
                if lastLoggedLEDError != msg {
                    lastLoggedLEDError = msg
                    DaemonLog.warn("MagSafe LED update failed: \(msg)")
                }
            }
        }

        return (hasWriteCapability: anyWriteSucceeded, error: firstError)
    }
}
