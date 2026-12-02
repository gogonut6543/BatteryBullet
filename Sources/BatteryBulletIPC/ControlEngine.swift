import Foundation
import BatteryBulletCore

/// Persistent hysteresis & runtime memory for the pure deterministic `ControlEngine`.
public struct ControlEngineMemory: Codable, Sendable, Equatable {
    /// True while Heat Protection is actively latched until temperature drops to `resumeTempC`.
    public var heatProtectionLatched: Bool
    /// True once SoC reached `chargeLimit` and we are holding/drifting in the Sailing band.
    public var sailingLatched: Bool
    /// Timestamp when SoC first reached 100% during an active One-Shot Top-Up.
    public var topUpAt100Since: Date?
    /// Tracks whether our previous directive isolated the AC adapter (`CHIE`),
    /// since macOS may report `isExternalConnected == false` while adapter isolation is engaged.
    public var lastDisableAdapter: Bool
    /// True while macOS is preparing to sleep / sleeping.
    public var isSystemSleeping: Bool

    public init(
        heatProtectionLatched: Bool = false,
        sailingLatched: Bool = false,
        topUpAt100Since: Date? = nil,
        lastDisableAdapter: Bool = false,
        isSystemSleeping: Bool = false
    ) {
        self.heatProtectionLatched = heatProtectionLatched
        self.sailingLatched = sailingLatched
        self.topUpAt100Since = topUpAt100Since
        self.lastDisableAdapter = lastDisableAdapter
        self.isSystemSleeping = isSystemSleeping
    }
}

/// Output hardware directives & updated state produced by a single `ControlEngine` evaluation.
public struct ControlDecision: Equatable, Sendable {
    public var inhibitCharging: Bool
    public var disableAdapter: Bool
    /// Concrete MagSafe LED mode to apply (`.syncState` is already resolved to `.green`/`.amber`/`.off`/`.auto`).
    public var ledMode: MagSafeLEDMode
    public var controlState: DaemonControlState
    public var updatedPolicy: ChargePolicy
    public var updatedCalibration: CalibrationState
    public var updatedMemory: ControlEngineMemory
    public var actionDescription: String
    /// Whether the daemon should hold a `PreventUserIdleSystemSleep` IOPMAssertion.
    public var preventSleep: Bool

    public init(
        inhibitCharging: Bool,
        disableAdapter: Bool,
        ledMode: MagSafeLEDMode,
        controlState: DaemonControlState,
        updatedPolicy: ChargePolicy,
        updatedCalibration: CalibrationState,
        updatedMemory: ControlEngineMemory,
        actionDescription: String,
        preventSleep: Bool
    ) {
        self.inhibitCharging = inhibitCharging
        self.disableAdapter = disableAdapter
        self.ledMode = ledMode
        self.controlState = controlState
        self.updatedPolicy = updatedPolicy
        self.updatedCalibration = updatedCalibration
        self.updatedMemory = updatedMemory
        self.actionDescription = actionDescription
        self.preventSleep = preventSleep
    }
}

/// Pure, deterministic battery charging & calibration state machine.
public struct ControlEngine: Sendable, Equatable {
    /// Hard safety floor: active discharge is NEVER allowed below 15% SoC.
    public static let hardDischargeFloorPercent: Int = 15
    /// Fallback duration at 100% SoC before One-Shot Top-Up auto-reverts if `isFullyCharged` lags.
    public static let topUpFullHoldSeconds: TimeInterval = 10 * 60

    public var memory: ControlEngineMemory

    public init(memory: ControlEngineMemory = .init()) {
        self.memory = memory
    }

    /// Creates an initialized `CalibrationState` starting at Phase 1 (`chargingToFull`).
    public static func startCalibration(
        lowTargetPercent: Int = 15,
        holdMinutesAtFull: Int = 45,
        restMinutesAtLow: Int = 30,
        now: Date = Date()
    ) -> CalibrationState {
        let clampedLow = max(hardDischargeFloorPercent, min(30, lowTargetPercent))
        let clampedHold = max(0, holdMinutesAtFull)
        let clampedRest = max(0, restMinutesAtLow)
        return CalibrationState(
            phase: .chargingToFull,
            startedAt: now,
            phaseStartedAt: now,
            lowTargetPercent: clampedLow,
            holdMinutesAtFull: clampedHold,
            restMinutesAtLow: clampedRest,
            progressPercent: 0,
            statusMessage: "Phase 1/6: Charging to 100%"
        )
    }

    public mutating func setSystemSleeping(_ sleeping: Bool) {
        memory.isSystemSleeping = sleeping
    }

    /// Stateful wrapper around the pure static `evaluate(...)`.
    public mutating func evaluate(
        policy: ChargePolicy,
        telemetry: BatteryTelemetrySnapshot,
        calibration: CalibrationState,
        now: Date = Date()
    ) -> ControlDecision {
        let decision = Self.evaluate(
            policy: policy,
            telemetry: telemetry,
            calibration: calibration,
            memory: memory,
            now: now
        )
        memory = decision.updatedMemory
        return decision
    }

