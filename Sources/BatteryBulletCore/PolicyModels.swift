import Foundation

public enum MagSafeLEDMode: String, Codable, Sendable, CaseIterable {
    case auto       // System controlled (0x00)
    case off        // Always off (0x01)
    case green      // Solid green (0x03)
    case amber      // Solid amber/orange (0x04)
    case syncState  // BatteryBullet auto-syncs: Green when holding/bypass, Amber when charging, Off when discharging

    public var displayName: String {
        switch self {
        case .auto: return "System Auto"
        case .off: return "Off"
        case .green: return "Green"
        case .amber: return "Amber"
        case .syncState: return "Smart Sync"
        }
    }
}

public struct SailingConfig: Codable, Sendable, Equatable {
    public var enabled: Bool
    /// How many percent below chargeLimit the battery can drift before recharging resumes (1...30).
    public var dropPercent: Int

    public var lowerBound: Int { max(15, 0) } // computed with ChargePolicy.chargeLimit

    public init(enabled: Bool = true, dropPercent: Int = 5) {
        self.enabled = enabled
        self.dropPercent = dropPercent
    }
}

public struct HeatProtectionConfig: Codable, Sendable, Equatable {
    public var enabled: Bool
    /// Pause charging when battery temperature exceeds this value (°C).
    public var maxTempC: Double
    /// Resume charging once battery cools down below this value (°C).
    public var resumeTempC: Double

    public init(enabled: Bool = true, maxTempC: Double = 36.0, resumeTempC: Double = 32.0) {
        self.enabled = enabled
        self.maxTempC = maxTempC
        self.resumeTempC = resumeTempC
    }
}

public struct SleepPolicyConfig: Codable, Sendable, Equatable {
    public var stopChargingWhenSleeping: Bool
    public var disableSleepDuringDischarge: Bool
    public var allowDischargeInClamshell: Bool
    public var restoreChargingOnUninstall: Bool

    public init(
        stopChargingWhenSleeping: Bool = true,
        disableSleepDuringDischarge: Bool = true,
        allowDischargeInClamshell: Bool = false,
        restoreChargingOnUninstall: Bool = true
    ) {
        self.stopChargingWhenSleeping = stopChargingWhenSleeping
        self.disableSleepDuringDischarge = disableSleepDuringDischarge
        self.allowDischargeInClamshell = allowDischargeInClamshell
        self.restoreChargingOnUninstall = restoreChargingOnUninstall
    }
}

/// Active charging policy enforced by batterybulletd.
public struct ChargePolicy: Codable, Sendable, Equatable {
    public var isEnabled: Bool
    /// Target charge cap (20...100).
    public var chargeLimit: Int
    public var sailing: SailingConfig
    public var heatProtection: HeatProtectionConfig
    public var sleepPolicy: SleepPolicyConfig
    public var magSafeLED: MagSafeLEDMode
    /// Temporary one-shot override to charge to 100%, then auto-revert.
    public var topUpActive: Bool
    /// Active discharge mode: isolates wall power until battery reaches dischargeTargetPercent.
    public var activeDischargeEnabled: Bool
    public var dischargeTargetPercent: Int?
    /// Manual hard pause override.
    public var manualChargePaused: Bool
    /// Name of currently active automation profile (if any).
    public var activeProfileName: String?

    public var sailingFloorPercent: Int {
        guard sailing.enabled else { return chargeLimit }
        return max(15, chargeLimit - sailing.dropPercent)
    }

    public init(
        isEnabled: Bool = true,
        chargeLimit: Int = 80,
        sailing: SailingConfig = .init(),
        heatProtection: HeatProtectionConfig = .init(),
        sleepPolicy: SleepPolicyConfig = .init(),
        magSafeLED: MagSafeLEDMode = .syncState,
        topUpActive: Bool = false,
        activeDischargeEnabled: Bool = false,
        dischargeTargetPercent: Int? = nil,
        manualChargePaused: Bool = false,
        activeProfileName: String? = "Precision Desk"
    ) {
        self.isEnabled = isEnabled
        self.chargeLimit = min(100, max(20, chargeLimit))
        self.sailing = sailing
        self.heatProtection = heatProtection
        self.sleepPolicy = sleepPolicy
        self.magSafeLED = magSafeLED
        self.topUpActive = topUpActive
        self.activeDischargeEnabled = activeDischargeEnabled
        self.dischargeTargetPercent = dischargeTargetPercent
        self.manualChargePaused = manualChargePaused
        self.activeProfileName = activeProfileName
    }
}

public enum CalibrationPhase: String, Codable, Sendable {
    case idle
    case chargingToFull         // Step 1: Charge to 100%
    case holdingAtFull          // Step 2: Hold at 100% for 60 min (low-stress saturation)
    case dischargingToLow       // Step 3: Discharge down to 15%
    case restingAtLow           // Step 4: Rest at 15% for 30 min
    case rechargingToFull       // Step 5: Recharge to 100%
    case returningToLimit       // Step 6: Return to user's normal ChargePolicy
    case completed
    case cancelled
    case failed
}

public struct CalibrationState: Codable, Sendable, Equatable {
    public var phase: CalibrationPhase
    public var startedAt: Date?
    public var phaseStartedAt: Date?
    public var lowTargetPercent: Int
    public var holdMinutesAtFull: Int
    public var restMinutesAtLow: Int
    public var progressPercent: Double
    public var statusMessage: String

