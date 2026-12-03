import Foundation
import IOKit
import IOKit.ps
import BatteryBulletCore

/// Raw IOKit battery payload parsed from `AppleSmartBattery` + `IOPSCopyPowerSourcesInfo`.
public struct IOKitBatteryReading: Sendable {
    public var stateOfCharge: Int
    public var exactStateOfCharge: Double
    public var isExternalConnected: Bool
    public var isCharging: Bool
    public var isFullyCharged: Bool
    public var timeRemainingMinutes: Int?
    public var timeToFullMinutes: Int?

    public var capacity: CapacityMetrics
    public var adapter: AdapterPDMetrics

    // Raw power telemetry fields (for fusion with SMC rails)
    public var telemetrySystemPowerInWatts: Double?
    public var telemetrySystemLoadWatts: Double?
    public var telemetryBatteryPowerWatts: Double?
    public var telemetryAdapterLossWatts: Double
    public var telemetryVoltageInVolts: Double
    public var telemetryCurrentInAmps: Double

    public var batteryVoltageVolts: Double
    public var batteryCurrentAmps: Double
    public var packVoltageMillivolts: Int
    public var iokitTemperatureC: Double?

    public var notChargingReasonRaw: UInt64
    public var slowChargingReasonRaw: UInt64
    public var iokitCellMillivolts: [Int]

    public init(
        stateOfCharge: Int,
        exactStateOfCharge: Double,
        isExternalConnected: Bool,
        isCharging: Bool,
        isFullyCharged: Bool,
        timeRemainingMinutes: Int?,
        timeToFullMinutes: Int?,
        capacity: CapacityMetrics,
        adapter: AdapterPDMetrics,
        telemetrySystemPowerInWatts: Double?,
        telemetrySystemLoadWatts: Double?,
        telemetryBatteryPowerWatts: Double?,
        telemetryAdapterLossWatts: Double,
        telemetryVoltageInVolts: Double,
        telemetryCurrentInAmps: Double,
        batteryVoltageVolts: Double,
        batteryCurrentAmps: Double,
        packVoltageMillivolts: Int,
        iokitTemperatureC: Double?,
        notChargingReasonRaw: UInt64,
        slowChargingReasonRaw: UInt64,
        iokitCellMillivolts: [Int]
    ) {
        self.stateOfCharge = stateOfCharge
        self.exactStateOfCharge = exactStateOfCharge
        self.isExternalConnected = isExternalConnected
        self.isCharging = isCharging
        self.isFullyCharged = isFullyCharged
        self.timeRemainingMinutes = timeRemainingMinutes
        self.timeToFullMinutes = timeToFullMinutes
        self.capacity = capacity
        self.adapter = adapter
        self.telemetrySystemPowerInWatts = telemetrySystemPowerInWatts
        self.telemetrySystemLoadWatts = telemetrySystemLoadWatts
        self.telemetryBatteryPowerWatts = telemetryBatteryPowerWatts
        self.telemetryAdapterLossWatts = telemetryAdapterLossWatts
        self.telemetryVoltageInVolts = telemetryVoltageInVolts
        self.telemetryCurrentInAmps = telemetryCurrentInAmps
        self.batteryVoltageVolts = batteryVoltageVolts
        self.batteryCurrentAmps = batteryCurrentAmps
        self.packVoltageMillivolts = packVoltageMillivolts
        self.iokitTemperatureC = iokitTemperatureC
        self.notChargingReasonRaw = notChargingReasonRaw
        self.slowChargingReasonRaw = slowChargingReasonRaw
        self.iokitCellMillivolts = iokitCellMillivolts
    }
}

/// Complete `AppleSmartBattery` + `IOPSCopyPowerSourcesInfo` telemetry reader.
public final class IOKitBatteryReader: @unchecked Sendable {
    public init() {}

    public func readBattery() -> IOKitBatteryReading? {
        autoreleasepool {
            readBatteryUncached()
        }
    }