    /// Pure deterministic evaluation function.
    public static func evaluate(
        policy: ChargePolicy,
        telemetry: BatteryTelemetrySnapshot,
        calibration: CalibrationState,
        memory: ControlEngineMemory = .init(),
        now: Date = Date()
    ) -> ControlDecision {
        var nextPolicy = policy
        nextPolicy.chargeLimit = min(100, max(20, nextPolicy.chargeLimit))
        nextPolicy.sailing.dropPercent = min(30, max(1, nextPolicy.sailing.dropPercent))

        var nextCal = calibration
        var nextMem = memory

        // 1. Always update Heat Protection hysteresis from live temperature.
        if nextPolicy.heatProtection.enabled {
            let maxT = nextPolicy.heatProtection.maxTempC
            let resumeT = min(nextPolicy.heatProtection.resumeTempC, maxT - 0.5)
            if telemetry.thermals.batteryTempC >= maxT {
                nextMem.heatProtectionLatched = true
            } else if nextMem.heatProtectionLatched && telemetry.thermals.batteryTempC <= resumeT {
                nextMem.heatProtectionLatched = false
            }
        } else {
            nextMem.heatProtectionLatched = false
        }

        // Helper to assemble final decision & consistently resolve MagSafe LED + memory.
        func makeDecision(
            inhibit: Bool,
            disableAdapter: Bool,
            state: DaemonControlState,
            action: String,
            preventSleep: Bool = false
        ) -> ControlDecision {
            nextMem.lastDisableAdapter = disableAdapter
            let led = resolveMagSafeLED(
                configured: nextPolicy.magSafeLED,
                controlState: state,
                inhibitCharging: inhibit,
                disableAdapter: disableAdapter,
                isExternalConnected: telemetry.isExternalConnected || disableAdapter
            )
            return ControlDecision(
                inhibitCharging: inhibit,
                disableAdapter: disableAdapter,
                ledMode: led,
                controlState: state,
                updatedPolicy: nextPolicy,
                updatedCalibration: nextCal,
                updatedMemory: nextMem,
                actionDescription: action,
                preventSleep: preventSleep
            )
        }

        // 2. If policy is completely disabled and no calibration is active, allow normal OS charging.
        if !nextPolicy.isEnabled && !nextCal.isRunning {
            nextMem.sailingLatched = false
            nextMem.topUpAt100Since = nil
            return makeDecision(
                inhibit: false,
                disableAdapter: false,
                state: telemetry.isExternalConnected ? .monitoringOnly : .onBattery,
                action: "Charge control disabled (normal macOS charging)"
            )
        }

        // 3. Determine effective AC attachment.
        // Note: while active adapter isolation (`CHIE = 0x08`) is engaged, macOS may report
        // `isExternalConnected == false` even though the charger is physically plugged in.
        let adapterActivelyIsolated = telemetry.charger.isAdapterDisabled || nextMem.lastDisableAdapter
        let effectivelyPluggedIn = telemetry.isExternalConnected || adapterActivelyIsolated

        if !effectivelyPluggedIn {
            nextMem.topUpAt100Since = nil
            if nextCal.isRunning {
                nextCal.statusMessage = "Paused: plug in AC adapter to continue calibration"
            }
            return makeDecision(
                inhibit: false,
                disableAdapter: false,
                state: .onBattery,
                action: "Running on battery (\(telemetry.stateOfCharge)%)"
            )
        }

        // 4. System sleeping policy (prevent creeping above limit during sleep; stop discharge in clamshell if disallowed).
        if nextMem.isSystemSleeping && nextPolicy.sleepPolicy.stopChargingWhenSleeping {
            let allowSleepDischarge = nextPolicy.sleepPolicy.allowDischargeInClamshell
                && (nextPolicy.activeDischargeEnabled || nextCal.phase == .dischargingToLow)
            if !allowSleepDischarge {
                return makeDecision(
                    inhibit: true,
                    disableAdapter: false,
                    state: .holdingAtLimit,
                    action: "System sleeping: charging inhibited to protect limit"
                )
            }
        }

        // 5. Manual hard pause override.
        if nextPolicy.manualChargePaused {
            nextMem.topUpAt100Since = nil
            return makeDecision(
                inhibit: true,
                disableAdapter: false,
                state: .manualPaused,
                action: "Charging manually paused at \(telemetry.stateOfCharge)%"
            )
        }

        // 6. Guided Calibration 6-phase state machine.
        if nextCal.isRunning {
            return evaluateCalibration(
                policy: &nextPolicy,
                telemetry: telemetry,
                calibration: &nextCal,
                memory: &nextMem,
                now: now
            )
        }

        // 7. Heat Protection override (overrides normal charging, Top-Up, and Active Discharge).
        if nextMem.heatProtectionLatched {
            let tempStr = String(format: "%.1f°C", telemetry.thermals.batteryTempC)
            let resumeStr = String(format: "%.1f°C", min(nextPolicy.heatProtection.resumeTempC, nextPolicy.heatProtection.maxTempC - 0.5))
            return makeDecision(
                inhibit: true,
                disableAdapter: false,
                state: .heatPaused,
                action: "Heat Protection paused charging at \(tempStr) (resumes ≤ \(resumeStr))"
            )
        }

        // 8. Active Discharge (adapter isolation down to max(15, target ?? chargeLimit)).
        if nextPolicy.activeDischargeEnabled {
            let requestedTarget = nextPolicy.dischargeTargetPercent ?? nextPolicy.chargeLimit
            let effectiveTarget = max(hardDischargeFloorPercent, min(100, requestedTarget))
            if telemetry.stateOfCharge > effectiveTarget {
                let floorNote = requestedTarget < hardDischargeFloorPercent ? " (15% safety floor enforced)" : ""
                return makeDecision(
                    inhibit: true,
                    disableAdapter: true,
                    state: .discharging,
                    action: "Active Discharge: \(telemetry.stateOfCharge)% → \(effectiveTarget)%\(floorNote)",
                    preventSleep: nextPolicy.sleepPolicy.disableSleepDuringDischarge
                )
            } else {
                // Target or hard 15% floor reached: auto-disable Active Discharge and fall through to normal policy.
                nextPolicy.activeDischargeEnabled = false
                nextPolicy.dischargeTargetPercent = nil
                nextMem.lastDisableAdapter = false
                // If user genuinely unplugged while discharging and we just hit floor/target:
                if !telemetry.isExternalConnected && !telemetry.charger.isAdapterDisabled {
                    return makeDecision(
                        inhibit: false,
                        disableAdapter: false,
                        state: .onBattery,
                        action: "Active Discharge finished at \(telemetry.stateOfCharge)% (on battery)"
                    )
                }
            }
        }

        // 9. One-Shot Top-Up to 100%.
        if nextPolicy.topUpActive {
            if telemetry.stateOfCharge >= 100 {
                let since = nextMem.topUpAt100Since ?? now
                nextMem.topUpAt100Since = since
                let heldSeconds = now.timeIntervalSince(since)
                if telemetry.isFullyCharged || heldSeconds >= topUpFullHoldSeconds {
                    nextPolicy.topUpActive = false
                    nextMem.topUpAt100Since = nil
                    nextMem.sailingLatched = true
                    return makeDecision(
                        inhibit: true,
                        disableAdapter: false,
                        state: .holdingAtLimit,
                        action: "Top-Up complete at 100%; reverted to \(nextPolicy.chargeLimit)% limit"
                    )
                } else {
                    let remainingMin = Int(ceil(max(0, topUpFullHoldSeconds - heldSeconds) / 60.0))
                    return makeDecision(
                        inhibit: false,
                        disableAdapter: false,
                        state: .toppingUp,
                        action: "Top-Up saturating at 100% (auto-revert in ~\(remainingMin)m or when full)"
                    )
                }
            } else {
                nextMem.topUpAt100Since = nil
                return makeDecision(
                    inhibit: false,
                    disableAdapter: false,
                    state: .toppingUp,
                    action: "Top-Up charging to 100% (now \(telemetry.stateOfCharge)%)"
                )
            }
        } else {
            nextMem.topUpAt100Since = nil
        }

        // 10. Charge Limit + Sailing Mode Hysteresis Band.
        let soc = telemetry.stateOfCharge
        let limit = nextPolicy.chargeLimit
        let floor = nextPolicy.sailingFloorPercent

        if soc >= limit {
            nextMem.sailingLatched = true
            return makeDecision(
                inhibit: true,
                disableAdapter: false,
                state: .holdingAtLimit,
                action: "Holding at \(soc)% (limit \(limit)%, wall bypass active)"
            )
        }

        if nextPolicy.sailing.enabled && nextMem.sailingLatched && soc > floor {
            return makeDecision(
                inhibit: true,
                disableAdapter: false,
                state: .sailingDrifting,
                action: "Sailing drift at \(soc)% (band \(floor)%–\(limit)%, charging inhibited)"
            )
        }

        // Below sailing floor (or sailing disabled and below limit, or never latched yet): charge smoothly to limit.
        nextMem.sailingLatched = false
        return makeDecision(
            inhibit: false,
            disableAdapter: false,
            state: .chargingToLimit,
            action: "Charging \(soc)% → \(limit)%"
        )
    }