    public var isRunning: Bool {
        switch phase {
        case .chargingToFull, .holdingAtFull, .dischargingToLow, .restingAtLow, .rechargingToFull, .returningToLimit:
            return true
        default:
            return false
        }
    }

    public init(
        phase: CalibrationPhase = .idle,
        startedAt: Date? = nil,
        phaseStartedAt: Date? = nil,
        lowTargetPercent: Int = 15,
        holdMinutesAtFull: Int = 45,
        restMinutesAtLow: Int = 30,
        progressPercent: Double = 0,
        statusMessage: String = "Ready to calibrate"
    ) {
        self.phase = phase
        self.startedAt = startedAt
        self.phaseStartedAt = phaseStartedAt
        self.lowTargetPercent = lowTargetPercent
        self.holdMinutesAtFull = holdMinutesAtFull
        self.restMinutesAtLow = restMinutesAtLow
        self.progressPercent = progressPercent
        self.statusMessage = statusMessage
    }
}

public enum AutomationTriggerKind: String, Codable, Sendable, CaseIterable {
    case manual
    case schedule          // Time window + days of week
    case wifiSSID          // Connected to specific Wi-Fi network
    case chargerWattage    // Connected to adapter within wattage range or ID
    case calendarEvent     // Upcoming calendar event containing travel/flight/offsite keywords
    case highLoadThermal   // Sustained high system wattage / temperature
}

public struct AutomationTrigger: Codable, Sendable, Equatable {
    public var kind: AutomationTriggerKind
    public var startHour: Int?
    public var startMinute: Int?
    public var endHour: Int?
    public var endMinute: Int?
    public var weekdays: [Int]? // 1=Sun ... 7=Sat
    public var wifiSSID: String?
    public var minChargerWatts: Int?
    public var maxChargerWatts: Int?
    public var calendarKeywords: [String]?
    public var calendarLeadHours: Int?
    public var minSystemWatts: Double?

    public init(
        kind: AutomationTriggerKind = .manual,
        startHour: Int? = nil,
        startMinute: Int? = nil,
        endHour: Int? = nil,
        endMinute: Int? = nil,
        weekdays: [Int]? = nil,
        wifiSSID: String? = nil,
        minChargerWatts: Int? = nil,
        maxChargerWatts: Int? = nil,
        calendarKeywords: [String]? = nil,
        calendarLeadHours: Int? = nil,
        minSystemWatts: Double? = nil
    ) {
        self.kind = kind
        self.startHour = startHour
        self.startMinute = startMinute
        self.endHour = endHour
        self.endMinute = endMinute
        self.weekdays = weekdays
        self.wifiSSID = wifiSSID
        self.minChargerWatts = minChargerWatts
        self.maxChargerWatts = maxChargerWatts
        self.calendarKeywords = calendarKeywords
        self.calendarLeadHours = calendarLeadHours
        self.minSystemWatts = minSystemWatts
    }
}

public struct AutomationProfile: Codable, Sendable, Equatable, Identifiable {
    public var id: UUID
    public var name: String
    public var subtitle: String
    public var icon: String
    public var isEnabled: Bool
    public var priority: Int
    public var trigger: AutomationTrigger
    public var chargeLimit: Int
    public var sailingDrop: Int
    public var sailingEnabled: Bool
    public var heatProtectionMaxC: Double
    public var topUpOnMatch: Bool

    public init(
        id: UUID = UUID(),
        name: String,
        subtitle: String,
        icon: String = "bolt.shield",
        isEnabled: Bool = true,
        priority: Int = 50,
        trigger: AutomationTrigger = .init(),
        chargeLimit: Int = 80,
        sailingDrop: Int = 5,
        sailingEnabled: Bool = true,
        heatProtectionMaxC: Double = 36.0,
        topUpOnMatch: Bool = false
    ) {
        self.id = id
        self.name = name
        self.subtitle = subtitle
        self.icon = icon
        self.isEnabled = isEnabled
        self.priority = priority
        self.trigger = trigger
        self.chargeLimit = chargeLimit
        self.sailingDrop = sailingDrop
        self.sailingEnabled = sailingEnabled
        self.heatProtectionMaxC = heatProtectionMaxC
        self.topUpOnMatch = topUpOnMatch
    }
}

public enum MenuBarStyle: String, Codable, Sendable, CaseIterable {
    case precisionPill   // [● 80% · 8.4W]
    case wattsFlow       // [⚡ 8.4W]
    case minimalPercent  // [80%]
    case compactRing     // [◎ 80]
    case dualTelemetry   // [80% | 27°C | 8.4W]

    public var displayName: String {
        switch self {
        case .precisionPill: return "Precision Pill"
        case .wattsFlow: return "Live Watts"
        case .minimalPercent: return "Minimal %"
        case .compactRing: return "Gauge Ring"
        case .dualTelemetry: return "Full Telemetry"
        }
    }
}

public enum AppTheme: String, Codable, Sendable, CaseIterable, Identifiable {
    case systemSettings
    case studioInstrument

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .systemSettings: return "System Settings"
        case .studioInstrument: return "Studio Instrument"
        }
    }

    public var subtitle: String {
        switch self {
        case .systemSettings: return "Native macOS Control Center & grouped Settings"
        case .studioInstrument: return "Hardware console with live power topology"
        }
    }

    public static func fromCLIArg(_ arg: String) -> AppTheme? {
        switch arg.lowercased() {
        case "system", "systemsettings", "macos", "native":
            return .systemSettings
        case "studio", "studioinstrument", "instrument", "console":
            return .studioInstrument
        default:
            return nil
        }
    }
}
