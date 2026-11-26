import Foundation
import BatteryBulletCore
import BatteryBulletIntelligence

func runIntelligenceTests() -> BBTestSuiteResult {
    var r = BBTestSuiteResult()
    testLongevityStore(&r)
    testLongevityAnalyzer(&r)
    testAutomationEngine(&r)
    testURLSchemeRouter(&r)
    testRoutineTrainer(&r)
    testAutoSwitchAndChargerBinding(&r)
    testURLSchemeRouterV2(&r)
    return r
}

// MARK: - Helpers

private func makeSnapshot(
    timestamp: Date = Date(),
    soc: Int = 78,
    exactSoc: Double? = nil,
    external: Bool = true,
    charging: Bool = false,
    designMah: Int = 6250,
    nominalMah: Int = 6250,
    fullMah: Int = 6200,
    cycles: Int = 25,
    tempC: Double = 27.0,
    cells: [Int] = [4150, 4153, 4152],
    wallWatts: Double = 14.0,
    systemWatts: Double = 14.0,
    batteryWatts: Double = 0.0,
    adapterWatts: Int = 70,
    adapterConnected: Bool = true
) -> BatteryTelemetrySnapshot {
    BatteryTelemetrySnapshot(
        timestamp: timestamp,
        stateOfCharge: soc,
        exactStateOfCharge: exactSoc ?? Double(soc),
        isExternalConnected: external,
        isCharging: charging,
        isFullyCharged: soc >= 100,
        capacity: CapacityMetrics(
            designCapacityMah: designMah,
            nominalCapacityMah: nominalMah,
            fullChargeCapacityMah: fullMah,
            currentCapacityMah: Int(Double(fullMah) * Double(soc) / 100.0),
            cycleCount: cycles,
            designCycleCount: 1000
        ),
        powerFlow: PowerFlowMetrics(
            wallInputWatts: wallWatts,
            systemLoadWatts: systemWatts,
            batteryPowerWatts: batteryWatts,
            inputVoltageVolts: external ? 20.0 : 0.0,
            inputCurrentAmps: external ? wallWatts / 20.0 : 0.0,
            batteryVoltageVolts: Double(cells.reduce(0, +)) / 1000.0,
            batteryCurrentAmps: 0.0
        ),
        cells: CellVoltageMetrics(
            cellMillivolts: cells,
            packVoltageMillivolts: cells.reduce(0, +)
        ),
        thermals: ThermalMetrics(batteryTempC: tempC, sensorTempsC: ["TB0T": tempC]),
        adapter: AdapterPDMetrics(
            isConnected: adapterConnected && external,
            description: adapterConnected ? "\(adapterWatts)W USB-C Power Adapter" : "Disconnected",
            ratedWatts: adapterConnected ? adapterWatts : 0,
            negotiatedVoltageVolts: adapterConnected ? 20.0 : 0.0,
            negotiatedCurrentAmps: adapterConnected ? Double(adapterWatts) / 20.0 : 0.0
        )
    )
}

private func makeDate(year: Int, month: Int, day: Int, hour: Int, minute: Int) -> Date {
    var comps = DateComponents()
    comps.calendar = Calendar(identifier: .gregorian)
    comps.timeZone = .current
    comps.year = year
    comps.month = month
    comps.day = day
    comps.hour = hour
    comps.minute = minute
    comps.second = 0
    return comps.date ?? Date()
}

// MARK: - 1. LongevityStore Tests

