import Foundation

// MARK: - 1. Apple Silicon Power Rail Breakdown (IOReport / SMC)

public struct PowerRailBreakdown: Codable, Sendable, Equatable {
    public var cpuWatts: Double
    public var gpuWatts: Double
    public var aneWatts: Double
    public var dramWatts: Double
    public var otherWatts: Double
    public var totalWatts: Double
    public var source: String
    public var timestamp: Date

    public init(
        cpuWatts: Double = 0,
        gpuWatts: Double = 0,
        aneWatts: Double = 0,
        dramWatts: Double = 0,
        otherWatts: Double = 0,
        totalWatts: Double = 0,
        source: String = "Unavailable",
        timestamp: Date = Date()
    ) {
        self.cpuWatts = cpuWatts
        self.gpuWatts = gpuWatts
        self.aneWatts = aneWatts
        self.dramWatts = dramWatts
        self.otherWatts = otherWatts
        self.totalWatts = totalWatts
        self.source = source
        self.timestamp = timestamp
    }
}

// MARK: - 2. Connected Bluetooth & HID Device Batteries

public enum DeviceBatteryCategory: String, Codable, Sendable, CaseIterable {
    case airPods
    case keyboard
    case mouse
    case trackpad
    case controller
    case other

    public var displayName: String {
        switch self {
        case .airPods: return "AirPods"
        case .keyboard: return "Keyboard"
        case .mouse: return "Mouse"
        case .trackpad: return "Trackpad"
        case .controller: return "Controller"
        case .other: return "Accessory"
        }
    }

    public var sfSymbol: String {
        switch self {
        case .airPods: return "airpodspro"
        case .keyboard: return "keyboard"
        case .mouse: return "magicmouse"
        case .trackpad: return "trackpad"
        case .controller: return "gamecontroller"
        case .other: return "dot.radiowaves.left.and.right"
        }
    }
}

public struct ConnectedDeviceBattery: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var name: String
    public var category: DeviceBatteryCategory
    public var percent: Int
    public var leftPercent: Int?
    public var rightPercent: Int?
    public var casePercent: Int?
    public var isCharging: Bool
    public var transport: String

    public init(
        id: String,
        name: String,
        category: DeviceBatteryCategory = .other,
        percent: Int,
        leftPercent: Int? = nil,
        rightPercent: Int? = nil,
        casePercent: Int? = nil,
        isCharging: Bool = false,
        transport: String = "Bluetooth"
    ) {
        self.id = id
        self.name = name
        self.category = category
        self.percent = min(100, max(0, percent))
        self.leftPercent = leftPercent.map { min(100, max(0, $0)) }
        self.rightPercent = rightPercent.map { min(100, max(0, $0)) }
        self.casePercent = casePercent.map { min(100, max(0, $0)) }
        self.isCharging = isCharging
        self.transport = transport
    }
}

// MARK: - 3. Overnight Sleep Forensics & Power Assertions

public struct SleepSession: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var startDate: Date
    public var endDate: Date
    public var durationMinutes: Int
    public var startPercent: Int
    public var endPercent: Int
    public var percentLost: Int
    public var darkWakeCount: Int
    public var wakeReasons: [String]
    public var wasOnBattery: Bool

    public init(
        id: String = UUID().uuidString,
        startDate: Date,
        endDate: Date,
        durationMinutes: Int,
        startPercent: Int,
        endPercent: Int,
        percentLost: Int,
        darkWakeCount: Int = 0,
        wakeReasons: [String] = [],
        wasOnBattery: Bool = true
    ) {
        self.id = id
        self.startDate = startDate
        self.endDate = endDate
        self.durationMinutes = max(0, durationMinutes)
        self.startPercent = min(100, max(0, startPercent))
        self.endPercent = min(100, max(0, endPercent))
        self.percentLost = max(0, percentLost)
        self.darkWakeCount = max(0, darkWakeCount)
        self.wakeReasons = wakeReasons
        self.wasOnBattery = wasOnBattery
    }
}

