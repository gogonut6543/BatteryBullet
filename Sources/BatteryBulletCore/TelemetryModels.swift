import Foundation

/// Full live telemetry snapshot captured from AppleSmartBattery IOKit + AppleSMC.
public struct BatteryTelemetrySnapshot: Codable, Sendable, Equatable {
    public var timestamp: Date
    /// Reported OS battery percentage (0...100).
    public var stateOfCharge: Int
    /// Exact raw percentage calculated from AppleRawCurrentCapacity / AppleRawMaxCapacity.
    public var exactStateOfCharge: Double
    public var isExternalConnected: Bool
    public var isCharging: Bool
    public var isFullyCharged: Bool
    /// Minutes remaining (nil if calculating or plugged in and idle).
    public var timeRemainingMinutes: Int?
    public var timeToFullMinutes: Int?

    public var capacity: CapacityMetrics
    public var powerFlow: PowerFlowMetrics
    public var cells: CellVoltageMetrics
    public var thermals: ThermalMetrics
    public var adapter: AdapterPDMetrics
    public var charger: ChargerStatusMetrics
    public var fan: FanMetrics
    public var smcCapabilities: SMCCapabilities

    public init(
        timestamp: Date = Date(),
        stateOfCharge: Int = 80,
        exactStateOfCharge: Double = 80.0,
        isExternalConnected: Bool = true,
        isCharging: Bool = false,
        isFullyCharged: Bool = false,
        timeRemainingMinutes: Int? = nil,
        timeToFullMinutes: Int? = nil,
        capacity: CapacityMetrics = .init(),
        powerFlow: PowerFlowMetrics = .init(),
        cells: CellVoltageMetrics = .init(),
        thermals: ThermalMetrics = .init(),
        adapter: AdapterPDMetrics = .init(),
        charger: ChargerStatusMetrics = .init(),
        fan: FanMetrics = .init(),
        smcCapabilities: SMCCapabilities = .init()
    ) {
        self.timestamp = timestamp
        self.stateOfCharge = stateOfCharge
        self.exactStateOfCharge = exactStateOfCharge
        self.isExternalConnected = isExternalConnected
        self.isCharging = isCharging
        self.isFullyCharged = isFullyCharged
        self.timeRemainingMinutes = timeRemainingMinutes
        self.timeToFullMinutes = timeToFullMinutes
        self.capacity = capacity
        self.powerFlow = powerFlow
        self.cells = cells
        self.thermals = thermals
        self.adapter = adapter
        self.charger = charger
        self.fan = fan
        self.smcCapabilities = smcCapabilities
    }
}

public struct CapacityMetrics: Codable, Sendable, Equatable {
    public var designCapacityMah: Int
    public var nominalCapacityMah: Int
    public var fullChargeCapacityMah: Int
    public var currentCapacityMah: Int
    public var cycleCount: Int
    public var designCycleCount: Int
    public var serialNumber: String
    public var deviceName: String

    /// Health vs Design Capacity (can exceed 100% on new packs).
    public var healthPercentDesign: Double {
        guard designCapacityMah > 0 else { return 100.0 }
        return (Double(fullChargeCapacityMah) / Double(designCapacityMah)) * 100.0
    }

    /// Health vs Nominal Capacity (often closer to macOS System Settings).
    public var healthPercentNominal: Double {
        guard nominalCapacityMah > 0 else { return healthPercentDesign }
        return (Double(fullChargeCapacityMah) / Double(nominalCapacityMah)) * 100.0
    }

    public init(
        designCapacityMah: Int = 6249,
        nominalCapacityMah: Int = 6440,
        fullChargeCapacityMah: Int = 6288,
        currentCapacityMah: Int = 5293,
        cycleCount: Int = 18,
        designCycleCount: Int = 1000,
        serialNumber: String = "",
        deviceName: String = "AppleSmartBattery"
    ) {
        self.designCapacityMah = designCapacityMah
        self.nominalCapacityMah = nominalCapacityMah
        self.fullChargeCapacityMah = fullChargeCapacityMah
        self.currentCapacityMah = currentCapacityMah
        self.cycleCount = cycleCount
        self.designCycleCount = designCycleCount
        self.serialNumber = serialNumber
        self.deviceName = deviceName
    }
}

