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