    // MARK: - Guided Calibration State Machine (6 Phases)

    private static func evaluateCalibration(
        policy: inout ChargePolicy,
        telemetry: BatteryTelemetrySnapshot,
        calibration: inout CalibrationState,
        memory: inout ControlEngineMemory,
        now: Date
    ) -> ControlDecision {
        let soc = telemetry.stateOfCharge
        let lowTarget = max(hardDischargeFloorPercent, min(30, calibration.lowTargetPercent))
        calibration.lowTargetPercent = lowTarget
        let holdSec = TimeInterval(max(0, calibration.holdMinutesAtFull) * 60)
        let restSec = TimeInterval(max(0, calibration.restMinutesAtLow) * 60)
        let limitTarget = max(hardDischargeFloorPercent, min(100, policy.chargeLimit))
        let phaseStart = calibration.phaseStartedAt ?? now
        let elapsed = max(0, now.timeIntervalSince(phaseStart))
        let preventSleep = policy.sleepPolicy.disableSleepDuringDischarge

        func finish(
            inhibit: Bool,
            disableAdapter: Bool,
            state: DaemonControlState,
            action: String
        ) -> ControlDecision {
            memory.lastDisableAdapter = disableAdapter
            let led = resolveMagSafeLED(
                configured: policy.magSafeLED,
                controlState: state,
                inhibitCharging: inhibit,
                disableAdapter: disableAdapter,
                isExternalConnected: telemetry.isExternalConnected || disableAdapter
            )
            return ControlDecision(
                inhibitCharging: inhibit,
                disableAdapter: disableAdapter,
                ledMode: led,
                controlState: state,
                updatedPolicy: policy,
                updatedCalibration: calibration,
                updatedMemory: memory,
                actionDescription: action,
                preventSleep: preventSleep && calibration.isRunning
            )
        }

        // Phase transitions
        switch calibration.phase {
        case .chargingToFull:
            if soc >= 100 {
                calibration.phase = .holdingAtFull
                calibration.phaseStartedAt = now
                calibration.progressPercent = 20.0
                calibration.statusMessage = "Phase 2/6: Holding at 100% (\(calibration.holdMinutesAtFull)m remaining)"
            }
        case .holdingAtFull:
            if elapsed >= holdSec {
                calibration.phase = .dischargingToLow
                calibration.phaseStartedAt = now
                calibration.progressPercent = 35.0
                calibration.statusMessage = "Phase 3/6: Discharging to \(lowTarget)% (now \(soc)%)"
            }
        case .dischargingToLow:
            if soc <= lowTarget {
                calibration.phase = .restingAtLow
                calibration.phaseStartedAt = now
                calibration.progressPercent = 60.0
                calibration.statusMessage = "Phase 4/6: Resting at \(lowTarget)% (\(calibration.restMinutesAtLow)m remaining)"
            }
        case .restingAtLow:
            if elapsed >= restSec {
                calibration.phase = .rechargingToFull
                calibration.phaseStartedAt = now
                calibration.progressPercent = 70.0
                calibration.statusMessage = "Phase 5/6: Recharging to 100% (now \(soc)%)"
            }
        case .rechargingToFull:
            if soc >= 100 {
                if soc <= limitTarget {
                    calibration.phase = .completed
                    calibration.phaseStartedAt = now
                    calibration.progressPercent = 100.0
                    calibration.statusMessage = "Calibration complete"
                    memory.sailingLatched = true
                } else {
                    calibration.phase = .returningToLimit
                    calibration.phaseStartedAt = now
                    calibration.progressPercent = 90.0
                    calibration.statusMessage = "Phase 6/6: Returning to \(limitTarget)% (now \(soc)%)"
                }
            }
        case .returningToLimit:
            if soc <= limitTarget {
                calibration.phase = .completed
                calibration.phaseStartedAt = now
                calibration.progressPercent = 100.0
                calibration.statusMessage = "Calibration complete"
                memory.sailingLatched = true
            }
        default:
            break
        }

        // Compute current-phase progress, status, and hardware directives
        let currentPhaseElapsed = max(0, now.timeIntervalSince(calibration.phaseStartedAt ?? now))
        switch calibration.phase {
        case .chargingToFull:
            let progress = min(19.9, max(0.0, (Double(soc) / 100.0) * 20.0))
            calibration.progressPercent = progress
            if memory.heatProtectionLatched {
                calibration.statusMessage = "Phase 1/6: Heat protection pause at \(soc)%"
                return finish(inhibit: true, disableAdapter: false, state: .heatPaused, action: calibration.statusMessage)
            }
            calibration.statusMessage = "Phase 1/6: Charging to 100% (now \(soc)%)"
            return finish(inhibit: false, disableAdapter: false, state: .calibrating, action: calibration.statusMessage)

        case .holdingAtFull:
            let frac = holdSec > 0 ? min(1.0, currentPhaseElapsed / holdSec) : 1.0
            calibration.progressPercent = 20.0 + frac * 15.0
            let remMin = Int(ceil(max(0, holdSec - currentPhaseElapsed) / 60.0))
            if memory.heatProtectionLatched {
                calibration.statusMessage = "Phase 2/6: Heat protection pause while holding at 100%"
                return finish(inhibit: true, disableAdapter: false, state: .heatPaused, action: calibration.statusMessage)
            }
            calibration.statusMessage = "Phase 2/6: Holding at 100% (\(remMin)m remaining)"
            return finish(inhibit: false, disableAdapter: false, state: .calibrating, action: calibration.statusMessage)

        case .dischargingToLow:
            let span = Double(max(1, 100 - lowTarget))
            let done = Double(max(0, 100 - soc))
            calibration.progressPercent = 35.0 + min(1.0, done / span) * 25.0
            calibration.statusMessage = "Phase 3/6: Discharging to \(lowTarget)% (now \(soc)%)"
            return finish(inhibit: true, disableAdapter: true, state: .calibrating, action: calibration.statusMessage)

        case .restingAtLow:
            let frac = restSec > 0 ? min(1.0, currentPhaseElapsed / restSec) : 1.0
            calibration.progressPercent = 60.0 + frac * 10.0
            let remMin = Int(ceil(max(0, restSec - currentPhaseElapsed) / 60.0))
            calibration.statusMessage = "Phase 4/6: Resting at \(lowTarget)% (\(remMin)m remaining)"
            return finish(inhibit: true, disableAdapter: false, state: .calibrating, action: calibration.statusMessage)

        case .rechargingToFull:
            let span = Double(max(1, 100 - lowTarget))
            let done = Double(max(0, soc - lowTarget))
            calibration.progressPercent = 70.0 + min(1.0, done / span) * 20.0
            if memory.heatProtectionLatched {
                calibration.statusMessage = "Phase 5/6: Heat protection pause at \(soc)%"
                return finish(inhibit: true, disableAdapter: false, state: .heatPaused, action: calibration.statusMessage)
            }
            calibration.statusMessage = "Phase 5/6: Recharging to 100% (now \(soc)%)"
            return finish(inhibit: false, disableAdapter: false, state: .calibrating, action: calibration.statusMessage)

        case .returningToLimit:
            let span = Double(max(1, 100 - limitTarget))
            let done = Double(max(0, 100 - soc))
            calibration.progressPercent = 90.0 + min(1.0, done / span) * 10.0
            calibration.statusMessage = "Phase 6/6: Returning to \(limitTarget)% (now \(soc)%)"
            return finish(inhibit: true, disableAdapter: true, state: .calibrating, action: calibration.statusMessage)

        case .completed:
            calibration.progressPercent = 100.0
            calibration.statusMessage = "Calibration complete"
            return finish(
                inhibit: true,
                disableAdapter: false,
                state: .holdingAtLimit,
                action: "Calibration complete; holding at \(soc)% (limit \(policy.chargeLimit)%)"
            )

        default:
            return finish(
                inhibit: false,
                disableAdapter: false,
                state: .monitoringOnly,
                action: calibration.statusMessage
            )
        }
    }