public struct PowerFlowMetrics: Codable, Sendable, Equatable {
    /// Total power coming in from wall / USB-C PD (Watts).
    public var wallInputWatts: Double
    /// Total system consumption (CPU + GPU + Display + Peripherals, Watts).
    public var systemLoadWatts: Double
    /// Net battery power in Watts: positive = charging into battery, negative = discharging from battery.
    public var batteryPowerWatts: Double
    /// Adapter efficiency loss estimate (Watts), if exposed by PowerTelemetryData.
    public var adapterEfficiencyLossWatts: Double
    /// DC-in voltage (Volts).
    public var inputVoltageVolts: Double
    /// DC-in current (Amps).
    public var inputCurrentAmps: Double
    /// Battery pack total voltage (Volts).
    public var batteryVoltageVolts: Double
    /// Battery pack current (Amps; positive charging, negative discharging).
    public var batteryCurrentAmps: Double

    public var flowMode: PowerFlowMode {
        if wallInputWatts > 0.3 {
            if batteryPowerWatts > 0.5 { return .charging }
            if batteryPowerWatts < -0.5 { return .hybridBoost }
            return .directWallBypass
        } else {
            return .onBattery
        }
    }

    public init(
        wallInputWatts: Double = 0,
        systemLoadWatts: Double = 0,
        batteryPowerWatts: Double = 0,
        adapterEfficiencyLossWatts: Double = 0,
        inputVoltageVolts: Double = 0,
        inputCurrentAmps: Double = 0,
        batteryVoltageVolts: Double = 12.6,
        batteryCurrentAmps: Double = 0
    ) {
        self.wallInputWatts = wallInputWatts
        self.systemLoadWatts = systemLoadWatts
        self.batteryPowerWatts = batteryPowerWatts
        self.adapterEfficiencyLossWatts = adapterEfficiencyLossWatts
        self.inputVoltageVolts = inputVoltageVolts
        self.inputCurrentAmps = inputCurrentAmps
        self.batteryVoltageVolts = batteryVoltageVolts
        self.batteryCurrentAmps = batteryCurrentAmps
    }
}

public enum PowerFlowMode: String, Codable, Sendable {
    case directWallBypass   // Running directly off AC wall power, battery resting at 0W!
    case charging           // Wall power feeding system + charging battery
    case hybridBoost        // Wall power + battery assisting under heavy load
    case onBattery          // Running purely off battery (or Active Discharge)

    public var displayLabel: String {
        switch self {
        case .directWallBypass: return "WALL BYPASS"
        case .charging: return "CHARGING"
        case .hybridBoost: return "HYBRID BOOST"
        case .onBattery: return "ON BATTERY"
        }
    }
}

public struct CellVoltageMetrics: Codable, Sendable, Equatable {
    /// Individual cell voltages in millivolts (e.g. BC1V, BC2V, BC3V).
    public var cellMillivolts: [Int]
    public var packVoltageMillivolts: Int

    public var maxCellMillivolts: Int { cellMillivolts.max() ?? 0 }
    public var minCellMillivolts: Int { cellMillivolts.min() ?? 0 }
    public var imbalanceMillivolts: Int {
        guard !cellMillivolts.isEmpty else { return 0 }
        return maxCellMillivolts - minCellMillivolts
    }

    public init(cellMillivolts: [Int] = [], packVoltageMillivolts: Int = 12600) {
        self.cellMillivolts = cellMillivolts
        self.packVoltageMillivolts = packVoltageMillivolts
    }
}

public struct ThermalMetrics: Codable, Sendable, Equatable {
    /// Primary battery temperature in Celsius (average of available TB0T/TB1T/TB2T or B0AT).
    public var batteryTempC: Double
    /// Individual battery thermal sensor readings in Celsius.
    public var sensorTempsC: [String: Double]