public struct PowerAssertionItem: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var pid: Int32
    public var processName: String
    public var assertionType: String
    public var assertionName: String
    public var durationText: String

    public init(
        id: String = UUID().uuidString,
        pid: Int32,
        processName: String,
        assertionType: String,
        assertionName: String,
        durationText: String = ""
    ) {
        self.id = id
        self.pid = pid
        self.processName = processName
        self.assertionType = assertionType
        self.assertionName = assertionName
        self.durationText = durationText
    }
}

public struct SleepForensicsReport: Codable, Sendable, Equatable {
    public var sessions: [SleepSession]
    public var activeAssertions: [PowerAssertionItem]
    public var totalDarkWakes24h: Int
    public var totalPercentLostAsleep24h: Int
    public var topWakeReason: String?
    public var generatedAt: Date

    public init(
        sessions: [SleepSession] = [],
        activeAssertions: [PowerAssertionItem] = [],
        totalDarkWakes24h: Int = 0,
        totalPercentLostAsleep24h: Int = 0,
        topWakeReason: String? = nil,
        generatedAt: Date = Date()
    ) {
        self.sessions = sessions
        self.activeAssertions = activeAssertions
        self.totalDarkWakes24h = totalDarkWakes24h
        self.totalPercentLostAsleep24h = totalPercentLostAsleep24h
        self.topWakeReason = topWakeReason
        self.generatedAt = generatedAt
    }
}

// MARK: - 4. USB-C Charger & Cable Fingerprint

public struct ChargerFingerprint: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var signature: String
    public var customName: String
    public var ratedWatts: Int
    public var negotiatedVoltageV: Double
    public var negotiatedCurrentA: Double
    public var negotiatedWatts: Double
    public var isCableThrottled: Bool
    public var throttleReason: String?
    public var efficiencyLossPercent: Double
    public var firstSeen: Date
    public var lastSeen: Date
    public var boundProfileID: UUID?

    public init(
        id: String = "",
        signature: String,
        customName: String,
        ratedWatts: Int = 0,
        negotiatedVoltageV: Double = 0,
        negotiatedCurrentA: Double = 0,
        negotiatedWatts: Double = 0,
        isCableThrottled: Bool = false,
        throttleReason: String? = nil,
        efficiencyLossPercent: Double = 0,
        firstSeen: Date = Date(),
        lastSeen: Date = Date(),
        boundProfileID: UUID? = nil
    ) {
        self.id = id.isEmpty ? signature : id
        self.signature = signature
        self.customName = customName
        self.ratedWatts = ratedWatts
        self.negotiatedVoltageV = negotiatedVoltageV
        self.negotiatedCurrentA = negotiatedCurrentA
        self.negotiatedWatts = negotiatedWatts
        self.isCableThrottled = isCableThrottled
        self.throttleReason = throttleReason
        self.efficiencyLossPercent = efficiencyLossPercent
        self.firstSeen = firstSeen
        self.lastSeen = lastSeen
        self.boundProfileID = boundProfileID
    }
}

// MARK: - 5. Cool-Charge Acoustic Fan Curve

public struct CoolChargeFanConfig: Codable, Sendable, Equatable {
    public var enabled: Bool
    public var targetRPM: Int
    public var triggerTempC: Double
    public var releaseTempC: Double
    public var coolWhileFastCharging: Bool
    public var fastChargeThresholdWatts: Double

    public init(
        enabled: Bool = false,
        targetRPM: Int = 3800,
        triggerTempC: Double = 34.0,
        releaseTempC: Double = 30.0,
        coolWhileFastCharging: Bool = true,
        fastChargeThresholdWatts: Double = 35.0
    ) {
        self.enabled = enabled
        self.targetRPM = targetRPM
        self.triggerTempC = triggerTempC
        self.releaseTempC = releaseTempC
        self.coolWhileFastCharging = coolWhileFastCharging
        self.fastChargeThresholdWatts = fastChargeThresholdWatts
    }
}

// MARK: - 6. Automatic macOS Low Power Mode Policy

public struct LowPowerModePolicy: Codable, Sendable, Equatable {
    public var autoEnableOnBattery: Bool
    public var batteryThresholdPercent: Int
    public var autoRestoreOnAC: Bool