    // MARK: - MagSafe LED Smart Sync

    /// Maps configured `MagSafeLEDMode` (especially `.syncState`) to a concrete hardware LED state.
    public static func resolveMagSafeLED(
        configured: MagSafeLEDMode,
        controlState: DaemonControlState,
        inhibitCharging: Bool,
        disableAdapter: Bool,
        isExternalConnected: Bool
    ) -> MagSafeLEDMode {
        guard configured == .syncState else {
            return configured
        }
        guard isExternalConnected else {
            return .auto
        }
        switch controlState {
        case .holdingAtLimit, .sailingDrifting, .heatPaused, .manualPaused:
            return .green
        case .chargingToLimit, .toppingUp:
            return .amber
        case .discharging:
            return .off
        case .calibrating:
            if disableAdapter { return .off }
            if inhibitCharging { return .green }
            return .amber
        case .onBattery, .monitoringOnly:
            return .auto
        }
    }
}

// MARK: - Cool-Charge Acoustic Fan State Machine

/// Persistent hysteresis memory for the deterministic Cool-Charge fan controller.
public struct CoolChargeFanMemory: Codable, Sendable, Equatable {
    /// True while manual Cool-Charge RPM override is latched ON until battery cools to `releaseTempC`.
    public var isOverrideLatched: Bool