    public var thermalState: BatteryThermalState {
        if batteryTempC >= 40.0 { return .critical }
        if batteryTempC >= 35.0 { return .warm }
        if batteryTempC <= 10.0 { return .cold }
        return .optimal
    }

    public init(batteryTempC: Double = 27.0, sensorTempsC: [String: Double] = [:]) {
        self.batteryTempC = batteryTempC
        self.sensorTempsC = sensorTempsC
    }
}

public enum BatteryThermalState: String, Codable, Sendable {
    case cold
    case optimal
    case warm
    case critical
}

public struct USBPDProfile: Codable, Sendable, Equatable, Identifiable {
    public var id: Int { index }
    public var index: Int
    public var maxVoltageVolts: Double
    public var maxCurrentAmps: Double
    public var isActive: Bool

    public var maxWatts: Double { maxVoltageVolts * maxCurrentAmps }

    public init(index: Int, maxVoltageVolts: Double, maxCurrentAmps: Double, isActive: Bool) {
        self.index = index
        self.maxVoltageVolts = maxVoltageVolts
        self.maxCurrentAmps = maxCurrentAmps
        self.isActive = isActive
    }
}

public struct AdapterPDMetrics: Codable, Sendable, Equatable {
    public var isConnected: Bool
    public var description: String
    public var ratedWatts: Int
    public var negotiatedVoltageVolts: Double
    public var negotiatedCurrentAmps: Double
    public var activePDOIndex: Int
    public var pdoProfiles: [USBPDProfile]
    public var adapterID: Int
    public var isWireless: Bool

    public init(
        isConnected: Bool = false,
        description: String = "Disconnected",
        ratedWatts: Int = 0,
        negotiatedVoltageVolts: Double = 0,
        negotiatedCurrentAmps: Double = 0,
        activePDOIndex: Int = -1,
        pdoProfiles: [USBPDProfile] = [],
        adapterID: Int = 0,
        isWireless: Bool = false
    ) {
        self.isConnected = isConnected
        self.description = description
        self.ratedWatts = ratedWatts
        self.negotiatedVoltageVolts = negotiatedVoltageVolts
        self.negotiatedCurrentAmps = negotiatedCurrentAmps
        self.activePDOIndex = activePDOIndex
        self.pdoProfiles = pdoProfiles
        self.adapterID = adapterID
        self.isWireless = isWireless
    }
}

public struct ChargerStatusMetrics: Codable, Sendable, Equatable {
    public var notChargingReasonRaw: UInt64
    public var notChargingReasons: [String]
    public var slowChargingReasonRaw: UInt64
    public var isChargingInhibited: Bool
    public var isAdapterDisabled: Bool
    public var hardwareChargeLimitPercent: Int?
    public var magSafeLEDState: MagSafeLEDMode

    public init(
        notChargingReasonRaw: UInt64 = 0,
        notChargingReasons: [String] = [],
        slowChargingReasonRaw: UInt64 = 0,
        isChargingInhibited: Bool = false,
        isAdapterDisabled: Bool = false,
        hardwareChargeLimitPercent: Int? = nil,
        magSafeLEDState: MagSafeLEDMode = .auto
    ) {
        self.notChargingReasonRaw = notChargingReasonRaw
        self.notChargingReasons = notChargingReasons
        self.slowChargingReasonRaw = slowChargingReasonRaw
        self.isChargingInhibited = isChargingInhibited
        self.isAdapterDisabled = isAdapterDisabled
        self.hardwareChargeLimitPercent = hardwareChargeLimitPercent
        self.magSafeLEDState = magSafeLEDState
    }
}

public struct FanMetrics: Codable, Sendable, Equatable {
    public var fanCount: Int
    public var rpmActual: Double
    public var rpmMin: Double
    public var rpmMax: Double

