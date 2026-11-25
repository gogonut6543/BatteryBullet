import Foundation
import BatteryBulletCore
import BatteryBulletHardware

func runHardwareTests() -> BBTestSuiteResult {
    var r = BBTestSuiteResult()

    // =========================================================================
    // 1. Pure Unit Tests (Decoding, Math, Error Handling — zero hardware I/O)
    // =========================================================================

    // Little-endian Apple Silicon SMC decoding verified against M5 live samples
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

    // IEEE-754 little-endian flt decode (TB0T [c8 cc d8 41] = 27.10°C)
    let tb0t = SMCKeyReading(key: "TB0T", dataType: "flt ", dataSize: 4, dataAttributes: 0x80, bytes: [0xc8, 0xcc, 0xd8, 0x41])
    r.expect(tb0t.floatValue != nil && abs((tb0t.floatValue ?? 0) - 27.10) < 0.01, "TB0T flt decode expected ~27.10°C, got \(String(describing: tb0t.floatValue))")

    // Classic sp78 / fpe2 decoding
    let sp78 = SMCKeyReading(key: "TB0T", dataType: "sp78", dataSize: 2, dataAttributes: 0x80, bytes: [0x1c, 0x80]) // 28.5°C
    r.expect(sp78.numericValue != nil && abs((sp78.numericValue ?? 0) - 28.5) < 0.01, "sp78 decode expected 28.5, got \(String(describing: sp78.numericValue))")

    let fpe2 = SMCKeyReading(key: "F0Ac", dataType: "fpe2", dataSize: 2, dataAttributes: 0x80, bytes: [0x1f, 0x40]) // 8000 / 4 = 2000 RPM
    r.expect(fpe2.numericValue != nil && abs((fpe2.numericValue ?? 0) - 2000.0) < 0.01, "fpe2 decode expected 2000.0, got \(String(describing: fpe2.numericValue))")

    // NotChargingReason bitmask decoding
    r.expect(IOKitBatteryReader.decodeNotChargingReasons(0).isEmpty, "NotChargingReason 0 should decode empty")
    let ncrSoft = IOKitBatteryReader.decodeNotChargingReasons(0x0100_0000)
    r.expect(ncrSoft == ["Software Charge Limit"], "0x01000000 should decode to Software Charge Limit, got \(ncrSoft)")
    let ncrCombo = IOKitBatteryReader.decodeNotChargingReasons(0x0100_000a)
    r.expect(ncrCombo.contains("Thermal Protection"), "0x0100000a should contain Thermal Protection")
    r.expect(ncrCombo.contains("Adapter Insufficient"), "0x0100000a should contain Adapter Insufficient")
    r.expect(ncrCombo.contains("Software Charge Limit"), "0x0100000a should contain Software Charge Limit")

    // ACLC MagSafe LED byte mapping
    r.expect(SMCSensorReader.decodeACLCByte(0x00) == .auto, "ACLC 0x00 -> .auto")
    r.expect(SMCSensorReader.decodeACLCByte(0x01) == .off, "ACLC 0x01 -> .off")
    r.expect(SMCSensorReader.decodeACLCByte(0x03) == .green, "ACLC 0x03 -> .green")
    r.expect(SMCSensorReader.decodeACLCByte(0x04) == .amber, "ACLC 0x04 -> .amber")

    // Minutes-saved energy estimation math
    let savedMin = EnergyMonitor.estimateMinutesSaved(appWatts: 5.0, totalSystemWatts: 25.0, batteryRemainingWh: 65.0)
    r.expect(savedMin == 39, "Minutes saved for 5W out of 25W on 65Wh expected 39m, got \(savedMin)m")
    r.expect(EnergyMonitor.estimateMinutesSaved(appWatts: 0.0, totalSystemWatts: 25.0, batteryRemainingWh: 65.0) == 0, "0W app should save 0 min")

    // Power flow fusion: guard against stale negative telemetry BatteryPower during charge ramp-up
    let transitionReading = IOKitBatteryReading(
        stateOfCharge: 79,
        exactStateOfCharge: 79.0,
        isExternalConnected: true,
        isCharging: true,
        isFullyCharged: false,
        timeRemainingMinutes: nil,
        timeToFullMinutes: 25,
        capacity: CapacityMetrics(),
        adapter: AdapterPDMetrics(isConnected: true, ratedWatts: 100),
        telemetrySystemPowerInWatts: 73.0,
        telemetrySystemLoadWatts: 11.0,
        telemetryBatteryPowerWatts: -11.0,
        telemetryAdapterLossWatts: 1.5,
        telemetryVoltageInVolts: 20.0,
        telemetryCurrentInAmps: 3.65,
        batteryVoltageVolts: 12.25,
        batteryCurrentAmps: 4.9,
        packVoltageMillivolts: 12250,
        iokitTemperatureC: 26.3,
        notChargingReasonRaw: 0,
        slowChargingReasonRaw: 0,
        iokitCellMillivolts: []
    )
    let fusedTransition = IOKitBatteryReader.fusePowerFlow(iokit: transitionReading, smc: SMCSensorSnapshot())
    r.expect(fusedTransition.batteryPowerWatts > 50.0, "Stale negative BatteryPower while charging should defer to real-time V*I, got \(fusedTransition.batteryPowerWatts)")
    r.expect(fusedTransition.flowMode == .charging, "Transitioning charge flow should report .charging, got \(fusedTransition.flowMode)")

    // HardwareError privilege formatting
    r.expect(
        HardwareError.formatIOReturn(HardwareError.kIOReturnNotPrivilegedCode) == "0xe00002c1",
        "kIOReturnNotPrivileged should format as 0xe00002c1"
    )

    // =========================================================================
    // 2. Live Hardware Read-Only Verification (Apple M5 / macOS host)
    //    NOTE: Strictly READ-ONLY on AppleSMC — never mutates charging state!
    // =========================================================================

    let provider = HardwareTelemetryProvider()
    let controller = SMCHardwareController()

    let snapshot = provider.readSnapshot()
    let smcSensors = provider.readSMCSensors()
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
    r.expect(caps.supportsCellVoltages, "M5 host should report supportsCellVoltages=true")
    r.expect(caps.supportsMagSafeLED, "M5 host should report supportsMagSafeLED=true (ACLC)")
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
        r.expect(hog.cpuPercent >= 0 && hog.cpuPercent.isFinite, "Invalid cpuPercent for \(hog.name): \(hog.cpuPercent)")
        r.expect(hog.estimatedWatts >= 0 && hog.estimatedWatts.isFinite, "Invalid estimatedWatts for \(hog.name): \(hog.estimatedWatts)")
        r.expect(hog.memoryMB >= 0 && hog.memoryMB.isFinite, "Invalid memoryMB for \(hog.name): \(hog.memoryMB)")
        r.expect(hog.estimatedMinutesSavedIfQuit >= 0, "estimatedMinutesSavedIfQuit must be >=0")
    }

    // Live Conflict Detection (adapts cleanly whether AlDente is installed or uninstalled)
    let conflicts = provider.detectConflicts()
    let fm = FileManager.default
    let aldentePresentOnDisk = [
        "/Library/LaunchDaemons/com.apphousekitchen.aldente-pro.helper.plist",
        "/Library/LaunchDaemons/com.davidwernhart.Helper.plist",
        "/Library/PrivilegedHelperTools/com.apphousekitchen.aldente-pro.helper",
        "/Library/PrivilegedHelperTools/com.davidwernhart.Helper",
        "/Applications/AlDente.app",
        "\(NSHomeDirectory())/Applications/AlDente.app"
    ].contains { fm.fileExists(atPath: $0) }
    let aldenteConflict = conflicts.first { $0.id == "conflict.aldente" }
    if aldentePresentOnDisk {
        r.expect(aldenteConflict != nil, "ConflictDetector should detect installed AlDente conflict on this host")
        if let ac = aldenteConflict {
            r.expect(!ac.detail.isEmpty && ac.remediation.contains("launchctl"), "AlDente conflict should include actionable remediation")
        }
    } else {
        r.expect(aldenteConflict == nil, "ConflictDetector should not report AlDente when not installed")
    }
    if caps.chargeInhibitBackend == .nativeLimit {
        r.expect(!conflicts.contains { $0.id == "conflict.smc_chlt_limit" }, "Own macOS charge limit should not be flagged as a CHLT conflict")
    }

    // Print live M5 telemetry sample summary for diagnostics
    let cellsStr = snapshot.cells.cellMillivolts.map { "\($0)mV" }.joined(separator: ", ")
    let tempsStr = snapshot.thermals.sensorTempsC.sorted { $0.key < $1.key }.map { "\($0.key)=\(String(format: "%.2f", $0.value))°C" }.joined(separator: ", ")
    let pdStr = snapshot.adapter.pdoProfiles.map {
        "\(Int($0.maxVoltageVolts))V/\(String(format: "%.2f", $0.maxCurrentAmps))A(\(Int($0.maxWatts.rounded()))W)\($0.isActive ? "*" : "")"
    }.joined(separator: ", ")
    let smcRails = "PDTR=\(smcSensors.dcInWatts.map { String(format: "%.2fW", $0) } ?? "n/a") PSTR=\(smcSensors.systemTotalWatts.map { String(format: "%.2fW", $0) } ?? "n/a") PBAT=\(smcSensors.batteryRailWatts.map { String(format: "%.2fW", $0) } ?? "n/a")"
    let topHogStr = hogs.prefix(3).map { "\($0.name)(\(String(format: "%.1f", $0.cpuPercent))%/\(String(format: "%.2f", $0.estimatedWatts))W/+\($0.estimatedMinutesSavedIfQuit)m)" }.joined(separator: ", ")

    print("""
    --- Live Hardware Telemetry Sample (\(caps.chipModel) / macOS \(caps.macOSVersion)) ---
      SOC: \(snapshot.stateOfCharge)% (exact \(String(format: "%.2f", snapshot.exactStateOfCharge))%) | External=\(snapshot.isExternalConnected) Charging=\(snapshot.isCharging) Flow=\(snapshot.powerFlow.flowMode.displayLabel)
      Capacity: \(snapshot.capacity.currentCapacityMah)/\(snapshot.capacity.fullChargeCapacityMah) mAh (Design \(snapshot.capacity.designCapacityMah), Nominal \(snapshot.capacity.nominalCapacityMah), Health \(String(format: "%.1f", snapshot.capacity.healthPercentDesign))%, Cycles \(snapshot.capacity.cycleCount)/\(snapshot.capacity.designCycleCount))
      PowerFlow: Wall=\(snapshot.powerFlow.wallInputWatts)W Load=\(snapshot.powerFlow.systemLoadWatts)W Batt=\(snapshot.powerFlow.batteryPowerWatts)W Loss=\(snapshot.powerFlow.adapterEfficiencyLossWatts)W | Vin=\(snapshot.powerFlow.inputVoltageVolts)V Iin=\(snapshot.powerFlow.inputCurrentAmps)A | Vbat=\(snapshot.powerFlow.batteryVoltageVolts)V Ibat=\(snapshot.powerFlow.batteryCurrentAmps)A
      SMC Rails: \(smcRails)
      Cells: [\(cellsStr)] Pack=\(snapshot.cells.packVoltageMillivolts)mV Imbalance=\(snapshot.cells.imbalanceMillivolts)mV
      Thermals: avg=\(snapshot.thermals.batteryTempC)°C (\(snapshot.thermals.thermalState.rawValue)) [\(tempsStr)]
      Fan: count=\(snapshot.fan.fanCount) actual=\(Int(snapshot.fan.rpmActual))rpm min=\(Int(snapshot.fan.rpmMin)) max=\(Int(snapshot.fan.rpmMax))
      Adapter: \(snapshot.adapter.description) \(snapshot.adapter.ratedWatts)W (\(snapshot.adapter.negotiatedVoltageVolts)V/\(snapshot.adapter.negotiatedCurrentAmps)A) PDOs=[\(pdStr)]
      Charger: NCR=0x\(String(format: "%llx", snapshot.charger.notChargingReasonRaw)) \(snapshot.charger.notChargingReasons) Inhibited=\(snapshot.charger.isChargingInhibited) AdapterDisabled=\(snapshot.charger.isAdapterDisabled) CHLT=\(snapshot.charger.hardwareChargeLimitPercent.map { "\($0)%" } ?? "nil") LED=\(snapshot.charger.magSafeLEDState.rawValue)
      SMC Caps: inhibit=\(caps.chargeInhibitBackend.rawValue) discharge=\(caps.dischargeBackend.rawValue) led=\(caps.supportsMagSafeLED) cells=\(caps.supportsCellVoltages) keys=\(caps.detectedSMCKeys.joined(separator: ","))
      Notes: \(caps.notes)
      Top Energy Hogs: \(topHogStr)
      Conflicts (\(conflicts.count)): \(conflicts.map { "\($0.name) [\($0.severity.rawValue)]" }.joined(separator: "; "))
    """)

    return r
}