    public init(isOverrideLatched: Bool = false) {
        self.isOverrideLatched = isOverrideLatched
    }
}

/// Output fan directive produced by a single `CoolChargeFanEngine` evaluation.
public struct CoolChargeFanDecision: Equatable, Sendable {
    public var overrideActive: Bool
    /// Clamped target RPM when `overrideActive == true`, or `nil` to restore automatic macOS fan control.
    public var targetRPM: Int?
    public var reason: String
    public var updatedMemory: CoolChargeFanMemory

    public init(
        overrideActive: Bool,
        targetRPM: Int?,
        reason: String,
        updatedMemory: CoolChargeFanMemory
    ) {
        self.overrideActive = overrideActive
        self.targetRPM = targetRPM
        self.reason = reason
        self.updatedMemory = updatedMemory
    }
}

/// Pure, deterministic Cool-Charge acoustic fan curve state machine with thermal hysteresis
/// and fast-charge trigger support.
public struct CoolChargeFanEngine: Sendable, Equatable {
    public static let defaultMinRPM: Int = 1200
    public static let defaultMaxRPM: Int = 6500

    public var memory: CoolChargeFanMemory

    public init(memory: CoolChargeFanMemory = .init()) {
        self.memory = memory
    }

    /// Resets any latched override (used on sleep, shutdown, and restoreDefaults).
    public mutating func resetOverride() {
        memory.isOverrideLatched = false
    }

    public mutating func evaluate(
        config: CoolChargeFanConfig,
        telemetry: BatteryTelemetrySnapshot,
        isSystemSleeping: Bool = false
    ) -> CoolChargeFanDecision {
        let decision = Self.evaluate(
            config: config,
            telemetry: telemetry,
            isSystemSleeping: isSystemSleeping,
            memory: memory
        )
        memory = decision.updatedMemory
        return decision
    }