    public var percentOfMax: Double {
        guard rpmMax > 0 else { return 0 }
        return min(100, max(0, (rpmActual / rpmMax) * 100.0))
    }

    public init(fanCount: Int = 1, rpmActual: Double = 0, rpmMin: Double = 0, rpmMax: Double = 6500) {
        self.fanCount = fanCount
        self.rpmActual = rpmActual
        self.rpmMin = rpmMin
        self.rpmMax = rpmMax
    }
}

public enum SMCChargeInhibitBackend: String, Codable, Sendable {
    case chte       // Apple Silicon Tahoe 4-byte CHTE
    case ch0bCh0c   // Classic Apple Silicon M1-M4 CH0B + CH0C
    case ch0j       // M5 / newer privileged CH0J
    case chls       // M5 / newer privileged CHLS
    case chieFallback // Adapter isolation fallback via CHIE
    /// macOS's own charge limiter. The only non-cycling option on macOS 27, where the SMC keys are locked.
    case nativeLimit = "macOS limit"
    case unavailable
}

public enum SMCDischargeBackend: String, Codable, Sendable {
    case chie       // Modern Apple Silicon CHIE (0x08 / 0x00)
    case ch0i       // Classic Apple Silicon CH0I (0x01 / 0x00)
    case unavailable
}

public struct SMCCapabilities: Codable, Sendable, Equatable {
    public var chipModel: String
    public var macOSVersion: String
    public var chargeInhibitBackend: SMCChargeInhibitBackend
    public var dischargeBackend: SMCDischargeBackend
    public var supportsMagSafeLED: Bool
    public var supportsCellVoltages: Bool
    public var detectedSMCKeys: [String]
    public var notes: String

    public init(
        chipModel: String = "Apple Silicon",
        macOSVersion: String = "",
        chargeInhibitBackend: SMCChargeInhibitBackend = .unavailable,
        dischargeBackend: SMCDischargeBackend = .unavailable,
        supportsMagSafeLED: Bool = false,
        supportsCellVoltages: Bool = false,
        detectedSMCKeys: [String] = [],
        notes: String = ""
    ) {
        self.chipModel = chipModel
        self.macOSVersion = macOSVersion
        self.chargeInhibitBackend = chargeInhibitBackend
        self.dischargeBackend = dischargeBackend
        self.supportsMagSafeLED = supportsMagSafeLED
        self.supportsCellVoltages = supportsCellVoltages
        self.detectedSMCKeys = detectedSMCKeys
        self.notes = notes
    }
}

public struct AppEnergyUsage: Codable, Sendable, Equatable, Identifiable {
    public var id: Int32 { pid }
    public var pid: Int32
    public var name: String
    public var bundleIdentifier: String?
    public var cpuPercent: Double
    public var estimatedWatts: Double
    public var estimatedMinutesSavedIfQuit: Int
    public var memoryMB: Double

    public init(
        pid: Int32,
        name: String,
        bundleIdentifier: String? = nil,
        cpuPercent: Double,
        estimatedWatts: Double,
        estimatedMinutesSavedIfQuit: Int,
        memoryMB: Double = 0
    ) {
        self.pid = pid
        self.name = name
        self.bundleIdentifier = bundleIdentifier
        self.cpuPercent = cpuPercent
        self.estimatedWatts = estimatedWatts
        self.estimatedMinutesSavedIfQuit = estimatedMinutesSavedIfQuit
        self.memoryMB = memoryMB
    }
}

public enum ConflictSeverity: String, Codable, Sendable {
    case high
    case medium
    case info
}

public struct ConflictItem: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var name: String
    public var detail: String
    public var remediation: String
    public var severity: ConflictSeverity
    public var isRunning: Bool

    public init(
        id: String,
        name: String,
        detail: String,
        remediation: String,
        severity: ConflictSeverity,
        isRunning: Bool
    ) {
        self.id = id
        self.name = name
        self.detail = detail
        self.remediation = remediation
        self.severity = severity
        self.isRunning = isRunning
    }
}
