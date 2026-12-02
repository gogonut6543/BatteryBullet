import Foundation
import Darwin
import BatteryBulletCore
import BatteryBulletHardware
import BatteryBulletIPC

/// Daemon-side coordinator bridging the pure deterministic `BatteryBulletIPC.ControlEngine`,
/// `CoolChargeFanEngine`, and `LowPowerModeEngine` with live `HardwareTelemetryProvider`,
/// `SMCHardwareController`, `SMCFanController`, `LowPowerModeController`, `PolicyPersistence`, and `SleepWatcher`.
final class DaemonController: @unchecked Sendable {
    static let daemonVersion = "2.0.0"

    private let lock = NSLock()
    private let telemetryProvider: HardwareTelemetryProvider
    private let hardwareController: SMCHardwareController
    private let fanController: SMCFanController
    private let lowPowerController: LowPowerModeController
    private let policyStore: PolicyPersistence
    private let startTime = Date()
    private let isRunningAsRoot: Bool = (geteuid() == 0)

    private var sleepWatcher: SleepWatcher?
    private var engine = ControlEngine()
    private var fanEngine = CoolChargeFanEngine()
    private var lowPowerEngine = LowPowerModeEngine()

    private var policy: ChargePolicy
    private var fanConfig: CoolChargeFanConfig
    private var lowPowerPolicy: LowPowerModePolicy
    private var calibration = CalibrationState()
    private var capabilities: SMCCapabilities
    private var latestTelemetry: BatteryTelemetrySnapshot?
    private var controlState: DaemonControlState = .monitoringOnly
    private var lastHardwareAction: String = "Initialized"
    private var lastError: String?

    // Track live v2.0 actuator states
    private var fanOverrideActive: Bool = false
    private var lowPowerModeActive: Bool = false
    private var lastFanError: String?
    private var lastLowPowerError: String?

    // Track last applied hardware state to avoid redundant SMC writes while still periodically refreshing.
    private var lastAppliedInhibit: Bool?
    private var lastAppliedDisableAdapter: Bool?
    private var lastAppliedLED: MagSafeLEDMode?
    /// Last target handed to macOS's own limiter (only used with the `.nativeLimit` backend).
    private var lastAppliedNativeTarget: Int?
    /// A native target that has been written but that macOS does not show as enforced yet.
    private var pendingNativeTarget: Int?
    private var pendingNativeSince: Date?
    /// Last timestamp a write (`request(target:)`) was issued for the pending native target.
    private var lastNativeWriteAt: Date?
    /// Set once `pendingNativeTarget` exceeds `nativeConfirmGraceSeconds`, throttling further retries.
    private var pendingNativeTimedOut: Bool = false
    /// macOS applies an exact target on its own schedule (commonly ten seconds or more), so an
    /// unconfirmed target only counts as a problem after this long.
    private static let nativeConfirmGraceSeconds: TimeInterval = 90
    /// Minimum interval before re-issuing a write for an already-pending target (avoids resetting
    /// PowerUIAgent reload debouncing every 2 s).
    private static let nativePendingRewriteIntervalSeconds: TimeInterval = 30
    private var lastAppliedFanRPM: Int?
    private var lastExternalConnected: Bool?
    private var lastIPCCommandAt: Date = .distantPast
    private var lastLoggedLEDError: String?
    private var lastLoggedFanError: String?
    private var lastLoggedLowPowerError: String?
    private var ticksSinceRefresh: Int = 0
    private let refreshIntervalTicks: Int = 30

    init(
        userMode: Bool,
        telemetryProvider: HardwareTelemetryProvider = HardwareTelemetryProvider(),
        hardwareController: SMCHardwareController = SMCHardwareController(),
        fanController: SMCFanController = SMCFanController(),
        lowPowerController: LowPowerModeController = LowPowerModeController()
    ) {
        self.telemetryProvider = telemetryProvider
        self.hardwareController = hardwareController
        self.fanController = fanController
        self.lowPowerController = lowPowerController
        self.policyStore = PolicyPersistence(userMode: userMode)
        self.policy = policyStore.load()
        self.fanConfig = policyStore.loadFanConfig()
        self.lowPowerPolicy = policyStore.loadLowPowerPolicy()
        self.capabilities = hardwareController.capabilities()
        self.lowPowerModeActive = lowPowerController.readSystemLowPowerMode(forceRefresh: true)
    }