    public static func sanitize(_ config: CoolChargeFanConfig) -> CoolChargeFanConfig {
        var out = config
        out.targetRPM = min(7500, max(1000, out.targetRPM))
        out.triggerTempC = min(55.0, max(25.0, out.triggerTempC))
        out.releaseTempC = min(out.triggerTempC - 0.5, max(18.0, out.releaseTempC))
        out.fastChargeThresholdWatts = min(150.0, max(5.0, out.fastChargeThresholdWatts))
        return out
    }

    public static func clampRPM(_ requestedRPM: Int, fan: FanMetrics) -> Int {
        let minRPM = fan.rpmMin > 0 ? Int(fan.rpmMin.rounded(.up)) : defaultMinRPM
        let maxRPM = fan.rpmMax > Double(minRPM) ? Int(fan.rpmMax.rounded(.down)) : defaultMaxRPM
        return min(maxRPM, max(minRPM, requestedRPM))
    }

    public static func evaluate(
        config: CoolChargeFanConfig,
        telemetry: BatteryTelemetrySnapshot,
        isSystemSleeping: Bool = false,
        memory: CoolChargeFanMemory = .init()
    ) -> CoolChargeFanDecision {
        var nextMem = memory

        // Safety first: never hold manual fan speed while sleeping.
        if isSystemSleeping {
            nextMem.isOverrideLatched = false
            return CoolChargeFanDecision(
                overrideActive: false,
                targetRPM: nil,
                reason: "System sleeping: automatic macOS fan control restored",
                updatedMemory: nextMem
            )
        }

        guard config.enabled else {
            nextMem.isOverrideLatched = false
            return CoolChargeFanDecision(
                overrideActive: false,
                targetRPM: nil,
                reason: "Cool-Charge fan control disabled (automatic macOS fan)",
                updatedMemory: nextMem
            )
        }

        guard telemetry.fan.fanCount > 0 else {
            nextMem.isOverrideLatched = false
            return CoolChargeFanDecision(
                overrideActive: false,
                targetRPM: nil,
                reason: "No controllable fan detected on this Mac",
                updatedMemory: nextMem
            )
        }

        let safe = sanitize(config)
        let targetRPM = clampRPM(safe.targetRPM, fan: telemetry.fan)
        let tempC = telemetry.thermals.batteryTempC
        let chargeWatts = telemetry.powerFlow.batteryPowerWatts

        let tempTriggered = tempC >= safe.triggerTempC
        let fastChargeTriggered = safe.coolWhileFastCharging && chargeWatts >= safe.fastChargeThresholdWatts

        if tempTriggered || fastChargeTriggered {
            nextMem.isOverrideLatched = true
            let reason: String
            if tempTriggered && fastChargeTriggered {
                reason = String(
                    format: "Cool-Charge active (%d RPM): battery %.1f°C ≥ %.1f°C & fast charging %.1fW",
                    targetRPM, tempC, safe.triggerTempC, chargeWatts
                )
            } else if tempTriggered {
                reason = String(
                    format: "Cool-Charge active (%d RPM): battery %.1f°C ≥ %.1f°C",
                    targetRPM, tempC, safe.triggerTempC
                )
            } else {
                reason = String(
                    format: "Cool-Charge active (%d RPM): fast charging %.1fW ≥ %.1fW",
                    targetRPM, chargeWatts, safe.fastChargeThresholdWatts
                )
            }
            return CoolChargeFanDecision(
                overrideActive: true,
                targetRPM: targetRPM,
                reason: reason,
                updatedMemory: nextMem
            )
        }

        if nextMem.isOverrideLatched {
            if tempC <= safe.releaseTempC {
                nextMem.isOverrideLatched = false
                return CoolChargeFanDecision(
                    overrideActive: false,
                    targetRPM: nil,
                    reason: String(
                        format: "Battery cooled to %.1f°C (≤ %.1f°C): automatic macOS fan restored",
                        tempC, safe.releaseTempC
                    ),
                    updatedMemory: nextMem
                )
            } else {
                return CoolChargeFanDecision(
                    overrideActive: true,
                    targetRPM: targetRPM,
                    reason: String(
                        format: "Cool-Charge cooling (%d RPM): %.1f°C → %.1f°C release",
                        targetRPM, tempC, safe.releaseTempC
                    ),
                    updatedMemory: nextMem
                )
            }
        }

        return CoolChargeFanDecision(
            overrideActive: false,
            targetRPM: nil,
            reason: "Cool-Charge standby (automatic macOS fan)",
            updatedMemory: nextMem
        )
    }
}

// MARK: - Automatic macOS Low Power Mode State Machine

/// Persistent session memory for `LowPowerModeEngine`.
public struct LowPowerModeMemory: Codable, Sendable, Equatable {
    /// True ONLY when BatteryBullet itself enabled Low Power Mode, so AC restore never fights manual user settings.
    public var enabledByBatteryBullet: Bool
    /// Prevents repeatedly re-enabling Low Power Mode during the same battery session if the user manually turns it off.
    public var triggeredThisBatterySession: Bool

    public init(
        enabledByBatteryBullet: Bool = false,
        triggeredThisBatterySession: Bool = false
    ) {
        self.enabledByBatteryBullet = enabledByBatteryBullet
        self.triggeredThisBatterySession = triggeredThisBatterySession
    }
}

