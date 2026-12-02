import Foundation
import BatteryBulletCore
import BatteryBulletHardware
import BatteryBulletIPC

/// Stand-in for macOS's limiter that behaves like the unprivileged slider path (80-100, 5% steps).
private final class FakeLimiter: NativeLimiting, @unchecked Sendable {
    var isSupported = true
    var limit = 100
    var failNext = false
    var applyCount = 0
    let available = [80, 85, 90, 95, 100]

    func currentState() -> NativeLimitState? {
        isSupported ? NativeLimitState(limit: limit, enabled: true, available: available) : nil
    }

    func apply(target: Int) -> Result<String, HardwareError> {
        applyCount += 1
        if failNext {
            failNext = false
            return .failure(.writeFailed("macOS did not confirm"))
        }
        let effective = NativeChargeLimit.resolve(target: target, available: available, exact: false)
        limit = effective
        return .success(effective == target ? "macOS limit set to \(effective)%" : "macOS limit set to \(effective)% (asked for \(target)%)")
    }
}

private func decision(
    state: DaemonControlState,
    policy: ChargePolicy,
    inhibit: Bool = false,
    disableAdapter: Bool = false,
    calibration: CalibrationState = .init()
) -> ControlDecision {
    ControlDecision(
        inhibitCharging: inhibit,
        disableAdapter: disableAdapter,
        ledMode: .auto,
        controlState: state,
        updatedPolicy: policy,
        updatedCalibration: calibration,
        updatedMemory: .init(),
        actionDescription: "test",
        preventSleep: false
    )
}

