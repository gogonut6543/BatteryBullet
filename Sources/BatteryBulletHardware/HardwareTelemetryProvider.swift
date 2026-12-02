import Foundation
import BatteryBulletCore

/// Primary entry point combining AppleSmartBattery IOKit telemetry, AppleSMC sensors,
/// adaptive SMC capabilities, live per-app energy monitoring, conflict detection,
/// IOReport power rails, Bluetooth/HID device batteries, sleep forensics, and charger fingerprinting.
public final class HardwareTelemetryProvider: @unchecked Sendable {
    private let iokitReader: IOKitBatteryReader
    private let smcReader: SMCSensorReader
    private let smcController: SMCHardwareController
    private let energyMonitor: EnergyMonitor
    private let conflictDetector: ConflictDetector
    private let powerRailReader: IOReportPowerReader
    private let connectedDevicesReader: ConnectedDevicesReader
    private let sleepForensicsReader: SleepForensicsReader
    private let chargerStore: ChargerFingerprintStore

    public init() {
        let conn = SMCConnection.shared
        let controller = SMCHardwareController(connection: conn)
        let iokit = IOKitBatteryReader()
        self.iokitReader = iokit
        self.smcReader = SMCSensorReader(connection: conn)
        self.smcController = controller
        self.energyMonitor = EnergyMonitor()
        self.conflictDetector = ConflictDetector(smcController: controller, iokitReader: iokit)
        self.powerRailReader = IOReportPowerReader(connection: conn)
        self.connectedDevicesReader = ConnectedDevicesReader()
        self.sleepForensicsReader = SleepForensicsReader()
        self.chargerStore = ChargerFingerprintStore()
    }

    public func readSnapshot() -> BatteryTelemetrySnapshot {
        let smcSensors = smcReader.readAllSensors()
        let caps = smcController.capabilities()

        guard let iokit = iokitReader.readBattery() else {
            return BatteryTelemetrySnapshot(
                timestamp: Date(),
                stateOfCharge: 0,
                exactStateOfCharge: 0,
                isExternalConnected: false,
                isCharging: false,
                isFullyCharged: false,
                cells: CellVoltageMetrics(
                    cellMillivolts: smcSensors.cellMillivolts,
                    packVoltageMillivolts: smcSensors.packVoltageMillivolts ?? 0
                ),
                thermals: ThermalMetrics(
                    batteryTempC: smcSensors.batteryTempC ?? 0,
                    sensorTempsC: smcSensors.sensorTempsC
                ),
                fan: smcSensors.fan,
                smcCapabilities: caps
            )
        }

        // Fuse power flow from PowerTelemetryData + V*I + SMC rails
        let powerFlow = IOKitBatteryReader.fusePowerFlow(iokit: iokit, smc: smcSensors)

        // Cell voltages: prefer AppleSMC BC1V..BC4V, fallback to IOKit CellVoltage array
        let cellMillivolts = !smcSensors.cellMillivolts.isEmpty
            ? smcSensors.cellMillivolts
            : iokit.iokitCellMillivolts
        let packMv = iokit.packVoltageMillivolts > 0
            ? iokit.packVoltageMillivolts
            : (smcSensors.packVoltageMillivolts ?? cellMillivolts.reduce(0, +))
        let cells = CellVoltageMetrics(
            cellMillivolts: cellMillivolts,
            packVoltageMillivolts: packMv
        )

        // Thermals: prefer SMC TB0T/TB1T/TB2T/B0AT, fallback to IOKit Temperature
        let primaryTemp = smcSensors.batteryTempC ?? iokit.iokitTemperatureC ?? 25.0
        var sensorTemps = smcSensors.sensorTempsC
        if sensorTemps.isEmpty, let ioTemp = iokit.iokitTemperatureC {
            sensorTemps["IOKit"] = (ioTemp * 100.0).rounded() / 100.0
        }
        let thermals = ThermalMetrics(
            batteryTempC: (primaryTemp * 100.0).rounded() / 100.0,
            sensorTempsC: sensorTemps
        )

        // Charger status: combine IOKit NotChargingReason with SMC CHNC / CHLT / CHIE / ACLC
        let ncr = iokit.notChargingReasonRaw != 0
            ? iokit.notChargingReasonRaw
            : (smcSensors.notChargingReasonCHNC ?? 0)
        let reasons = IOKitBatteryReader.decodeNotChargingReasons(ncr)
        let isAdapterDisabled = smcSensors.isAdapterDisabledCHIE
            ?? smcSensors.isAdapterDisabledCH0I
            ?? false
        let isChargingInhibited: Bool = {
            if let smcInhibit = smcController.readChargingInhibited() {
                return smcInhibit
            }
            return (ncr & 0x0123_0000) != 0
        }()

        let charger = ChargerStatusMetrics(
            notChargingReasonRaw: ncr,
            notChargingReasons: reasons,
            slowChargingReasonRaw: iokit.slowChargingReasonRaw,
            isChargingInhibited: isChargingInhibited,
            isAdapterDisabled: isAdapterDisabled,
            hardwareChargeLimitPercent: smcSensors.hardwareChargeLimitPercent,
            magSafeLEDState: smcSensors.magSafeLEDState ?? .auto
        )

        return BatteryTelemetrySnapshot(
            timestamp: Date(),
            stateOfCharge: iokit.stateOfCharge,
            exactStateOfCharge: iokit.exactStateOfCharge,
            isExternalConnected: iokit.isExternalConnected,
            isCharging: iokit.isCharging,
            isFullyCharged: iokit.isFullyCharged,
            timeRemainingMinutes: iokit.timeRemainingMinutes,
            timeToFullMinutes: iokit.timeToFullMinutes,
            capacity: iokit.capacity,
            powerFlow: powerFlow,
            cells: cells,
            thermals: thermals,
            adapter: iokit.adapter,
            charger: charger,
            fan: smcSensors.fan,
            smcCapabilities: caps
        )
    }