public enum LowPowerModeAction: String, Codable, Sendable, Equatable {
    case noChange
    case enable
    case disable
}

public struct LowPowerModeDecision: Equatable, Sendable {
    public var action: LowPowerModeAction
    public var expectedActive: Bool
    public var reason: String
    public var updatedMemory: LowPowerModeMemory

    public init(
        action: LowPowerModeAction,
        expectedActive: Bool,
        reason: String,
        updatedMemory: LowPowerModeMemory
    ) {
        self.action = action
        self.expectedActive = expectedActive
        self.reason = reason
        self.updatedMemory = updatedMemory
    }
}

/// Pure, deterministic state machine deciding when to toggle macOS Low Power Mode.
public struct LowPowerModeEngine: Sendable, Equatable {
    public var memory: LowPowerModeMemory

    public init(memory: LowPowerModeMemory = .init()) {
        self.memory = memory
    }

    /// Resets per-session trigger suppression (e.g., when user updates `LowPowerModePolicy`).
    public mutating func resetSessionTrigger() {
        memory.triggeredThisBatterySession = false
    }

    public mutating func commit(_ updatedMemory: LowPowerModeMemory) {
        memory = updatedMemory
    }

    public static func sanitize(_ policy: LowPowerModePolicy) -> LowPowerModePolicy {
        LowPowerModePolicy(
            autoEnableOnBattery: policy.autoEnableOnBattery,
            batteryThresholdPercent: min(100, max(5, policy.batteryThresholdPercent)),
            autoRestoreOnAC: policy.autoRestoreOnAC
        )
    }

    /// Parses `pmset -g` stdout for `lowpowermode 0|1`.
    public static func parsePmsetLowPowerMode(output: String) -> Bool? {
        for rawLine in output.split(whereSeparator: \.isNewline) {
            let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.hasPrefix("lowpowermode") {
                let parts = trimmed.split(whereSeparator: \.isWhitespace)
                if parts.count >= 2, let val = Int(parts[1]) {
                    return val != 0
                }
            }
        }
        return nil
    }

    public func evaluate(
        policy: LowPowerModePolicy,
        telemetry: BatteryTelemetrySnapshot,
        systemLowPowerModeActive: Bool,
        adapterActivelyIsolated: Bool = false
    ) -> LowPowerModeDecision {
        Self.evaluate(
            policy: policy,
            telemetry: telemetry,
            systemLowPowerModeActive: systemLowPowerModeActive,
            adapterActivelyIsolated: adapterActivelyIsolated,
            memory: memory
        )
    }

    public static func evaluate(
        policy: LowPowerModePolicy,
        telemetry: BatteryTelemetrySnapshot,
        systemLowPowerModeActive: Bool,
        adapterActivelyIsolated: Bool = false,
        memory: LowPowerModeMemory = .init()
    ) -> LowPowerModeDecision {
        let safe = sanitize(policy)
        var nextMem = memory

        // Treat SMC-isolated Active Discharge on a desk charger as still attached to AC.
        let isOnBattery = !telemetry.isExternalConnected
            && !telemetry.charger.isAdapterDisabled
            && !adapterActivelyIsolated

        if isOnBattery {
            guard safe.autoEnableOnBattery else {
                if !systemLowPowerModeActive {
                    nextMem.enabledByBatteryBullet = false
                }
                return LowPowerModeDecision(
                    action: .noChange,
                    expectedActive: systemLowPowerModeActive,
                    reason: "Auto Low Power Mode disabled",
                    updatedMemory: nextMem
                )
            }

            let threshold = safe.batteryThresholdPercent
            let meetsThreshold = (threshold >= 100) || (telemetry.stateOfCharge <= threshold)

            if meetsThreshold {
                if systemLowPowerModeActive {
                    nextMem.triggeredThisBatterySession = true
                    return LowPowerModeDecision(
                        action: .noChange,
                        expectedActive: true,
                        reason: "Low Power Mode active on battery (\(telemetry.stateOfCharge)%)",
                        updatedMemory: nextMem
                    )
                }

                if nextMem.triggeredThisBatterySession {
                    // User manually turned Low Power Mode off during this battery session — respect it.
                    nextMem.enabledByBatteryBullet = false
                    return LowPowerModeDecision(
                        action: .noChange,
                        expectedActive: false,
                        reason: "Respecting manual Low Power Mode off during current battery session",
                        updatedMemory: nextMem
                    )
                }

                nextMem.enabledByBatteryBullet = true
                nextMem.triggeredThisBatterySession = true
                return LowPowerModeDecision(
                    action: .enable,
                    expectedActive: true,
                    reason: "Unplugged at \(telemetry.stateOfCharge)% (≤ \(threshold)%): enabling Low Power Mode",
                    updatedMemory: nextMem
                )
            } else {
                if !systemLowPowerModeActive {
                    nextMem.enabledByBatteryBullet = false
                }
                return LowPowerModeDecision(
                    action: .noChange,
                    expectedActive: systemLowPowerModeActive,
                    reason: "On battery at \(telemetry.stateOfCharge)% (waiting for ≤ \(threshold)%)",
                    updatedMemory: nextMem
                )
            }
        } else {
            // Plugged into AC power.
            nextMem.triggeredThisBatterySession = false

            if safe.autoRestoreOnAC && nextMem.enabledByBatteryBullet {
                nextMem.enabledByBatteryBullet = false
                if systemLowPowerModeActive {
                    return LowPowerModeDecision(
                        action: .disable,
                        expectedActive: false,
                        reason: "AC power connected: restoring Low Power Mode off",
                        updatedMemory: nextMem
                    )
                }
                return LowPowerModeDecision(
                    action: .noChange,
                    expectedActive: false,
                    reason: "AC power connected: Low Power Mode already off",
                    updatedMemory: nextMem
                )
            }

            if !systemLowPowerModeActive {
                nextMem.enabledByBatteryBullet = false
            }

            let reason = systemLowPowerModeActive
                ? "Preserving user-enabled Low Power Mode on AC power"
                : "AC power connected: Low Power Mode off"
            return LowPowerModeDecision(
                action: .noChange,
                expectedActive: systemLowPowerModeActive,
                reason: reason,
                updatedMemory: nextMem
            )
        }
    }
}