    private func readBatteryUncached() -> IOKitBatteryReading? {
        let iops = readIOPSPowerSource()
        guard let props = readAppleSmartBatteryProperties() else {
            return iops.map { fallbackReading(from: $0) }
        }

        let batteryData = props["BatteryData"] as? [String: Any] ?? [:]
        let telemetry = props["PowerTelemetryData"] as? [String: Any] ?? [:]
        let adapterDict = (props["AdapterDetails"] as? [String: Any])
            ?? ((props["AppleRawAdapterDetails"] as? [[String: Any]])?.first)
            ?? [:]
        let chargerData = props["ChargerData"] as? [String: Any] ?? [:]

        // 1. Capacity Metrics
        let designMah = readPositiveInt(batteryData, "DesignCapacity")
            ?? readPositiveInt(props, "DesignCapacity")
            ?? 0
        let nominalMah = readPositiveInt(batteryData, "NominalChargeCapacity")
            ?? readPositiveInt(props, "NominalChargeCapacity")
            ?? designMah
        let rawMaxMah = readPositiveInt(batteryData, "AppleRawMaxCapacity")
            ?? readPositiveInt(batteryData, "FullChargeCapacity")
            ?? readPositiveInt(props, "AppleRawMaxCapacity")
            ?? readPositiveInt(props, "FullChargeCapacity")
            ?? {
                let topMax = readPositiveInt(props, "MaxCapacity") ?? 0
                return topMax > 100 ? topMax : designMah
            }()
        let rawCurrentMah = readPositiveInt(batteryData, "AppleRawCurrentCapacity")
            ?? readPositiveInt(batteryData, "RemainingCapacity")
            ?? readPositiveInt(props, "AppleRawCurrentCapacity")
            ?? 0
        let cycleCount = readInt(props, "CycleCount") ?? readInt(batteryData, "CycleCount") ?? 0
        let designCycleCount = readPositiveInt(props, "DesignCycleCount9C") ?? 1000
        let serial = (props["Serial"] as? String) ?? ""
        let deviceName = (props["DeviceName"] as? String) ?? "AppleSmartBattery"

        let capacity = CapacityMetrics(
            designCapacityMah: designMah,
            nominalCapacityMah: nominalMah,
            fullChargeCapacityMah: rawMaxMah,
            currentCapacityMah: rawCurrentMah,
            cycleCount: cycleCount,
            designCycleCount: designCycleCount,
            serialNumber: serial,
            deviceName: deviceName
        )

        // 2. State of Charge & Charging Flags
        let osCapacity = readInt(props, "CurrentCapacity")
            ?? readInt(batteryData, "CurrentCapacity")
            ?? iops?.currentCapacity
            ?? 0
        let soc = min(100, max(0, osCapacity))
        let exactSOC: Double
        if rawMaxMah > 0 && rawCurrentMah >= 0 {
            let pct = (Double(rawCurrentMah) / Double(rawMaxMah)) * 100.0
            exactSOC = min(100.0, max(0.0, (pct * 100.0).rounded() / 100.0))
        } else {
            exactSOC = Double(soc)
        }

        let isExternalConnected = readBool(props, "ExternalConnected")
            ?? readBool(props, "AppleRawExternalConnected")
            ?? iops?.isOnAC
            ?? false
        let isCharging = readBool(props, "IsCharging")
            ?? (readInt(chargerData, "IsCharging").map { $0 != 0 })
            ?? iops?.isCharging
            ?? false
        let isFullyCharged = readBool(props, "FullyCharged")
            ?? (readInt(batteryData, "FullyCharged").map { $0 != 0 })
            ?? iops?.isCharged
            ?? false

        let rawTimeRemaining = readInt(props, "TimeRemaining")
            ?? readInt(props, "AvgTimeToEmpty")
            ?? readInt(batteryData, "AvgTimeToEmpty")
            ?? iops?.timeToEmpty
        let rawTimeToFull = readInt(props, "AvgTimeToFull")
            ?? iops?.timeToFull

        let timeRemainingMinutes: Int? = {
            guard !isCharging, let m = rawTimeRemaining, m > 0, m < 65535 else { return nil }
            return m
        }()
        let timeToFullMinutes: Int? = {
            guard isCharging, let m = rawTimeToFull, m > 0, m < 65535 else { return nil }
            return m
        }()

        // 3. Voltage, Current, and PowerTelemetryData (all mV / mA / mW in AppleSmartBattery)
        let packMv = readPositiveInt(props, "AppleRawBatteryVoltage")
            ?? readPositiveInt(props, "Voltage")
            ?? 0
        let batteryVoltageV = Double(packMv) / 1000.0

        let rawAmpsMa = readSignedInt64(props, "InstantAmperage")
            ?? readSignedInt64(props, "Amperage")
            ?? 0
        let batteryCurrentA = Double(rawAmpsMa) / 1000.0

        let sysPowerInW = readSignedInt64(telemetry, "SystemPowerIn").map { Double($0) / 1000.0 }
        let sysLoadW = readSignedInt64(telemetry, "SystemLoad").map { Double($0) / 1000.0 }
        let batPowerW = readSignedInt64(telemetry, "BatteryPower").map { Double($0) / 1000.0 }
            ?? readSignedInt64(batteryData, "BatteryPower").map { Double($0) / 1000.0 }
        let adapterLossW = readSignedInt64(telemetry, "AdapterEfficiencyLoss").map { max(0.0, Double($0) / 1000.0) } ?? 0.0
        let voltageInV = readSignedInt64(telemetry, "SystemVoltageIn").map { max(0.0, Double($0) / 1000.0) } ?? 0.0
        let currentInA = readSignedInt64(telemetry, "SystemCurrentIn").map { max(0.0, Double($0) / 1000.0) } ?? 0.0

        // Optional IOKit temperature fallback (centi-Kelvin or centi-Celsius depending on Mac)
        let iokitTempC: Double? = {
            guard let raw = readInt(props, "Temperature"), raw > 0 else { return nil }
            if raw > 20000 { // deci-Kelvin * 10 -> centi-Kelvin
                let c = Double(raw) / 100.0 - 273.15
                return (c > -20 && c < 110) ? c : nil
            } else if raw > 2000 && raw < 4000 { // 0.1K
                let c = Double(raw) / 10.0 - 273.15
                return (c > -20 && c < 110) ? c : nil
            } else { // 0.01°C
                let c = Double(raw) / 100.0
                return (c > -20 && c < 110) ? c : nil
            }
        }()

        // Optional IOKit CellVoltage array fallback if exposed
        let iokitCells: [Int] = {
            if let arr = batteryData["CellVoltage"] as? [NSNumber] {
                return arr.map { $0.intValue }.filter { (2000...5000).contains($0) }
            }
            return []
        }()

        // 4. Adapter & USB-C PD PDO Profiles (UsbHvcMenu)
        let adapter = parseAdapterDetails(adapterDict, isExternalConnected: isExternalConnected)

        // 5. Charger status reasons
        let notChargingRaw = readUInt64(chargerData, "NotChargingReason") ?? 0
        let slowChargingRaw = readUInt64(chargerData, "SlowChargingReason") ?? 0

        return IOKitBatteryReading(
            stateOfCharge: soc,
            exactStateOfCharge: exactSOC,
            isExternalConnected: isExternalConnected,
            isCharging: isCharging,
            isFullyCharged: isFullyCharged,
            timeRemainingMinutes: timeRemainingMinutes,
            timeToFullMinutes: timeToFullMinutes,
            capacity: capacity,
            adapter: adapter,
            telemetrySystemPowerInWatts: sysPowerInW,
            telemetrySystemLoadWatts: sysLoadW,
            telemetryBatteryPowerWatts: batPowerW,
            telemetryAdapterLossWatts: adapterLossW,
            telemetryVoltageInVolts: voltageInV,
            telemetryCurrentInAmps: currentInA,
            batteryVoltageVolts: batteryVoltageV,
            batteryCurrentAmps: batteryCurrentA,
            packVoltageMillivolts: packMv,
            iokitTemperatureC: iokitTempC,
            notChargingReasonRaw: notChargingRaw,
            slowChargingReasonRaw: slowChargingRaw,
            iokitCellMillivolts: iokitCells
        )
    }