private func testLongevityStore(_ r: inout BBTestSuiteResult) {
    let tempDir = FileManager.default.temporaryDirectory
        .appendingPathComponent("bb-intel-test-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let store = LongevityStore(directory: tempDir)
    let base = Calendar.current.startOfDay(for: Date()).addingTimeInterval(10 * 3600) // Today 10:00

    // Record 4 samples spaced 10 minutes apart:
    // t0: 80% SoC, 28°C, 4mV imbalance
    // t1 (+10m): 92% SoC, 38°C, 10mV imbalance (above 85% and above 36°C -> midpoint 5m)
    // t2 (+20m): 95% SoC, 39°C, 12mV imbalance (both above -> +10m)
    // t3 (+30m): 82% SoC, 31°C, 6mV imbalance (exit both -> midpoint +5m)
    // Total expected: minutesAbove85Percent = 20.0, minutesAbove36C = 20.0
    let s0 = makeSnapshot(timestamp: base, soc: 80, fullMah: 6200, cycles: 20, tempC: 28.0, cells: [4100, 4104, 4102])
    let s0Dup = makeSnapshot(timestamp: base.addingTimeInterval(2), soc: 80, fullMah: 6200, cycles: 20, tempC: 28.1, cells: [4100, 4104, 4102])
    let s1 = makeSnapshot(timestamp: base.addingTimeInterval(600), soc: 92, fullMah: 6210, cycles: 20, tempC: 38.0, cells: [4150, 4160, 4155])
    let s2 = makeSnapshot(timestamp: base.addingTimeInterval(1200), soc: 95, fullMah: 6220, cycles: 21, tempC: 39.0, cells: [4180, 4192, 4186])
    let s3 = makeSnapshot(timestamp: base.addingTimeInterval(1800), soc: 82, fullMah: 6210, cycles: 21, tempC: 31.0, cells: [4120, 4126, 4122])

    store.record(snapshot: s0)
    store.record(snapshot: s0Dup) // should be throttled (< 30s unchanged state)
    store.record(snapshot: s1)
    store.record(snapshot: s2)
    store.record(snapshot: s3)

    let samples = store.recentSamples(hours: 48)
    r.expect(samples.count == 4, "LongevityStore throttled unchanged 2s duplicate and retained 4 samples (got \(samples.count))")

    let dailies = store.dailySummaries(days: 7)
    r.expect(dailies.count == 1, "LongevityStore produced 1 DailyHealthSummary for today")
    if let d = dailies.first {
        r.expect(d.sampleCount == 4, "DailyHealthSummary sampleCount == 4 (got \(d.sampleCount))")
        r.expect(d.maxCycleCount == 21, "DailyHealthSummary maxCycleCount == 21 (got \(d.maxCycleCount))")
        r.expect(d.avgFullChargeMah == 6210, "DailyHealthSummary avgFullChargeMah == 6210 (got \(d.avgFullChargeMah))")
        r.expect(abs(d.avgTempC - 34.0) < 0.05, "DailyHealthSummary avgTempC == 34.0 (got \(d.avgTempC))")
        r.expect(abs(d.peakTempC - 39.0) < 0.05, "DailyHealthSummary peakTempC == 39.0 (got \(d.peakTempC))")
        r.expect(abs(d.minutesAbove85Percent - 20.0) < 0.1, "DailyHealthSummary minutesAbove85Percent == 20.0 (got \(d.minutesAbove85Percent))")
        r.expect(abs(d.minutesAbove36C - 20.0) < 0.1, "DailyHealthSummary minutesAbove36C == 20.0 (got \(d.minutesAbove36C))")
        r.expect(abs(d.avgCellImbalanceMv - 8.0) < 0.1, "DailyHealthSummary avgCellImbalanceMv == 8.0 (got \(d.avgCellImbalanceMv))")
    }

    // Calibration records persistence
    let calOld = CalibrationRecord(completedAt: base.addingTimeInterval(-20 * 86400), capacityBeforeMah: 6180, capacityAfterMah: 6220, cycleCountAtRun: 15)
    let calNew = CalibrationRecord(completedAt: base.addingTimeInterval(-2 * 86400), capacityBeforeMah: 6200, capacityAfterMah: 6235, cycleCountAtRun: 20)
    store.addCalibrationRecord(calOld)
    store.addCalibrationRecord(calNew)

    // Verify cold reload from disk in a brand-new LongevityStore instance
    let reloaded = LongevityStore(directory: tempDir)
    r.expect(reloaded.recentSamples(hours: 48).count == 4, "Reloaded LongevityStore reads 4 JSONL samples from disk")
    r.expect(reloaded.dailySummaries(days: 7).count == 1, "Reloaded LongevityStore reads daily_summaries.json")
    let reloadedCals = reloaded.calibrationRecords()
    r.expect(reloadedCals.count == 2, "Reloaded LongevityStore reads 2 calibration records")
    r.expect(reloadedCals.first?.cycleCountAtRun == 20, "Calibration records sorted newest first")

    // CSV & JSON exports
    let csvURL = tempDir.appendingPathComponent("export/history.csv")
    let jsonURL = tempDir.appendingPathComponent("export/history.json")
    do {
        try reloaded.exportCSV(to: csvURL)
        let csvText = try String(contentsOf: csvURL, encoding: .utf8)
        let csvLines = csvText.split(whereSeparator: \.isNewline)
        r.expect(csvLines.count == 5, "CSV export has header + 4 data rows (got \(csvLines.count))")
        r.expect(csvLines.first?.contains("cell_imbalance_mv") == true, "CSV header includes expected telemetry columns")
        r.expect(csvText.contains(",95,"), "CSV export contains recorded 95% SoC sample")
    } catch {
        r.expect(false, "exportCSV threw unexpected error: \(error)")
    }

    do {
        try reloaded.exportJSON(to: jsonURL)
        let jsonData = try Data(contentsOf: jsonURL)
        let obj = try JSONSerialization.jsonObject(with: jsonData) as? [String: Any]
        r.expect((obj?["sampleCount"] as? Int) == 4, "JSON export contains sampleCount == 4")
        r.expect((obj?["dailySummaries"] as? [Any])?.count == 1, "JSON export includes dailySummaries")
        r.expect((obj?["calibrations"] as? [Any])?.count == 2, "JSON export includes calibrations")
    } catch {
        r.expect(false, "exportJSON threw unexpected error: \(error)")
    }

    // Verify bounded 24h in-memory ring trims older-than-24h samples from RAM while preserving full disk history for >24h queries & export
    let oldSnap = makeSnapshot(timestamp: Date().addingTimeInterval(-36 * 3600), soc: 70, fullMah: 6190, cycles: 19, tempC: 27.0)
    reloaded.record(snapshot: oldSnap)
    r.expect(reloaded.inMemorySampleCount() == 4, "In-memory 24h ring excludes 36h-old sample (count == \(reloaded.inMemorySampleCount()))")
    r.expect(reloaded.recentSamples(hours: 24).count <= 4, "24h query serves compact in-memory ring")
    r.expect(reloaded.recentSamples(hours: 48).count == 5, "48h query still recovers 36h-old sample from disk (got \(reloaded.recentSamples(hours: 48).count))")
}

// MARK: - 2. LongevityAnalyzer Tests

private func testLongevityAnalyzer(_ r: inout BBTestSuiteResult) {
    let analyzer = LongevityAnalyzer()
    let now = Date()

    // Case A: Pristine battery, cool, balanced cells, recently calibrated
    let pristineSnap = makeSnapshot(
        timestamp: now,
        soc: 75,
        designMah: 6250,
        nominalMah: 6250,
        fullMah: 6280,
        cycles: 18,
        tempC: 26.5,
        cells: [4110, 4114, 4112]
    )
    let recentCal = CalibrationRecord(
        completedAt: now.addingTimeInterval(-5 * 86400),
        capacityBeforeMah: 6270,
        capacityAfterMah: 6280,
        cycleCountAtRun: 17
    )
    let pristineReport = analyzer.analyze(
        snapshot: pristineSnap,
        samples: [],
        dailies: [],
        calibrations: [recentCal]
    )
    r.expect(pristineReport.longevityScore >= 95, "Pristine pack scores >= 95 (got \(pristineReport.longevityScore))")
    r.expect(pristineReport.grade == "S", "Pristine pack receives grade S (got \(pristineReport.grade))")
    r.expect(pristineReport.stress.cellBalanceGrade == "EXCELLENT", "4mV cell spread graded EXCELLENT")
    r.expect(pristineReport.calibrationDueInDays == 25, "Calibration due in 25 days when run 5 days ago (got \(pristineReport.calibrationDueInDays))")
    r.expect((pristineReport.projection.estimatedMonthsTo80Percent ?? 0) >= 36, "Pristine pack projects long life to 80%")
    r.expect(!pristineReport.recommendations.isEmpty, "LongevityReport includes actionable recommendations")

    // Case B: Heavily stressed & degraded battery
    let stressedSnap = makeSnapshot(
        timestamp: now,
        soc: 98,
        designMah: 6250,
        nominalMah: 6250,
        fullMah: 4900, // 78.4% health
        cycles: 450,
        tempC: 41.2,
        cells: [4110, 4175, 4130] // 65mV imbalance -> CHECK
    )
    let hotDailies = (0..<7).map { offset -> DailyHealthSummary in
        let day = Calendar.current.date(byAdding: .day, value: -offset, to: now) ?? now
        return DailyHealthSummary(
            dateKey: "day-\(offset)",
            date: Calendar.current.startOfDay(for: day),
            avgFullChargeMah: 4920,
            designCapacityMah: 6250,
            maxCycleCount: 450 - offset,
            avgTempC: 37.5,
            peakTempC: 42.0,
            minutesAbove85Percent: 480.0, // 8h/day high SoC
            minutesAbove36C: 180.0,       // 3h/day hot
            avgCellImbalanceMv: 58.0,
            sampleCount: 120
        )
    }
    let stressedReport = analyzer.analyze(
        snapshot: stressedSnap,
        samples: [],
        dailies: hotDailies,
        calibrations: []
    )
    r.expect(stressedReport.longevityScore < 65, "Severely stressed pack scores < 65 (got \(stressedReport.longevityScore))")
    r.expect(stressedReport.grade == "C", "Severely stressed pack receives grade C (got \(stressedReport.grade))")
    r.expect(stressedReport.stress.cellBalanceGrade == "CHECK", "65mV imbalance graded CHECK")
    r.expect(stressedReport.projection.estimatedMonthsTo80Percent == 0, "Pack below 80% health reports 0 months to 80%")
    r.expect(stressedReport.calibrationDueInDays == 0, "Never-calibrated pack with cycles >= 10 has calibrationDueInDays == 0")
    r.expect(stressedReport.recommendations.count >= 3, "Stressed pack emits multiple specific recommendations")

    // Case C: Exact cell balance grade thresholds
    r.expect(LongevityAnalyzer.cellBalanceGrade(forMillivolts: 10) == "EXCELLENT", "10mV -> EXCELLENT")
    r.expect(LongevityAnalyzer.cellBalanceGrade(forMillivolts: 11) == "GOOD", "11mV -> GOOD")
    r.expect(LongevityAnalyzer.cellBalanceGrade(forMillivolts: 25) == "GOOD", "25mV -> GOOD")
    r.expect(LongevityAnalyzer.cellBalanceGrade(forMillivolts: 26) == "FAIR", "26mV -> FAIR")
    r.expect(LongevityAnalyzer.cellBalanceGrade(forMillivolts: 50) == "FAIR", "50mV -> FAIR")
    r.expect(LongevityAnalyzer.cellBalanceGrade(forMillivolts: 51) == "CHECK", "51mV -> CHECK")

    // Case D: Calibration due early when full vs nominal diverges strongly
    let driftedSnap = makeSnapshot(timestamp: now, designMah: 6250, nominalMah: 6400, fullMah: 5500, cycles: 30)
    let driftedReport = analyzer.analyze(snapshot: driftedSnap, samples: [], dailies: [], calibrations: [recentCal])
    r.expect(driftedReport.calibrationDueInDays == 0, "Strong raw vs nominal divergence triggers immediate calibration")
}

// MARK: - 3. AutomationEngine Tests

private func testAutomationEngine(_ r: inout BBTestSuiteResult) {
    let tempDir = FileManager.default.temporaryDirectory
        .appendingPathComponent("bb-auto-test-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let engine = AutomationEngine(directory: tempDir)
    let defaults = AutomationEngine.defaultProfiles()
    r.expect(defaults.count == 5, "AutomationEngine ships 5 default profiles (got \(defaults.count))")
    let names = Set(defaults.map(\.name))
    r.expect(names.contains("Precision Desk"), "Includes Precision Desk profile")
    r.expect(names.contains("Travel Ready"), "Includes Travel Ready profile")
    r.expect(names.contains("Studio Heavy Load"), "Includes Studio Heavy Load profile")
    r.expect(names.contains("Night Quiet"), "Includes Night Quiet profile")
    r.expect(names.contains("Portable USB-C"), "Includes Portable USB-C profile")

    // Persistence round-trip
    var customized = defaults
    customized[0].chargeLimit = 72
    engine.saveProfiles(customized)
    let loaded = engine.loadProfiles()
    r.expect(loaded.count == 5 && loaded[0].chargeLimit == 72, "AutomationEngine saves and reloads customized profiles")

    // Noon timestamp (outside Night Quiet 22:00-07:00)
    let noon = makeDate(year: 2026, month: 6, day: 15, hour: 13, minute: 0)
    engine.calendarEventsProvider = { _, _ in [] }
    engine.wifiSSIDProvider = { nil }

    // 1. Desk charger >= 65W -> Precision Desk (75%)
    let deskSnap = makeSnapshot(timestamp: noon, systemWatts: 14.0, adapterWatts: 96, adapterConnected: true)
    let deskMatch = engine.evaluate(profiles: defaults, snapshot: deskSnap, now: noon)
    r.expect(deskMatch?.profile.name == "Precision Desk", "96W charger at noon matches Precision Desk (got \(deskMatch?.profile.name ?? "nil"))")
    r.expect(deskMatch?.profile.chargeLimit == 75, "Precision Desk applies 75% limit")

    // 2. Compact 30W charger -> Portable USB-C (85%)
    let portableSnap = makeSnapshot(timestamp: noon, systemWatts: 12.0, adapterWatts: 30, adapterConnected: true)
    let portableMatch = engine.evaluate(profiles: defaults, snapshot: portableSnap, now: noon)
    r.expect(portableMatch?.profile.name == "Portable USB-C", "30W charger matches Portable USB-C (got \(portableMatch?.profile.name ?? "nil"))")
    r.expect(portableMatch?.profile.chargeLimit == 85, "Portable USB-C applies 85% limit")

    // 3. Overnight schedule (23:30 and 02:15) beats Precision Desk!
    let lateNight = makeDate(year: 2026, month: 6, day: 15, hour: 23, minute: 30)
    let earlyMorning = makeDate(year: 2026, month: 6, day: 16, hour: 2, minute: 15)
    let nightMatch1 = engine.evaluate(profiles: defaults, snapshot: deskSnap, now: lateNight)
    let nightMatch2 = engine.evaluate(profiles: defaults, snapshot: deskSnap, now: earlyMorning)
    r.expect(nightMatch1?.profile.name == "Night Quiet", "23:30 matches Night Quiet over Precision Desk")
    r.expect(nightMatch2?.profile.name == "Night Quiet", "02:15 overnight wraparound matches Night Quiet")

    // 4. High Load >= 35W beats Night Quiet & Precision Desk!
    let heavySnap = makeSnapshot(timestamp: lateNight, systemWatts: 48.0, adapterWatts: 140, adapterConnected: true)
    let heavyMatch = engine.evaluate(profiles: defaults, snapshot: heavySnap, now: lateNight)
    r.expect(heavyMatch?.profile.name == "Studio Heavy Load", "48W load matches Studio Heavy Load (65% cap)")
    r.expect(heavyMatch?.profile.chargeLimit == 65 && heavyMatch?.profile.heatProtectionMaxC == 34.0, "Studio Heavy Load enforces 65% & 34°C")

    // 5. Travel Calendar trigger beats everything (highest priority 95)!
    engine.calendarEventsProvider = { start, end in
        let flightStart = start.addingTimeInterval(90 * 60) // 1.5h from now (within 3h lead)
        if flightStart <= end {
            return [CalendarEventSummary(title: "United Flight 842 to Tokyo", location: "SFO Airport", startDate: flightStart)]
        }
        return []
    }
    let travelMatch = engine.evaluate(profiles: defaults, snapshot: heavySnap, now: noon)
    r.expect(travelMatch?.profile.name == "Travel Ready", "Upcoming flight within 3h matches Travel Ready")
    r.expect(travelMatch?.profile.topUpOnMatch == true, "Travel Ready enables topUpOnMatch")
    r.expect(travelMatch?.reason.contains("United Flight") == true, "Travel Ready reason includes event title")

    // 6. Wi-Fi SSID matching (case-insensitive)
    engine.calendarEventsProvider = { _, _ in [] }
    engine.wifiSSIDProvider = { "Studio-5G" }
    let wifiProfile = AutomationProfile(
        name: "Office Wi-Fi",
        subtitle: "80% at office",
        isEnabled: true,
        priority: 99,
        trigger: AutomationTrigger(kind: .wifiSSID, wifiSSID: "studio-5g"),
        chargeLimit: 80
    )
    let wifiMatch = engine.evaluate(profiles: [wifiProfile] + defaults, snapshot: deskSnap, now: noon)
    r.expect(wifiMatch?.profile.name == "Office Wi-Fi", "Case-insensitive Wi-Fi SSID trigger matches")

    // 7. Disabled profile is skipped
    var disabledWifi = wifiProfile
    disabledWifi.isEnabled = false
    let afterDisable = engine.evaluate(profiles: [disabledWifi] + defaults, snapshot: deskSnap, now: noon)
    r.expect(afterDisable?.profile.name == "Precision Desk", "Disabled profile is skipped in favor of next matching profile")
}

// MARK: - 4. URLSchemeRouter Tests

private func testURLSchemeRouter(_ r: inout BBTestSuiteResult) {
    func parse(_ raw: String) -> DaemonCommand? {
        guard let url = URL(string: raw) else { return nil }
        return URLSchemeRouter.parse(url: url)
    }

    // limit
    if case .setLimit(let pct) = parse("batterybullet://limit?percent=80") {
        r.expect(pct == 80, "limit?percent=80 -> .setLimit(80)")
    } else {
        r.expect(false, "limit?percent=80 failed to parse")
    }
    if case .setLimit(let pct) = parse("batterybullet://limit?percent=5") {
        r.expect(pct == 20, "limit clamps below 20 to 20")
    } else {
        r.expect(false, "limit clamp lower failed")
    }
    r.expect(parse("batterybullet://limit?percent=abc") == nil, "Non-numeric limit returns nil")

    // sail
    if case .setSailing(let en, let drop) = parse("batterybullet://sail?enabled=true&drop=7") {
        r.expect(en == true && drop == 7, "sail?enabled=true&drop=7 -> .setSailing(true, 7)")
    } else {
        r.expect(false, "sail enabled=true&drop=7 failed")
    }
    if case .setSailing(let en, let drop) = parse("batterybullet://sail?enabled=false") {
        r.expect(en == false && drop == 5, "sail?enabled=false defaults drop to 5")
    } else {
        r.expect(false, "sail enabled=false failed")
    }

    // topup
    if case .startTopUp = parse("batterybullet://topup") {
        r.expect(true, "topup -> .startTopUp")
    } else {
        r.expect(false, "topup failed")
    }
    if case .cancelTopUp = parse("batterybullet://topup/cancel") {
        r.expect(true, "topup/cancel -> .cancelTopUp")
    } else {
        r.expect(false, "topup/cancel failed")
    }

    // discharge
    if case .startDischarge(let target) = parse("batterybullet://discharge?to=50") {
        r.expect(target == 50, "discharge?to=50 -> .startDischarge(50)")
    } else {
        r.expect(false, "discharge?to=50 failed")
    }
    if case .startDischarge(let target) = parse("batterybullet://discharge?to=5") {
        r.expect(target == 15, "discharge?to=5 enforces 15% floor")
    } else {
        r.expect(false, "discharge floor clamp failed")
    }
    if case .stopDischarge = parse("batterybullet://discharge/stop") {
        r.expect(true, "discharge/stop -> .stopDischarge")
    } else {
        r.expect(false, "discharge/stop failed")
    }

    // pause / resume
    if case .setManualPause(let paused) = parse("batterybullet://pause") {
        r.expect(paused == true, "pause -> .setManualPause(true)")
    } else {
        r.expect(false, "pause failed")
    }
    if case .setManualPause(let paused) = parse("batterybullet://resume") {
        r.expect(paused == false, "resume -> .setManualPause(false)")
    } else {
        r.expect(false, "resume failed")
    }

    // led modes
    let ledCases: [(String, MagSafeLEDMode)] = [
        ("batterybullet://led?mode=green", .green),
        ("batterybullet://led?mode=amber", .amber),
        ("batterybullet://led?mode=off", .off),
        ("batterybullet://led?mode=auto", .auto),
        ("batterybullet://led?mode=sync", .syncState)
    ]
    for (urlStr, expected) in ledCases {
        if case .setMagSafeLED(let actual) = parse(urlStr) {
            r.expect(actual == expected, "\(urlStr) -> \(expected.rawValue)")
        } else {
            r.expect(false, "\(urlStr) failed to parse")
        }
    }
    r.expect(parse("batterybullet://led?mode=rainbow") == nil, "Invalid LED mode returns nil")

    // calibrate
    if case .startCalibration(let low, let hold, let rest) = parse("batterybullet://calibrate/start") {
        r.expect(low == 15 && hold == 45 && rest == 30, "calibrate/start uses defaults (15, 45, 30)")
    } else {
        r.expect(false, "calibrate/start failed")
    }
    if case .cancelCalibration = parse("batterybullet://calibrate/cancel") {
        r.expect(true, "calibrate/cancel -> .cancelCalibration")
    } else {
        r.expect(false, "calibrate/cancel failed")
    }

    // Invalid schemes & routes
    r.expect(parse("https://limit?percent=80") == nil, "Non-batterybullet scheme rejected")
    r.expect(parse("batterybullet://unknownaction") == nil, "Unknown action returns nil")
}

// MARK: - 5. RoutineTrainer & Internal Resistance Tests (v2.0)

private func testRoutineTrainer(_ r: inout BBTestSuiteResult) {
    let tempDir = FileManager.default.temporaryDirectory
        .appendingPathComponent("bb-routine-test-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let trainer = RoutineTrainer(directory: tempDir)

    // Cold-start baseline before any sessions
    let initialPred = trainer.predict(now: makeDate(year: 2026, month: 6, day: 15, hour: 7, minute: 0))
    r.expect(initialPred.confidence == 0.0, "Cold-start routine confidence is 0.0")
    r.expect(initialPred.nextExpectedUnplug == nil, "Cold-start routine has nil nextExpectedUnplug")
    r.expect(initialPred.explanation.contains("Collecting routine data"), "Cold-start explanation guides user")

    // Simulate 4 weekday unplug/plug-in cycles on Monday (2026-06-01, 08, 15, 22): unplug 09:00 @ 80%, plug in 12:00 @ 62% (18% drain -> desk cap 70%)
    for day in [1, 8, 15, 22] {
        let onAC = makeSnapshot(timestamp: makeDate(year: 2026, month: 6, day: day, hour: 8, minute: 50), soc: 80, external: true)
        let unplugged = makeSnapshot(timestamp: makeDate(year: 2026, month: 6, day: day, hour: 9, minute: 0), soc: 80, external: false)
        let pluggedBack = makeSnapshot(timestamp: makeDate(year: 2026, month: 6, day: day, hour: 12, minute: 0), soc: 62, external: true)
        trainer.observe(snapshot: onAC)
        trainer.observe(snapshot: unplugged)
        trainer.observe(snapshot: pluggedBack)
    }

    // Micro-glitch (< 5 min unplug) must be ignored
    let glitchStart = makeSnapshot(timestamp: makeDate(year: 2026, month: 6, day: 22, hour: 13, minute: 0), soc: 75, external: false)
    let glitchEnd = makeSnapshot(timestamp: makeDate(year: 2026, month: 6, day: 22, hour: 13, minute: 2), soc: 75, external: true)
    trainer.observe(snapshot: glitchStart)
    trainer.observe(snapshot: glitchEnd)

    r.expect(trainer.totalLearnedSessions() == 4, "RoutineTrainer recorded 4 valid sessions and ignored 2m glitch (got \(trainer.totalLearnedSessions()))")
    let slots = trainer.routineSlots()
    r.expect(slots.count == 1, "RoutineTrainer produced 1 Monday RoutineSlot (got \(slots.count))")
    if let mon = slots.first {
        r.expect(mon.sampleCount == 4, "Monday slot has sampleCount == 4")
        r.expect(abs(mon.unplugHour - 9.0) < 0.05, "Monday unplugHour ~ 9.0 (got \(mon.unplugHour))")
        r.expect(abs(mon.plugInHour - 12.0) < 0.05, "Monday plugInHour ~ 12.0 (got \(mon.plugInHour))")
        r.expect(abs(mon.typicalDrainPercent - 18.0) < 0.5, "Monday typicalDrainPercent ~ 18% (got \(mon.typicalDrainPercent))")
    }

    // Verify cold reload from routine.json
    let reloaded = RoutineTrainer(directory: tempDir)
    r.expect(reloaded.totalLearnedSessions() == 4, "Reloaded RoutineTrainer restored 4 sessions from routine.json")

    // Predict on Monday at 07:00 -> expects unplug ~09:00 and Just-in-Time pre-charge 45-60m before
    let mondayMorning = makeDate(year: 2026, month: 6, day: 29, hour: 7, minute: 0)
    let pred = reloaded.predict(now: mondayMorning)
    r.expect(pred.recommendedDeskCap == 70, "Light 18% drain recommends 70% desk cap (got \(pred.recommendedDeskCap))")
    r.expect(pred.confidence >= 0.65, "4 matching sessions produce high confidence (got \(pred.confidence))")
    if let unplug = pred.nextExpectedUnplug, let preStart = pred.recommendedPreChargeStart {
        let leadMins = unplug.timeIntervalSince(preStart) / 60.0
        r.expect(leadMins >= 44.9 && leadMins <= 60.1, "Pre-charge lead time is 45-60m before unplug (got \(leadMins)m)")
        let hr = Calendar.current.component(.hour, from: unplug)
        r.expect(hr == 9, "Predicted next unplug hour is 09:00 (got \(hr))")
    } else {
        r.expect(false, "Expected non-nil nextExpectedUnplug and recommendedPreChargeStart")
    }

    // Pure DC internal resistance calculation & outlier filtering
    if let validR = RoutineTrainer.calculateResistanceMilliohms(
        voltage1Mv: 12600, current1Ma: -400, temp1C: 28.0,
        voltage2Mv: 12515, current2Ma: -1400, temp2C: 28.2
    ) {
        r.expect(abs(validR.milliohms - 85.0) < 0.1, "R = |85mV / 1000mA| * 1000 == 85.0 mΩ (got \(validR.milliohms))")
    } else {
        r.expect(false, "Valid 1000mA step failed resistance calculation")
    }

    r.expect(
        RoutineTrainer.calculateResistanceMilliohms(
            voltage1Mv: 12600, current1Ma: -400, temp1C: 28.0,
            voltage2Mv: 12570, current2Ma: -700, temp2C: 28.1
        ) == nil,
        "Current step < 600mA is rejected"
    )
    r.expect(
        RoutineTrainer.calculateResistanceMilliohms(
            voltage1Mv: 12600, current1Ma: -400, temp1C: 28.0,
            voltage2Mv: 12500, current2Ma: -1400, temp2C: 33.0
        ) == nil,
        "Unstable temperature step (>2°C) is rejected"
    )
    r.expect(
        RoutineTrainer.calculateResistanceMilliohms(
            voltage1Mv: 12600, current1Ma: -400, temp1C: 28.0,
            voltage2Mv: 12595, current2Ma: -1400, temp2C: 28.0
        ) == nil,
        "Outlier resistance < 10 mΩ (5 mΩ) is filtered out"
    )
    r.expect(
        RoutineTrainer.calculateResistanceMilliohms(
            voltage1Mv: 12600, current1Ma: -400, temp1C: 28.0,
            voltage2Mv: 11800, current2Ma: -1400, temp2C: 28.0
        ) == nil,
        "Outlier resistance > 500 mΩ (800 mΩ) is filtered out"
    )

    // Live snapshot resistance capture + resistance.jsonl persistence
    let t0 = makeDate(year: 2026, month: 6, day: 29, hour: 10, minute: 0)
    var p1 = makeSnapshot(timestamp: t0, external: false, tempC: 29.0, cells: [4200, 4200, 4200])
    p1.powerFlow.batteryCurrentAmps = -0.3
    var p2 = makeSnapshot(timestamp: t0.addingTimeInterval(5), external: false, tempC: 29.1, cells: [4165, 4165, 4165])
    p2.powerFlow.batteryCurrentAmps = -1.3 // ΔI = 1000 mA, ΔV = 105 mV -> 105.0 mΩ
    trainer.observe(snapshot: p1)
    trainer.observe(snapshot: p2)

    let reloaded2 = RoutineTrainer(directory: tempDir)
    let rSamples = reloaded2.resistanceSamples()
    r.expect(rSamples.count == 1, "Persisted and reloaded 1 InternalResistanceSample in resistance.jsonl (got \(rSamples.count))")
    if let sample = rSamples.first {
        r.expect(abs(sample.milliohms - 105.0) < 0.2, "Captured resistance sample == 105.0 mΩ (got \(sample.milliohms))")
    }
    r.expect(reloaded2.resistanceHealthInterpretation().contains("GOOD"), "105 mΩ interprets as GOOD")
}

// MARK: - 6. Charger-Bound Profiles & AutoSwitchCoordinator Tests (v2.0)

private func testAutoSwitchAndChargerBinding(_ r: inout BBTestSuiteResult) {
    let tempDir = FileManager.default.temporaryDirectory
        .appendingPathComponent("bb-autoswitch-test-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let engine = AutomationEngine(directory: tempDir)
    engine.calendarEventsProvider = { start, end in
        // Even with a high-priority Travel event present, a charger-bound profile should win!
        [CalendarEventSummary(title: "Flight 101", location: "Airport", startDate: start.addingTimeInterval(3600))]
    }
    engine.wifiSSIDProvider = { nil }

    let profiles = AutomationEngine.defaultProfiles()
    let nightProfile = profiles.first(where: { $0.name == "Night Quiet" })!
    let deskProfile = profiles.first(where: { $0.name == "Precision Desk" })!

    let noon = makeDate(year: 2026, month: 6, day: 15, hour: 13, minute: 0)
    let boundCharger = ChargerFingerprint(
        signature: "PD-100W-TEST",
        customName: "Studio GaN 100W",
        ratedWatts: 100,
        negotiatedVoltageV: 20.0,
        negotiatedCurrentA: 5.0,
        negotiatedWatts: 100.0,
        boundProfileID: nightProfile.id
    )
    let deskSnap = makeSnapshot(timestamp: noon, systemWatts: 14.0, adapterWatts: 100, adapterConnected: true)

    let boundMatch = engine.evaluate(profiles: profiles, snapshot: deskSnap, charger: boundCharger, now: noon)
    r.expect(boundMatch?.profile.id == nightProfile.id, "Charger boundProfileID takes top priority over Travel Ready P95")
    r.expect(boundMatch?.reason.contains("Studio GaN 100W") == true, "Bound match reason names the charger")

    // AutoSwitchCoordinator: anti-flap 60s cooldown + manual pin + unplug auto-release
    engine.calendarEventsProvider = { _, _ in [] }
    let coordinator = AutoSwitchCoordinator(cooldownSeconds: 60.0, isEnabled: true)
    let initialPolicy = ChargePolicy(chargeLimit: 80)

    // T=0: switches to Precision Desk (75%)
    let d1 = coordinator.evaluateSwitch(engine: engine, profiles: profiles, snapshot: deskSnap, currentPolicy: initialPolicy, charger: nil, now: noon)
    r.expect(d1.shouldApply == true, "First profile switch applies immediately")
    r.expect(d1.appliedPolicy?.chargeLimit == deskProfile.chargeLimit, "Applied Precision Desk 75% limit")

    // T=+15s: heavy load triggers Studio Heavy Load (65%), blocked by 60s anti-flap cooldown!
    let heavySnap = makeSnapshot(timestamp: noon.addingTimeInterval(15), systemWatts: 48.0, adapterWatts: 100, adapterConnected: true)
    let d2 = coordinator.evaluateSwitch(engine: engine, profiles: profiles, snapshot: heavySnap, currentPolicy: d1.appliedPolicy ?? initialPolicy, charger: nil, now: noon.addingTimeInterval(15))
    r.expect(d2.shouldApply == false, "Profile flip at +15s is blocked by 60s anti-flap cooldown")
    r.expect(d2.cooldownRemainingSeconds >= 44.0 && d2.cooldownRemainingSeconds <= 46.0, "Cooldown remaining ~45s (got \(d2.cooldownRemainingSeconds))")

    // T=+65s: cooldown elapsed -> Studio Heavy Load applies!
    let d3 = coordinator.evaluateSwitch(engine: engine, profiles: profiles, snapshot: heavySnap, currentPolicy: d1.appliedPolicy ?? initialPolicy, charger: nil, now: noon.addingTimeInterval(65))
    r.expect(d3.shouldApply == true && d3.appliedPolicy?.chargeLimit == 65, "Profile flip after 60s cooldown applies Studio Heavy Load (65%)")

    // User manually drags slider -> pinManualOverride pauses auto-switching
    coordinator.pinManualOverride()
    let portableSnap = makeSnapshot(timestamp: noon.addingTimeInterval(200), systemWatts: 12.0, adapterWatts: 30, adapterConnected: true)
    let d4 = coordinator.evaluateSwitch(engine: engine, profiles: profiles, snapshot: portableSnap, currentPolicy: ChargePolicy(chargeLimit: 90), charger: nil, now: noon.addingTimeInterval(200))
    r.expect(d4.shouldApply == false && d4.isManualOverridePinned == true, "Pinned manual override blocks auto-switching")

    // Charger unplugs and replugs -> automatically unpins manual override!
    let unpluggedSnap = makeSnapshot(timestamp: noon.addingTimeInterval(210), external: false, systemWatts: 12.0, adapterWatts: 0, adapterConnected: false)
    _ = coordinator.evaluateSwitch(engine: engine, profiles: profiles, snapshot: unpluggedSnap, currentPolicy: ChargePolicy(chargeLimit: 90), charger: nil, now: noon.addingTimeInterval(210))
    r.expect(coordinator.manualOverridePinned == false, "Unplugging charger clears manualOverridePinned automatically")

    let repluggedSnap = makeSnapshot(timestamp: noon.addingTimeInterval(270), external: true, systemWatts: 12.0, adapterWatts: 30, adapterConnected: true)
    let d5 = coordinator.evaluateSwitch(engine: engine, profiles: profiles, snapshot: repluggedSnap, currentPolicy: ChargePolicy(chargeLimit: 90), charger: nil, now: noon.addingTimeInterval(270))
    r.expect(d5.shouldApply == true && d5.appliedPolicy?.chargeLimit == 85, "After replug, Portable USB-C (85%) auto-applies cleanly")
}

// MARK: - 7. URLSchemeRouter v2.0 Tests

private func testURLSchemeRouterV2(_ r: inout BBTestSuiteResult) {
    func parseCmd(_ raw: String) -> DaemonCommand? {
        guard let url = URL(string: raw) else { return nil }
        return URLSchemeRouter.parse(url: url)
    }
    func parseRoute(_ raw: String) -> URLRouteResult? {
        guard let url = URL(string: raw) else { return nil }
        return URLSchemeRouter.parseRoute(url: url)
    }

    // HUD deep links
    if case .appAction(.toggleHUD) = parseRoute("batterybullet://hud/toggle") {
        r.expect(true, "hud/toggle -> .appAction(.toggleHUD)")
    } else {
        r.expect(false, "hud/toggle failed")
    }
    r.expect(URLSchemeRouter.parseAppAction(url: URL(string: "batterybullet://hud/show")!) == .showHUD, "hud/show -> .showHUD")
    r.expect(URLSchemeRouter.parseAppAction(url: URL(string: "batterybullet://hud/hide")!) == .hideHUD, "hud/hide -> .hideHUD")

    // Fan control deep links
    if case .setFanControl(let cfg) = parseCmd("batterybullet://fan?mode=cool&rpm=4200") {
        r.expect(cfg.enabled == true && cfg.targetRPM == 4200, "fan?mode=cool&rpm=4200 -> enabled 4200 RPM")
    } else {
        r.expect(false, "fan?mode=cool&rpm=4200 failed")
    }
    if case .setFanControl(let cfg) = parseCmd("batterybullet://fan?mode=auto") {
        r.expect(cfg.enabled == false, "fan?mode=auto -> disabled (auto)")
    } else {
        r.expect(false, "fan?mode=auto failed")
    }

    // Low Power Mode deep links
    if case .setLowPowerPolicy(let policy) = parseCmd("batterybullet://lowpower?auto=true&threshold=30") {
        r.expect(policy.autoEnableOnBattery == true && policy.batteryThresholdPercent == 30 && policy.autoRestoreOnAC == true, "lowpower?auto=true&threshold=30 parsed accurately")
    } else {
        r.expect(false, "lowpower?auto=true&threshold=30 failed")
    }
    if case .setLowPowerPolicy(let policy) = parseCmd("batterybullet://lowpower?auto=false") {
        r.expect(policy.autoEnableOnBattery == false, "lowpower?auto=false disables auto LPM")
    } else {
        r.expect(false, "lowpower?auto=false failed")
    }
}