    func attachSleepWatcher(_ watcher: SleepWatcher) {
        lock.lock()
        self.sleepWatcher = watcher
        lock.unlock()
    }

    /// Computes the adaptive GCD timer cadence (2s active vs. 8s steady with 1s E-Core coalescing leeway).
    func recommendedTickSchedule(baseInterval: TimeInterval, now: Date = Date()) -> DaemonTickSchedule {
        lock.lock()
        let state = controlState
        let calRunning = calibration.isRunning
        let disEnabled = policy.activeDischargeEnabled
        let fanActive = fanOverrideActive
        let secondsSinceIPC = now.timeIntervalSince(lastIPCCommandAt)
        let hasPendingNative = (pendingNativeTarget != nil && !pendingNativeTimedOut)
        lock.unlock()

        return DaemonTickScheduler.schedule(
            controlState: state,
            calibrationRunning: calRunning,
            activeDischargeEnabled: disEnabled,
            fanOverrideActive: fanActive,
            secondsSinceLastIPC: secondsSinceIPC,
            baseInterval: baseInterval,
            hasPendingNativeTarget: hasPendingNative
        )
    }

    /// Runs a single control loop evaluation and actuates SMC charging, Cool-Charge fan, and Low Power Mode.
    func tick(forceHardwareRefresh: Bool = false) {
        autoreleasepool {
            let snapshot = telemetryProvider.readSnapshot()
            let freshCapabilities = hardwareController.capabilities()
            let now = Date()

            lock.lock()
            let acChanged = (lastExternalConnected != nil && lastExternalConnected != snapshot.isExternalConnected)
            let acConnectedTransition = (lastExternalConnected == false && snapshot.isExternalConnected == true)
            lastExternalConnected = snapshot.isExternalConnected
            lock.unlock()

            let currentSystemLPM = lowPowerController.readSystemLowPowerMode(forceRefresh: forceHardwareRefresh || acChanged)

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
            let periodicRefresh = ticksSinceRefresh >= refreshIntervalTicks
            if forceHardwareRefresh || periodicRefresh {
                ticksSinceRefresh = 0
            }

            let applied = applyHardwareDirectives(
                decision: decision,
                telemetry: snapshot,
                explicitForce: forceHardwareRefresh,
                periodicRefresh: periodicRefresh,
                acConnectedTransition: acConnectedTransition,
                now: now
            )
            if applied.hasWriteCapability {
                self.controlState = decision.controlState
                self.lastHardwareAction = decision.actionDescription
                self.lastError = applied.error
            } else {
                self.controlState = snapshot.isExternalConnected ? .monitoringOnly : .onBattery
                self.lastHardwareAction = "\(decision.actionDescription) [monitoring-only]"
                self.lastError = applied.error
            }

            // Cool-Charge Acoustic Fan evaluation & actuation.
            applyCoolChargeFan(telemetry: snapshot, force: forceHardwareRefresh || periodicRefresh)

            // Automatic macOS Low Power Mode evaluation & actuation.
            applyLowPowerMode(
                telemetry: snapshot,
                systemLowPowerModeActive: currentSystemLPM,
                adapterActivelyIsolated: decision.disableAdapter || engine.memory.lastDisableAdapter
            )
        }
    }

    /// Handles incoming IPC commands synchronously and triggers an immediate control tick on mutations.
    func handleCommand(_ command: DaemonCommand) -> DaemonResponse {
        autoreleasepool {
            // Only bump `lastIPCCommandAt` on mutating commands so idle read-only `.ping`/`.getStatus`
            // polls do not keep the daemon locked out of its 8 s steady-state E-Core cadence.
            switch command {
            case .ping, .getStatus:
                break
            default:
                lock.lock()
                lastIPCCommandAt = Date()
                lock.unlock()
            }
            return executeCommand(command)
        }
    }