    /// Fuses IOKit `PowerTelemetryData` + V*I + SMC `PDTR`/`PSTR`/`PBAT` into physically consistent `PowerFlowMetrics`.
    public static func fusePowerFlow(
        iokit: IOKitBatteryReading,
        smc: SMCSensorSnapshot
    ) -> PowerFlowMetrics {
        let batteryVoltageV = iokit.batteryVoltageVolts > 1.0
            ? iokit.batteryVoltageVolts
            : Double(smc.packVoltageMillivolts ?? 0) / 1000.0
        let batteryCurrentA: Double = {
            if abs(iokit.batteryCurrentAmps) > 0.001 {
                return iokit.batteryCurrentAmps
            }
            if let smcMa = smc.packCurrentMilliamps {
                return Double(smcMa) / 1000.0
            }
            return 0.0
        }()
        let viBatteryWatts = batteryVoltageV * batteryCurrentA

        let inputVoltageV: Double = {
            guard iokit.isExternalConnected else { return 0.0 }
            if iokit.telemetryVoltageInVolts > 0.1 {
                return iokit.telemetryVoltageInVolts
            }
            return iokit.adapter.negotiatedVoltageVolts
        }()
        let inputCurrentA = iokit.isExternalConnected ? iokit.telemetryCurrentInAmps : 0.0

        // Wall Input Watts: strictly 0 when unplugged (never surface stale PowerTelemetryData.SystemPowerIn);
        // otherwise prefer PowerTelemetryData.SystemPowerIn, fallback to SMC PDTR, then V_in * I_in.
        var wallWatts: Double = {
            guard iokit.isExternalConnected else { return 0.0 }
            if let pIn = iokit.telemetrySystemPowerInWatts, pIn > 0.05 {
                return pIn
            }
            if let pdtr = smc.dcInWatts, pdtr > 0.05 {
                return pdtr
            }
            if inputVoltageV > 0.1 && inputCurrentA > 0.01 {
                return inputVoltageV * inputCurrentA
            }
            return 0.0
        }()

        // System Load Watts: prefer PowerTelemetryData.SystemLoad, fallback to SMC PSTR, then V*I balance.
        let prelimSystemLoadW: Double? = {
            if let telLoad = iokit.telemetrySystemLoadWatts, telLoad > 0.1 {
                return telLoad
            }
            if let pstr = smc.systemTotalWatts, pstr > 0.1 {
                return pstr
            }
            return nil
        }()

        // Battery Power Watts (+ charging, - discharging):
        // PowerTelemetryData.BatteryPower can lag 15-30s behind InstantAmperage (V*I) during
        // transitions (charging ramp-up, charge stop/hold, or unplug). Cross-check sign and
        // magnitude against real-time V*I, IsCharging, and power conservation (Wall - SysLoad).
        var telBatOverriddenToZero = false
        let batteryWatts: Double = {
            let inferredChargeDelta = prelimSystemLoadW.map { wallWatts - $0 }
            if let telBat = iokit.telemetryBatteryPowerWatts {
                let signContradictsVI = abs(viBatteryWatts) > 0.25 && ((telBat < -0.1 && viBatteryWatts > 0.25) || (telBat > 0.1 && viBatteryWatts < -0.25))
                let staleNegativeWhileCharging = iokit.isExternalConnected && (iokit.isCharging || (inferredChargeDelta ?? 0) > 3.0) && telBat < -0.1
                let stalePositiveWhileNotCharging = !iokit.isCharging && abs(viBatteryWatts) <= 0.25 && telBat > 1.0
                if signContradictsVI {
                    return viBatteryWatts
                }
                if staleNegativeWhileCharging {
                    if viBatteryWatts > 0.25 { return viBatteryWatts }
                    if let delta = inferredChargeDelta, delta > 0.5 { return delta }
                }
                if stalePositiveWhileNotCharging {
                    telBatOverriddenToZero = true
                    return viBatteryWatts
                }
                if abs(telBat) > 0.05 {
                    return telBat
                }
                if abs(viBatteryWatts) > 0.25 {
                    return viBatteryWatts
                }
                return telBat
            }
            if abs(viBatteryWatts) > 0.05 {
                return viBatteryWatts
            }
            if let pbat = smc.batteryRailWatts {
                return pbat
            }
            return 0.0
        }()

        // System Load Watts: finalize with conservation fallback if neither telemetry nor PSTR was present.
        var systemLoadWatts: Double = prelimSystemLoadW ?? max(0.0, wallWatts - batteryWatts)

        // Energy conservation reconciliation on AC during PowerTelemetryData lag windows:
        // PowerTelemetryData updates every ~15-30s while InstantAmperage (V*I) and SMC PDTR/PSTR
        // are real-time. Leave steady-state readings (charging, holding, discharging, hybrid boost) untouched.
        if iokit.isExternalConnected {
            let pdtr = smc.dcInWatts.flatMap { $0 > 0.05 ? $0 : nil }
            let pstr = smc.systemTotalWatts.flatMap { $0 > 0.1 ? $0 : nil }

            // Charging ramp-up lag: live V*I jumped positive while PowerTelemetryData.SystemPowerIn lagged.
            if batteryWatts > 0.5 && wallWatts + 2.0 < systemLoadWatts + batteryWatts {
                if let pdtr {
                    let currentMatchesPdtr = pdtr >= systemLoadWatts + batteryWatts - 2.0
                    let pstrMatchesPdtr: Bool = {
                        guard let pstr else { return false }
                        let gap = pdtr - (pstr + batteryWatts)
                        return gap >= -2.0 && gap <= max(10.0, pdtr * 0.15)
                    }()

                    if let pstr, pstrMatchesPdtr,
                       (!currentMatchesPdtr || (pdtr >= pstr + batteryWatts && abs(pdtr - (pstr + batteryWatts)) < abs(pdtr - (systemLoadWatts + batteryWatts)))) {
                        systemLoadWatts = pstr
                        wallWatts = pdtr
                    } else if currentMatchesPdtr {
                        wallWatts = pdtr
                        if prelimSystemLoadW == nil {
                            systemLoadWatts = max(0.0, wallWatts - batteryWatts)
                        }
                    } else {
                        wallWatts = systemLoadWatts + batteryWatts
                    }
                } else {
                    wallWatts = systemLoadWatts + batteryWatts
                }
            }
            // Charge-stop / taper lag: battery settled near 0W while SystemPowerIn still reflects prior charging draw.
            else if batteryWatts >= -0.25 && batteryWatts <= 0.25 && wallWatts > systemLoadWatts + 5.0 {
                if let pdtr,
                   abs(pdtr - systemLoadWatts) + 2.0 < abs(wallWatts - systemLoadWatts) {
                    wallWatts = pdtr
                } else if telBatOverriddenToZero {
                    wallWatts = systemLoadWatts
                }
            }
        }

        return PowerFlowMetrics(
            wallInputWatts: round2(max(0.0, wallWatts)),
            systemLoadWatts: round2(max(0.0, systemLoadWatts)),
            batteryPowerWatts: round2(batteryWatts),
            adapterEfficiencyLossWatts: round2(max(0.0, iokit.telemetryAdapterLossWatts)),
            inputVoltageVolts: round2(inputVoltageV),
            inputCurrentAmps: round3(inputCurrentA),
            batteryVoltageVolts: round3(batteryVoltageV),
            batteryCurrentAmps: round3(batteryCurrentA)
        )
    }

