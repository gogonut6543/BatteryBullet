import Foundation

public enum BatteryBulletPaths {
    public static let privilegedSocketPath = "/var/run/batterybullet.sock"
    public static let userSocketPath: String = {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return "\(home)/Library/Application Support/BatteryBullet/batterybullet.sock"
    }()
    public static let appSupportDirectory: URL = {
        let home = FileManager.default.homeDirectoryForCurrentUser
        return home.appendingPathComponent("Library/Application Support/BatteryBullet", isDirectory: true)
    }()
    public static let daemonLabel = "com.batterybullet.daemon"
    public static let daemonPlistPath = "/Library/LaunchDaemons/com.batterybullet.daemon.plist"
    public static let daemonBinaryPath = "/Library/PrivilegedHelperTools/batterybulletd"
    public static let cliInstallPath = "/usr/local/bin/bb"
}

public enum DaemonControlState: String, Codable, Sendable {
    case monitoringOnly     // Unprivileged / no write backend
    case holdingAtLimit     // Wall bypass active, battery resting at limit
    case sailingDrifting    // Within sailing band, resting without recharging
    case chargingToLimit    // Charging toward chargeLimit
    case toppingUp          // One-shot Top-Up to 100%
    case discharging        // Active wall-isolation discharge
    case heatPaused         // Paused due to Heat Protection
    case manualPaused       // User manually paused charging
    case calibrating        // Guided calibration in progress
    case onBattery          // Unplugged
}

public struct DaemonStatus: Codable, Sendable, Equatable {
    public var daemonVersion: String
    public var isRunningAsRoot: Bool
    public var isConnectedToHardware: Bool
    public var uptimeSeconds: TimeInterval
    public var controlState: DaemonControlState
    public var activePolicy: ChargePolicy
    public var calibration: CalibrationState
    public var lastHardwareAction: String
    public var lastError: String?
    public var latestTelemetry: BatteryTelemetrySnapshot?
    public var smcCapabilities: SMCCapabilities
    public var fanControl: CoolChargeFanConfig
    public var fanOverrideActive: Bool
    public var lowPowerPolicy: LowPowerModePolicy
    public var lowPowerModeActive: Bool

    public init(
        daemonVersion: String = "2.0.0",
        isRunningAsRoot: Bool = false,
        isConnectedToHardware: Bool = false,
        uptimeSeconds: TimeInterval = 0,
        controlState: DaemonControlState = .monitoringOnly,
        activePolicy: ChargePolicy = .init(),
        calibration: CalibrationState = .init(),
        lastHardwareAction: String = "Initialized",
        lastError: String? = nil,
        latestTelemetry: BatteryTelemetrySnapshot? = nil,
        smcCapabilities: SMCCapabilities = .init(),
        fanControl: CoolChargeFanConfig = .init(),
        fanOverrideActive: Bool = false,
        lowPowerPolicy: LowPowerModePolicy = .init(),
        lowPowerModeActive: Bool = false
    ) {
        self.daemonVersion = daemonVersion
        self.isRunningAsRoot = isRunningAsRoot
        self.isConnectedToHardware = isConnectedToHardware
        self.uptimeSeconds = uptimeSeconds
        self.controlState = controlState
        self.activePolicy = activePolicy
        self.calibration = calibration
        self.lastHardwareAction = lastHardwareAction
        self.lastError = lastError
        self.latestTelemetry = latestTelemetry
        self.smcCapabilities = smcCapabilities
        self.fanControl = fanControl
        self.fanOverrideActive = fanOverrideActive
        self.lowPowerPolicy = lowPowerPolicy
        self.lowPowerModeActive = lowPowerModeActive
    }

    private enum CodingKeys: String, CodingKey {
        case daemonVersion, isRunningAsRoot, isConnectedToHardware, uptimeSeconds
        case controlState, activePolicy, calibration, lastHardwareAction, lastError
        case latestTelemetry, smcCapabilities
        case fanControl, fanOverrideActive, lowPowerPolicy, lowPowerModeActive
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.daemonVersion = try c.decodeIfPresent(String.self, forKey: .daemonVersion) ?? "2.0.0"
        self.isRunningAsRoot = try c.decodeIfPresent(Bool.self, forKey: .isRunningAsRoot) ?? false
        self.isConnectedToHardware = try c.decodeIfPresent(Bool.self, forKey: .isConnectedToHardware) ?? false
        self.uptimeSeconds = try c.decodeIfPresent(TimeInterval.self, forKey: .uptimeSeconds) ?? 0
        self.controlState = try c.decodeIfPresent(DaemonControlState.self, forKey: .controlState) ?? .monitoringOnly
        self.activePolicy = try c.decodeIfPresent(ChargePolicy.self, forKey: .activePolicy) ?? .init()
        self.calibration = try c.decodeIfPresent(CalibrationState.self, forKey: .calibration) ?? .init()
        self.lastHardwareAction = try c.decodeIfPresent(String.self, forKey: .lastHardwareAction) ?? "Initialized"
        self.lastError = try c.decodeIfPresent(String.self, forKey: .lastError)
        self.latestTelemetry = try c.decodeIfPresent(BatteryTelemetrySnapshot.self, forKey: .latestTelemetry)
        self.smcCapabilities = try c.decodeIfPresent(SMCCapabilities.self, forKey: .smcCapabilities) ?? .init()
        self.fanControl = try c.decodeIfPresent(CoolChargeFanConfig.self, forKey: .fanControl) ?? .init()
        self.fanOverrideActive = try c.decodeIfPresent(Bool.self, forKey: .fanOverrideActive) ?? false
        self.lowPowerPolicy = try c.decodeIfPresent(LowPowerModePolicy.self, forKey: .lowPowerPolicy) ?? .init()
        self.lowPowerModeActive = try c.decodeIfPresent(Bool.self, forKey: .lowPowerModeActive) ?? false
    }
}

public enum DaemonCommand: Codable, Sendable {
    case ping
    case getStatus
    case setPolicy(ChargePolicy)
    case setLimit(Int)
    case setSailing(enabled: Bool, dropPercent: Int)
    case setHeatProtection(enabled: Bool, maxTempC: Double, resumeTempC: Double)
    case startTopUp
    case cancelTopUp
    case startDischarge(targetPercent: Int?)
    case stopDischarge
    case setManualPause(Bool)
    case setMagSafeLED(MagSafeLEDMode)
    case startCalibration(lowTargetPercent: Int, holdMinutesAtFull: Int, restMinutesAtLow: Int)
    case cancelCalibration
    case restoreDefaults
    case setFanControl(CoolChargeFanConfig)
    case setLowPowerPolicy(LowPowerModePolicy)
}

public struct DaemonResponse: Codable, Sendable {
    public var ok: Bool
    public var message: String
    public var status: DaemonStatus?

    public init(ok: Bool, message: String = "", status: DaemonStatus? = nil) {
        self.ok = ok
        self.message = message
        self.status = status
    }
}
