import Foundation
import BatteryBulletCore
import BatteryBulletHardware

func runHardwareTests() -> BBTestSuiteResult {
    var r = BBTestSuiteResult()

    // =========================================================================
    // 1. Pure Unit Tests (Decoding, Math, Error Handling — zero hardware I/O)
    // =========================================================================

    #if arch(arm64)
    let b0av = SMCKeyReading(key: "B0AV", dataType: "ui16", dataSize: 2, dataAttributes: 0x80, bytes: [0x67, 0x31])
    r.expect(b0av.uint16Value == 12647, "B0AV LE ui16 decode expected 12647 mV, got \(String(describing: b0av.uint16Value))")

    let b0at = SMCKeyReading(key: "B0AT", dataType: "ui16", dataSize: 2, dataAttributes: 0x80, bytes: [0xbb, 0x0b])
    r.expect(b0at.uint16Value == 3003, "B0AT LE ui16 decode expected 3003 (0.1K), got \(String(describing: b0at.uint16Value))")
    let b0atC = Double(b0at.uint16Value ?? 0) * 0.1 - 273.15
    r.expect(abs(b0atC - 27.15) < 0.01, "B0AT 0.1K->C expected 27.15°C, got \(b0atC)")

    let b0acNeg = SMCKeyReading(key: "B0AC", dataType: "si16", dataSize: 2, dataAttributes: 0x80, bytes: [0x00, 0xfc])
    r.expect(b0acNeg.int16Value == -1024, "B0AC LE si16 decode expected -1024 mA, got \(String(describing: b0acNeg.int16Value))")
    #endif

    let tb0t = SMCKeyReading(key: "TB0T", dataType: "flt ", dataSize: 4, dataAttributes: 0x80, bytes: [0xc8, 0xcc, 0xd8, 0x41])
    r.expect(tb0t.floatValue != nil && abs((tb0t.floatValue ?? 0) - 27.10) < 0.01, "TB0T flt decode expected ~27.10°C, got \(String(describing: tb0t.floatValue))")

    let sp78 = SMCKeyReading(key: "TB0T", dataType: "sp78", dataSize: 2, dataAttributes: 0x80, bytes: [0x1c, 0x80])
    r.expect(sp78.numericValue != nil && abs((sp78.numericValue ?? 0) - 28.5) < 0.01, "sp78 decode expected 28.5, got \(String(describing: sp78.numericValue))")

    let fpe2 = SMCKeyReading(key: "F0Ac", dataType: "fpe2", dataSize: 2, dataAttributes: 0x80, bytes: [0x1f, 0x40])
    r.expect(fpe2.numericValue != nil && abs((fpe2.numericValue ?? 0) - 2000.0) < 0.01, "fpe2 decode expected 2000.0, got \(String(describing: fpe2.numericValue))")

    r.expect(IOKitBatteryReader.decodeNotChargingReasons(0).isEmpty, "NotChargingReason 0 should decode empty")
    let ncrSoft = IOKitBatteryReader.decodeNotChargingReasons(0x0100_0000)
    r.expect(ncrSoft == ["Software Charge Limit"], "0x01000000 should decode to Software Charge Limit, got \(ncrSoft)")
    let ncrCombo = IOKitBatteryReader.decodeNotChargingReasons(0x0100_000a)
    r.expect(ncrCombo.contains("Thermal Protection"), "0x0100000a should contain Thermal Protection")
    r.expect(ncrCombo.contains("Adapter Insufficient"), "0x0100000a should contain Adapter Insufficient")
    r.expect(ncrCombo.contains("Software Charge Limit"), "0x0100000a should contain Software Charge Limit")

    r.expect(SMCSensorReader.decodeACLCByte(0x00) == .auto, "ACLC 0x00 -> .auto")
    r.expect(SMCSensorReader.decodeACLCByte(0x01) == .off, "ACLC 0x01 -> .off")
    r.expect(SMCSensorReader.decodeACLCByte(0x03) == .green, "ACLC 0x03 -> .green")
    r.expect(SMCSensorReader.decodeACLCByte(0x04) == .amber, "ACLC 0x04 -> .amber")

    let savedMin = EnergyMonitor.estimateMinutesSaved(appWatts: 5.0, totalSystemWatts: 25.0, batteryRemainingWh: 65.0)
    r.expect(savedMin == 39, "Minutes saved for 5W out of 25W on 65Wh expected 39m, got \(savedMin)m")
    r.expect(EnergyMonitor.estimateMinutesSaved(appWatts: 0.0, totalSystemWatts: 25.0, batteryRemainingWh: 65.0) == 0, "0W app should save 0 min")

    r.expect(
        HardwareError.formatIOReturn(HardwareError.kIOReturnNotPrivilegedCode) == "0xe00002c1",
        "kIOReturnNotPrivileged should format as 0xe00002c1"
    )

    // 1b. Power Flow Fusion & Energy Conservation (PowerTelemetryData lag transitions)
    do {
        func makeIOKit(
            isExternalConnected: Bool,
            isCharging: Bool,
            sysPowerIn: Double?,
            sysLoad: Double?,
            telBat: Double?,
            batVoltage: Double = 12.5,
            batCurrent: Double = 0.0,
            voltageIn: Double = 20.0,
            currentIn: Double = 0.0
        ) -> IOKitBatteryReading {
            IOKitBatteryReading(
                stateOfCharge: 65,
                exactStateOfCharge: 65.0,
                isExternalConnected: isExternalConnected,
                isCharging: isCharging,
                isFullyCharged: false,
                timeRemainingMinutes: nil,
                timeToFullMinutes: isCharging ? 45 : nil,
                capacity: CapacityMetrics(),
                adapter: AdapterPDMetrics(
                    isConnected: isExternalConnected,
                    description: isExternalConnected ? "pd charger" : "Disconnected",
                    ratedWatts: isExternalConnected ? 100 : 0,
                    negotiatedVoltageVolts: isExternalConnected ? 20.0 : 0.0,
                    negotiatedCurrentAmps: isExternalConnected ? 5.0 : 0.0
                ),
                telemetrySystemPowerInWatts: sysPowerIn,
                telemetrySystemLoadWatts: sysLoad,
                telemetryBatteryPowerWatts: telBat,
                telemetryAdapterLossWatts: 0.0,
                telemetryVoltageInVolts: voltageIn,
                telemetryCurrentInAmps: currentIn,
                batteryVoltageVolts: batVoltage,
                batteryCurrentAmps: batCurrent,
                packVoltageMillivolts: Int((batVoltage * 1000.0).rounded()),
                iokitTemperatureC: 30.0,
                notChargingReasonRaw: 0,
                slowChargingReasonRaw: 0,
                iokitCellMillivolts: [4167, 4167, 4166]
            )
        }

        // Case 1a: Live-hardware charging ramp-up lag WITHOUT SMC PDTR:
        // Stale SystemPowerIn=9.6W, SystemLoad=9.6W, telBat=0W, live V*I=+56.2W (12.5V * 4.496A).
        let rampNoSMC = IOKitBatteryReader.fusePowerFlow(
            iokit: makeIOKit(
                isExternalConnected: true,
                isCharging: true,
                sysPowerIn: 9.6,
                sysLoad: 9.6,
                telBat: 0.0,
                batVoltage: 12.5,
                batCurrent: 4.496
            ),
            smc: SMCSensorSnapshot()
        )
        r.expect(abs(rampNoSMC.batteryPowerWatts - 56.2) < 0.05, "Ramp-up lag (no SMC) battery should be +56.2W, got \(rampNoSMC.batteryPowerWatts)")
        r.expect(abs(rampNoSMC.systemLoadWatts - 9.6) < 0.05, "Ramp-up lag (no SMC) load should remain 9.6W, got \(rampNoSMC.systemLoadWatts)")
        r.expect(rampNoSMC.wallInputWatts >= rampNoSMC.systemLoadWatts + rampNoSMC.batteryPowerWatts - 0.01, "Ramp-up lag (no SMC) must satisfy wall >= load + bat, got \(rampNoSMC)")
        r.expect(abs(rampNoSMC.wallInputWatts - 65.8) < 0.05, "Ramp-up lag (no SMC) reconciled wall expected 65.8W, got \(rampNoSMC.wallInputWatts)")
        r.expect(rampNoSMC.flowMode == .charging, "Ramp-up lag (no SMC) should report .charging, got \(rampNoSMC.flowMode)")

        // Case 1b: Charging ramp-up lag WITH live SMC PDTR (68.4W) -> prefer live PDTR.
        let rampWithPDTR = IOKitBatteryReader.fusePowerFlow(
            iokit: makeIOKit(
                isExternalConnected: true,
                isCharging: true,
                sysPowerIn: 9.6,
                sysLoad: 9.6,
                telBat: 0.0,
                batVoltage: 12.5,
                batCurrent: 4.496
            ),
            smc: SMCSensorSnapshot(dcInWatts: 68.4)
        )
        r.expect(abs(rampWithPDTR.wallInputWatts - 68.4) < 0.05, "Ramp-up lag with live PDTR should prefer 68.4W, got \(rampWithPDTR.wallInputWatts)")
        r.expect(rampWithPDTR.wallInputWatts >= rampWithPDTR.systemLoadWatts + rampWithPDTR.batteryPowerWatts - 0.01, "Ramp-up lag with PDTR must satisfy wall >= load + bat, got \(rampWithPDTR)")

        // Case 1c: Charging ramp-up lag WITH live SMC PDTR + consistent live SMC PSTR.
        let rampWithPDTRAndPSTR = IOKitBatteryReader.fusePowerFlow(
            iokit: makeIOKit(
                isExternalConnected: true,
                isCharging: true,
                sysPowerIn: 9.6,
                sysLoad: 9.6,
                telBat: 0.0,
                batVoltage: 12.5,
                batCurrent: 4.496
            ),
            smc: SMCSensorSnapshot(dcInWatts: 68.4, systemTotalWatts: 10.6)
        )
        r.expect(abs(rampWithPDTRAndPSTR.wallInputWatts - 68.4) < 0.05, "Ramp-up lag with PDTR+PSTR should use PDTR 68.4W, got \(rampWithPDTRAndPSTR.wallInputWatts)")
        r.expect(abs(rampWithPDTRAndPSTR.systemLoadWatts - 10.6) < 0.05, "Ramp-up lag with consistent PSTR should use PSTR 10.6W, got \(rampWithPDTRAndPSTR.systemLoadWatts)")
        r.expect(rampWithPDTRAndPSTR.wallInputWatts >= rampWithPDTRAndPSTR.systemLoadWatts + rampWithPDTRAndPSTR.batteryPowerWatts - 0.01, "Ramp-up lag with PDTR+PSTR must satisfy wall >= load + bat, got \(rampWithPDTRAndPSTR)")

        // Case 2: Unplugged (isExternalConnected = false) with stale SystemPowerIn = 61W -> wall must be 0.
        let unpluggedStale = IOKitBatteryReader.fusePowerFlow(
            iokit: makeIOKit(
                isExternalConnected: false,
                isCharging: false,
                sysPowerIn: 61.0,
                sysLoad: 14.5,
                telBat: -14.5,
                batVoltage: 12.5,
                batCurrent: -1.16,
                voltageIn: 20.0,
                currentIn: 3.05
            ),
            smc: SMCSensorSnapshot(dcInWatts: 61.0)
        )
        r.expect(unpluggedStale.wallInputWatts == 0.0, "Unplugged with stale SystemPowerIn=61W must report wallInputWatts==0, got \(unpluggedStale.wallInputWatts)")
        r.expect(unpluggedStale.inputVoltageVolts == 0.0 && unpluggedStale.inputCurrentAmps == 0.0, "Unplugged input voltage/current must be 0")
        r.expect(abs(unpluggedStale.batteryPowerWatts - (-14.5)) < 0.05, "Unplugged battery power should be -14.5W, got \(unpluggedStale.batteryPowerWatts)")
        r.expect(unpluggedStale.flowMode == .onBattery, "Unplugged flowMode must be .onBattery, got \(unpluggedStale.flowMode)")

        // Case 3a: Just stopped charging (isCharging=false, V*I=0, stale telBat=+50W, stale SystemPowerIn=61W,
        // SystemLoad=11W, live smc.dcInWatts=11.5W) -> battery=0W, wall matches ~11.5W.
        let stopWithPDTR = IOKitBatteryReader.fusePowerFlow(
            iokit: makeIOKit(
                isExternalConnected: true,
                isCharging: false,
                sysPowerIn: 61.0,
                sysLoad: 11.0,
                telBat: 50.0,
                batVoltage: 12.6,
                batCurrent: 0.0
            ),
            smc: SMCSensorSnapshot(dcInWatts: 11.5)
        )
        r.expect(stopWithPDTR.batteryPowerWatts == 0.0, "Charge-stop lag should clear stale +50W telBat to 0W, got \(stopWithPDTR.batteryPowerWatts)")
        r.expect(abs(stopWithPDTR.wallInputWatts - 11.5) < 0.05, "Charge-stop lag with live PDTR should prefer 11.5W, got \(stopWithPDTR.wallInputWatts)")
        r.expect(stopWithPDTR.flowMode == .directWallBypass, "Charge-stop lag should report .directWallBypass, got \(stopWithPDTR.flowMode)")

        // Case 3b: Just stopped charging WITHOUT SMC PDTR -> reconcile wall to SystemLoad (11.0W).
        let stopNoSMC = IOKitBatteryReader.fusePowerFlow(
            iokit: makeIOKit(
                isExternalConnected: true,
                isCharging: false,
                sysPowerIn: 61.0,
                sysLoad: 11.0,
                telBat: 50.0,
                batVoltage: 12.6,
                batCurrent: 0.0
            ),
            smc: SMCSensorSnapshot()
        )
        r.expect(stopNoSMC.batteryPowerWatts == 0.0, "Charge-stop lag (no SMC) should report 0W battery, got \(stopNoSMC.batteryPowerWatts)")
        r.expect(abs(stopNoSMC.wallInputWatts - 11.0) < 0.05, "Charge-stop lag (no SMC) should reconcile wall to SystemLoad 11.0W, got \(stopNoSMC.wallInputWatts)")

        // Case 4: Steady-state readings (charging, wall-bypass hold, hybrid boost) stay untouched.
        let steadyCharging = IOKitBatteryReader.fusePowerFlow(
            iokit: makeIOKit(
                isExternalConnected: true,
                isCharging: true,
                sysPowerIn: 65.35,
                sysLoad: 13.0,
                telBat: 52.35,
                batVoltage: 12.69,
                batCurrent: 4.125
            ),
            smc: SMCSensorSnapshot(dcInWatts: 67.1, systemTotalWatts: 14.0)
        )
        r.expect(abs(steadyCharging.wallInputWatts - 65.35) < 0.01 && abs(steadyCharging.systemLoadWatts - 13.0) < 0.01 && abs(steadyCharging.batteryPowerWatts - 52.35) < 0.01, "Steady-state charging should remain untouched: \(steadyCharging)")

        let steadyHold = IOKitBatteryReader.fusePowerFlow(
            iokit: makeIOKit(
                isExternalConnected: true,
                isCharging: false,
                sysPowerIn: 11.2,
                sysLoad: 10.8,
                telBat: 0.0,
                batVoltage: 12.6,
                batCurrent: 0.0
            ),
            smc: SMCSensorSnapshot(dcInWatts: 11.4, systemTotalWatts: 10.9)
        )
        r.expect(abs(steadyHold.wallInputWatts - 11.2) < 0.01 && abs(steadyHold.systemLoadWatts - 10.8) < 0.01 && steadyHold.batteryPowerWatts == 0.0, "Steady-state wall bypass should remain untouched: \(steadyHold)")

        let hybridBoost = IOKitBatteryReader.fusePowerFlow(
            iokit: makeIOKit(
                isExternalConnected: true,
                isCharging: false,
                sysPowerIn: 60.0,
                sysLoad: 85.0,
                telBat: -25.0,
                batVoltage: 12.5,
                batCurrent: -2.0
            ),
            smc: SMCSensorSnapshot(dcInWatts: 60.0, systemTotalWatts: 85.0)
        )
        r.expect(abs(hybridBoost.wallInputWatts - 60.0) < 0.01 && abs(hybridBoost.systemLoadWatts - 85.0) < 0.01 && abs(hybridBoost.batteryPowerWatts - (-25.0)) < 0.01, "Hybrid boost (battery-assist) should remain untouched: \(hybridBoost)")
        r.expect(hybridBoost.flowMode == .hybridBoost, "Hybrid boost should report .hybridBoost, got \(hybridBoost.flowMode)")
    }

    // =========================================================================
    // 2. v2.0 Pure Unit Tests (IOReport, Devices, Sleep Forensics, Fan, Charger)
    // =========================================================================

    // 2a. IOReport energy unit conversion & rail fusion
    r.expect(abs(IOReportPowerReader.convertEnergyToWatts(value: 500_000_000, unit: "nJ", elapsedSeconds: 0.5) - 1.0) < 0.001, "500M nJ / 0.5s == 1.0W")
    r.expect(abs(IOReportPowerReader.convertEnergyToWatts(value: 2_000_000, unit: "uJ", elapsedSeconds: 1.0) - 2.0) < 0.001, "2M uJ / 1.0s == 2.0W")
    r.expect(abs(IOReportPowerReader.convertEnergyToWatts(value: 5_000, unit: "mJ", elapsedSeconds: 1.0) - 5.0) < 0.001, "5000 mJ / 1.0s == 5.0W")

    let pureRails = IOReportPowerReader.fusePowerRails(
        iorValid: true, iorCPU: 6.2, iorGPU: 2.4, iorANE: 0.3, iorDRAM: 1.1,
        hasLiveCPU: true, hasLiveGPU: true, hasLiveANE: true, hasLiveDRAM: true,
        smcPSTR: 14.5
    )
    r.expect(pureRails.source == "IOReport Energy Model", "Expected IOReport Energy Model source, got \(pureRails.source)")
    r.expect(abs(pureRails.cpuWatts - 6.2) < 0.01 && abs(pureRails.gpuWatts - 2.4) < 0.01, "Pure IOReport CPU/GPU should pass through")
    r.expect(abs(pureRails.otherWatts - 4.5) < 0.05 && abs(pureRails.totalWatts - 14.5) < 0.05, "Other watts should equal total - silicon")

    let hybridRails = IOReportPowerReader.fusePowerRails(
        iorValid: true, iorCPU: 0, iorGPU: 1.5, iorANE: 0, iorDRAM: 0,
        hasLiveCPU: false, hasLiveGPU: true, hasLiveANE: false, hasLiveDRAM: false,
        smcPHPC: 12.0, smcPSTR: 18.0
    )
    r.expect(hybridRails.source == "IOReport + SMC (PHPC/PSTR)", "Hybrid source expected, got \(hybridRails.source)")
    r.expect(abs(hybridRails.gpuWatts - 1.5) < 0.01, "Hybrid GPU should keep live IOReport value")
    r.expect(hybridRails.cpuWatts > 5.0 && hybridRails.otherWatts > 4.0, "Hybrid CPU and Other watts should be populated from PHPC/PSTR")

    // 2a-bis. SegmentedBarLayout math: guarantees zero horizontal overflow on skewed/zero rails
    do {
        let skewed = [8.3, 0.9, 0.0, 0.9, 29.6] // exact screenshot repro case (ANE=0, OTHER=74%)
        let w = SegmentedBarLayout.widths(values: skewed, totalWidth: 680.0, spacing: 3.0, minPositiveWidth: 6.0)
        r.expect(w.count == 5, "Expected 5 widths, got \(w.count)")
        r.expect(w[2] == 0.0, "Zero-watt ANE segment should have 0 width, got \(w[2])")
        let visibleCount = w.filter { $0 > 0 }.count
        let occupied = w.reduce(0, +) + Double(max(0, visibleCount - 1)) * 3.0
        r.expect(abs(occupied - 680.0) < 0.01, "Skewed rail bar total occupied width \(occupied) must equal 680.0")
        r.expect(w[4] > w[0] && w[0] > w[1], "Segment ordering must remain monotonic: \(w)")

        let extreme = [0.01, 0.01, 0.01, 0.01, 99.96]
        let wExt = SegmentedBarLayout.widths(values: extreme, totalWidth: 300.0, spacing: 3.0, minPositiveWidth: 6.0)
        let occExt = wExt.reduce(0, +) + 4.0 * 3.0
        r.expect(occExt <= 300.001, "Extreme skewed bar must never overflow 300.0, got \(occExt)")
        r.expect(wExt.allSatisfy { $0 >= 6.0 - 0.001 }, "Every positive segment in extreme case should respect minPositiveWidth")

        let tiny = SegmentedBarLayout.widths(values: [10, 10, 10, 10, 10], totalWidth: 16.0, spacing: 2.0, minPositiveWidth: 6.0)
        let occTiny = tiny.reduce(0, +) + 4.0 * 2.0
        r.expect(occTiny <= 16.001, "Narrow container bar must never overflow 16.0, got \(occTiny)")

        let zeros = SegmentedBarLayout.widths(values: [0, -5, .nan, 0], totalWidth: 200.0, spacing: 3.0, minPositiveWidth: 6.0)
        r.expect(zeros.allSatisfy { $0 == 0.0 }, "Zero/negative/NaN inputs should return all zero widths")

        r.expect(SegmentedBarLayout.clampedBarWidth(fraction: 1.8, totalWidth: 100.0, minWidth: 8.0) == 100.0, "clampedBarWidth must cap >1.0 at totalWidth")
        r.expect(SegmentedBarLayout.clampedBarWidth(fraction: 0.5, totalWidth: 4.0, minWidth: 8.0) == 4.0, "clampedBarWidth must cap minWidth at totalWidth")
        r.expect(SegmentedBarLayout.clampedMarkerOffset(fraction: 1.0, totalWidth: 100.0, markerWidth: 2.0) == 98.0, "clampedMarkerOffset at 1.0 must stay inside track")
        r.expect(SegmentedBarLayout.clampedMarkerOffset(fraction: 0.0, totalWidth: 100.0, markerWidth: 2.0) == 0.0, "clampedMarkerOffset at 0.0 must stay >= 0")
    }

    // 2b. Connected Bluetooth/HID Devices JSON parser & deduplication
    let sampleBTJSON = """
    {
      "SPBluetoothDataType": [
        {
          "device_connected": [
            {
              "AirPods Pro": {
                "device_address": "AA:BB:CC:11:22:33",
                "device_minorType": "Headphones",
                "device_batteryLevelLeft": "92%",
                "device_batteryLevelRight": "88%",
                "device_batteryLevelCase": "64%"
              }
            },
            {
              "Magic Keyboard": {
                "device_address": "DD:EE:FF:44:55:66",
                "device_minorType": "Keyboard",
                "device_batteryLevelMain": "71%"
              }
            }
          ]
        }
      ]
    }
    """.data(using: .utf8)!
    let parsedBT = ConnectedDevicesReader.parseBluetoothProfilerJSON(sampleBTJSON)
    r.expect(parsedBT.count == 2, "Expected 2 parsed BT devices, got \(parsedBT.count)")
    if let airpods = parsedBT.first(where: { $0.category == .airPods }) {
        r.expect(airpods.leftPercent == 92 && airpods.rightPercent == 88 && airpods.casePercent == 64, "AirPods L/R/Case parsing mismatch")
        r.expect(airpods.percent == 88, "AirPods primary percent should be min(L,R)=88, got \(airpods.percent)")
    } else {
        r.expect(false, "Expected AirPods Pro entry")
    }
    let dupHID = [ConnectedDeviceBattery(id: "hid-ddeeff445566", name: "Magic Keyboard", category: .keyboard, percent: 70, transport: "Bluetooth")]
    let mergedDev = ConnectedDevicesReader.mergeDevices(hid: dupHID, bluetooth: parsedBT)
    r.expect(mergedDev.count == 2, "Merging matching BT+HID address should deduplicate to 2 devices, got \(mergedDev.count)")
    r.expect(mergedDev.first(where: { $0.category == .keyboard })?.percent == 70, "HID live percent should update merged keyboard entry")

    // 2c. Sleep Forensics log & assertions parser (strictly synthetic, zero PII)
    let isoFmt = DateFormatter()
    isoFmt.locale = Locale(identifier: "en_US_POSIX")
    isoFmt.dateFormat = "yyyy-MM-dd HH:mm:ss Z"
    let baseNow = isoFmt.date(from: "2026-11-25 12:00:00 +0000")!
    let syntheticLog = """
    2026-11-25 02:00:00 +0000 Sleep               \tEntering Sleep state due to 'Clamshell Sleep':TCPKeepAlive=active Using Batt (Charge:84%) 1800 secs
    2026-11-25 02:30:00 +0000 DarkWake            \tDarkWake from Deep Idle [CDNP] : due to smc.sysState.Wake(0x70070000) wifibt SMC.OutboxNotEmpty/ Using BATT (Charge:83%) 12 secs
    2026-11-25 02:30:12 +0000 Sleep               \tEntering Sleep state due to 'Maintenance Sleep':TCPKeepAlive=active Using Batt (Charge:83%) 3600 secs
    2026-11-25 03:30:12 +0000 DarkWake            \tDarkWake from Deep Idle [CDNP] : due to smc.sysState.Wake(0x70070000) wifibt SMC.OutboxNotEmpty/ Using BATT (Charge:82%) 9 secs
    2026-11-25 03:30:21 +0000 Sleep               \tEntering Sleep state due to 'Maintenance Sleep':TCPKeepAlive=active Using Batt (Charge:82%) 7200 secs
    2026-11-25 05:30:21 +0000 DarkWake            \tDarkWake from Deep Idle [CDNP] : due to NUB.SPMI0.SW3 nub-spmi0.0x02 rtc/Maintenance Using BATT (Charge:81%) 11 secs
    2026-11-25 05:30:32 +0000 Sleep               \tEntering Sleep state due to 'Maintenance Sleep':TCPKeepAlive=active Using Batt (Charge:81%) 5368 secs
    2026-11-25 07:00:00 +0000 Wake                \tWake from Deep Idle [CDNVA] : due to smc.sysState.Wake(0x70070000) lid/UserActivity Assertion Using BATT (Charge:80%)
    """
    let parsedSleep = SleepForensicsReader.parseSleepLog(syntheticLog, now: baseNow)
    r.expect(parsedSleep.sessions.count == 1, "Maintenance Sleep cycles should merge into 1 overnight session, got \(parsedSleep.sessions.count)")
    r.expect(parsedSleep.totalDarkWakes24h == 3, "Expected 3 dark wakes, got \(parsedSleep.totalDarkWakes24h)")
    r.expect(parsedSleep.totalPercentLostAsleep24h == 4, "Expected 4% lost (84->80), got \(parsedSleep.totalPercentLostAsleep24h)")
    r.expect(parsedSleep.topWakeReason == "wifibt SMC.OutboxNotEmpty", "Expected top wake reason wifibt SMC.OutboxNotEmpty, got \(String(describing: parsedSleep.topWakeReason))")
    if let s = parsedSleep.sessions.first {
        r.expect(s.durationMinutes == 300 && s.startPercent == 84 && s.endPercent == 80 && s.wasOnBattery, "Overnight session metrics mismatch: \(s)")
    }

    let syntheticAssertions = """
    Listed by owning process:
       pid 412(caffeinate): [0x00001234] 01:15:00 PreventUserIdleSystemSleep named: "caffeinate command-line tool"
        Details: caffeinate asserting on behalf of '/Users/demo/project/build' (pid 411)
       pid 174(WindowServer): [0x00005678] 00:00:00 UserIsActive named: "com.apple.iohideventsystem.queue.tickle"
       pid 900(Safari): [0x00009999] 00:22:10 NoIdleSleepAssertion named: "Video Playback /Users/demo/clip.mov"
    No kernel assertions.
    """
    let parsedAssertions = SleepForensicsReader.parseAssertions(syntheticAssertions)
    r.expect(parsedAssertions.count == 2, "Expected 2 sleep-blocking assertions (excluding UserIsActive), got \(parsedAssertions.count)")
    r.expect(!parsedAssertions.contains { $0.assertionName.contains("/Users/") }, "Assertion names must never contain /Users/ paths")

    // 2c-ii. The expensive `pmset -g log` read happens once per sleep cycle, not once per refresh.
    final class SleepReaderProbe: @unchecked Sendable {
        private let lock = NSLock()
        private var logReadCount = 0
        private var stamp: SleepForensicsReader.PowerCycleStamp? = .init(sleepMicros: 100, wakeMicros: 200)
        var logReads: Int { lock.lock(); defer { lock.unlock() }; return logReadCount }
        func countLogRead() { lock.lock(); logReadCount += 1; lock.unlock() }
        func currentStamp() -> SleepForensicsReader.PowerCycleStamp? { lock.lock(); defer { lock.unlock() }; return stamp }
        func setStamp(_ s: SleepForensicsReader.PowerCycleStamp?) { lock.lock(); stamp = s; lock.unlock() }
    }
    let sleepProbe = SleepReaderProbe()
    let gatedReader = SleepForensicsReader(
        cacheTTL: 0.0,
        maxLogAge: 3600.0,
        readSleepLog: { sleepProbe.countLogRead(); return syntheticLog },
        readAssertions: { syntheticAssertions },
        readPowerCycleStamp: { sleepProbe.currentStamp() }
    )
    let gatedFirst = gatedReader.readSleepForensics()
    _ = gatedReader.readSleepForensics()
    _ = gatedReader.readSleepForensics()
    r.expect(sleepProbe.logReads == 1, "Sleep log must be read once while the Mac stays awake, got \(sleepProbe.logReads) reads")
    r.expect(gatedFirst.activeAssertions.count == 2, "Assertions must still refresh on every call, got \(gatedFirst.activeAssertions.count)")
    sleepProbe.setStamp(.init(sleepMicros: 300, wakeMicros: 400))
    _ = gatedReader.readSleepForensics()
    r.expect(sleepProbe.logReads == 2, "A sleep/wake cycle must trigger a fresh sleep log read, got \(sleepProbe.logReads) reads")
    _ = gatedReader.readSleepForensics(forceRefresh: true)
    r.expect(sleepProbe.logReads == 3, "forceRefresh must always re-read the sleep log, got \(sleepProbe.logReads) reads")
    sleepProbe.setStamp(nil)
    _ = gatedReader.readSleepForensics()
    r.expect(sleepProbe.logReads == 4, "Without a kernel sleep/wake stamp the log must never be reused, got \(sleepProbe.logReads) reads")
    let agingReader = SleepForensicsReader(
        cacheTTL: 0.0,
        maxLogAge: 0.0,
        readSleepLog: { sleepProbe.countLogRead(); return syntheticLog },
        readAssertions: { syntheticAssertions },
        readPowerCycleStamp: { .init(sleepMicros: 1, wakeMicros: 2) }
    )
    _ = agingReader.readSleepForensics()
    _ = agingReader.readSleepForensics()
    r.expect(sleepProbe.logReads == 6, "A log older than maxLogAge must be re-read even without a sleep cycle, got \(sleepProbe.logReads) reads")

    // 2c-iii. SleepForensicsReader cache invalidation on short sleep, failure preservation & single-flight coalescing.
    do {
        final class RobustSleepProbe: @unchecked Sendable {
            private let lock = NSLock()
            private var _reads = 0
            private var _failNextLog = false
            private var _delayLogMs: UInt32 = 0
            private var _stamp: SleepForensicsReader.PowerCycleStamp? = .init(sleepMicros: 1000, wakeMicros: 2000)

            var reads: Int { lock.lock(); defer { lock.unlock() }; return _reads }
            func setFailNextLog(_ fail: Bool) { lock.lock(); _failNextLog = fail; lock.unlock() }
            func setDelayLogMs(_ ms: UInt32) { lock.lock(); _delayLogMs = ms; lock.unlock() }
            func setStamp(_ s: SleepForensicsReader.PowerCycleStamp?) { lock.lock(); _stamp = s; lock.unlock() }
            func currentStamp() -> SleepForensicsReader.PowerCycleStamp? { lock.lock(); defer { lock.unlock() }; return _stamp }

            func readLog(returning text: String) -> String? {
                lock.lock()
                _reads += 1
                let shouldFail = _failNextLog
                let delayMs = _delayLogMs
                lock.unlock()
                if delayMs > 0 { Thread.sleep(forTimeInterval: TimeInterval(delayMs) / 1000.0) }
                return shouldFail ? nil : text
            }
        }

        // Dynamic timestamps within the last 48h so sessions actually parse against Date().
        let nowForLog = Date()
        let recentSleepStr = isoFmt.string(from: nowForLog.addingTimeInterval(-3600 * 3))
        let recentWakeStr = isoFmt.string(from: nowForLog.addingTimeInterval(-3600 * 1))
        let recentLog = """
        \(recentSleepStr) Sleep               \tEntering Sleep state due to 'Clamshell Sleep':TCPKeepAlive=active Using Batt (Charge:84%) 7200 secs
        \(recentWakeStr) Wake                \tWake from Deep Idle [CDNVA] : due to lid/UserActivity Assertion Using BATT (Charge:82%)
        """

        // Short sleep (< cacheTTL) must immediately invalidate cachedReport when PowerCycleStamp changes.
        let pShort = RobustSleepProbe()
        let shortReader = SleepForensicsReader(
            cacheTTL: 300.0,
            maxLogAge: 3600.0,
            readSleepLog: { pShort.readLog(returning: recentLog) },
            readAssertions: { syntheticAssertions },
            readPowerCycleStamp: { pShort.currentStamp() }
        )
        let firstShort = shortReader.readSleepForensics()
        _ = shortReader.readSleepForensics()
        r.expect(pShort.reads == 1 && firstShort.sessions.count == 1, "Within cacheTTL with same stamp, cachedReport avoids re-reading log (reads=\(pShort.reads), sessions=\(firstShort.sessions.count))")
        pShort.setStamp(.init(sleepMicros: 5000, wakeMicros: 6000))
        _ = shortReader.readSleepForensics()
        r.expect(pShort.reads == 2, "Short sleep (< cacheTTL) with new PowerCycleStamp must immediately invalidate cachedReport (got \(pShort.reads))")

        // Transient pmset -g log failure must preserve prior cached sessions and must NOT poison cachedReport.
        pShort.setStamp(.init(sleepMicros: 7000, wakeMicros: 8000))
        pShort.setFailNextLog(true)
        let failedReport = shortReader.readSleepForensics()
        r.expect(pShort.reads == 3, "New stamp triggers log read attempt")
        r.expect(failedReport.sessions.count == 1, "Transient log failure must preserve prior cached sleep sessions, got \(failedReport.sessions.count)")
        r.expect(failedReport.activeAssertions.count == 2, "Assertions still parsed during transient log failure")
        // Because the failure was NOT cached in cachedReport, the very next call retries even within cacheTTL.
        pShort.setFailNextLog(false)
        let recoveredReport = shortReader.readSleepForensics()
        r.expect(pShort.reads == 4, "Transient log failure must not poison cachedReport; next call retries immediately (got \(pShort.reads))")
        r.expect(recoveredReport.sessions.count == 1 && recoveredReport.activeAssertions.count == 2, "Recovered report returns fresh sessions and assertions")

        // Concurrent cold calls must coalesce via single-flight refreshLock instead of spawning duplicate pmset runs.
        let pConcurrent = RobustSleepProbe()
        pConcurrent.setDelayLogMs(40)
        let concurrentReader = SleepForensicsReader(
            cacheTTL: 300.0,
            maxLogAge: 3600.0,
            readSleepLog: { pConcurrent.readLog(returning: recentLog) },
            readAssertions: { syntheticAssertions },
            readPowerCycleStamp: { pConcurrent.currentStamp() }
        )
        DispatchQueue.concurrentPerform(iterations: 4) { _ in
            _ = concurrentReader.readSleepForensics()
        }
        r.expect(pConcurrent.reads == 1, "4 concurrent cold calls must coalesce to 1 sleep log read, got \(pConcurrent.reads)")
    }

    // 2d. SMCFanController safety clamping & float32 encoding (100% read-only)
    r.expect(SMCFanController.clampTargetRPM(500, minRPM: 2317, maxRPM: 6550) == 2317, "Fan clamp must enforce minRPM floor")
    r.expect(SMCFanController.clampTargetRPM(9999, minRPM: 2317, maxRPM: 6550) == 6550, "Fan clamp must enforce maxRPM ceiling")
    r.expect(SMCFanController.clampTargetRPM(4000, minRPM: 2317, maxRPM: 6550) == 4000, "In-range RPM should stay unchanged")
    let fBytes = SMCFanController.encodeFloat32LE(3800.0)
    r.expect(fBytes.count == 4 && SMCKeyReading(key: "F0Tg", dataType: "flt ", dataSize: 4, dataAttributes: 0, bytes: fBytes).floatValue == 3800.0, "F0Tg float32 LE round-trip expected 3800.0")

    // 2e. ChargerFingerprintStore deterministic signature, cable throttle warning & temp-file persistence
    let goodAdapter = AdapterPDMetrics(
        isConnected: true, description: "pd charger", ratedWatts: 100,
        negotiatedVoltageVolts: 20.0, negotiatedCurrentAmps: 5.0, activePDOIndex: 1,
        pdoProfiles: [
            USBPDProfile(index: 0, maxVoltageVolts: 5.0, maxCurrentAmps: 3.0, isActive: false),
            USBPDProfile(index: 1, maxVoltageVolts: 20.0, maxCurrentAmps: 5.0, isActive: true)
        ], adapterID: 0, isWireless: false
    )
    let sig1 = ChargerFingerprintStore.computeSignature(adapter: goodAdapter)
    let sig2 = ChargerFingerprintStore.computeSignature(adapter: goodAdapter)
    r.expect(sig1 == sig2 && sig1.hasPrefix("pd-100w-"), "Charger signature must be deterministic: \(sig1)")
    r.expect(!ChargerFingerprintStore.evaluateCableThrottle(adapter: goodAdapter).isThrottled, "Healthy 100W @ 20V/5A must not flag throttled")

    let badCableAdapter = AdapterPDMetrics(
        isConnected: true, description: "pd charger", ratedWatts: 100,
        negotiatedVoltageVolts: 9.0, negotiatedCurrentAmps: 3.0, activePDOIndex: 0,
        pdoProfiles: [USBPDProfile(index: 0, maxVoltageVolts: 9.0, maxCurrentAmps: 3.0, isActive: true)],
        adapterID: 0, isWireless: false
    )
    let throttleCheck = ChargerFingerprintStore.evaluateCableThrottle(adapter: badCableAdapter)
    r.expect(throttleCheck.isThrottled && throttleCheck.reason != nil, "100W charger negotiating 9V/27W must trigger cable throttle warning")

    let tmpChargerFile = FileManager.default.temporaryDirectory.appendingPathComponent("bb-test-chargers-\(UUID().uuidString).json")
    defer { try? FileManager.default.removeItem(at: tmpChargerFile) }
    let tmpStore = ChargerFingerprintStore(storageURL: tmpChargerFile)
    let testSnap = BatteryTelemetrySnapshot(
        isExternalConnected: true,
        powerFlow: PowerFlowMetrics(wallInputWatts: 20.0, systemLoadWatts: 20.0, batteryPowerWatts: 0, adapterEfficiencyLossWatts: 1.0),
        adapter: goodAdapter
    )
    if let observed = tmpStore.observe(snapshot: testSnap) {
        r.expect(observed.signature == sig1 && observed.ratedWatts == 100, "Observed charger fingerprint mismatch")
        let renamed = tmpStore.rename(signature: sig1, name: "Studio 100W GaN")
        let profID = UUID()
        let bound = tmpStore.bindProfile(signature: sig1, profileID: profID)
        r.expect(renamed?.customName == "Studio 100W GaN" && bound?.boundProfileID == profID, "Rename/bind should persist in memory")
        // Verify reload from disk
        let reloadedStore = ChargerFingerprintStore(storageURL: tmpChargerFile)
        let reloaded = reloadedStore.allChargers().first
        r.expect(reloaded?.customName == "Studio 100W GaN" && reloaded?.boundProfileID == profID, "Charger rename/bind must reload from JSON")
    } else {
        r.expect(false, "ChargerFingerprintStore.observe should return fingerprint when connected")
    }

    // =========================================================================
    // 3. Live Hardware Read-Only Verification (Apple Silicon / macOS host)
    //    NOTE: Strictly READ-ONLY on AppleSMC — never mutates charging/fan state!
    // =========================================================================

    let provider = HardwareTelemetryProvider()
    let controller = SMCHardwareController()
    let fanController = SMCFanController()

    let snapshot = provider.readSnapshot()
    let caps = provider.detectCapabilities()

    // State of Charge & Capacity
    r.expect((1...100).contains(snapshot.stateOfCharge), "Live SOC expected 1...100, got \(snapshot.stateOfCharge)")
    r.expect(snapshot.exactStateOfCharge > 0.0 && snapshot.exactStateOfCharge <= 100.0, "Live exactSOC expected (0,100], got \(snapshot.exactStateOfCharge)")
    r.expect(snapshot.capacity.designCapacityMah > 1000, "DesignCapacity expected >1000 mAh, got \(snapshot.capacity.designCapacityMah)")
    r.expect(snapshot.capacity.fullChargeCapacityMah > 1000, "FullChargeCapacity expected >1000 mAh, got \(snapshot.capacity.fullChargeCapacityMah)")
    r.expect(snapshot.capacity.currentCapacityMah > 0, "CurrentCapacity expected >0 mAh, got \(snapshot.capacity.currentCapacityMah)")
    r.expect(snapshot.capacity.designCycleCount >= 500, "DesignCycleCount expected >=500, got \(snapshot.capacity.designCycleCount)")
    r.expect(!snapshot.capacity.serialNumber.isEmpty, "Battery serial number should be non-empty")
    r.expect(!snapshot.capacity.deviceName.isEmpty, "Battery device name should be non-empty")

    // Individual Cell Voltages (AppleSMC BC1V/BC2V/BC3V)
    r.expect(snapshot.cells.cellMillivolts.count >= 3, "Expected >=3 cell voltages from SMC, got \(snapshot.cells.cellMillivolts)")
    for (idx, mv) in snapshot.cells.cellMillivolts.enumerated() {
        r.expect((3000...4500).contains(mv), "Cell \(idx + 1) voltage expected 3000...4500 mV, got \(mv) mV")
    }
    r.expect(snapshot.cells.packVoltageMillivolts > 9000, "Pack voltage expected >9000 mV, got \(snapshot.cells.packVoltageMillivolts)")
    r.expect(snapshot.cells.imbalanceMillivolts >= 0 && snapshot.cells.imbalanceMillivolts < 500, "Cell imbalance expected 0...499 mV, got \(snapshot.cells.imbalanceMillivolts)")

    // Battery Thermals (TB0T/TB1T/TB2T/B0AT)
    r.expect((15.0...55.0).contains(snapshot.thermals.batteryTempC), "Battery temp expected 15...55°C, got \(snapshot.thermals.batteryTempC)°C")
    r.expect(!snapshot.thermals.sensorTempsC.isEmpty, "Expected individual thermal sensors from SMC, got empty")

    // Power Flow Metrics
    r.expect(snapshot.powerFlow.systemLoadWatts > 0.0 && snapshot.powerFlow.systemLoadWatts < 300.0, "System load expected (0,300)W, got \(snapshot.powerFlow.systemLoadWatts)W")
    r.expect(snapshot.powerFlow.batteryVoltageVolts > 9.0 && snapshot.powerFlow.batteryVoltageVolts < 20.0, "Battery voltage expected 9...20V, got \(snapshot.powerFlow.batteryVoltageVolts)V")
    if snapshot.isExternalConnected {
        r.expect(snapshot.adapter.isConnected, "Adapter should be marked connected when ExternalConnected=true")
        r.expect(snapshot.adapter.ratedWatts > 0, "Connected adapter ratedWatts expected >0, got \(snapshot.adapter.ratedWatts)")
        r.expect(!snapshot.adapter.pdoProfiles.isEmpty, "USB-PD UsbHvcMenu profiles should be parsed when on PD adapter")
        for p in snapshot.adapter.pdoProfiles {
            r.expect(p.maxVoltageVolts >= 5.0 && p.maxCurrentAmps > 0.0, "Invalid USB-PD profile: \(p)")
        }
        if snapshot.adapter.activePDOIndex >= 0 {
            r.expect(snapshot.adapter.pdoProfiles.contains { $0.isActive }, "Active USB-PD profile index \(snapshot.adapter.activePDOIndex) should match a profile")
        }
    }

    // Charger Status & Read-Only SMC Control Keys
    if snapshot.charger.notChargingReasonRaw != 0 {
        r.expect(!snapshot.charger.notChargingReasons.isEmpty, "Non-zero NotChargingReason must decode to >=1 reason")
    }
    r.expect(controller.readAdapterDisabled() != nil, "CHIE/CH0I adapter disabled state should be readable")
    r.expect(controller.readChargingInhibited() != nil, "Charging inhibited state should be readable (via backend or CHNC)")
    if let hwLimit = controller.readHardwareChargeLimit() {
        r.expect((1...100).contains(hwLimit), "CHLT hardware charge limit expected 1...100%, got \(hwLimit)%")
    }

    // SMC Capabilities Probe
    r.expect(!caps.chipModel.isEmpty, "Chip model should be detected")
    r.expect(!caps.macOSVersion.isEmpty, "macOS version should be detected")
    r.expect(caps.supportsCellVoltages, "Host should report supportsCellVoltages=true")
    r.expect(caps.supportsMagSafeLED, "Host should report supportsMagSafeLED=true (ACLC)")
    r.expect(caps.chargeInhibitBackend != .unavailable, "Charge inhibit backend should be detected, got \(caps.chargeInhibitBackend)")
    r.expect(caps.dischargeBackend != .unavailable, "Discharge backend should be detected, got \(caps.dischargeBackend)")
    r.expect(caps.detectedSMCKeys.count >= 8, "Expected >=8 detected SMC keys, got \(caps.detectedSMCKeys.count)")
    r.expect(caps == controller.capabilities(), "Provider and controller capabilities should match")

    // Live Per-App Energy Hog Sampling
    let remainingWh = (Double(snapshot.capacity.currentCapacityMah) / 1000.0) * max(11.0, snapshot.powerFlow.batteryVoltageVolts)
    let hogs = provider.sampleTopEnergyApps(
        limit: 8,
        totalSystemWatts: max(10.0, snapshot.powerFlow.systemLoadWatts),
        batteryRemainingWh: remainingWh
    )
    r.expect(!hogs.isEmpty, "EnergyMonitor should return live top energy apps")
    r.expect(hogs.count <= 8, "EnergyMonitor should respect limit=8, got \(hogs.count)")
    for hog in hogs {
        r.expect(hog.pid > 0 && !hog.name.isEmpty, "Invalid app entry: \(hog)")
        r.expect(hog.cpuPercent >= 0 && hog.cpuPercent.isFinite, "Invalid cpuPercent")
        r.expect(hog.estimatedWatts >= 0 && hog.estimatedWatts.isFinite, "Invalid estimatedWatts")
        r.expect(hog.memoryMB >= 0 && hog.memoryMB.isFinite, "Invalid memoryMB")
        r.expect(hog.estimatedMinutesSavedIfQuit >= 0, "estimatedMinutesSavedIfQuit must be >=0")
    }

    // Live v2.0 Power Rail Breakdown (IOReport + SMC) + zero-blocking warm poll verification
    let rails = provider.readPowerRails()
    r.expect(rails.source != "Unavailable", "PowerRailBreakdown should succeed via IOReport or SMC, got \(rails.source)")
    r.expect(rails.totalWatts > 0.0 && rails.totalWatts < 350.0, "PowerRailBreakdown totalWatts expected (0,350)W, got \(rails.totalWatts)W")
    r.expect(rails.cpuWatts >= 0 && rails.gpuWatts >= 0 && rails.aneWatts >= 0 && rails.dramWatts >= 0 && rails.otherWatts >= 0, "All rail watts must be non-negative")

    let warmStart = ProcessInfo.processInfo.systemUptime
    let warmRails = provider.readPowerRails()
    let warmElapsedMs = (ProcessInfo.processInfo.systemUptime - warmStart) * 1000.0
    r.expect(warmRails.totalWatts > 0.0 && warmElapsedMs < 50.0, "Warm readPowerRails() must be non-blocking (<50ms), took \(String(format: "%.1f", warmElapsedMs))ms")

    // Verify SMC KeyInfo cache populated (eliminates redundant kSMCGetKeyInfo kernel traps)
    r.expect(SMCConnection.shared.cachedKeyInfoCount >= 10, "SMC KeyInfo cache should hold >=10 keys after telemetry read, got \(SMCConnection.shared.cachedKeyInfoCount)")

    // Live v2.0 SMC Fan Controller Read-Only Probe
    let fanState = fanController.readFanState()
    r.expect(fanState.fanCount >= 1, "Expected >=1 fan on MacBook Pro host, got \(fanState.fanCount)")
    r.expect(fanState.rpmMax > fanState.rpmMin && fanState.rpmMin >= 1000, "Expected valid F0Mn/F0Mx RPM bounds, got \(fanState.rpmMin)...\(fanState.rpmMax)")
    r.expect(fanState.supportsManualControl, "Expected F0md/F0Tg manual fan keys present on host")

    // Live v2.0 Connected Devices Reader (non-blocking zero-fork fast path)
    let devStart = ProcessInfo.processInfo.systemUptime
    let connectedDevices = provider.readConnectedDevices()
    let devElapsedMs = (ProcessInfo.processInfo.systemUptime - devStart) * 1000.0
    r.expect(devElapsedMs < 250.0, "ConnectedDevicesReader fast path should not block on system_profiler (<250ms), took \(String(format: "%.1f", devElapsedMs))ms")
    for dev in connectedDevices {
        r.expect((0...100).contains(dev.percent) && !dev.name.isEmpty, "Invalid connected device: \(dev)")
    }

    // Live v2.0 Sleep Forensics Reader (streaming bounded-memory parser + 180s cache)
    let sleepReport = provider.readSleepForensics()
    let sleepCacheStart = ProcessInfo.processInfo.systemUptime
    let cachedSleepReport = provider.readSleepForensics()
    let sleepCacheMs = (ProcessInfo.processInfo.systemUptime - sleepCacheStart) * 1000.0
    r.expect(sleepCacheMs < 10.0 && cachedSleepReport.generatedAt == sleepReport.generatedAt, "SleepForensicsReader cached read should be <10ms, took \(String(format: "%.2f", sleepCacheMs))ms")
    r.expect(sleepReport.totalDarkWakes24h >= 0 && sleepReport.totalPercentLostAsleep24h >= 0, "Sleep forensics counters must be non-negative")
    for a in sleepReport.activeAssertions {
        r.expect(!a.assertionName.contains("/Users/") && !a.processName.contains("/Users/"), "Active assertions must strip /Users/ paths")
    }

    // Live v2.0 Charger Fingerprint (read without mutating user saved file when on AC -> verify observe & allSavedChargers)
    if snapshot.isExternalConnected {
        let fp = provider.currentChargerFingerprint(snapshot: snapshot)
        r.expect(fp != nil, "Expected ChargerFingerprint when AC connected")
        if let fp {
            r.expect(!fp.signature.isEmpty && fp.ratedWatts == snapshot.adapter.ratedWatts, "Charger fingerprint signature/ratedWatts mismatch")
        }
    }

    // Live Conflict Detection
    let conflicts = provider.detectConflicts()
    for c in conflicts {
        r.expect(!c.id.isEmpty && !c.name.isEmpty && !c.remediation.isEmpty, "Invalid conflict entry")
    }

    // Privacy-safe live telemetry summary
    let cellsStr = snapshot.cells.cellMillivolts.map { "\($0)mV" }.joined(separator: ", ")
    print("""
    --- Live Hardware Telemetry Summary (\(caps.chipModel) / macOS \(caps.macOSVersion)) ---
      SOC: \(snapshot.stateOfCharge)% (exact \(String(format: "%.2f", snapshot.exactStateOfCharge))%) | External=\(snapshot.isExternalConnected) Flow=\(snapshot.powerFlow.flowMode.displayLabel)
      Capacity: \(snapshot.capacity.currentCapacityMah)/\(snapshot.capacity.fullChargeCapacityMah) mAh (Design \(snapshot.capacity.designCapacityMah), Cycles \(snapshot.capacity.cycleCount)/\(snapshot.capacity.designCycleCount))
      PowerFlow: Wall=\(snapshot.powerFlow.wallInputWatts)W Load=\(snapshot.powerFlow.systemLoadWatts)W Batt=\(snapshot.powerFlow.batteryPowerWatts)W
      PowerRails [\(rails.source)]: CPU=\(rails.cpuWatts)W GPU=\(rails.gpuWatts)W ANE=\(rails.aneWatts)W DRAM=\(rails.dramWatts)W Other=\(rails.otherWatts)W Total=\(rails.totalWatts)W
      Cells: [\(cellsStr)] Pack=\(snapshot.cells.packVoltageMillivolts)mV Imbalance=\(snapshot.cells.imbalanceMillivolts)mV | Temp=\(snapshot.thermals.batteryTempC)°C
      Fan: count=\(fanState.fanCount) actual=\(Int(fanState.rpmActual))rpm range=\(Int(fanState.rpmMin))..\(Int(fanState.rpmMax)) manual=\(fanState.isManualMode) controllable=\(fanState.supportsManualControl)
      Connected Devices: \(connectedDevices.count) | Sleep Forensics (48h sessions=\(sleepReport.sessions.count), 24h darkWakes=\(sleepReport.totalDarkWakes24h), 24h lost=\(sleepReport.totalPercentLostAsleep24h)%, assertions=\(sleepReport.activeAssertions.count))
    """)

    return r
}