    /// Decodes AppleSmartBattery `ChargerData.NotChargingReason` (or SMC `CHNC`) bitmask into human-readable tags.
    public static func decodeNotChargingReasons(_ mask: UInt64) -> [String] {
        guard mask != 0 else { return [] }

        let bitTable: [(UInt64, String)] = [
            (0x0000_0001, "Fully Charged"),
            (0x0000_0002, "Thermal Protection"),
            (0x0000_0004, "System Thermal Limit"),
            (0x0000_0008, "Adapter Insufficient"),
            (0x0000_0010, "Battery Too Cold"),
            (0x0000_0020, "Battery Too Hot"),
            (0x0000_0040, "Charge Timeout"),
            (0x0000_0080, "No External Adapter"),
            (0x0000_0100, "Adapter Disabled"),
            (0x0000_0200, "Voltage Protection"),
            (0x0000_0400, "Battery Absent"),
            (0x0000_1000, "Optimized Battery Charging"),
            (0x0000_2000, "High System Load Priority"),
            (0x0001_0000, "System Policy Inhibit"),
            (0x0002_0000, "Charge Limit Reached"),
            (0x0010_0000, "Battery Health Management"),
            (0x0020_0000, "Charging Inhibited"),
            (0x0100_0000, "Software Charge Limit"),
            (0x0200_0000, "Adapter Current Limit"),
            (0x0400_0000, "Thermal Charge Hold"),
            (0x0800_0000, "External Charger Inhibit")
        ]

        var reasons: [String] = []
        var knownMask: UInt64 = 0
        for (bit, label) in bitTable {
            knownMask |= bit
            if (mask & bit) != 0 {
                reasons.append(label)
            }
        }
        let unknown = mask & ~knownMask
        if unknown != 0 {
            reasons.append(String(format: "Charger Hold (0x%llx)", unknown))
        }
        return reasons
    }

