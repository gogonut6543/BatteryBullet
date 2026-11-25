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

    public init(
        daemonVersion: String = "1.0.0",
        isRunningAsRoot: Bool = false,
        isConnectedToHardware: Bool = false,
        uptimeSeconds: TimeInterval = 0,
        controlState: DaemonControlState = .monitoringOnly,
        activePolicy: ChargePolicy = .init(),
        calibration: CalibrationState = .init(),
        lastHardwareAction: String = "Initialized",
        lastError: String? = nil,
        latestTelemetry: BatteryTelemetrySnapshot? = nil,
        smcCapabilities: SMCCapabilities = .init()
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