    public init(
        autoEnableOnBattery: Bool = false,
        batteryThresholdPercent: Int = 100,
        autoRestoreOnAC: Bool = true
    ) {
        self.autoEnableOnBattery = autoEnableOnBattery
        self.batteryThresholdPercent = min(100, max(5, batteryThresholdPercent))
        self.autoRestoreOnAC = autoRestoreOnAC
    }
}

// MARK: - 7. Adaptive Routine Trainer & Internal Resistance (mOhm)

public struct RoutineSlot: Codable, Sendable, Equatable, Identifiable {
    public var id: Int { weekday }
    /// 1 = Sunday ... 7 = Saturday
    public var weekday: Int
    public var unplugHour: Double
    public var plugInHour: Double
    public var typicalDrainPercent: Double
    public var sampleCount: Int

    public init(
        weekday: Int,
        unplugHour: Double = 9.0,
        plugInHour: Double = 17.5,
        typicalDrainPercent: Double = 25.0,
        sampleCount: Int = 0
    ) {
        self.weekday = weekday
        self.unplugHour = unplugHour
        self.plugInHour = plugInHour
        self.typicalDrainPercent = typicalDrainPercent
        self.sampleCount = sampleCount
    }
}

public struct RoutinePrediction: Codable, Sendable, Equatable {
    public var nextExpectedUnplug: Date?
    public var recommendedPreChargeStart: Date?
    public var recommendedDeskCap: Int
    public var targetDeparturePercent: Int
    public var confidence: Double
    public var explanation: String

    public init(
        nextExpectedUnplug: Date? = nil,
        recommendedPreChargeStart: Date? = nil,
        recommendedDeskCap: Int = 80,
        targetDeparturePercent: Int = 90,
        confidence: Double = 0.0,
        explanation: String = "Collecting routine data — plug/unplug patterns will sharpen over 3–7 days."
    ) {
        self.nextExpectedUnplug = nextExpectedUnplug
        self.recommendedPreChargeStart = recommendedPreChargeStart
        self.recommendedDeskCap = min(100, max(50, recommendedDeskCap))
        self.targetDeparturePercent = min(100, max(60, targetDeparturePercent))
        self.confidence = min(1.0, max(0.0, confidence))
        self.explanation = explanation
    }
}

public struct InternalResistanceSample: Codable, Sendable, Equatable, Identifiable {
    public var id: UUID
    public var timestamp: Date
    public var milliohms: Double
    public var deltaVoltageMv: Double
    public var deltaCurrentMa: Double
    public var tempC: Double

    public init(
        id: UUID = UUID(),
        timestamp: Date = Date(),
        milliohms: Double,
        deltaVoltageMv: Double,
        deltaCurrentMa: Double,
        tempC: Double
    ) {
        self.id = id
        self.timestamp = timestamp
        self.milliohms = milliohms
        self.deltaVoltageMv = deltaVoltageMv
        self.deltaCurrentMa = deltaCurrentMa
        self.tempC = tempC
    }
}

// MARK: - 8. Smart Native Notification Preferences

public struct NotificationPreferences: Codable, Sendable, Equatable {
    public var enabled: Bool
    public var throttledCableAlert: Bool
    public var heatGuardAlert: Bool
    public var runawayHogAlert: Bool
    public var travelTopUpAlert: Bool
    public var lowDeviceBatteryAlert: Bool

    public init(
        enabled: Bool = true,
        throttledCableAlert: Bool = true,
        heatGuardAlert: Bool = true,
        runawayHogAlert: Bool = true,
        travelTopUpAlert: Bool = true,
        lowDeviceBatteryAlert: Bool = true
    ) {
        self.enabled = enabled
        self.throttledCableAlert = throttledCableAlert
        self.heatGuardAlert = heatGuardAlert
        self.runawayHogAlert = runawayHogAlert
        self.travelTopUpAlert = travelTopUpAlert
        self.lowDeviceBatteryAlert = lowDeviceBatteryAlert
    }
}