    // MARK: - Private IOKit Parsing Helpers

    private func parseAdapterDetails(_ dict: [String: Any], isExternalConnected: Bool) -> AdapterPDMetrics {
        guard isExternalConnected || !dict.isEmpty else {
            return AdapterPDMetrics(isConnected: false, description: "Disconnected")
        }

        let ratedWatts = readInt(dict, "Watts") ?? 0
        let voltageMv = readInt(dict, "AdapterVoltage") ?? 0
        let currentMa = readInt(dict, "Current") ?? 0
        let activeIdx = readInt(dict, "UsbHvcHvcIndex") ?? -1
        let adapterID = readInt(dict, "AdapterID") ?? 0
        let isWireless = readBool(dict, "IsWireless") ?? false

        let rawDesc = (dict["Description"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let connected = isExternalConnected || ratedWatts > 0 || voltageMv > 0
        let description: String
        if !connected {
            description = "Disconnected"
        } else if !rawDesc.isEmpty {
            description = rawDesc
        } else if ratedWatts > 0 {
            description = "\(ratedWatts)W Power Adapter"
        } else {
            description = "AC Power Adapter"
        }

        var profiles: [USBPDProfile] = []
        if let menu = dict["UsbHvcMenu"] as? [[String: Any]] {
            for entry in menu {
                guard let idx = readInt(entry, "Index"),
                      let maxV = readInt(entry, "MaxVoltage"),
                      let maxC = readInt(entry, "MaxCurrent"),
                      maxV > 0 else {
                    continue
                }
                profiles.append(USBPDProfile(
                    index: idx,
                    maxVoltageVolts: Self.round2(Double(maxV) / 1000.0),
                    maxCurrentAmps: Self.round3(Double(maxC) / 1000.0),
                    isActive: idx == activeIdx
                ))
            }
            profiles.sort { $0.index < $1.index }
        }

        return AdapterPDMetrics(
            isConnected: connected,
            description: description,
            ratedWatts: ratedWatts,
            negotiatedVoltageVolts: Self.round2(Double(voltageMv) / 1000.0),
            negotiatedCurrentAmps: Self.round3(Double(currentMa) / 1000.0),
            activePDOIndex: activeIdx,
            pdoProfiles: profiles,
            adapterID: adapterID,
            isWireless: isWireless
        )
    }

    private func readAppleSmartBatteryProperties() -> [String: Any]? {
        let matching = IOServiceMatching("AppleSmartBattery")
        let service = IOServiceGetMatchingService(kIOMainPortDefault, matching)
        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }

        var cfProps: Unmanaged<CFMutableDictionary>?
        let kr = IORegistryEntryCreateCFProperties(service, &cfProps, kCFAllocatorDefault, 0)
        guard kr == KERN_SUCCESS, let dict = cfProps?.takeRetainedValue() as? [String: Any] else {
            return nil
        }
        return dict
    }

    private struct IOPSFallback {
        let currentCapacity: Int?
        let isOnAC: Bool?
        let isCharging: Bool?
        let isCharged: Bool?
        let timeToEmpty: Int?
        let timeToFull: Int?
    }

    private func readIOPSPowerSource() -> IOPSFallback? {
        guard let blob = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let sources = IOPSCopyPowerSourcesList(blob)?.takeRetainedValue() as? [CFTypeRef] else {
            return nil
        }
        for src in sources {
            guard let desc = IOPSGetPowerSourceDescription(blob, src)?.takeUnretainedValue() as? [String: Any] else {
                continue
            }
            let type = desc[kIOPSTypeKey as String] as? String
            if type == nil || type == (kIOPSInternalBatteryType as String) {
                let state = desc[kIOPSPowerSourceStateKey as String] as? String
                return IOPSFallback(
                    currentCapacity: (desc[kIOPSCurrentCapacityKey as String] as? NSNumber)?.intValue,
                    isOnAC: state.map { $0 == (kIOPSACPowerValue as String) },
                    isCharging: (desc[kIOPSIsChargingKey as String] as? NSNumber)?.boolValue,
                    isCharged: (desc[kIOPSIsChargedKey as String] as? NSNumber)?.boolValue,
                    timeToEmpty: (desc[kIOPSTimeToEmptyKey as String] as? NSNumber)?.intValue,
                    timeToFull: (desc[kIOPSTimeToFullChargeKey as String] as? NSNumber)?.intValue
                )
            }
        }
        return nil
    }

    private func fallbackReading(from iops: IOPSFallback) -> IOKitBatteryReading {
        let soc = min(100, max(0, iops.currentCapacity ?? 0))
        return IOKitBatteryReading(
            stateOfCharge: soc,
            exactStateOfCharge: Double(soc),
            isExternalConnected: iops.isOnAC ?? false,
            isCharging: iops.isCharging ?? false,
            isFullyCharged: iops.isCharged ?? false,
            timeRemainingMinutes: (iops.timeToEmpty ?? -1) > 0 ? iops.timeToEmpty : nil,
            timeToFullMinutes: (iops.timeToFull ?? -1) > 0 ? iops.timeToFull : nil,
            capacity: CapacityMetrics(
                designCapacityMah: 0,
                nominalCapacityMah: 0,
                fullChargeCapacityMah: 0,
                currentCapacityMah: 0,
                cycleCount: 0,
                designCycleCount: 1000,
                serialNumber: "",
                deviceName: "InternalBattery"
            ),
            adapter: AdapterPDMetrics(isConnected: iops.isOnAC ?? false, description: (iops.isOnAC ?? false) ? "AC Power" : "Disconnected"),
            telemetrySystemPowerInWatts: nil,
            telemetrySystemLoadWatts: nil,
            telemetryBatteryPowerWatts: nil,
            telemetryAdapterLossWatts: 0,
            telemetryVoltageInVolts: 0,
            telemetryCurrentInAmps: 0,
            batteryVoltageVolts: 0,
            batteryCurrentAmps: 0,
            packVoltageMillivolts: 0,
            iokitTemperatureC: nil,
            notChargingReasonRaw: 0,
            slowChargingReasonRaw: 0,
            iokitCellMillivolts: []
        )
    }

    private func readBool(_ dict: [String: Any], _ key: String) -> Bool? {
        if let b = dict[key] as? Bool { return b }
        if let n = dict[key] as? NSNumber { return n.boolValue }
        return nil
    }

    private func readInt(_ dict: [String: Any], _ key: String) -> Int? {
        if let n = dict[key] as? NSNumber { return n.intValue }
        return nil
    }

    private func readPositiveInt(_ dict: [String: Any], _ key: String) -> Int? {
        guard let v = readInt(dict, key), v > 0 else { return nil }
        return v
    }

    private func readSignedInt64(_ dict: [String: Any], _ key: String) -> Int64? {
        guard let n = dict[key] as? NSNumber else { return nil }
        return Int64(bitPattern: n.uint64Value)
    }

    private func readUInt64(_ dict: [String: Any], _ key: String) -> UInt64? {
        guard let n = dict[key] as? NSNumber else { return nil }
        return n.uint64Value
    }

    private static func round2(_ v: Double) -> Double { (v * 100.0).rounded() / 100.0 }
    private static func round3(_ v: Double) -> Double { (v * 1000.0).rounded() / 1000.0 }
}