    public func detectCapabilities() -> SMCCapabilities {
        smcController.capabilities()
    }

    public func sampleTopEnergyApps(limit: Int = 8, totalSystemWatts: Double, batteryRemainingWh: Double) -> [AppEnergyUsage] {
        energyMonitor.sampleTopEnergyApps(
            limit: limit,
            totalSystemWatts: totalSystemWatts,
            batteryRemainingWh: batteryRemainingWh
        )
    }

    public func detectConflicts() -> [ConflictItem] {
        conflictDetector.detectConflicts()
    }

    /// Direct read-only access to the raw AppleSMC sensor snapshot.
    public func readSMCSensors() -> SMCSensorSnapshot {
        smcReader.readAllSensors()
    }

    // MARK: - v2.0 Hardware Telemetry APIs

    public func readPowerRails() -> PowerRailBreakdown {
        let sysWatts = iokitReader.readBattery()?.telemetrySystemLoadWatts
        return powerRailReader.readPowerRails(systemTotalWatts: sysWatts)
    }

    public func readConnectedDevices() -> [ConnectedDeviceBattery] {
        connectedDevicesReader.readConnectedDevices()
    }

    public func readSleepForensics(forceRefresh: Bool = false) -> SleepForensicsReport {
        sleepForensicsReader.readSleepForensics(forceRefresh: forceRefresh)
    }

    public func currentChargerFingerprint(snapshot: BatteryTelemetrySnapshot? = nil) -> ChargerFingerprint? {
        let snap = snapshot ?? readSnapshot()
        return chargerStore.observe(snapshot: snap)
    }

    public func allSavedChargers() -> [ChargerFingerprint] {
        chargerStore.allChargers()
    }

    @discardableResult
    public func renameCharger(signature: String, name: String) -> ChargerFingerprint? {
        chargerStore.rename(signature: signature, name: name)
    }

    @discardableResult
    public func bindCharger(signature: String, profileID: UUID?) -> ChargerFingerprint? {
        chargerStore.bindProfile(signature: signature, profileID: profileID)
    }
}
