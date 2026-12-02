import Foundation
import Darwin
import BatteryBulletCore
import BatteryBulletIPC

private func makeSnapshot(
    soc: Int = 80,
    isExternalConnected: Bool = true,
    isCharging: Bool = false,
    isFullyCharged: Bool = false,
    batteryTempC: Double = 27.0,
    isAdapterDisabled: Bool = false,
    batteryPowerWatts: Double = 0,
    fanCount: Int = 1,
    rpmMin: Double = 2317,
    rpmMax: Double = 6550
) -> BatteryTelemetrySnapshot {
    BatteryTelemetrySnapshot(
        stateOfCharge: soc,
        exactStateOfCharge: Double(soc),
        isExternalConnected: isExternalConnected,
        isCharging: isCharging,
        isFullyCharged: isFullyCharged,
        powerFlow: PowerFlowMetrics(batteryPowerWatts: batteryPowerWatts),
        thermals: ThermalMetrics(batteryTempC: batteryTempC),
        charger: ChargerStatusMetrics(isAdapterDisabled: isAdapterDisabled),
        fan: FanMetrics(fanCount: fanCount, rpmActual: rpmMin, rpmMin: rpmMin, rpmMax: rpmMax)
    )
}

func runDaemonTests() -> BBTestSuiteResult {
    var r = BBTestSuiteResult()

    // MARK: - 1. Basic Charge Limit, Disabled Policy & On-Battery
    do {
        var engine = ControlEngine()
        let policy = ChargePolicy(chargeLimit: 80, sailing: SailingConfig(enabled: false, dropPercent: 5))

        let d1 = engine.evaluate(policy: policy, telemetry: makeSnapshot(soc: 60), calibration: CalibrationState())
        r.expect(d1.inhibitCharging == false, "Below limit should allow charging")
        r.expect(d1.disableAdapter == false, "Below limit should keep adapter enabled")
        r.expect(d1.controlState == .chargingToLimit, "Below limit state is chargingToLimit")

        let d2 = engine.evaluate(policy: policy, telemetry: makeSnapshot(soc: 80), calibration: CalibrationState())
        r.expect(d2.inhibitCharging == true, "At limit should inhibit charging")
        r.expect(d2.disableAdapter == false, "At limit should keep wall bypass enabled")
        r.expect(d2.controlState == .holdingAtLimit, "At limit state is holdingAtLimit")

        let d3 = engine.evaluate(policy: policy, telemetry: makeSnapshot(soc: 92), calibration: CalibrationState())
        r.expect(d3.inhibitCharging == true, "Above limit should inhibit charging")
        r.expect(d3.controlState == .holdingAtLimit, "Above limit state is holdingAtLimit")

        // Sailing disabled: dropping 1% below limit resumes charging immediately
        let d4 = engine.evaluate(policy: policy, telemetry: makeSnapshot(soc: 79), calibration: CalibrationState())
        r.expect(d4.inhibitCharging == false, "Sailing disabled: 79% < 80% immediately resumes charging")
        r.expect(d4.controlState == .chargingToLimit, "Sailing disabled: 79% state is chargingToLimit")

        // Policy disabled
        var disabledPolicy = policy
        disabledPolicy.isEnabled = false
        let d5 = engine.evaluate(policy: disabledPolicy, telemetry: makeSnapshot(soc: 95), calibration: CalibrationState())
        r.expect(d5.inhibitCharging == false, "Disabled policy does not inhibit charging")
        r.expect(d5.disableAdapter == false, "Disabled policy keeps adapter enabled")
        r.expect(d5.controlState == .monitoringOnly, "Disabled policy reports monitoringOnly when plugged in")

        // Unplugged on battery
        let d6 = engine.evaluate(policy: policy, telemetry: makeSnapshot(soc: 75, isExternalConnected: false), calibration: CalibrationState())
        r.expect(d6.inhibitCharging == false, "Unplugged does not inhibit")
        r.expect(d6.disableAdapter == false, "Unplugged does not disable adapter")
        r.expect(d6.controlState == .onBattery, "Unplugged state is onBattery")
    }

    // MARK: - 2. Sailing Mode Hysteresis Band (75% - 80%)
    do {
        var engine = ControlEngine()
        let policy = ChargePolicy(chargeLimit: 80, sailing: SailingConfig(enabled: true, dropPercent: 5))

        // Charging up to limit
        let c1 = engine.evaluate(policy: policy, telemetry: makeSnapshot(soc: 77), calibration: CalibrationState())
        r.expect(c1.controlState == .chargingToLimit && !c1.inhibitCharging, "Pre-latch at 77% charges toward 80%")

        // Hit 80% -> latch holding
        let c2 = engine.evaluate(policy: policy, telemetry: makeSnapshot(soc: 80), calibration: CalibrationState())
        r.expect(c2.controlState == .holdingAtLimit && c2.inhibitCharging, "At 80% holds and latches sailing")
        r.expect(c2.updatedMemory.sailingLatched == true, "Sailing latch becomes true at chargeLimit")

        // Drift down inside band: 79, 78, 77, 76 MUST stay inhibited in sailingDrifting
        for driftSoc in [79, 78, 77, 76] {
            let drift = engine.evaluate(policy: policy, telemetry: makeSnapshot(soc: driftSoc), calibration: CalibrationState())
            r.expect(drift.controlState == .sailingDrifting, "Sailing drift at \(driftSoc)% reports sailingDrifting")
            r.expect(drift.inhibitCharging == true, "Sailing drift at \(driftSoc)% keeps charging inhibited")
            r.expect(drift.disableAdapter == false, "Sailing drift at \(driftSoc)% keeps wall bypass")
        }

        // Hit floor at 75% -> unlatch & resume charging
        let floorDec = engine.evaluate(policy: policy, telemetry: makeSnapshot(soc: 75), calibration: CalibrationState())
        r.expect(floorDec.controlState == .chargingToLimit, "At 75% floor resumes chargingToLimit")
        r.expect(floorDec.inhibitCharging == false, "At 75% floor clears inhibit")
        r.expect(floorDec.updatedMemory.sailingLatched == false, "At 75% floor unlatches sailing")

        // Charging back up 76 -> 79 MUST stay charging (no premature re-latch!)
        for riseSoc in [76, 77, 78, 79] {
            let rise = engine.evaluate(policy: policy, telemetry: makeSnapshot(soc: riseSoc), calibration: CalibrationState())
            r.expect(rise.controlState == .chargingToLimit && !rise.inhibitCharging, "Rising at \(riseSoc)% continues charging to 80%")
        }

        // Reaches 80% again -> re-latches
        let top = engine.evaluate(policy: policy, telemetry: makeSnapshot(soc: 80), calibration: CalibrationState())
        r.expect(top.controlState == .holdingAtLimit && top.inhibitCharging, "Reaching 80% again re-latches holdingAtLimit")
    }

    // MARK: - 3. Heat Protection Cutoff & Cooldown Hysteresis
    do {
        var engine = ControlEngine()
        let policy = ChargePolicy(
            chargeLimit: 80,
            heatProtection: HeatProtectionConfig(enabled: true, maxTempC: 36.0, resumeTempC: 32.0)
        )

        let cool = engine.evaluate(policy: policy, telemetry: makeSnapshot(soc: 50, batteryTempC: 35.5), calibration: CalibrationState())
        r.expect(cool.controlState == .chargingToLimit && !cool.inhibitCharging, "35.5C below maxTempC allows charging")

        let hot = engine.evaluate(policy: policy, telemetry: makeSnapshot(soc: 50, batteryTempC: 36.0), calibration: CalibrationState())
        r.expect(hot.controlState == .heatPaused && hot.inhibitCharging, "36.0C triggers heatPaused & inhibits")
        r.expect(hot.disableAdapter == false, "Heat protection keeps adapter enabled (wall bypass)")

        let warmMid = engine.evaluate(policy: policy, telemetry: makeSnapshot(soc: 50, batteryTempC: 34.0), calibration: CalibrationState())
        r.expect(warmMid.controlState == .heatPaused && warmMid.inhibitCharging, "34.0C stays heatPaused inside cooldown hysteresis")

        let warmNear = engine.evaluate(policy: policy, telemetry: makeSnapshot(soc: 50, batteryTempC: 32.1), calibration: CalibrationState())
        r.expect(warmNear.controlState == .heatPaused && warmNear.inhibitCharging, "32.1C stays heatPaused above resumeTempC")

        let cooled = engine.evaluate(policy: policy, telemetry: makeSnapshot(soc: 50, batteryTempC: 32.0), calibration: CalibrationState())
        r.expect(cooled.controlState == .chargingToLimit && !cooled.inhibitCharging, "32.0C unlatches heat protection and resumes charging")

        // Heat protection overrides One-Shot Top-Up without cancelling topUpActive
        var topUpPolicy = policy
        topUpPolicy.topUpActive = true
        let hotTopUp = engine.evaluate(policy: topUpPolicy, telemetry: makeSnapshot(soc: 85, batteryTempC: 37.5), calibration: CalibrationState())
        r.expect(hotTopUp.controlState == .heatPaused && hotTopUp.inhibitCharging, "Heat protection overrides Top-Up at 37.5C")
        r.expect(hotTopUp.updatedPolicy.topUpActive == true, "Heat pause preserves topUpActive flag for later resume")

        let resumedTopUp = engine.evaluate(policy: hotTopUp.updatedPolicy, telemetry: makeSnapshot(soc: 85, batteryTempC: 31.5), calibration: CalibrationState())
        r.expect(resumedTopUp.controlState == .toppingUp && !resumedTopUp.inhibitCharging, "Cooling to 31.5C automatically resumes Top-Up")
    }

    // MARK: - 4. One-Shot Top-Up Auto-Revert (isFullyCharged & 10-min dwell)
    do {
        // Case A: Auto-revert immediately on soc == 100 && isFullyCharged == true
        var engineA = ControlEngine()
        let topPolicy = ChargePolicy(chargeLimit: 80, topUpActive: true)

        let charging = engineA.evaluate(policy: topPolicy, telemetry: makeSnapshot(soc: 88, isFullyCharged: false), calibration: CalibrationState())
        r.expect(charging.controlState == .toppingUp && !charging.inhibitCharging, "Top-Up charges past 80% limit at 88%")
        r.expect(charging.updatedPolicy.topUpActive == true, "Top-Up stays active while below 100%")

        let full = engineA.evaluate(policy: charging.updatedPolicy, telemetry: makeSnapshot(soc: 100, isFullyCharged: true), calibration: CalibrationState())
        r.expect(full.updatedPolicy.topUpActive == false, "Top-Up auto-disables when soc=100 && isFullyCharged=true")
        r.expect(full.inhibitCharging == true && full.controlState == .holdingAtLimit, "Top-Up completion transitions immediately to holdingAtLimit")

        // Case B: Auto-revert after 10 minutes at 100% even if isFullyCharged lags false
        var engineB = ControlEngine()
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)

        let at100Start = engineB.evaluate(policy: topPolicy, telemetry: makeSnapshot(soc: 100, isFullyCharged: false), calibration: CalibrationState(), now: t0)
        r.expect(at100Start.updatedPolicy.topUpActive == true && at100Start.controlState == .toppingUp, "Top-Up saturates at 100% when isFullyCharged is false")

        let at100Min9 = engineB.evaluate(policy: at100Start.updatedPolicy, telemetry: makeSnapshot(soc: 100, isFullyCharged: false), calibration: CalibrationState(), now: t0.addingTimeInterval(9 * 60))
        r.expect(at100Min9.updatedPolicy.topUpActive == true && at100Min9.controlState == .toppingUp, "Top-Up remains active at 9 min dwell")

        let at100Min10 = engineB.evaluate(policy: at100Min9.updatedPolicy, telemetry: makeSnapshot(soc: 100, isFullyCharged: false), calibration: CalibrationState(), now: t0.addingTimeInterval(10 * 60))
        r.expect(at100Min10.updatedPolicy.topUpActive == false, "Top-Up auto-disables after 10 min at 100%")
        r.expect(at100Min10.inhibitCharging == true && at100Min10.controlState == .holdingAtLimit, "Top-Up 10-min revert inhibits charging")
    }

    // MARK: - 5. Active Discharge & Hard 15% Safety Floor
    do {
        var engine = ControlEngine()
        // Discharge down to default chargeLimit (80%)
        let disPolicy = ChargePolicy(chargeLimit: 80, activeDischargeEnabled: true, dischargeTargetPercent: nil)

        let d1 = engine.evaluate(policy: disPolicy, telemetry: makeSnapshot(soc: 90), calibration: CalibrationState())
        r.expect(d1.disableAdapter == true && d1.inhibitCharging == true, "Active discharge isolates adapter at 90% > 80%")
        r.expect(d1.controlState == .discharging, "Active discharge state is discharging")
        r.expect(d1.preventSleep == true, "Active discharge requests sleep prevention when enabled")

        // Simulate macOS reporting ExternalConnected=false while CHIE adapter isolation is active
        let d2 = engine.evaluate(
            policy: d1.updatedPolicy,
            telemetry: makeSnapshot(soc: 85, isExternalConnected: false, isAdapterDisabled: true),
            calibration: CalibrationState()
        )
        r.expect(d2.disableAdapter == true && d2.controlState == .discharging, "Active discharge continues cleanly while SMC adapter isolation hides AC")

        // Reach 80% target -> stops cleanly & holds at limit
        let d3 = engine.evaluate(
            policy: d2.updatedPolicy,
            telemetry: makeSnapshot(soc: 80, isExternalConnected: false, isAdapterDisabled: true),
            calibration: CalibrationState()
        )
        r.expect(d3.updatedPolicy.activeDischargeEnabled == false, "Active discharge auto-disables at target 80%")
        r.expect(d3.disableAdapter == false, "Active discharge re-enables adapter at target 80%")
        r.expect(d3.inhibitCharging == true && d3.controlState == .holdingAtLimit, "Active discharge transitions to holdingAtLimit at 80%")
        r.expect(d3.preventSleep == false, "Sleep prevention released when discharge completes")

        // Hard 15% safety floor test (even if caller asks for targetPercent = 5%)
        var floorEngine = ControlEngine()
        let unsafePolicy = ChargePolicy(chargeLimit: 80, activeDischargeEnabled: true, dischargeTargetPercent: 5)

        let f16 = floorEngine.evaluate(policy: unsafePolicy, telemetry: makeSnapshot(soc: 16), calibration: CalibrationState())
        r.expect(f16.disableAdapter == true && f16.controlState == .discharging, "Discharge allowed at 16% above 15% safety floor")

        let f15 = floorEngine.evaluate(policy: f16.updatedPolicy, telemetry: makeSnapshot(soc: 15), calibration: CalibrationState())
        r.expect(f15.disableAdapter == false, "Hard 15% safety floor MUST re-enable adapter at 15%")
        r.expect(f15.updatedPolicy.activeDischargeEnabled == false, "Hard 15% safety floor MUST disable activeDischargeEnabled")
        r.expect(f15.preventSleep == false, "Hard 15% safety floor releases sleep prevention")
    }

    // MARK: - 6. Manual Pause & Sleep Policy
    do {
        var engine = ControlEngine()
        let pausedPolicy = ChargePolicy(chargeLimit: 80, manualChargePaused: true)
        let p = engine.evaluate(policy: pausedPolicy, telemetry: makeSnapshot(soc: 40), calibration: CalibrationState())
        r.expect(p.inhibitCharging == true && p.disableAdapter == false && p.controlState == .manualPaused, "Manual pause inhibits charging even below limit")

        var sleepEngine = ControlEngine()
        sleepEngine.setSystemSleeping(true)
        let normalPolicy = ChargePolicy(chargeLimit: 80, sleepPolicy: SleepPolicyConfig(stopChargingWhenSleeping: true))
        let s = sleepEngine.evaluate(policy: normalPolicy, telemetry: makeSnapshot(soc: 50), calibration: CalibrationState())
        r.expect(s.inhibitCharging == true && s.disableAdapter == false, "Sleeping with stopChargingWhenSleeping inhibits charging")
    }

    // MARK: - 7. Full 6-Phase Guided Calibration State Machine
    do {
        var engine = ControlEngine()
        let policy = ChargePolicy(
            chargeLimit: 80,
            heatProtection: HeatProtectionConfig(enabled: true, maxTempC: 36.0, resumeTempC: 32.0),
            sleepPolicy: SleepPolicyConfig(disableSleepDuringDischarge: true)
        )
        let t0 = Date(timeIntervalSince1970: 1_700_100_000)
        // Request 10% low target -> must clamp to hard 15% floor
        var cal = ControlEngine.startCalibration(lowTargetPercent: 10, holdMinutesAtFull: 45, restMinutesAtLow: 30, now: t0)
        r.expect(cal.phase == .chargingToFull, "Calibration starts in Phase 1 (chargingToFull)")
        r.expect(cal.lowTargetPercent == 15, "Calibration clamps lowTargetPercent to hard 15% floor")

        // Phase 1: Charging to 100%
        let p1 = engine.evaluate(policy: policy, telemetry: makeSnapshot(soc: 60), calibration: cal, now: t0.addingTimeInterval(60))
        cal = p1.updatedCalibration
        r.expect(cal.phase == .chargingToFull && !p1.inhibitCharging && !p1.disableAdapter, "Phase 1 charges toward 100%")
        r.expect(p1.controlState == .calibrating && p1.preventSleep == true, "Phase 1 reports calibrating & prevents sleep")
        r.expect(cal.progressPercent > 0 && cal.progressPercent < 20, "Phase 1 progress in (0, 20)")

        // Phase 1 respects heat protection
        let p1Hot = engine.evaluate(policy: policy, telemetry: makeSnapshot(soc: 75, batteryTempC: 38.0), calibration: cal, now: t0.addingTimeInterval(120))
        cal = p1Hot.updatedCalibration
        r.expect(p1Hot.controlState == .heatPaused && p1Hot.inhibitCharging, "Phase 1 pauses for heat protection at 38C")

        let p1Cool = engine.evaluate(policy: policy, telemetry: makeSnapshot(soc: 75, batteryTempC: 31.0), calibration: cal, now: t0.addingTimeInterval(180))
        cal = p1Cool.updatedCalibration
        r.expect(p1Cool.controlState == .calibrating && !p1Cool.inhibitCharging, "Phase 1 resumes charging after cooling to 31C")

        // Phase 1 -> Phase 2 (holdingAtFull) when soc hits 100%
        let tHoldStart = t0.addingTimeInterval(600)
        let p2Start = engine.evaluate(policy: policy, telemetry: makeSnapshot(soc: 100), calibration: cal, now: tHoldStart)
        cal = p2Start.updatedCalibration
        r.expect(cal.phase == .holdingAtFull, "Reaching 100% enters Phase 2 (holdingAtFull)")
        r.expect(!p2Start.inhibitCharging && !p2Start.disableAdapter, "Phase 2 saturates on AC power")
        r.expect(abs(cal.progressPercent - 20.0) < 0.01, "Phase 2 starts at 20% progress")

        // Mid-hold (22.5 min)
        let p2Mid = engine.evaluate(policy: policy, telemetry: makeSnapshot(soc: 100), calibration: cal, now: tHoldStart.addingTimeInterval(22.5 * 60))
        cal = p2Mid.updatedCalibration
        r.expect(cal.phase == .holdingAtFull && cal.progressPercent > 25 && cal.progressPercent < 30, "Phase 2 mid-hold progress ~27.5%")

        // Phase 2 -> Phase 3 (dischargingToLow) after 45 min
        let tDisStart = tHoldStart.addingTimeInterval(45 * 60)
        let p3Start = engine.evaluate(policy: policy, telemetry: makeSnapshot(soc: 100), calibration: cal, now: tDisStart)
        cal = p3Start.updatedCalibration
        r.expect(cal.phase == .dischargingToLow, "After 45m hold enters Phase 3 (dischargingToLow)")
        r.expect(p3Start.disableAdapter == true && p3Start.inhibitCharging == true, "Phase 3 enables active discharge (disableAdapter=true)")
        r.expect(abs(cal.progressPercent - 35.0) < 0.01, "Phase 3 starts at 35% progress")

        // Mid-discharge at 50%
        let p3Mid = engine.evaluate(policy: policy, telemetry: makeSnapshot(soc: 50, isExternalConnected: false, isAdapterDisabled: true), calibration: cal, now: tDisStart.addingTimeInterval(1800))
        cal = p3Mid.updatedCalibration
        r.expect(cal.phase == .dischargingToLow && p3Mid.disableAdapter == true, "Phase 3 continues discharging at 50%")
        r.expect(cal.progressPercent > 45 && cal.progressPercent < 55, "Phase 3 progress advances smoothly")

        // Phase 3 -> Phase 4 (restingAtLow) at 15%
        let tRestStart = tDisStart.addingTimeInterval(3600)
        let p4Start = engine.evaluate(policy: policy, telemetry: makeSnapshot(soc: 15, isExternalConnected: false, isAdapterDisabled: true), calibration: cal, now: tRestStart)
        cal = p4Start.updatedCalibration
        r.expect(cal.phase == .restingAtLow, "At 15% enters Phase 4 (restingAtLow)")
        r.expect(p4Start.disableAdapter == false && p4Start.inhibitCharging == true, "Phase 4 rests at 15% on wall bypass (disableAdapter=false, inhibit=true)")
        r.expect(abs(cal.progressPercent - 60.0) < 0.01, "Phase 4 starts at 60% progress")

        // Mid-rest (15 min)
        let p4Mid = engine.evaluate(policy: policy, telemetry: makeSnapshot(soc: 15), calibration: cal, now: tRestStart.addingTimeInterval(15 * 60))
        cal = p4Mid.updatedCalibration
        r.expect(cal.phase == .restingAtLow && abs(cal.progressPercent - 65.0) < 0.1, "Phase 4 mid-rest progress is 65%")

        // Phase 4 -> Phase 5 (rechargingToFull) after 30 min
        let tRechStart = tRestStart.addingTimeInterval(30 * 60)
        let p5Start = engine.evaluate(policy: policy, telemetry: makeSnapshot(soc: 15), calibration: cal, now: tRechStart)
        cal = p5Start.updatedCalibration
        r.expect(cal.phase == .rechargingToFull, "After 30m rest enters Phase 5 (rechargingToFull)")
        r.expect(p5Start.inhibitCharging == false && p5Start.disableAdapter == false, "Phase 5 recharges to 100%")
        r.expect(abs(cal.progressPercent - 70.0) < 0.01, "Phase 5 starts at 70% progress")

        let p5Mid = engine.evaluate(policy: policy, telemetry: makeSnapshot(soc: 60), calibration: cal, now: tRechStart.addingTimeInterval(1200))
        cal = p5Mid.updatedCalibration
        r.expect(cal.phase == .rechargingToFull && cal.progressPercent > 75 && cal.progressPercent < 88, "Phase 5 progress advances during recharge")

        // Phase 5 -> Phase 6 (returningToLimit) at 100%
        let tRetStart = tRechStart.addingTimeInterval(3600)
        let p6Start = engine.evaluate(policy: policy, telemetry: makeSnapshot(soc: 100), calibration: cal, now: tRetStart)
        cal = p6Start.updatedCalibration
        r.expect(cal.phase == .returningToLimit, "At 100% enters Phase 6 (returningToLimit)")
        r.expect(p6Start.disableAdapter == true && p6Start.inhibitCharging == true, "Phase 6 discharges back down to 80% limit")
        r.expect(abs(cal.progressPercent - 90.0) < 0.01, "Phase 6 starts at 90% progress")

        let p6Mid = engine.evaluate(policy: policy, telemetry: makeSnapshot(soc: 90, isExternalConnected: false, isAdapterDisabled: true), calibration: cal, now: tRetStart.addingTimeInterval(600))
        cal = p6Mid.updatedCalibration
        r.expect(cal.phase == .returningToLimit && abs(cal.progressPercent - 95.0) < 0.1, "Phase 6 at 90% is halfway to 80% (95% total progress)")

        // Phase 6 -> completed at 80%
        let pDone = engine.evaluate(policy: policy, telemetry: makeSnapshot(soc: 80, isExternalConnected: false, isAdapterDisabled: true), calibration: cal, now: tRetStart.addingTimeInterval(1200))
        cal = pDone.updatedCalibration
        r.expect(cal.phase == .completed, "Reaching 80% completes calibration")
        r.expect(abs(cal.progressPercent - 100.0) < 0.01, "Completed calibration reports 100% progress")
        r.expect(pDone.disableAdapter == false && pDone.inhibitCharging == true, "Completed calibration restores wall bypass hold")
        r.expect(pDone.controlState == .holdingAtLimit && pDone.preventSleep == false, "Completed calibration holds at limit & releases sleep assertion")
    }

    // MARK: - 8. MagSafe LED Smart Sync
    do {
        var engine = ControlEngine()
        let syncPolicy = ChargePolicy(chargeLimit: 80, sailing: SailingConfig(enabled: true, dropPercent: 5), magSafeLED: .syncState)

        let ledCharge = engine.evaluate(policy: syncPolicy, telemetry: makeSnapshot(soc: 50), calibration: CalibrationState())
        r.expect(ledCharge.ledMode == .amber, "MagSafe syncState -> amber when chargingToLimit")

        let ledHold = engine.evaluate(policy: syncPolicy, telemetry: makeSnapshot(soc: 80), calibration: CalibrationState())
        r.expect(ledHold.ledMode == .green, "MagSafe syncState -> green when holdingAtLimit")

        let ledSail = engine.evaluate(policy: syncPolicy, telemetry: makeSnapshot(soc: 77), calibration: CalibrationState())
        r.expect(ledSail.ledMode == .green, "MagSafe syncState -> green when sailingDrifting")

        var topUpP = syncPolicy
        topUpP.topUpActive = true
        let ledTopUp = engine.evaluate(policy: topUpP, telemetry: makeSnapshot(soc: 85), calibration: CalibrationState())
        r.expect(ledTopUp.ledMode == .amber, "MagSafe syncState -> amber when toppingUp")

        let ledHeat = engine.evaluate(policy: syncPolicy, telemetry: makeSnapshot(soc: 50, batteryTempC: 39.0), calibration: CalibrationState())
        r.expect(ledHeat.ledMode == .green, "MagSafe syncState -> green when heatPaused")

        var pauseP = syncPolicy
        pauseP.manualChargePaused = true
        let ledPause = engine.evaluate(policy: pauseP, telemetry: makeSnapshot(soc: 50), calibration: CalibrationState())
        r.expect(ledPause.ledMode == .green, "MagSafe syncState -> green when manualPaused")

        var disEngine = ControlEngine()
        var disP = syncPolicy
        disP.activeDischargeEnabled = true
        disP.dischargeTargetPercent = 50
        let ledDis = disEngine.evaluate(policy: disP, telemetry: makeSnapshot(soc: 70), calibration: CalibrationState())
        r.expect(ledDis.ledMode == .off, "MagSafe syncState -> off when discharging")

        let ledBattery = disEngine.evaluate(policy: syncPolicy, telemetry: makeSnapshot(soc: 70, isExternalConnected: false), calibration: CalibrationState())
        r.expect(ledBattery.ledMode == .auto, "MagSafe syncState -> auto when on battery")

        // Explicit mode overrides syncState
        var forcedOff = syncPolicy
        forcedOff.magSafeLED = .off
        let ledExplicit = ControlEngine.evaluate(policy: forcedOff, telemetry: makeSnapshot(soc: 50), calibration: CalibrationState())
        r.expect(ledExplicit.ledMode == .off, "Explicit MagSafe LED mode .off overrides charging state")
    }

    // MARK: - 9. Real End-to-End Unix Domain Socket IPC Round-Trip Tests
    do {
        let sockPath = "/tmp/bb-ipc-test-\(UUID().uuidString.prefix(8)).sock"
        defer { _ = Darwin.unlink(sockPath) }

        final class MockDaemonState: @unchecked Sendable {
            let lock = NSLock()
            var policy = ChargePolicy()
            var fanControl = CoolChargeFanConfig()
            var lowPowerPolicy = LowPowerModePolicy()
            var calibration = CalibrationState()
            var engine = ControlEngine()
            var fanEngine = CoolChargeFanEngine()

            func handle(_ cmd: DaemonCommand) -> DaemonResponse {
                lock.lock()
                defer { lock.unlock() }
                switch cmd {
                case .ping:
                    return DaemonResponse(ok: true, message: "pong")
                case .getStatus:
                    return DaemonResponse(ok: true, message: "ok", status: status())
                case .setPolicy(let p):
                    policy = p
                    return DaemonResponse(ok: true, message: "policy set", status: status())
                case .setLimit(let pct):
                    policy.chargeLimit = min(100, max(20, pct))
                    return DaemonResponse(ok: true, message: "limit \(policy.chargeLimit)", status: status())
                case .setSailing(let enabled, let drop):
                    policy.sailing = SailingConfig(enabled: enabled, dropPercent: drop)
                    return DaemonResponse(ok: true, message: "sailing updated", status: status())
                case .setHeatProtection(let enabled, let maxT, let resumeT):
                    policy.heatProtection = HeatProtectionConfig(enabled: enabled, maxTempC: maxT, resumeTempC: resumeT)
                    return DaemonResponse(ok: true, message: "heat updated", status: status())
                case .startTopUp:
                    policy.topUpActive = true
                    return DaemonResponse(ok: true, message: "topup on", status: status())
                case .cancelTopUp:
                    policy.topUpActive = false
                    return DaemonResponse(ok: true, message: "topup off", status: status())
                case .startDischarge(let target):
                    policy.activeDischargeEnabled = true
                    policy.dischargeTargetPercent = max(ControlEngine.hardDischargeFloorPercent, target ?? policy.chargeLimit)
                    return DaemonResponse(ok: true, message: "discharge on", status: status())
                case .stopDischarge:
                    policy.activeDischargeEnabled = false
                    policy.dischargeTargetPercent = nil
                    return DaemonResponse(ok: true, message: "discharge off", status: status())
                case .setManualPause(let paused):
                    policy.manualChargePaused = paused
                    return DaemonResponse(ok: true, message: "pause \(paused)", status: status())
                case .setMagSafeLED(let mode):
                    policy.magSafeLED = mode
                    return DaemonResponse(ok: true, message: "led \(mode.rawValue)", status: status())
                case .startCalibration(let low, let hold, let rest):
                    calibration = ControlEngine.startCalibration(lowTargetPercent: low, holdMinutesAtFull: hold, restMinutesAtLow: rest)
                    return DaemonResponse(ok: true, message: "cal started", status: status())
                case .cancelCalibration:
                    calibration.phase = .cancelled
                    return DaemonResponse(ok: true, message: "cal cancelled", status: status())
                case .setFanControl(let cfg):
                    fanControl = CoolChargeFanEngine.sanitize(cfg)
                    if !fanControl.enabled { fanEngine.resetOverride() }
                    return DaemonResponse(ok: true, message: "fan updated", status: status())
                case .setLowPowerPolicy(let lpm):
                    lowPowerPolicy = LowPowerModeEngine.sanitize(lpm)
                    return DaemonResponse(ok: true, message: "lpm updated", status: status())
                case .restoreDefaults:
                    policy = ChargePolicy()
                    fanControl = CoolChargeFanConfig()
                    lowPowerPolicy = LowPowerModePolicy()
                    fanEngine.resetOverride()
                    calibration = CalibrationState()
                    return DaemonResponse(ok: true, message: "restored", status: status())
                }
            }

            func status() -> DaemonStatus {
                let snap = makeSnapshot(soc: 76, batteryTempC: 35.0, batteryPowerWatts: 42.0)
                let dec = engine.evaluate(policy: policy, telemetry: snap, calibration: calibration)
                let fanDec = fanEngine.evaluate(config: fanControl, telemetry: snap)
                return DaemonStatus(
                    daemonVersion: "2.0.0",
                    isRunningAsRoot: false,
                    isConnectedToHardware: true,
                    uptimeSeconds: 12.5,
                    controlState: dec.controlState,
                    activePolicy: policy,
                    calibration: calibration,
                    lastHardwareAction: dec.actionDescription,
                    latestTelemetry: snap,
                    fanControl: fanControl,
                    fanOverrideActive: fanDec.overrideActive,
                    lowPowerPolicy: lowPowerPolicy,
                    lowPowerModeActive: false
                )
            }
        }

        let state = MockDaemonState()
        let server = BatteryBulletIPCServer(socketPath: sockPath) { cmd in
            state.handle(cmd)
        }

        var startedOK = false
        do {
            try server.start()
            startedOK = true
        } catch {
            r.expect(false, "IPC server start failed: \(error.localizedDescription)")
        }
        r.expect(startedOK, "IPC server starts cleanly on temp Unix socket")

        let client = BatteryBulletIPCClient(socketPath: sockPath)
        r.expect(client.activeSocketPath == sockPath, "IPC client reports activeSocketPath matching temp socket")
        r.expect(client.isDaemonReachable() == true, "IPC client detects running server via ping")

        let pingResp = client.send(.ping)
        r.expect(pingResp.ok && pingResp.message == "pong", "IPC ping round-trip succeeds")

        let limitResp = client.send(.setLimit(72))
        r.expect(limitResp.ok && limitResp.status?.activePolicy.chargeLimit == 72, "IPC setLimit(72) round-trip updates policy")

        let sailResp = client.send(.setSailing(enabled: true, dropPercent: 8))
        r.expect(sailResp.ok && sailResp.status?.activePolicy.sailing == SailingConfig(enabled: true, dropPercent: 8), "IPC setSailing round-trip succeeds")

        let heatResp = client.send(.setHeatProtection(enabled: true, maxTempC: 35.0, resumeTempC: 31.0))
        r.expect(heatResp.ok && heatResp.status?.activePolicy.heatProtection.maxTempC == 35.0, "IPC setHeatProtection round-trip succeeds")

        let topUpResp = client.send(.startTopUp)
        r.expect(topUpResp.ok && topUpResp.status?.activePolicy.topUpActive == true, "IPC startTopUp round-trip succeeds")
        let cancelTopUpResp = client.send(.cancelTopUp)
        r.expect(cancelTopUpResp.ok && cancelTopUpResp.status?.activePolicy.topUpActive == false, "IPC cancelTopUp round-trip succeeds")

        let disResp = client.send(.startDischarge(targetPercent: 10))
        r.expect(disResp.ok && disResp.status?.activePolicy.activeDischargeEnabled == true, "IPC startDischarge round-trip succeeds")
        r.expect(disResp.status?.activePolicy.dischargeTargetPercent == 15, "IPC startDischarge enforces 15% safety floor")
        let stopDisResp = client.send(.stopDischarge)
        r.expect(stopDisResp.ok && stopDisResp.status?.activePolicy.activeDischargeEnabled == false, "IPC stopDischarge round-trip succeeds")

        let pauseResp = client.send(.setManualPause(true))
        r.expect(pauseResp.ok && pauseResp.status?.activePolicy.manualChargePaused == true, "IPC setManualPause(true) succeeds")
        _ = client.send(.setManualPause(false))

        let ledResp = client.send(.setMagSafeLED(.amber))
        r.expect(ledResp.ok && ledResp.status?.activePolicy.magSafeLED == .amber, "IPC setMagSafeLED(.amber) succeeds")

        let calResp = client.send(.startCalibration(lowTargetPercent: 15, holdMinutesAtFull: 30, restMinutesAtLow: 15))
        r.expect(calResp.ok && calResp.status?.calibration.phase == .chargingToFull, "IPC startCalibration succeeds")
        let cancelCalResp = client.send(.cancelCalibration)
        r.expect(cancelCalResp.ok && cancelCalResp.status?.calibration.phase == .cancelled, "IPC cancelCalibration succeeds")

        let customPolicy = ChargePolicy(chargeLimit: 65, sailing: SailingConfig(enabled: true, dropPercent: 10), activeProfileName: "Studio Heavy Load")
        let setPolResp = client.send(.setPolicy(customPolicy))
        r.expect(setPolResp.ok && setPolResp.status?.activePolicy == customPolicy, "IPC full setPolicy round-trip preserves all fields")

        let statusResp = client.send(.getStatus)
        r.expect(statusResp.ok && statusResp.status?.latestTelemetry?.stateOfCharge == 76, "IPC getStatus returns telemetry & state")

        // Concurrent multi-client stress test (8 simultaneous clients)
        let concurrentLock = NSLock()
        var concurrentPassed = 0
        DispatchQueue.concurrentPerform(iterations: 8) { _ in
            let c = BatteryBulletIPCClient(socketPath: sockPath)
            let resp = c.send(.getStatus, timeout: 2.0)
            if resp.ok && resp.status?.activePolicy.chargeLimit == 65 {
                concurrentLock.lock()
                concurrentPassed += 1
                concurrentLock.unlock()
            }
        }
        r.expect(concurrentPassed == 8, "IPC server handles 8 concurrent client connections cleanly (\(concurrentPassed)/8)")

        let fanCfg = CoolChargeFanConfig(
            enabled: true,
            targetRPM: 4100,
            triggerTempC: 34.0,
            releaseTempC: 30.0,
            coolWhileFastCharging: true,
            fastChargeThresholdWatts: 35.0
        )
        let fanResp = client.send(.setFanControl(fanCfg))
        r.expect(fanResp.ok && fanResp.status?.fanControl == fanCfg, "IPC setFanControl round-trip updates fanControl")
        r.expect(fanResp.status?.fanOverrideActive == true, "IPC setFanControl activates fanOverrideActive when temp/charge triggers")

        let lpmCfg = LowPowerModePolicy(autoEnableOnBattery: true, batteryThresholdPercent: 60, autoRestoreOnAC: true)
        let lpmResp = client.send(.setLowPowerPolicy(lpmCfg))
        r.expect(lpmResp.ok && lpmResp.status?.lowPowerPolicy == lpmCfg, "IPC setLowPowerPolicy round-trip updates lowPowerPolicy")

        let restoreResp = client.send(.restoreDefaults)
        r.expect(restoreResp.ok && restoreResp.status?.activePolicy.chargeLimit == 80, "IPC restoreDefaults resets policy to 80%")
        r.expect(restoreResp.status?.fanControl.enabled == false && restoreResp.status?.fanOverrideActive == false, "IPC restoreDefaults disables Cool-Charge fan override")
        r.expect(restoreResp.status?.lowPowerPolicy.autoEnableOnBattery == false, "IPC restoreDefaults resets lowPowerPolicy")

        // Peer authorization & DaemonInstaller plist checks
        r.expect(BatteryBulletIPCServer.isAuthorizedPeer(uid: 0) == true, "Peer auth always allows root UID 0")

        // A daemon that is slow to answer is still running. Only a missing daemon may be replaced by
        // local control, otherwise the app would set a second limit behind the daemon's back.
        r.expect(BatteryBulletIPCClient.meansDaemonIsRunning(IPCError.timeout), "A timed-out request means a daemon is running (no local fallback)")
        r.expect(BatteryBulletIPCClient.meansDaemonIsRunning(IPCError.malformedMessage("Empty response from daemon")), "A broken reply means a daemon is running (no local fallback)")
        r.expect(BatteryBulletIPCClient.meansDaemonIsRunning(IPCError.connectFailed("/var/run/batterybullet.sock", EAGAIN)), "EAGAIN (full listen backlog) means a daemon is running (no local fallback)")
        r.expect(BatteryBulletIPCClient.meansDaemonIsRunning(IPCError.connectFailed("/var/run/batterybullet.sock", EWOULDBLOCK)), "EWOULDBLOCK means a daemon is running (no local fallback)")
        r.expect(BatteryBulletIPCClient.meansDaemonIsRunning(IPCError.connectFailed("/var/run/batterybullet.sock", EACCES)), "EACCES (root socket permission window) means a daemon is running")
        r.expect(BatteryBulletIPCClient.meansDaemonIsRunning(IPCError.connectFailed("/var/run/batterybullet.sock", EPERM)), "EPERM means a daemon is running")
        r.expect(BatteryBulletIPCClient.meansDaemonIsRunning(IPCError.connectFailed("/var/run/batterybullet.sock", EINTR)), "EINTR means interrupted connect, not missing daemon")
        r.expect(!BatteryBulletIPCClient.meansDaemonIsRunning(IPCError.connectFailed("/nonexistent.sock", ENOENT)), "A missing socket means no daemon (local fallback allowed)")
        r.expect(!BatteryBulletIPCClient.meansDaemonIsRunning(IPCError.connectFailed("/stale.sock", ECONNREFUSED)), "A refused connection means no daemon (local fallback allowed)")
        r.expect(BatteryBulletIPCServer.isAuthorizedPeer(uid: geteuid()) == true, "Peer auth allows current effective UID")

        // sendWithMetadata accurately flags real socket responses vs slow/busy daemon timeouts.
        let okMeta = client.sendWithMetadata(.ping, timeout: 1.0)
        r.expect(okMeta.response.ok && !okMeta.answeredLocally && !okMeta.daemonBusy, "Real daemon response sets answeredLocally=false, daemonBusy=false")

        let slowSockPath = "/tmp/bb-ipc-slow-\(UUID().uuidString.prefix(8)).sock"
        defer { _ = Darwin.unlink(slowSockPath) }
        let slowServer = BatteryBulletIPCServer(socketPath: slowSockPath) { _ in
            usleep(350_000)
            return DaemonResponse(ok: true, message: "late pong")
        }
        do {
            try slowServer.start()
            let slowClient = BatteryBulletIPCClient(socketPath: slowSockPath)
            let slowMeta = slowClient.sendWithMetadata(.ping, timeout: 0.1)
            r.expect(!slowMeta.response.ok && slowMeta.daemonBusy && !slowMeta.answeredLocally,
                     "Timed-out daemon reports daemonBusy=true, answeredLocally=false (got msg=\(slowMeta.response.message))")
            r.expect(slowMeta.response.message.lowercased().contains("busy"), "Timed-out daemon message reports daemon is busy")
            slowServer.stop()
        } catch {
            r.expect(false, "Slow IPC test server failed to start: \(error.localizedDescription)")
        }

        let plistXML = DaemonInstaller.generateLaunchDaemonPlist()
        r.expect(plistXML.contains(BatteryBulletPaths.daemonLabel), "Generated plist contains com.batterybullet.daemon")
        r.expect(plistXML.contains(BatteryBulletPaths.daemonBinaryPath), "Generated plist points to /Library/PrivilegedHelperTools/batterybulletd")
        r.expect(plistXML.contains("<key>RunAtLoad</key>") && plistXML.contains("<key>KeepAlive</key>"), "Generated plist enables RunAtLoad & KeepAlive")
        r.expect(plistXML.contains("<key>ThrottleInterval</key>") && plistXML.contains("<integer>5</integer>"), "Generated plist sets ThrottleInterval = 5")

        // Stop server and verify clean socket removal + unreachable error handling
        server.stop()
        r.expect(!FileManager.default.fileExists(atPath: sockPath), "IPC server stop() unlinks socket file")
        r.expect(client.isDaemonReachable() == false, "Client reports unreachable after server stop()")
        let deadResp = client.send(.ping, timeout: 0.3)
        r.expect(deadResp.ok == false, "Sending to stopped socket returns ok=false cleanly")
    }

    // MARK: - 10. Cool-Charge Acoustic Fan Engine (Thermal Hysteresis, Fast-Charge, Safety)
    do {
        var fanEngine = CoolChargeFanEngine()
        let config = CoolChargeFanConfig(
            enabled: true,
            targetRPM: 3800,
            triggerTempC: 34.0,
            releaseTempC: 30.0,
            coolWhileFastCharging: true,
            fastChargeThresholdWatts: 35.0
        )

        // Standby below trigger temp and below fast-charge threshold
        let s1 = fanEngine.evaluate(config: config, telemetry: makeSnapshot(batteryTempC: 33.5, batteryPowerWatts: 20.0))
        r.expect(s1.overrideActive == false && s1.targetRPM == nil, "Cool-Charge stays auto at 33.5C & 20W")

        // Trigger at 34.0C
        let s2 = fanEngine.evaluate(config: config, telemetry: makeSnapshot(batteryTempC: 34.0, batteryPowerWatts: 10.0))
        r.expect(s2.overrideActive == true && s2.targetRPM == 3800, "Cool-Charge latches ON at 34.0C with 3800 RPM")

        // Hysteresis band: 32.0C and 30.1C stay latched ON
        let s3 = fanEngine.evaluate(config: config, telemetry: makeSnapshot(batteryTempC: 32.0, batteryPowerWatts: 0.0))
        r.expect(s3.overrideActive == true && s3.targetRPM == 3800, "Cool-Charge holds hysteresis at 32.0C")
        let s4 = fanEngine.evaluate(config: config, telemetry: makeSnapshot(batteryTempC: 30.1, batteryPowerWatts: 0.0))
        r.expect(s4.overrideActive == true && s4.targetRPM == 3800, "Cool-Charge holds hysteresis at 30.1C")

        // Release at 30.0C -> restores automatic fan control
        let s5 = fanEngine.evaluate(config: config, telemetry: makeSnapshot(batteryTempC: 30.0, batteryPowerWatts: 0.0))
        r.expect(s5.overrideActive == false && s5.targetRPM == nil, "Cool-Charge releases to auto at 30.0C")
        r.expect(s5.updatedMemory.isOverrideLatched == false, "Cool-Charge unlatches memory at releaseTempC")

        // Fast-charge trigger even when battery is cool (27.0C)
        let fc1 = fanEngine.evaluate(config: config, telemetry: makeSnapshot(batteryTempC: 27.0, batteryPowerWatts: 40.0))
        r.expect(fc1.overrideActive == true && fc1.targetRPM == 3800, "Fast charging (40W >= 35W) triggers Cool-Charge at 27.0C")

        // Fast charge ends while battery is still cool (27.0C <= 30.0C) -> immediately releases
        let fc2 = fanEngine.evaluate(config: config, telemetry: makeSnapshot(batteryTempC: 27.0, batteryPowerWatts: 12.0))
        r.expect(fc2.overrideActive == false && fc2.targetRPM == nil, "Fast-charge stop at 27.0C releases back to auto")

        // Fast charge warms battery to 32.5C then stops -> stays cooling until <= 30.0C
        let fc3 = fanEngine.evaluate(config: config, telemetry: makeSnapshot(batteryTempC: 32.5, batteryPowerWatts: 45.0))
        r.expect(fc3.overrideActive == true, "Fast charging at 32.5C latches Cool-Charge")
        let fc4 = fanEngine.evaluate(config: config, telemetry: makeSnapshot(batteryTempC: 32.5, batteryPowerWatts: 5.0))
        r.expect(fc4.overrideActive == true, "After fast-charge stops at 32.5C (> 30.0C), Cool-Charge keeps cooling")
        let fc5 = fanEngine.evaluate(config: config, telemetry: makeSnapshot(batteryTempC: 29.8, batteryPowerWatts: 5.0))
        r.expect(fc5.overrideActive == false && fc5.targetRPM == nil, "Cooled to 29.8C after fast-charge restores auto")

        // Heavy discharging (-45W) must NOT trigger fast-charge cooling
        let dis = fanEngine.evaluate(config: config, telemetry: makeSnapshot(batteryTempC: 28.0, batteryPowerWatts: -45.0))
        r.expect(dis.overrideActive == false, "Negative batteryPowerWatts (discharging) does not trigger fast-charge cooling")

        // RPM clamping strictly to [rpmMin, rpmMax]
        var clampLowCfg = config
        clampLowCfg.targetRPM = 1100
        let clLow = CoolChargeFanEngine.evaluate(
            config: clampLowCfg,
            telemetry: makeSnapshot(batteryTempC: 36.0, rpmMin: 2317, rpmMax: 6550)
        )
        r.expect(clLow.overrideActive && clLow.targetRPM == 2317, "Cool-Charge clamps RPM floor to hardware rpmMin (2317)")

        var clampHighCfg = config
        clampHighCfg.targetRPM = 9000
        let clHigh = CoolChargeFanEngine.evaluate(
            config: clampHighCfg,
            telemetry: makeSnapshot(batteryTempC: 36.0, rpmMin: 2317, rpmMax: 6550)
        )
        r.expect(clHigh.overrideActive && clHigh.targetRPM == 6550, "Cool-Charge clamps RPM ceiling to hardware rpmMax (6550)")

        // Fanless Mac guard
        let fanless = CoolChargeFanEngine.evaluate(
            config: config,
            telemetry: makeSnapshot(batteryTempC: 38.0, fanCount: 0, rpmMin: 0, rpmMax: 0)
        )
        r.expect(fanless.overrideActive == false && fanless.targetRPM == nil, "Fanless Mac (fanCount=0) never overrides fan")

        // CRITICAL SAFETY: sleep & shutdown/reset ALWAYS release fan override back to automatic
        var safetyEngine = CoolChargeFanEngine()
        let hotStart = safetyEngine.evaluate(config: config, telemetry: makeSnapshot(batteryTempC: 36.0))
        r.expect(hotStart.overrideActive == true, "Pre-sleep fan override active at 36.0C")
        let onSleep = safetyEngine.evaluate(config: config, telemetry: makeSnapshot(batteryTempC: 36.0), isSystemSleeping: true)
        r.expect(onSleep.overrideActive == false && onSleep.targetRPM == nil, "Sleep ALWAYS restores automatic fan control")
        r.expect(onSleep.updatedMemory.isOverrideLatched == false, "Sleep clears fan override latch")

        // Shutdown / resetOverride clears latch
        _ = safetyEngine.evaluate(config: config, telemetry: makeSnapshot(batteryTempC: 36.0))
        r.expect(safetyEngine.memory.isOverrideLatched == true, "Latched before resetOverride")
        safetyEngine.resetOverride()
        r.expect(safetyEngine.memory.isOverrideLatched == false, "resetOverride (shutdown/restore) clears fan override latch")

        // Disabling config releases immediately
        var offCfg = config
        offCfg.enabled = false
        let disabledDec = CoolChargeFanEngine.evaluate(
            config: offCfg,
            telemetry: makeSnapshot(batteryTempC: 37.0),
            memory: CoolChargeFanMemory(isOverrideLatched: true)
        )
        r.expect(disabledDec.overrideActive == false && disabledDec.targetRPM == nil, "Disabling Cool-Charge restores automatic fan immediately")
    }

    // MARK: - 11. Automatic macOS Low Power Mode Engine & pmset Parser
    do {
        // pmset -g parser verification
        let samplePmsetOff = """
        System-wide power settings:
         SleepDisabled\t\t0
        Currently in use:
         hibernatemode        3
         lowpowermode         0
         womp                 0
        """
        let samplePmsetOn = "Currently in use:\n lowpowermode         1\n"
        r.expect(LowPowerModeEngine.parsePmsetLowPowerMode(output: samplePmsetOff) == false, "pmset parser reads lowpowermode 0 as false")
        r.expect(LowPowerModeEngine.parsePmsetLowPowerMode(output: samplePmsetOn) == true, "pmset parser reads lowpowermode 1 as true")
        r.expect(LowPowerModeEngine.parsePmsetLowPowerMode(output: "standby 1\n") == nil, "pmset parser returns nil when key absent")

        // Unplug -> auto-enable, Plug back into AC -> auto-restore OFF
        var lpmEngine = LowPowerModeEngine()
        let policy = LowPowerModePolicy(autoEnableOnBattery: true, batteryThresholdPercent: 100, autoRestoreOnAC: true)

        let onAC0 = lpmEngine.evaluate(policy: policy, telemetry: makeSnapshot(soc: 80, isExternalConnected: true), systemLowPowerModeActive: false)
        r.expect(onAC0.action == .noChange, "On AC with LPM off makes no change")
        lpmEngine.commit(onAC0.updatedMemory)

        let unplugged = lpmEngine.evaluate(policy: policy, telemetry: makeSnapshot(soc: 80, isExternalConnected: false), systemLowPowerModeActive: false)
        r.expect(unplugged.action == .enable && unplugged.updatedMemory.enabledByBatteryBullet == true, "Unplugging enables Low Power Mode & records ownership")
        lpmEngine.commit(unplugged.updatedMemory)

        // Still unplugged with LPM already active -> noChange
        let stillBatt = lpmEngine.evaluate(policy: policy, telemetry: makeSnapshot(soc: 75, isExternalConnected: false), systemLowPowerModeActive: true)
        r.expect(stillBatt.action == .noChange && stillBatt.updatedMemory.enabledByBatteryBullet == true, "Staying on battery keeps LPM active without redundant writes")
        lpmEngine.commit(stillBatt.updatedMemory)

        // Plugged back into AC -> restores LPM off because BatteryBullet enabled it
        let replugged = lpmEngine.evaluate(policy: policy, telemetry: makeSnapshot(soc: 75, isExternalConnected: true), systemLowPowerModeActive: true)
        r.expect(replugged.action == .disable && replugged.updatedMemory.enabledByBatteryBullet == false, "Reconnecting AC restores Low Power Mode off when BatteryBullet enabled it")
        lpmEngine.commit(replugged.updatedMemory)

        // CRITICAL UX: NEVER fight a user who manually enabled Low Power Mode while on AC!
        let userManualOnAC = lpmEngine.evaluate(policy: policy, telemetry: makeSnapshot(soc: 80, isExternalConnected: true), systemLowPowerModeActive: true)
        r.expect(userManualOnAC.action == .noChange && userManualOnAC.expectedActive == true, "Manual Low Power Mode on AC is NEVER disabled by BatteryBullet")
        lpmEngine.commit(userManualOnAC.updatedMemory)

        // If user already had LPM ON before unplugging, plugging back into AC still preserves user's manual setting!
        let unplugPreOn = lpmEngine.evaluate(policy: policy, telemetry: makeSnapshot(soc: 80, isExternalConnected: false), systemLowPowerModeActive: true)
        r.expect(unplugPreOn.action == .noChange && unplugPreOn.updatedMemory.enabledByBatteryBullet == false, "Pre-existing user LPM on unplug does not transfer ownership")
        lpmEngine.commit(unplugPreOn.updatedMemory)
        let replugPreOn = lpmEngine.evaluate(policy: policy, telemetry: makeSnapshot(soc: 70, isExternalConnected: true), systemLowPowerModeActive: true)
        r.expect(replugPreOn.action == .noChange, "Reconnecting AC preserves pre-existing user-enabled LPM")
        lpmEngine.commit(replugPreOn.updatedMemory)

        // Threshold gating (< 100%): only enables once battery drops <= batteryThresholdPercent
        var threshEngine = LowPowerModeEngine()
        let threshPolicy = LowPowerModePolicy(autoEnableOnBattery: true, batteryThresholdPercent: 40, autoRestoreOnAC: true)

        let aboveThresh = threshEngine.evaluate(policy: threshPolicy, telemetry: makeSnapshot(soc: 65, isExternalConnected: false), systemLowPowerModeActive: false)
        r.expect(aboveThresh.action == .noChange, "On battery at 65% (> 40% threshold) does not enable LPM yet")
        threshEngine.commit(aboveThresh.updatedMemory)

        let atThresh = threshEngine.evaluate(policy: threshPolicy, telemetry: makeSnapshot(soc: 40, isExternalConnected: false), systemLowPowerModeActive: false)
        r.expect(atThresh.action == .enable && atThresh.updatedMemory.enabledByBatteryBullet == true, "Dropping to 40% (<= 40% threshold) enables LPM")
        threshEngine.commit(atThresh.updatedMemory)

        // User manually turns LPM OFF during same battery session -> do NOT fight them!
        let userTurnedOff = threshEngine.evaluate(policy: threshPolicy, telemetry: makeSnapshot(soc: 38, isExternalConnected: false), systemLowPowerModeActive: false)
        r.expect(userTurnedOff.action == .noChange && userTurnedOff.updatedMemory.enabledByBatteryBullet == false, "Respects user manually disabling LPM during same battery session")
        threshEngine.commit(userTurnedOff.updatedMemory)

        // Active Discharge on AC (adapter isolated via CHIE) does NOT falsely trigger battery Low Power Mode
        let disLpmEngine = LowPowerModeEngine()
        let disOnAC = disLpmEngine.evaluate(
            policy: policy,
            telemetry: makeSnapshot(soc: 85, isExternalConnected: false, isAdapterDisabled: true),
            systemLowPowerModeActive: false,
            adapterActivelyIsolated: true
        )
        r.expect(disOnAC.action == .noChange, "Active Discharge while plugged in does not trigger battery Low Power Mode")

        // autoRestoreOnAC = false keeps LPM enabled when plugging back into AC
        var noRestoreEngine = LowPowerModeEngine()
        let noRestorePolicy = LowPowerModePolicy(autoEnableOnBattery: true, batteryThresholdPercent: 100, autoRestoreOnAC: false)
        let nr1 = noRestoreEngine.evaluate(policy: noRestorePolicy, telemetry: makeSnapshot(soc: 70, isExternalConnected: false), systemLowPowerModeActive: false)
        r.expect(nr1.action == .enable, "Unplugging enables LPM with autoRestoreOnAC=false")
        noRestoreEngine.commit(nr1.updatedMemory)
        let nr2 = noRestoreEngine.evaluate(policy: noRestorePolicy, telemetry: makeSnapshot(soc: 70, isExternalConnected: true), systemLowPowerModeActive: true)
        r.expect(nr2.action == .noChange, "autoRestoreOnAC=false leaves LPM on when reconnecting AC")
    }

    // MARK: - 12. Adaptive Steady-State Daemon Cadence & CHLT Native-Limit Fast-Path
    do {
        // Steady states (holdingAtLimit, sailingDrifting, onBattery) relax to 8s w/ 1000ms leeway after 15s IPC quiet window
        for steadyState in [DaemonControlState.holdingAtLimit, .sailingDrifting, .onBattery] {
            let s = DaemonTickScheduler.schedule(
                controlState: steadyState,
                calibrationRunning: false,
                activeDischargeEnabled: false,
                fanOverrideActive: false,
                secondsSinceLastIPC: 20.0,
                baseInterval: 2.0
            )
            r.expect(s.isSteadyState == true && s.intervalSeconds == 8.0 && s.leewayMilliseconds == 1000,
                     "\(steadyState.rawValue) relaxes to 8s steady cadence with 1s leeway")
        }

        // Active states stay at 2s w/ 200ms leeway
        for activeState in [DaemonControlState.chargingToLimit, .toppingUp, .discharging, .calibrating, .heatPaused] {
            let s = DaemonTickScheduler.schedule(
                controlState: activeState,
                calibrationRunning: false,
                activeDischargeEnabled: false,
                fanOverrideActive: false,
                secondsSinceLastIPC: 60.0,
                baseInterval: 2.0
            )
            r.expect(s.isSteadyState == false && s.intervalSeconds == 2.0 && s.leewayMilliseconds == 200,
                     "\(activeState.rawValue) stays at 2s active cadence")
        }

        // Recent IPC command (< 15s) keeps even steady states responsive at 2s
        let recentIPC = DaemonTickScheduler.schedule(
            controlState: .holdingAtLimit,
            calibrationRunning: false,
            activeDischargeEnabled: false,
            fanOverrideActive: false,
            secondsSinceLastIPC: 5.0,
            baseInterval: 2.0
        )
        r.expect(recentIPC.isSteadyState == false && recentIPC.intervalSeconds == 2.0,
                 "Within 15s of IPC command stays at 2s active cadence")

        // Active Cool-Charge fan override keeps daemon at 2s even when holdingAtLimit
        let fanActive = DaemonTickScheduler.schedule(
            controlState: .holdingAtLimit,
            calibrationRunning: false,
            activeDischargeEnabled: false,
            fanOverrideActive: true,
            secondsSinceLastIPC: 120.0,
            baseInterval: 2.0
        )
        r.expect(fanActive.isSteadyState == false && fanActive.intervalSeconds == 2.0,
                 "Active Cool-Charge fan override keeps daemon at 2s cadence")

        // Pending native charge limit confirmation keeps daemon at 2s active cadence even past 15s IPC window
        let pendingNative = DaemonTickScheduler.schedule(
            controlState: .holdingAtLimit,
            calibrationRunning: false,
            activeDischargeEnabled: false,
            fanOverrideActive: false,
            secondsSinceLastIPC: 120.0,
            baseInterval: 2.0,
            hasPendingNativeTarget: true
        )
        r.expect(pendingNative.isSteadyState == false && pendingNative.intervalSeconds == 2.0,
                 "Pending native limit confirmation keeps daemon at 2s active cadence")

        // CHLT fast-path skips pmset/nativeLimit.apply when periodic refresh sees matching SMC CHLT
        r.expect(
            DaemonTickScheduler.shouldApplyNativeLimit(
                desiredTarget: 80,
                lastAppliedTarget: 80,
                hardwareCHLT: 80,
                explicitForce: false,
                periodicRefresh: true
            ) == false,
            "Periodic nativeLimit refresh skips apply when SMC CHLT already matches target 80%"
        )

        // Periodic refresh DOES re-apply if macOS drifted CHLT away from target
        r.expect(
            DaemonTickScheduler.shouldApplyNativeLimit(
                desiredTarget: 80,
                lastAppliedTarget: 80,
                hardwareCHLT: 100,
                explicitForce: false,
                periodicRefresh: true
            ) == true,
            "Periodic nativeLimit refresh re-applies when SMC CHLT drifted from 80% to 100%"
        )

        // Explicit force (IPC / wake / startup) always applies
        r.expect(
            DaemonTickScheduler.shouldApplyNativeLimit(
                desiredTarget: 80,
                lastAppliedTarget: 80,
                hardwareCHLT: 80,
                explicitForce: true,
                periodicRefresh: false
            ) == true,
            "Explicit force always applies nativeLimit"
        )

        // Target change always applies
        r.expect(
            DaemonTickScheduler.shouldApplyNativeLimit(
                desiredTarget: 85,
                lastAppliedTarget: 80,
                hardwareCHLT: 80,
                explicitForce: false,
                periodicRefresh: false
            ) == true,
            "Changed target always applies nativeLimit"
        )

        // Target 100% with absent CHLT skips periodic apply
        r.expect(
            DaemonTickScheduler.shouldApplyNativeLimit(
                desiredTarget: 100,
                lastAppliedTarget: 100,
                hardwareCHLT: nil,
                explicitForce: false,
                periodicRefresh: true
            ) == false,
            "Periodic refresh skips apply for unlimited target=100% when CHLT is nil"
        )

        // Non-periodic unchanged tick never applies
        r.expect(
            DaemonTickScheduler.shouldApplyNativeLimit(
                desiredTarget: 80,
                lastAppliedTarget: 80,
                hardwareCHLT: nil,
                explicitForce: false,
                periodicRefresh: false
            ) == false,
            "Normal unchanged tick skips nativeLimit apply"
        )
    }

    return r
}