func runNativeLimitTests() -> BBTestSuiteResult {
    var r = BBTestSuiteResult()
    let slider = [80, 85, 90, 95, 100]

    // MARK: - 1. Choosing the limit to request

    r.expect(NativeChargeLimit.resolve(target: 85, available: slider, exact: false) == 85, "85 is offered, keep it")
    r.expect(NativeChargeLimit.resolve(target: 82, available: slider, exact: false) == 80, "82 rounds to nearest offered (80)")
    r.expect(NativeChargeLimit.resolve(target: 83, available: slider, exact: false) == 85, "83 rounds to nearest offered (85)")
    r.expect(NativeChargeLimit.resolve(target: 70, available: slider, exact: false) == 80, "below the slider clamps to its lowest (80)")
    r.expect(NativeChargeLimit.resolve(target: 70, available: slider, exact: true) == 70, "exact mode keeps 70")
    r.expect(NativeChargeLimit.resolve(target: 82, available: slider, exact: true) == 82, "exact mode keeps 82")
    r.expect(NativeChargeLimit.resolve(target: 100, available: slider, exact: false) == 100, "100 means no limit")
    r.expect(NativeChargeLimit.resolve(target: 140, available: slider, exact: true) == 100, "above 100 clamps to 100")
    r.expect(NativeChargeLimit.resolve(target: 60, available: [], exact: false) == 80, "empty offer list falls back to the known slider")

    // MARK: - 1b. Requesting a limit without waiting for macOS

    let quickLimiter = FakeLimiter()
    if case .success(.confirmed(let detail)) = quickLimiter.request(target: 85) {
        r.expect(quickLimiter.limit == 85 && detail.contains("85%"), "request() on a limiter that confirms at once reports confirmed (got: \(detail))")
    } else {
        r.expect(false, "request() on a limiter that confirms at once should report confirmed")
    }
    quickLimiter.failNext = true
    if case .failure = quickLimiter.request(target: 90) {
        r.expect(quickLimiter.limit == 85, "a refused request() must leave the previous limit in place")
    } else {
        r.expect(false, "request() must pass a refusal through as a failure")
    }
    r.expect(NativeLimitRequestOutcome.pending("x") != NativeLimitRequestOutcome.confirmed("x"), "pending and confirmed outcomes are distinct")

    // Read-only checkConfirmation() must never invoke apply() / write.
    let appliesBeforeCheck = quickLimiter.applyCount
    if case .success(.confirmed) = quickLimiter.checkConfirmation(target: 85) {
        r.expect(quickLimiter.applyCount == appliesBeforeCheck, "checkConfirmation() must be strictly read-only without calling apply()")
    } else {
        r.expect(false, "checkConfirmation(85) should confirm when current state is already 85%")
    }
    if case .success(.pending) = quickLimiter.checkConfirmation(target: 90) {
        r.expect(quickLimiter.applyCount == appliesBeforeCheck, "pending checkConfirmation(90) must not call apply()")
    } else {
        r.expect(false, "checkConfirmation(90) should report pending when current state is still 85%")
    }

    // MARK: - 2. Reading what macOS registered (`pmset -g battlimit`)

    let liveSample = """
    Battery level limits:
    (
            {
            Terminated = 0;
            chargeSocLimitDrain = 1;
            chargeSocLimitIsEOC = 1;
            chargeSocLimitNoChargeToFull = 0;
            chargeSocLimitOwner = 3557;
            chargeSocLimitReason = manualChargeLimit;
            chargeSocLimitSoc = 85;
        }
    )
    """
    r.expect(NativeChargeLimit.parseRegisteredManualLimits(liveSample) == [85], "live M5 sample should parse to [85]")
    r.expect(NativeChargeLimit.parseRegisteredManualLimits("No battery level limits set\n") == [], "no limits set parses to empty")

    let terminated = liveSample.replacingOccurrences(of: "Terminated = 0", with: "Terminated = 1")
    r.expect(NativeChargeLimit.parseRegisteredManualLimits(terminated) == [], "a terminated limit no longer counts")

    let otherReason = liveSample.replacingOccurrences(of: "manualChargeLimit", with: "\"optimizedCharging\"")
    r.expect(NativeChargeLimit.parseRegisteredManualLimits(otherReason) == [], "limits set for another reason are not ours")

    let twoRows = """
    Battery level limits:
    (
        { Terminated = 0; chargeSocLimitReason = somethingElse; chargeSocLimitSoc = 50; },
        { Terminated = 0; chargeSocLimitReason = manualChargeLimit; chargeSocLimitSoc = 90; }
    )
    """
    r.expect(NativeChargeLimit.parseRegisteredManualLimits(twoRows) == [90], "only the manual row is returned")
    r.expect(NativeChargeLimit.parseRegisteredManualLimits("something unexpected") == nil, "unknown output is never guessed")
    r.expect(NativeChargeLimit.parseRegisteredManualLimits("Battery level limits:\n({ Terminated = 0; })") == nil, "a row without a limit is unknown, not empty")

    // MARK: - 2b. Deciding whether macOS really took a limit

    typealias Limiter = NativeChargeLimit
    r.expect(Limiter.confirmation(wanted: 85, registered: [85], sliderLimit: 85, usedSlider: true) == .enforced, "registered 85 -> enforced")
    r.expect(Limiter.confirmation(wanted: 85, registered: [85, 85], sliderLimit: 85, usedSlider: true) == .enforced, "duplicate 85 rows -> enforced")
    r.expect(Limiter.confirmation(wanted: 85, registered: [70, 85], sliderLimit: 85, usedSlider: true) == .mismatch, "stale lower 70 cap still wins -> not confirmed")
    r.expect(Limiter.confirmation(wanted: 85, registered: [100], sliderLimit: 85, usedSlider: true) == .mismatch, "plugged in but still enforcing 100 -> not confirmed")
    r.expect(Limiter.confirmation(wanted: 85, registered: [], sliderLimit: 85, usedSlider: true) == .accepted, "on battery nothing is registered; the slider value is enough")
    r.expect(Limiter.confirmation(wanted: 85, registered: [], sliderLimit: 100, usedSlider: true) == .mismatch, "on battery and the slider did not move -> not confirmed")
    r.expect(Limiter.confirmation(wanted: 100, registered: [], sliderLimit: 85, usedSlider: true) == .mismatch, "asking for no limit while the slider says 85 is not already done")
    r.expect(Limiter.confirmation(wanted: 100, registered: [], sliderLimit: 100, usedSlider: true) == .accepted, "no registration and slider at 100 -> no limit")
    r.expect(Limiter.confirmation(wanted: 85, registered: nil, sliderLimit: 85, usedSlider: true) == .accepted, "unreadable registration falls back to the slider")
    r.expect(Limiter.confirmation(wanted: 70, registered: [70], sliderLimit: 80, usedSlider: false) == .enforced, "exact 70 registered -> enforced even though the slider shows 80")
    r.expect(Limiter.confirmation(wanted: 70, registered: [80], sliderLimit: 80, usedSlider: false) == .mismatch, "exact 70 requested but 80 enforced -> not confirmed")
    r.expect(Limiter.confirmation(wanted: 70, registered: [], sliderLimit: 80, usedSlider: false) == .accepted, "exact target on battery waits for a charger")
    r.expect(Limiter.confirmation(wanted: 70, registered: nil, sliderLimit: 80, usedSlider: false) == .mismatch, "unreadable pmset output must never confirm an exact target")

    // MARK: - 3. Engine decision -> one target for macOS

    var policy = ChargePolicy()
    policy.isEnabled = true
    policy.chargeLimit = 80

    r.expect(NativeLimitPlanner.target(decision: decision(state: .holdingAtLimit, policy: policy, inhibit: true), stateOfCharge: 80) == 80, "holding -> the limit")
    r.expect(NativeLimitPlanner.target(decision: decision(state: .chargingToLimit, policy: policy), stateOfCharge: 62) == 80, "charging -> the limit, so macOS stops there even if we are asleep")
    r.expect(NativeLimitPlanner.target(decision: decision(state: .sailingDrifting, policy: policy, inhibit: true), stateOfCharge: 77) == 77, "sailing -> hold current level instead of micro-charging back to limit")
    r.expect(NativeLimitPlanner.target(decision: decision(state: .sailingDrifting, policy: policy, inhibit: true), stateOfCharge: 84) == 80, "sailing above limit still caps at limit")
    r.expect(NativeLimitPlanner.target(decision: decision(state: .onBattery, policy: policy), stateOfCharge: 40) == 80, "on battery -> keep the limit registered")
    r.expect(NativeLimitPlanner.target(decision: decision(state: .toppingUp, policy: policy), stateOfCharge: 81) == 100, "top-up -> no limit")
    r.expect(NativeLimitPlanner.target(decision: decision(state: .manualPaused, policy: policy, inhibit: true), stateOfCharge: 67) == 67, "manual pause -> hold the current level")
    r.expect(NativeLimitPlanner.target(decision: decision(state: .heatPaused, policy: policy, inhibit: true), stateOfCharge: 91) == 91, "heat pause -> hold the current level")

    var disabled = policy
    disabled.isEnabled = false
    r.expect(NativeLimitPlanner.target(decision: decision(state: .holdingAtLimit, policy: disabled), stateOfCharge: 90) == 100, "disabled policy -> no limit")

    var discharging = policy
    discharging.activeDischargeEnabled = true
    discharging.dischargeTargetPercent = 60
    r.expect(NativeLimitPlanner.target(decision: decision(state: .discharging, policy: discharging, inhibit: true, disableAdapter: true), stateOfCharge: 85) == 60, "discharge -> the discharge target")
    discharging.dischargeTargetPercent = 5
    r.expect(NativeLimitPlanner.target(decision: decision(state: .discharging, policy: discharging, inhibit: true, disableAdapter: true), stateOfCharge: 85) == ControlEngine.hardDischargeFloorPercent, "discharge never goes below the safety floor")

    var calibration = CalibrationState()
    calibration.lowTargetPercent = 20
    calibration.phase = .dischargingToLow
    r.expect(NativeLimitPlanner.target(decision: decision(state: .calibrating, policy: policy, inhibit: true, disableAdapter: true, calibration: calibration), stateOfCharge: 70) == 20, "calibration drain -> its low target")
    calibration.phase = .returningToLimit
    r.expect(NativeLimitPlanner.target(decision: decision(state: .calibrating, policy: policy, inhibit: true, disableAdapter: true, calibration: calibration), stateOfCharge: 92) == 80, "calibration Phase 6 (returningToLimit) -> chargeLimit (80%), not lowTargetPercent (20%)")
    calibration.phase = .restingAtLow
    r.expect(NativeLimitPlanner.target(decision: decision(state: .calibrating, policy: policy, inhibit: true, calibration: calibration), stateOfCharge: 55) == 55, "calibration rest -> hold the current level")
    calibration.phase = .chargingToFull
    r.expect(NativeLimitPlanner.target(decision: decision(state: .calibrating, policy: policy, calibration: calibration), stateOfCharge: 55) == 100, "calibration charge -> no limit")

    // MARK: - 4. App/CLI control without a daemon

    let suiteName = "bb.selftest.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suiteName)!
    defer { defaults.removePersistentDomain(forName: suiteName) }

    let limiter = FakeLimiter()
    let telemetryBox = TelemetryBox()
    let local = LocalNativeControl(
        limiter: limiter,
        defaults: defaults,
        readTelemetry: { telemetryBox.value },
        readCapabilities: { SMCCapabilities(chargeInhibitBackend: .nativeLimit) }
    )

    r.expect(local.handle(.ping)?.ok == true, "local control answers ping when the limiter exists")

    let set85 = local.handle(.setLimit(85))
    r.expect(set85?.ok == true && limiter.limit == 85, "setLimit(85) sets the macOS limit")
    r.expect(set85?.status?.daemonVersion == "2.0.0 (no daemon)", "local status reports v2.0.0 (no daemon), got \(set85?.status?.daemonVersion ?? "nil")")
    r.expect(set85?.status?.activePolicy.chargeLimit == 85 && set85?.status?.activePolicy.isEnabled == true, "status reflects the 85% limit")
    r.expect(set85?.status?.isRunningAsRoot == false, "local status never claims to be the root daemon")
    r.expect(set85?.status?.activePolicy.sailing.enabled == false, "local status does not claim sailing is active")

    let set70 = local.handle(.setLimit(70))
    r.expect(set70?.ok == true && limiter.limit == 80, "setLimit(70) is rounded up to what macOS offers without root")
    r.expect(set70?.message.contains("70") == true, "the rounding is reported, got \(set70?.message ?? "nil")")
    r.expect(set70?.status?.activePolicy.chargeLimit == 80, "status shows the limit actually in force (80)")

    let topUp = local.handle(.startTopUp)
    r.expect(topUp?.ok == true && limiter.limit == 100, "Top-Up lifts the limit")
    r.expect(topUp?.status?.activePolicy.topUpActive == true && topUp?.status?.activePolicy.chargeLimit == 80, "Top-Up status remembers the 80% limit")

    // Failed cancelTopUp must preserve the saved previous limit so a retry still restores it.
    limiter.failNext = true
    let failedCancel = local.handle(.cancelTopUp)
    r.expect(failedCancel?.ok == false && failedCancel?.status?.activePolicy.topUpActive == true && failedCancel?.status?.activePolicy.chargeLimit == 80, "failed cancelTopUp preserves previous limit")
    let cancel = local.handle(.cancelTopUp)
    r.expect(cancel?.ok == true && limiter.limit == 80, "cancelling Top-Up restores the previous limit")

    _ = local.handle(.startTopUp)
    telemetryBox.value = BatteryTelemetrySnapshot(stateOfCharge: 100, exactStateOfCharge: 100, isExternalConnected: true, isCharging: false, isFullyCharged: true)
    Thread.sleep(forTimeInterval: 2.1) // let the status cache expire
    // If finishTopUpIfFull() fails to re-apply the previous limit, it must keep the saved key for retry.
    limiter.failNext = true
    let failedFinish = local.handle(.getStatus)
    r.expect(limiter.limit == 100 && failedFinish?.status?.activePolicy.topUpActive == true, "failed auto-finish preserves previous limit for retry")
    // Immediately retrying (with cachedState still fresh at 100%) must restore 80% AND invalidate cachedState!
    let afterFull = local.handle(.getStatus)
    r.expect(limiter.limit == 80, "a finished Top-Up puts the limit back, got \(limiter.limit)")
    r.expect(afterFull?.status?.activePolicy.chargeLimit == 80, "finished Top-Up immediately refreshes cachedState to 80%, got \(String(describing: afterFull?.status?.activePolicy.chargeLimit))")
    r.expect(afterFull?.status?.activePolicy.topUpActive == false, "Top-Up is no longer reported once finished")

    let sailing = local.handle(.setSailing(enabled: true, dropPercent: 5))
    r.expect(sailing?.ok == false && sailing?.message.contains("daemon") == true && sailing?.message.contains("BatteryBullet Settings -> General") == true, "sailing is refused with updated Settings hint")
    r.expect(local.handle(.startCalibration(lowTargetPercent: 20, holdMinutesAtFull: 60, restMinutesAtLow: 60))?.ok == false, "calibration is refused without the daemon")
    r.expect(local.handle(.setMagSafeLED(.green))?.ok == false, "LED control is refused without the daemon")

    limiter.failNext = true
    let failed = local.handle(.setLimit(90))
    r.expect(failed?.ok == false && limiter.limit == 80, "a limit macOS does not confirm is reported as a failure")

    let restore = local.handle(.restoreDefaults)
    r.expect(restore?.ok == true && limiter.limit == 100, "restore lifts the limit")
    r.expect(restore?.status?.activePolicy.isEnabled == false, "no limit means the policy is reported as off")

    limiter.isSupported = false
    r.expect(local.handle(.setLimit(80)) == nil, "no limiter -> not handled here, so the caller reports the daemon is missing")

    // Control state shown without a daemon
    let plugged = BatteryTelemetrySnapshot(stateOfCharge: 80, exactStateOfCharge: 80, isExternalConnected: true, isCharging: false)
    r.expect(LocalNativeControl.controlState(limit: 80, toppingUp: false, telemetry: plugged) == .holdingAtLimit, "plugged in at the limit -> holding")
    let charging = BatteryTelemetrySnapshot(stateOfCharge: 70, exactStateOfCharge: 70, isExternalConnected: true, isCharging: true)
    r.expect(LocalNativeControl.controlState(limit: 80, toppingUp: false, telemetry: charging) == .chargingToLimit, "charging below the limit -> charging")
    let above = BatteryTelemetrySnapshot(stateOfCharge: 90, exactStateOfCharge: 90, isExternalConnected: true, isCharging: false)
    r.expect(LocalNativeControl.controlState(limit: 80, toppingUp: false, telemetry: above) == .discharging, "above the limit -> draining down")
    let unplugged = BatteryTelemetrySnapshot(stateOfCharge: 50, exactStateOfCharge: 50, isExternalConnected: false, isCharging: false)
    r.expect(LocalNativeControl.controlState(limit: 80, toppingUp: false, telemetry: unplugged) == .onBattery, "unplugged -> on battery")

    return r
}

private final class TelemetryBox: @unchecked Sendable {
    var value: BatteryTelemetrySnapshot? = BatteryTelemetrySnapshot(
        stateOfCharge: 85,
        exactStateOfCharge: 85,
        isExternalConnected: true,
        isCharging: false
    )
}