    private func executeCommand(_ command: DaemonCommand) -> DaemonResponse {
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

        case .setFanControl(let incoming):
            let sanitized = CoolChargeFanEngine.sanitize(incoming)
            lock.lock()
            fanConfig = sanitized
            lastFanError = nil
            if !sanitized.enabled {
                fanEngine.resetOverride()
            }
            policyStore.saveFanConfig(sanitized)
            lock.unlock()

            if !sanitized.enabled {
                restoreAutoFanForSafety(context: "Cool-Charge disabled")
            }
            tick(forceHardwareRefresh: true)

            lock.lock()
            let fanErr = lastFanError
            lock.unlock()
            let status = currentStatus()
            if let fanErr, !fanErr.isEmpty {
                return DaemonResponse(ok: false, message: fanErr, status: status)
            }
            let msg = sanitized.enabled
                ? String(
                    format: "Cool-Charge fan enabled (%d RPM, trigger %.1f°C / release %.1f°C)",
                    sanitized.targetRPM, sanitized.triggerTempC, sanitized.releaseTempC
                )
                : "Cool-Charge fan disabled (automatic macOS fan restored)"
            return DaemonResponse(ok: true, message: msg, status: status)

        case .setLowPowerPolicy(let incoming):
            let sanitized = LowPowerModeEngine.sanitize(incoming)
            lock.lock()
            lowPowerPolicy = sanitized
            lastLowPowerError = nil
            lowPowerEngine.resetSessionTrigger()
            policyStore.saveLowPowerPolicy(sanitized)
            lock.unlock()

            tick(forceHardwareRefresh: true)

            lock.lock()
            let lpmErr = lastLowPowerError
            lock.unlock()
            let status = currentStatus()
            if let lpmErr, !lpmErr.isEmpty {
                return DaemonResponse(ok: false, message: lpmErr, status: status)
            }
            let msg = sanitized.autoEnableOnBattery
                ? "Auto Low Power Mode enabled (≤ \(sanitized.batteryThresholdPercent)% on battery, restore on AC: \(sanitized.autoRestoreOnAC ? "on" : "off"))"
                : "Auto Low Power Mode disabled"
            return DaemonResponse(ok: true, message: msg, status: status)

        case .restoreDefaults:
            let shouldRestoreLPM: Bool
            lock.lock()
            shouldRestoreLPM = lowPowerEngine.memory.enabledByBatteryBullet
            policy = ChargePolicy()
            fanConfig = CoolChargeFanConfig()
            lowPowerPolicy = LowPowerModePolicy()
            calibration = CalibrationState()
            engine = ControlEngine()
            fanEngine = CoolChargeFanEngine()
            lowPowerEngine = LowPowerModeEngine()
            fanOverrideActive = false
            lastAppliedInhibit = nil
            lastAppliedDisableAdapter = nil
            lastAppliedLED = nil
            lastAppliedNativeTarget = nil
            pendingNativeTarget = nil
            pendingNativeSince = nil
            lastNativeWriteAt = nil
            pendingNativeTimedOut = false
            lastAppliedFanRPM = nil
            lastFanError = nil
            lastLowPowerError = nil
            policyStore.save(policy)
            policyStore.saveFanConfig(fanConfig)
            policyStore.saveLowPowerPolicy(lowPowerPolicy)
            lock.unlock()

            if shouldRestoreLPM && isRunningAsRoot {
                _ = lowPowerController.setSystemLowPowerMode(false)
            }
            let restoreMsg = restoreNormalHardwareCharging(blockingNativeRestore: false)
            tick(forceHardwareRefresh: true)
            return DaemonResponse(ok: true, message: restoreMsg, status: currentStatus())
        }
    }

    func handleWillSleep() {
        lock.lock()
        engine.setSystemSleeping(true)
        fanEngine.resetOverride()
        let shouldInhibit = policy.isEnabled && policy.sleepPolicy.stopChargingWhenSleeping
        let allowClamshellDischarge = policy.sleepPolicy.allowDischargeInClamshell
        let usesNativeLimit = capabilities.chargeInhibitBackend == .nativeLimit
        lock.unlock()

        // CRITICAL SAFETY: Always return fan control to automatic macOS management before sleep.
        restoreAutoFanForSafety(context: "system sleep")

        // macOS keeps enforcing its own limit while asleep, so there is nothing else to write.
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
        pendingNativeTarget = nil
        pendingNativeSince = nil
        lastNativeWriteAt = nil
        pendingNativeTimedOut = false
        lastAppliedFanRPM = nil
        lock.unlock()

        tick(forceHardwareRefresh: true)
    }

    /// Always called on daemon shutdown so the user is NEVER stranded with manual fan override
    /// or adapter isolation active.
    func shutdown(restoreNormalCharging: Bool) {
        sleepWatcher?.setPreventSleep(false)

        // CRITICAL SAFETY: Always restore automatic macOS fan control on shutdown.
        restoreAutoFanForSafety(context: "daemon shutdown")

        lock.lock()
        let usesNativeLimit = (capabilities.chargeInhibitBackend == .nativeLimit)
        lock.unlock()

        if usesNativeLimit {
            // The macOS limit keeps working without us; only lift it when asked to restore.
            if restoreNormalCharging {
                _ = restoreNormalHardwareCharging(blockingNativeRestore: true)
            }
            return
        }
        if restoreNormalCharging {
            _ = restoreNormalHardwareCharging(blockingNativeRestore: true)
        } else {
            // Even when keeping charge limit across daemon restart, always release adapter isolation!
            _ = hardwareController.setAdapterDisabled(false)
        }
    }

    @discardableResult
    func restoreNormalHardwareCharging(blockingNativeRestore: Bool = true) -> String {
        var errors: [String] = []

        // Always restore automatic fan control (F0md = 0x00) alongside charging restore.
        if case .failure(let e) = fanController.restoreAutoFan() {
            if isRunningAsRoot {
                errors.append("fan: \(e.localizedDescription)")
            }
        }
        lock.lock()
        fanOverrideActive = false
        lastAppliedFanRPM = nil
        let caps = capabilities
        lock.unlock()

        if caps.chargeInhibitBackend == .nativeLimit {
            if blockingNativeRestore {
                if case .failure(let e) = hardwareController.nativeLimit.apply(target: 100) {
                    errors.append("macOS limit: \(e.localizedDescription)")
                }
            } else {
                if case .failure(let e) = hardwareController.nativeLimit.request(target: 100) {
                    errors.append("macOS limit: \(e.localizedDescription)")
                }
            }
            lock.lock()
            lastAppliedNativeTarget = nil
            pendingNativeTarget = nil
            pendingNativeSince = nil
            lastNativeWriteAt = nil
            pendingNativeTimedOut = false
            lock.unlock()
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
            if caps.supportsMagSafeLED {
                errors.append("led: \(e.localizedDescription)")
            }
        }
        if errors.isEmpty {
            return "Restored defaults, automatic fan control, and normal macOS charging"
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
            smcCapabilities: capabilities,
            fanControl: fanConfig,
            fanOverrideActive: fanOverrideActive,
            lowPowerPolicy: lowPowerPolicy,
            lowPowerModeActive: lowPowerModeActive
        )
    }

    // MARK: - Private Helpers

    /// Unconditionally attempts `F0md = 0x00` automatic fan restore on sleep/shutdown/disable.
    private func restoreAutoFanForSafety(context: String) {
        let hadOverride: Bool
        lock.lock()
        hadOverride = fanOverrideActive || (lastAppliedFanRPM != nil)
        fanOverrideActive = false
        lastAppliedFanRPM = nil
        fanEngine.resetOverride()
        lock.unlock()

        // Always issue `restoreAutoFan()` when running as root or when an override was active.
        if isRunningAsRoot || hadOverride {
            switch fanController.restoreAutoFan() {
            case .success:
                if hadOverride {
                    DaemonLog.info("Restored automatic macOS fan control on \(context)")
                }
            case .failure(let err):
                if hadOverride {
                    DaemonLog.warn("Automatic fan restore note on \(context): \(err.localizedDescription)")
                }
            }
        }
    }

    /// Evaluates `CoolChargeFanEngine` and writes `SMCFanController` (must be called while `lock` is held).
    private func applyCoolChargeFan(telemetry: BatteryTelemetrySnapshot, force: Bool) {
        let decision = fanEngine.evaluate(
            config: fanConfig,
            telemetry: telemetry,
            isSystemSleeping: engine.memory.isSystemSleeping
        )

        if decision.overrideActive, let targetRPM = decision.targetRPM {
            let needsWrite = force || !fanOverrideActive || lastAppliedFanRPM != targetRPM
            if needsWrite {
                switch fanController.setManualTargetRPM(targetRPM) {
                case .success:
                    if !fanOverrideActive || lastAppliedFanRPM != targetRPM {
                        DaemonLog.info(decision.reason)
                    }
                    fanOverrideActive = true
                    lastAppliedFanRPM = targetRPM
                    lastFanError = nil
                    lastLoggedFanError = nil
                case .failure(let err):
                    let msg = err.localizedDescription
                    fanOverrideActive = false
                    lastAppliedFanRPM = nil
                    lastFanError = msg
                    if lastLoggedFanError != msg {
                        lastLoggedFanError = msg
                        DaemonLog.warn("Cool-Charge fan write failed: \(msg)")
                    }
                }
            }
        } else {
            lastFanError = nil
            if fanOverrideActive || lastAppliedFanRPM != nil {
                switch fanController.restoreAutoFan() {
                case .success:
                    DaemonLog.info(decision.reason)
                    fanOverrideActive = false
                    lastAppliedFanRPM = nil
                    lastLoggedFanError = nil
                case .failure(let err):
                    let msg = err.localizedDescription
                    fanOverrideActive = false
                    lastAppliedFanRPM = nil
                    if lastLoggedFanError != msg {
                        lastLoggedFanError = msg
                        DaemonLog.warn("Cool-Charge auto-fan restore failed: \(msg)")
                    }
                }
            }
        }
    }

    /// Evaluates `LowPowerModeEngine` and toggles `/usr/bin/pmset` when root (must be called while `lock` is held).
    private func applyLowPowerMode(
        telemetry: BatteryTelemetrySnapshot,
        systemLowPowerModeActive: Bool,
        adapterActivelyIsolated: Bool
    ) {
        lowPowerModeActive = systemLowPowerModeActive
        let decision = lowPowerEngine.evaluate(
            policy: lowPowerPolicy,
            telemetry: telemetry,
            systemLowPowerModeActive: systemLowPowerModeActive,
            adapterActivelyIsolated: adapterActivelyIsolated
        )

        switch decision.action {
        case .noChange:
            lowPowerEngine.commit(decision.updatedMemory)
            lastLowPowerError = nil

        case .enable:
            guard isRunningAsRoot else {
                let msg = LowPowerModeError.notPrivileged.localizedDescription
                lastLowPowerError = msg
                if lastLoggedLowPowerError != msg {
                    lastLoggedLowPowerError = msg
                    DaemonLog.warn(msg)
                }
                return
            }
            switch lowPowerController.setSystemLowPowerMode(true) {
            case .success:
                lowPowerEngine.commit(decision.updatedMemory)
                lowPowerModeActive = true
                lastLowPowerError = nil
                lastLoggedLowPowerError = nil
                DaemonLog.info(decision.reason)
            case .failure(let err):
                let msg = err.localizedDescription
                lastLowPowerError = msg
                if lastLoggedLowPowerError != msg {
                    lastLoggedLowPowerError = msg
                    DaemonLog.warn(msg)
                }
            }

        case .disable:
            guard isRunningAsRoot else {
                let msg = LowPowerModeError.notPrivileged.localizedDescription
                lastLowPowerError = msg
                if lastLoggedLowPowerError != msg {
                    lastLoggedLowPowerError = msg
                    DaemonLog.warn(msg)
                }
                return
            }
            switch lowPowerController.setSystemLowPowerMode(false) {
            case .success:
                lowPowerEngine.commit(decision.updatedMemory)
                lowPowerModeActive = false
                lastLowPowerError = nil
                lastLoggedLowPowerError = nil
                DaemonLog.info(decision.reason)
            case .failure(let err):
                let msg = err.localizedDescription
                lastLowPowerError = msg
                if lastLoggedLowPowerError != msg {
                    lastLoggedLowPowerError = msg
                    DaemonLog.warn(msg)
                }
            }
        }
    }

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
        explicitForce: Bool,
        periodicRefresh: Bool,
        acConnectedTransition: Bool,
        now: Date
    ) -> (hasWriteCapability: Bool, error: String?) {
        let force = explicitForce || periodicRefresh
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
        /// While a target is `.pending`, poll read-only via `checkConfirmation(target:)` instead of
        /// re-writing prefs / posting reload notifications every tick, re-issuing a write only on
        /// explicit force, AC plug-in, or a 30 s backoff — and throttle polling once the 90 s grace
        /// period expires.
        func applyNativeTarget() {
            let target = NativeLimitPlanner.target(decision: decision, stateOfCharge: telemetry.stateOfCharge)

            if let pending = pendingNativeTarget, pending != target {
                pendingNativeTarget = nil
                pendingNativeSince = nil
                lastNativeWriteAt = nil
                pendingNativeTimedOut = false
            }

            let isPendingThisTarget = (pendingNativeTarget == target)

            if !isPendingThisTarget {
                let currentCHLT: Int? = periodicRefresh
                    ? (telemetry.charger.hardwareChargeLimitPercent ?? hardwareController.readHardwareChargeLimit())
                    : nil
                guard DaemonTickScheduler.shouldApplyNativeLimit(
                    desiredTarget: target,
                    lastAppliedTarget: lastAppliedNativeTarget,
                    hardwareCHLT: currentCHLT,
                    explicitForce: explicitForce || acConnectedTransition,
                    periodicRefresh: periodicRefresh
                ) else {
                    anyWriteSucceeded = true
                    return
                }
            } else if pendingNativeTimedOut && !explicitForce && !periodicRefresh && !acConnectedTransition {
                // Grace period already expired; stop polling `pmset` every tick until periodic refresh,
                // AC plug-in, or an explicit command/wake.
                anyWriteSucceeded = true
                if firstError == nil {
                    firstError = self.lastError
                }
                return
            }

            // Decide between read-only confirmation polling vs writing the target.
            let shouldWrite: Bool
            if !isPendingThisTarget || explicitForce || acConnectedTransition {
                shouldWrite = true
            } else if pendingNativeTimedOut {
                // On periodic refresh after timeout, check read-only first without notification spam.
                shouldWrite = false
            } else if let lastWrite = lastNativeWriteAt {
                shouldWrite = now.timeIntervalSince(lastWrite) >= Self.nativePendingRewriteIntervalSeconds
            } else {
                shouldWrite = true
            }

            // `request` and `checkConfirmation` never sleep waiting for macOS: this runs with the
            // engine lock held, so waiting here would stall every IPC client.
            let outcome: Result<NativeLimitRequestOutcome, HardwareError>
            if shouldWrite {
                lastNativeWriteAt = now
                outcome = hardwareController.nativeLimit.request(target: target)
            } else {
                outcome = hardwareController.nativeLimit.checkConfirmation(target: target)
            }

            switch outcome {
            case .success(.confirmed(let detail)):
                if lastAppliedNativeTarget != target || pendingNativeTarget != nil {
                    DaemonLog.info(detail)
                }
                lastAppliedNativeTarget = target
                pendingNativeTarget = nil
                pendingNativeSince = nil
                lastNativeWriteAt = nil
                pendingNativeTimedOut = false
                anyWriteSucceeded = true
            case .success(.pending(let detail)):
                // Written, but macOS has not applied it yet. Leave `lastAppliedNativeTarget` unset so
                // subsequent ticks poll read-only via `checkConfirmation`, and only report a problem
                // after the generous grace wait.
                if pendingNativeTarget != target {
                    pendingNativeTarget = target
                    pendingNativeSince = now
                    pendingNativeTimedOut = false
                    DaemonLog.info("macOS limit \(target)% requested; waiting for macOS to apply it")
                } else if explicitForce || acConnectedTransition {
                    pendingNativeTimedOut = false
                    if pendingNativeSince == nil {
                        pendingNativeSince = now
                    }
                }
                lastAppliedNativeTarget = nil
                anyWriteSucceeded = true
                if let since = pendingNativeSince,
                   now.timeIntervalSince(since) >= Self.nativeConfirmGraceSeconds {
                    if !pendingNativeTimedOut {
                        pendingNativeTimedOut = true
                        DaemonLog.warn("macOS limit \(target)% still unconfirmed after \(Int(Self.nativeConfirmGraceSeconds))s: \(detail)")
                    }
                    if firstError == nil {
                        firstError = detail
                    }
                }
            case .failure(let err):
                pendingNativeTarget = nil
                pendingNativeSince = nil
                lastNativeWriteAt = nil
                pendingNativeTimedOut = false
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