// MARK: - Adaptive Steady-State Daemon Cadence & Native Limit Refresh Policy

/// Computed GCD timer cadence & coalescing leeway for `batterybulletd`.
public struct DaemonTickSchedule: Equatable, Sendable {
    public var intervalSeconds: TimeInterval
    public var leewayMilliseconds: Int
    public var isSteadyState: Bool

    public init(intervalSeconds: TimeInterval, leewayMilliseconds: Int, isSteadyState: Bool) {
        self.intervalSeconds = intervalSeconds
        self.leewayMilliseconds = leewayMilliseconds
        self.isSteadyState = isSteadyState
    }
}

/// Pure, deterministic scheduler deciding when `batterybulletd` stays at its active cadence (e.g. 2s)
/// vs. relaxing to E-Core-coalesced steady-state cadence (8s, 1s leeway), and whether a periodic
/// `.nativeLimit` refresh actually needs to invoke `nativeLimit.request(target:)` after checking SMC `CHLT`.
public enum DaemonTickScheduler {
    public static let defaultSteadyIntervalSeconds: TimeInterval = 8.0
    public static let defaultActiveLeewayMs: Int = 200
    public static let defaultSteadyLeewayMs: Int = 1000
    public static let defaultIPCActiveWindowSeconds: TimeInterval = 15.0

    public static func schedule(
        controlState: DaemonControlState,
        calibrationRunning: Bool,
        activeDischargeEnabled: Bool,
        fanOverrideActive: Bool,
        secondsSinceLastIPC: TimeInterval,
        baseInterval: TimeInterval = 2.0,
        steadyInterval: TimeInterval = defaultSteadyIntervalSeconds,
        ipcActiveWindowSeconds: TimeInterval = defaultIPCActiveWindowSeconds,
        hasPendingNativeTarget: Bool = false
    ) -> DaemonTickSchedule {
        let clampedBase = min(60.0, max(0.25, baseInterval))
        let isWithinIPCWindow = secondsSinceLastIPC >= 0 && secondsSinceLastIPC < ipcActiveWindowSeconds

        if calibrationRunning || activeDischargeEnabled || fanOverrideActive || isWithinIPCWindow || hasPendingNativeTarget {
            return DaemonTickSchedule(
                intervalSeconds: clampedBase,
                leewayMilliseconds: defaultActiveLeewayMs,
                isSteadyState: false
            )
        }

        switch controlState {
        case .chargingToLimit, .toppingUp, .discharging, .calibrating, .heatPaused:
            return DaemonTickSchedule(
                intervalSeconds: clampedBase,
                leewayMilliseconds: defaultActiveLeewayMs,
                isSteadyState: false
            )

        case .holdingAtLimit, .sailingDrifting, .onBattery, .manualPaused, .monitoringOnly:
            return DaemonTickSchedule(
                intervalSeconds: max(clampedBase, steadyInterval),
                leewayMilliseconds: defaultSteadyLeewayMs,
                isSteadyState: true
            )
        }
    }

    /// Returns `true` ONLY when `nativeLimit.request(target:)` actually needs to run.
    /// During periodic refresh ticks, if cheap in-process SMC `CHLT` already matches `target`
    /// (or `target == 100` with `CHLT` absent/100), skips spawning `pmset -g battlimit`.
    public static func shouldApplyNativeLimit(
        desiredTarget: Int,
        lastAppliedTarget: Int?,
        hardwareCHLT: Int?,
        explicitForce: Bool,
        periodicRefresh: Bool
    ) -> Bool {
        if explicitForce {
            return true
        }
        if lastAppliedTarget != desiredTarget {
            return true
        }
        guard periodicRefresh else {
            return false
        }
        // Periodic drift check via cheap in-process SMC CHLT key.
        if let chlt = hardwareCHLT {
            return chlt != desiredTarget
        }
        // If CHLT is absent when target is 100 (unlimited), treat as matching to avoid unnecessary forks.
        return desiredTarget < 100
    }
}
