import Foundation
import SwiftUI
import AppKit
import Observation
import ServiceManagement
import BatteryBulletCore
import BatteryBulletHardware
import BatteryBulletIPC
import BatteryBulletIntelligence

// MARK: - Dashboard Navigation Tabs

public enum DashboardTab: String, CaseIterable, Identifiable, Sendable {
    case power
    case charge
    case profiles
    case longevity
    case system

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .power: return "Power Flow"
        case .charge: return "Charge & Hardware"
        case .profiles: return "Smart Profiles"
        case .longevity: return "Longevity & Health"
        case .system: return "System & Daemon"
        }
    }

    public var shortTitle: String {
        switch self {
        case .power: return "Power Flow"
        case .charge: return "Charge & HW"
        case .profiles: return "Profiles"
        case .longevity: return "Longevity"
        case .system: return "System"
        }
    }

    public var icon: String {
        switch self {
        case .power: return "bolt.horizontal.circle"
        case .charge: return "slider.horizontal.below.square.and.square.filled"
        case .profiles: return "sparkles.rectangle.stack"
        case .longevity: return "heart.text.square"
        case .system: return "cpu"
        }
    }

    public static func fromCLIArg(_ arg: String) -> DashboardTab? {
        switch arg.lowercased() {
        case "power", "powerflow", "flow": return .power
        case "charge", "hardware", "hw": return .charge
        case "profiles", "automation", "smart": return .profiles
        case "longevity", "health": return .longevity
        case "system", "daemon", "settings": return .system
        default: return nil
        }
    }
}

// MARK: - Live Rolling Sparkline Point

public struct LiveTelemetryPoint: Identifiable, Equatable, Sendable {
    public let id = UUID()
    public let index: Int
    public let timestamp: Date
    public let wallWatts: Double
    public let systemWatts: Double
    public let batteryWatts: Double
    public let tempC: Double
}

// MARK: - Inline Toast Notification

public struct BBToast: Identifiable, Equatable {
    public let id = UUID()
    public let message: String
    public let isError: Bool
    public let showsInstallAction: Bool

    public init(message: String, isError: Bool = false, showsInstallAction: Bool = false) {
        self.message = message
        self.isError = isError
        self.showsInstallAction = showsInstallAction
    }
}

// MARK: - Thread-Safe Background Poll State & Render Keys

private struct MenuBarRenderKey: Equatable, Sendable {
    let style: MenuBarStyle
    let soc: Int
    let wallTenthW: Int
    let sysTenthW: Int
    let batTenthW: Int
    let tempHalfC: Int
    let isExternal: Bool
    let isCharging: Bool
    let flowMode: PowerFlowMode
    let controlState: DaemonControlState
    let chargeLimit: Int
    let daemonReachable: Bool
}

private struct PollConfigSnapshot: Sendable {
    var isPopoverVisible: Bool = false
    var isDashboardVisible: Bool = false
    var isHUDVisible: Bool = false
    var selectedTab: DashboardTab = .power
    var menuBarStyle: MenuBarStyle = .precisionPill
    var autoSwitchProfiles: Bool = true
    var notificationPrefs: NotificationPreferences = .init()
    var policy: ChargePolicy = .init()
    var calibration: CalibrationState = .init()
    var fanControl: CoolChargeFanConfig = .init()
    var lowPowerPolicy: LowPowerModePolicy = .init()
    var profiles: [AutomationProfile] = []
    var isDemoMode: Bool = false
    var isSystemSleeping: Bool = false
    var commandEpoch: Int = 0

    var hasAnyVisibleSurface: Bool {
        isPopoverVisible || isDashboardVisible || isHUDVisible
    }
}

private struct BackgroundPollResult: Sendable {
    var hasRealHardware: Bool
    var snapshot: BatteryTelemetrySnapshot
    var daemonReachable: Bool
    var answeredLocally: Bool
    var daemonInstalled: Bool?
    var activeSocketPath: String?
    var daemonStatus: DaemonStatus?
    var commandEpoch: Int
    var powerRails: PowerRailBreakdown?
    var topEnergyApps: [AppEnergyUsage]?
    var sleepForensics: SleepForensicsReport?
    var connectedDevices: [ConnectedDeviceBattery]?
    var conflicts: [ConflictItem]?
    var currentCharger: ChargerFingerprint?
    var savedChargers: [ChargerFingerprint]?
    var currentWiFiSSID: String??
    var reloadedProfiles: [AutomationProfile]?
    var autoSwitchDecision: AutoSwitchDecision?
    var routineSlots: [RoutineSlot]?
    var routinePrediction: RoutinePrediction?
    var resistanceSamples: [InternalResistanceSample]?
    var resistanceInterpretation: String?
    var dailySummaries: [DailyHealthSummary]?
    var calibrationRecords: [CalibrationRecord]?
    var longevityReport: LongevityReport?
    var updatedMenuBarKey: MenuBarRenderKey?
    var didPowerSourceChange: Bool
    var shouldPublishToUI: Bool
}

// MARK: - Dedicated Off-Main `.utility` E-Core Telemetry Worker

/// Owns all background polling state and DispatchSourceTimer off `@MainActor`, ensuring
/// zero main-thread wakeups on idle ticks when nothing visible in the menu bar changed.
private final class TelemetryPollWorker: @unchecked Sendable {
    let telemetryQueue = DispatchQueue(label: "com.batterybullet.telemetry.poll", qos: .utility)

    let telemetryProvider: HardwareTelemetryProvider
    let ipcClient: BatteryBulletIPCClient
    let longevityStore: LongevityStore
    let longevityAnalyzer: LongevityAnalyzer
    let automationEngine: AutomationEngine
    let autoSwitchCoordinator: AutoSwitchCoordinator
    let routineTrainer: RoutineTrainer

    private let stateLock = NSLock()
    private var sharedConfig = PollConfigSnapshot()
    private var pollTimer: DispatchSourceTimer?
    private var currentPollInterval: TimeInterval = 0
    private var isPollInFlight: Bool = false

    // Cadence timestamps (strictly accessed on `telemetryQueue`)
    private var lastEnergyHogsAt: Date = .distantPast
    private var lastSleepForensicsAt: Date = .distantPast
    private var lastConnectedDevicesAt: Date = .distantPast
    private var lastConflictsAt: Date = .distantPast
    private var lastLongevityAt: Date = .distantPast
    private var lastAutomationEvalAt: Date = .distantPast
    private var lastDaemonInstalledCheckAt: Date = .distantPast
    private var lastNotificationEvalAt: Date = .distantPast
    private var cachedCapabilities: SMCCapabilities?
    private var lastPublishedMenuBarKey: MenuBarRenderKey?
    private var lastObservedExternalConnected: Bool?
    private var lastObservedAdapterWatts: Int = -1
    private var cachedTopAppsForNotifications: [AppEnergyUsage] = []
    private var cachedDevicesForNotifications: [ConnectedDeviceBattery] = []
    private var cachedChargerForNotifications: ChargerFingerprint?

    init(
        telemetryProvider: HardwareTelemetryProvider,
        ipcClient: BatteryBulletIPCClient,
        longevityStore: LongevityStore,
        longevityAnalyzer: LongevityAnalyzer,
        automationEngine: AutomationEngine,
        autoSwitchCoordinator: AutoSwitchCoordinator,
        routineTrainer: RoutineTrainer
    ) {
        self.telemetryProvider = telemetryProvider
        self.ipcClient = ipcClient
        self.longevityStore = longevityStore
        self.longevityAnalyzer = longevityAnalyzer
        self.automationEngine = automationEngine
        self.autoSwitchCoordinator = autoSwitchCoordinator
        self.routineTrainer = routineTrainer
    }

    deinit {
        stopTimer()
    }

    func updateConfig(_ update: (inout PollConfigSnapshot) -> Void) {
        stateLock.lock()
        update(&sharedConfig)
        stateLock.unlock()
    }

    func readConfig() -> PollConfigSnapshot {
        stateLock.lock()
        let copy = sharedConfig
        stateLock.unlock()
        return copy
    }

    func setCommandEpoch(_ epoch: Int) {
        stateLock.lock()
        if epoch > sharedConfig.commandEpoch {
            sharedConfig.commandEpoch = epoch
        }
        stateLock.unlock()
    }

    func readCommandEpoch() -> Int {
        stateLock.lock()
        let epoch = sharedConfig.commandEpoch
        stateLock.unlock()
        return epoch
    }

    func resetDashboardTabTimers() {
        telemetryQueue.async { [weak self] in
            guard let self else { return }
            self.lastEnergyHogsAt = .distantPast
            self.lastSleepForensicsAt = .distantPast
            self.lastLongevityAt = .distantPast
            if !self.readConfig().isPopoverVisible {
                self.lastConnectedDevicesAt = .distantPast
            }
        }
    }

    func stopTimer() {
        stateLock.lock()
        pollTimer?.cancel()
        pollTimer = nil
        currentPollInterval = 0
        stateLock.unlock()
    }

    func scheduleTimer(
        interval: TimeInterval,
        leeway: DispatchTimeInterval,
        forceReset: Bool,
        onTick: @escaping @Sendable () -> Void
    ) {
        stateLock.lock()
        if !forceReset, pollTimer != nil, abs(currentPollInterval - interval) < 0.05 {
            stateLock.unlock()
            return
        }
        pollTimer?.cancel()
        currentPollInterval = interval
        let timer = DispatchSource.makeTimerSource(queue: telemetryQueue)
        timer.schedule(deadline: .now() + interval, repeating: interval, leeway: leeway)
        timer.setEventHandler(handler: onTick)
        timer.resume()
        pollTimer = timer
        stateLock.unlock()
    }

    func dispatchPoll(
        forceDeep: Bool,
        tabTrigger: Bool,
        bypassChangeGate: Bool,
        delay: TimeInterval = 0,
        onDemoTick: @escaping @Sendable () -> Void,
        onResult: @escaping @Sendable (BackgroundPollResult) -> Void
    ) {
        let block: @Sendable () -> Void = { [weak self] in
            self?.runPoll(
                forceDeep: forceDeep,
                tabTrigger: tabTrigger,
                bypassChangeGate: bypassChangeGate,
                onDemoTick: onDemoTick,
                onResult: onResult
            )
        }
        if delay > 0 {
            telemetryQueue.asyncAfter(deadline: .now() + delay, execute: block)
        } else {
            telemetryQueue.async(execute: block)
        }
    }

    func runPoll(
        forceDeep: Bool,
        tabTrigger: Bool,
        bypassChangeGate: Bool,
        onDemoTick: @escaping @Sendable () -> Void,
        onResult: @escaping @Sendable (BackgroundPollResult) -> Void
    ) {
        let cfg = readConfig()
        guard !cfg.isSystemSleeping else { return }

        if cfg.isDemoMode {
            onDemoTick()
            return
        }

        stateLock.lock()
        if isPollInFlight && !forceDeep {
            stateLock.unlock()
            return
        }
        isPollInFlight = true
        stateLock.unlock()

        defer {
            stateLock.lock()
            isPollInFlight = false
            stateLock.unlock()
        }

        autoreleasepool {
            let now = Date()

            // 1. Lightweight core hardware snapshot + cached SMC capabilities
            var liveSnap = telemetryProvider.readSnapshot()
            let hasRealHardware = BatteryBulletViewModel.snapshotHasLiveHardware(liveSnap)
            if hasRealHardware {
                if cachedCapabilities == nil || forceDeep {
                    cachedCapabilities = telemetryProvider.detectCapabilities()
                }
                if liveSnap.smcCapabilities.detectedSMCKeys.isEmpty,
                   let caps = cachedCapabilities,
                   !caps.detectedSMCKeys.isEmpty {
                    liveSnap.smcCapabilities = caps
                }

                // Always record throttled 30s longevity sample & O(1) routine observation
                longevityStore.record(snapshot: liveSnap)
                routineTrainer.observe(snapshot: liveSnap)
            }

            let didPowerSourceChange =
                (lastObservedExternalConnected != nil && lastObservedExternalConnected != liveSnap.isExternalConnected) ||
                (lastObservedAdapterWatts != -1 && lastObservedAdapterWatts != liveSnap.adapter.ratedWatts)
            lastObservedExternalConnected = liveSnap.isExternalConnected
            lastObservedAdapterWatts = liveSnap.adapter.ratedWatts

            // 2. Query daemon (or macOS 27 native local fallback) in one Unix-socket round-trip.
            // Stamp the command epoch BEFORE `.getStatus` so any command issued while this poll
            // runs prevents stale status or auto-switch decisions from overwriting the user's choice.
            let pollCommandEpoch = readCommandEpoch()
            let ipcResult = ipcClient.sendWithMetadata(.getStatus, timeout: 1.2)
            let statusResp = ipcResult.response
            let answeredLocally = ipcResult.answeredLocally
            let reachable = statusResp.ok || ipcResult.daemonBusy
            let socketPath = answeredLocally ? nil : ipcClient.activeSocketPath
            let resolvedDaemonStatus: DaemonStatus? = statusResp.ok ? statusResp.status : nil

            let effectivePolicy = resolvedDaemonStatus?.activePolicy ?? cfg.policy
            let effectiveCalibration = resolvedDaemonStatus?.calibration ?? cfg.calibration
            let effectiveControlState: DaemonControlState = {
                if let st = resolvedDaemonStatus, (reachable || st.isConnectedToHardware) {
                    return st.controlState
                }
                return BatteryBulletViewModel.inferredControlState(
                    snapshot: liveSnap,
                    policy: effectivePolicy,
                    calibration: effectiveCalibration
                )
            }()

            var daemonInstalledUpdate: Bool? = nil
            if forceDeep || (cfg.isDashboardVisible && cfg.selectedTab == .system) || now.timeIntervalSince(lastDaemonInstalledCheckAt) >= 60.0 {
                lastDaemonInstalledCheckAt = now
                daemonInstalledUpdate = DaemonInstaller.isInstalled()
            }

            // 3. Surface- & tab-scoped expensive telemetry (ZERO unnecessary calls when hidden!)
            let isPowerTabVisible = cfg.isDashboardVisible && cfg.selectedTab == .power
            let isChargeTabVisible = cfg.isDashboardVisible && cfg.selectedTab == .charge
            let isProfilesTabVisible = cfg.isDashboardVisible && cfg.selectedTab == .profiles
            let isLongevityTabVisible = cfg.isDashboardVisible && cfg.selectedTab == .longevity
            let isSystemTabVisible = cfg.isDashboardVisible && cfg.selectedTab == .system

            var newRails: PowerRailBreakdown? = nil
            if hasRealHardware && (cfg.isHUDVisible || isPowerTabVisible) {
                newRails = telemetryProvider.readPowerRails()
            }

            var newTopApps: [AppEnergyUsage]? = nil
            if isPowerTabVisible && (forceDeep || tabTrigger || now.timeIntervalSince(lastEnergyHogsAt) >= 4.0) {
                lastEnergyHogsAt = now
                let remainingWh = Double(liveSnap.capacity.currentCapacityMah) * liveSnap.powerFlow.batteryVoltageVolts / 1000.0
                let apps = telemetryProvider.sampleTopEnergyApps(
                    limit: 8,
                    totalSystemWatts: max(4.0, liveSnap.powerFlow.systemLoadWatts),
                    batteryRemainingWh: max(5.0, remainingWh)
                )
                cachedTopAppsForNotifications = apps
                newTopApps = apps
            }

            var newSleepForensics: SleepForensicsReport? = nil
            if hasRealHardware && isPowerTabVisible && (forceDeep || now.timeIntervalSince(lastSleepForensicsAt) >= 120.0) {
                lastSleepForensicsAt = now
                newSleepForensics = telemetryProvider.readSleepForensics(forceRefresh: forceDeep)
            }

            var newDevices: [ConnectedDeviceBattery]? = nil
            if hasRealHardware && (cfg.isPopoverVisible || cfg.isDashboardVisible) && (forceDeep || now.timeIntervalSince(lastConnectedDevicesAt) >= 30.0) {
                lastConnectedDevicesAt = now
                let devs = telemetryProvider.readConnectedDevices()
                cachedDevicesForNotifications = devs
                newDevices = devs
            }

            var newConflicts: [ConflictItem]? = nil
            if (cfg.isPopoverVisible || isSystemTabVisible) && (forceDeep || now.timeIntervalSince(lastConflictsAt) >= 60.0) {
                lastConflictsAt = now
                newConflicts = telemetryProvider.detectConflicts()
            }

            // Chargers & Automation Profile auto-switch evaluation
            var newCurrentCharger: ChargerFingerprint? = nil
            var newSavedChargers: [ChargerFingerprint]? = nil
            var newWiFiSSID: String?? = nil
            var newProfiles: [AutomationProfile]? = nil
            var switchDecision: AutoSwitchDecision? = nil

            let automationInterval: TimeInterval = cfg.hasAnyVisibleSurface ? 15.0 : 60.0
            let shouldEvaluateAutomation =
                forceDeep ||
                didPowerSourceChange ||
                (isChargeTabVisible && now.timeIntervalSince(lastAutomationEvalAt) >= 10.0) ||
                (isProfilesTabVisible && now.timeIntervalSince(lastAutomationEvalAt) >= 10.0) ||
                (cfg.autoSwitchProfiles && now.timeIntervalSince(lastAutomationEvalAt) >= automationInterval)

            if shouldEvaluateAutomation && hasRealHardware {
                lastAutomationEvalAt = now
                let currentCh = telemetryProvider.currentChargerFingerprint(snapshot: liveSnap)
                cachedChargerForNotifications = currentCh
                newCurrentCharger = currentCh

                if isChargeTabVisible || isProfilesTabVisible || forceDeep {
                    newSavedChargers = telemetryProvider.allSavedChargers()
                }

                let activeProfiles: [AutomationProfile]
                if forceDeep {
                    let loaded = automationEngine.loadProfiles()
                    activeProfiles = loaded.isEmpty ? cfg.profiles : loaded
                    newProfiles = activeProfiles
                } else {
                    activeProfiles = cfg.profiles
                }

                if isProfilesTabVisible || forceDeep || activeProfiles.contains(where: { $0.isEnabled && $0.trigger.kind == .wifiSSID }) {
                    newWiFiSSID = .some(automationEngine.currentWiFiSSID())
                }

                let decision = autoSwitchCoordinator.evaluateSwitch(
                    engine: automationEngine,
                    profiles: activeProfiles,
                    snapshot: liveSnap,
                    currentPolicy: effectivePolicy,
                    charger: currentCh,
                    now: now
                )
                switchDecision = decision
            }

            // Longevity & Adaptive Routine Analytics (ONLY when Longevity or Profiles tab is open!)
            var newRoutineSlots: [RoutineSlot]? = nil
            var newRoutinePred: RoutinePrediction? = nil
            var newResistanceSamples: [InternalResistanceSample]? = nil
            var newResistanceInterp: String? = nil
            var newDailies: [DailyHealthSummary]? = nil
            var newCalRecords: [CalibrationRecord]? = nil
            var newLongevityReport: LongevityReport? = nil

            if (isLongevityTabVisible || isProfilesTabVisible) && (forceDeep || now.timeIntervalSince(lastLongevityAt) >= 60.0) {
                lastLongevityAt = now
                let recent = longevityStore.recentSamples(hours: 24)

                if hasRealHardware {
                    routineTrainer.observe(samples: recent)
                    newRoutineSlots = routineTrainer.routineSlots()
                    newRoutinePred = routineTrainer.predict(now: now)
                    newResistanceSamples = routineTrainer.resistanceSamples(limit: 40)
                    newResistanceInterp = routineTrainer.resistanceHealthInterpretation()
                }

                if isLongevityTabVisible || forceDeep {
                    let dailies = longevityStore.dailySummaries(days: 30)
                    let calRecords = longevityStore.calibrationRecords()
                    let analyzed = longevityAnalyzer.analyze(
                        snapshot: liveSnap,
                        samples: recent,
                        dailies: dailies,
                        calibrations: calRecords
                    )
                    newDailies = dailies.isEmpty ? BatteryBulletViewModel.synthesizedDailySummaries(for: liveSnap) : dailies
                    newCalRecords = calRecords
                    newLongevityReport = analyzed.recommendations.isEmpty
                        ? BatteryBulletViewModel.synthesizedLongevityReport(for: liveSnap)
                        : analyzed
                }
            }

            // Smart Native Notifications (rate-limited, zero-alloc fast-path when disabled)
            if hasRealHardware && cfg.notificationPrefs.enabled && (didPowerSourceChange || now.timeIntervalSince(lastNotificationEvalAt) >= 30.0) {
                lastNotificationEvalAt = now
                SmartNotificationManager.shared.evaluate(
                    snapshot: liveSnap,
                    hogs: cachedTopAppsForNotifications,
                    devices: cachedDevicesForNotifications,
                    prefs: cfg.notificationPrefs,
                    controlState: effectiveControlState,
                    matchedProfile: switchDecision?.match?.profile,
                    charger: cachedChargerForNotifications
                )
            }

            // 4. Menu-Bar-Only Visual Delta Gate: if NO surface is open and nothing visible in the
            // menu bar changed (and no auto-switch triggered), skip dispatching to @MainActor completely!
            let menuBarKey = MenuBarRenderKey(
                style: cfg.menuBarStyle,
                soc: liveSnap.stateOfCharge,
                wallTenthW: Int((liveSnap.powerFlow.wallInputWatts * 10.0).rounded()),
                sysTenthW: Int((liveSnap.powerFlow.systemLoadWatts * 10.0).rounded()),
                batTenthW: Int((liveSnap.powerFlow.batteryPowerWatts * 10.0).rounded()),
                tempHalfC: Int((liveSnap.thermals.batteryTempC * 2.0).rounded()),
                isExternal: liveSnap.isExternalConnected,
                isCharging: liveSnap.isCharging,
                flowMode: liveSnap.powerFlow.flowMode,
                controlState: effectiveControlState,
                chargeLimit: effectivePolicy.chargeLimit,
                daemonReachable: reachable
            )

            let menuBarChanged = (lastPublishedMenuBarKey != menuBarKey)
            let mustApplySwitch = (switchDecision?.shouldApply == true)
            let hasDeferredUIUpdates =
                newRails != nil ||
                newTopApps != nil ||
                newSleepForensics != nil ||
                newDevices != nil ||
                newConflicts != nil ||
                newCurrentCharger != nil ||
                newSavedChargers != nil ||
                newLongevityReport != nil ||
                newRoutinePred != nil ||
                daemonInstalledUpdate != nil

            let shouldPublish: Bool
            if cfg.hasAnyVisibleSurface {
                shouldPublish = true
            } else {
                shouldPublish = bypassChangeGate || menuBarChanged || didPowerSourceChange || mustApplySwitch || !hasRealHardware
            }

            if !shouldPublish && !hasDeferredUIUpdates {
                return
            }

            lastPublishedMenuBarKey = menuBarKey

            let result = BackgroundPollResult(
                hasRealHardware: hasRealHardware,
                snapshot: liveSnap,
                daemonReachable: reachable,
                answeredLocally: answeredLocally,
                daemonInstalled: daemonInstalledUpdate,
                activeSocketPath: socketPath,
                daemonStatus: resolvedDaemonStatus,
                commandEpoch: pollCommandEpoch,
                powerRails: newRails,
                topEnergyApps: newTopApps,
                sleepForensics: newSleepForensics,
                connectedDevices: newDevices,
                conflicts: newConflicts,
                currentCharger: newCurrentCharger,
                savedChargers: newSavedChargers,
                currentWiFiSSID: newWiFiSSID,
                reloadedProfiles: newProfiles,
                autoSwitchDecision: switchDecision,
                routineSlots: newRoutineSlots,
                routinePrediction: newRoutinePred,
                resistanceSamples: newResistanceSamples,
                resistanceInterpretation: newResistanceInterp,
                dailySummaries: newDailies,
                calibrationRecords: newCalRecords,
                longevityReport: newLongevityReport,
                updatedMenuBarKey: menuBarKey,
                didPowerSourceChange: didPowerSourceChange,
                shouldPublishToUI: shouldPublish
            )
            onResult(result)
        }
    }
}

// MARK: - Primary ViewModel

/// Views read this model through the Observation framework, so a change to one property
/// re-evaluates only the view bodies that read that property.
@MainActor
@Observable
public final class BatteryBulletViewModel {
    // Live Telemetry & Daemon State
    public var snapshot: BatteryTelemetrySnapshot = BatteryTelemetrySnapshot()
    public var daemonStatus: DaemonStatus = DaemonStatus()
    public var isDaemonReachable: Bool = false
    /// True when charge control is currently served in-process via macOS's built-in limiter (no daemon socket).
    public var isUsingLocalFallback: Bool = false
    /// True only when connected to a live `batterybulletd` Unix socket (not in-process local fallback).
    public var isDaemonSocketConnected: Bool { isDaemonReachable && !isUsingLocalFallback }
    public var isDaemonInstalled: Bool = DaemonInstaller.isInstalled()
    public var activeSocketPath: String? = nil

    // Editable local policy mirrors (synced to daemon / native fallback)
    public var policy: ChargePolicy = ChargePolicy()
    public var calibration: CalibrationState = CalibrationState()

    // Live Sparkline History (up to 120 samples when Dashboard open; trimmed to 30 when closed)
    public var liveSeries: [LiveTelemetryPoint] = []

    // Energy Hogs & Conflicts
    public var topEnergyApps: [AppEnergyUsage] = []
    public var conflicts: [ConflictItem] = []

    // v2.0 Hardware Telemetry (Apple Silicon Power Rails, Peripherals, Sleep Forensics, Chargers)
    public var powerRails: PowerRailBreakdown = .init()
    public var connectedDevices: [ConnectedDeviceBattery] = []
    public var sleepForensics: SleepForensicsReport = .init()
    public var currentCharger: ChargerFingerprint? = nil
    public var savedChargers: [ChargerFingerprint] = []

    // v2.0 Daemon Hardware Control (Cool-Charge Fan Curve & Auto Low Power Mode)
    public var fanControl: CoolChargeFanConfig = .init()
    public var fanOverrideActive: Bool = false
    public var lowPowerPolicy: LowPowerModePolicy = .init()
    public var lowPowerModeActive: Bool = false

    // Automation Profiles & True Auto-Switching
    public var profiles: [AutomationProfile] = []
    public var activeAutomationMatch: AutomationMatch? = nil
    public var currentWiFiSSID: String? = nil
    public var autoSwitchProfiles: Bool = true
    public var manualOverridePinned: Bool = false

    // v2.0 Adaptive Routine Trainer & Internal Resistance (mΩ)
    public var routinePrediction: RoutinePrediction = .init()
    public var routineSlots: [RoutineSlot] = []
    public var resistanceSamples: [InternalResistanceSample] = []
    public var resistanceInterpretation: String = "Collecting load-step impedance samples"

    // Longevity & Health
    public var longevityReport: LongevityReport = LongevityReport()
    public var dailySummaries: [DailyHealthSummary] = []
    public var calibrationRecords: [CalibrationRecord] = []

    // v2.0 App Preferences (Launch at Login, Floating HUD, Smart Notifications)
    public var launchAtLoginEnabled: Bool = false
    public var isPopoverVisible: Bool = false
    public var isDashboardVisible: Bool = false
    public var isHUDVisible: Bool = false
    public var hudHotkeyEnabled: Bool = true
    public var notificationPrefs: NotificationPreferences = .init()

    // UI Preferences & State
    public var appTheme: AppTheme = .systemSettings {
        didSet {
            if !suppressThemePersistence && oldValue != appTheme {
                UserDefaults.standard.set(appTheme.rawValue, forKey: Self.appThemeKey)
            }
        }
    }
    public var selectedTab: DashboardTab = .power {
        didSet {
            if oldValue != selectedTab && selectedTab == .power && isDashboardVisible {
                hydrateLiveSeriesFromIdleBuffer()
            }
            syncSharedPollConfig()
            if oldValue != selectedTab && isDashboardVisible {
                triggerTabScopedRefresh()
            }
        }
    }
    public var menuBarStyle: MenuBarStyle = .precisionPill {
        didSet {
            UserDefaults.standard.set(menuBarStyle.rawValue, forKey: "BatteryBullet.menuBarStyle")
            syncSharedPollConfig()
        }
    }
    public var toast: BBToast? = nil
    public var isBusyDaemonInstall: Bool = false
    public var isUIActive: Bool = false
    public var isDemoMode: Bool
    public var isUsingSampleFallback: Bool = false

    /// Callback hooked by App entry so `batterybullet://dashboard` opens the Dashboard window cleanly.
    @ObservationIgnored public var onOpenDashboardRequested: (() -> Void)?

    // Dependencies (all Sendable / thread-safe for off-main `.utility` polling)
    private let telemetryProvider = HardwareTelemetryProvider()
    private let ipcClient = BatteryBulletIPCClient()
    private let longevityStore = LongevityStore()
    private let longevityAnalyzer = LongevityAnalyzer()
    private let automationEngine = AutomationEngine()
    private let autoSwitchCoordinator = AutoSwitchCoordinator(cooldownSeconds: 60.0, isEnabled: true)
    private let routineTrainer = RoutineTrainer()
    private let worker: TelemetryPollWorker

    @ObservationIgnored private var isPollingStarted: Bool = false
    @ObservationIgnored private var isSystemSleeping: Bool = false

    // Daemon commands run on this serial queue so a slow reply never freezes the interface, and so
    // commands still reach the daemon in the order they were issued.
    private let commandQueue = DispatchQueue(label: "com.batterybullet.daemon.commands", qos: .userInitiated)
    @ObservationIgnored private var commandsInFlight: Int = 0
    @ObservationIgnored private var latestCommandID: Int = 0
    @ObservationIgnored private var suppressThemePersistence: Bool = false

    // Idle sparkline ring buffer (keeps max 30 pts without firing SwiftUI redraws while hidden)
    @ObservationIgnored private var idleSeriesBuffer: [LiveTelemetryPoint] = []
    @ObservationIgnored private var sampleCounter: Int = 0
    @ObservationIgnored nonisolated(unsafe) private var toastDismissTask: Task<Void, Never>?
    @ObservationIgnored nonisolated(unsafe) private var sleepObserver: NSObjectProtocol?
    @ObservationIgnored nonisolated(unsafe) private var wakeObserver: NSObjectProtocol?

    private static let appThemeKey = "BatteryBullet.appTheme"
    private static let autoSwitchKey = "BatteryBullet.v2.autoSwitchProfiles"
    private static let hudHotkeyKey = "BatteryBullet.v2.hudHotkeyEnabled"
    private static let notificationPrefsKey = "BatteryBullet.v2.notificationPrefs"

    public init(
        demoMode: Bool = false,
        initialTab: DashboardTab = .power,
        startPolling: Bool = true,
        initialTheme: AppTheme? = nil
    ) {
        self.isDemoMode = demoMode
        self.worker = TelemetryPollWorker(
            telemetryProvider: telemetryProvider,
            ipcClient: ipcClient,
            longevityStore: longevityStore,
            longevityAnalyzer: longevityAnalyzer,
            automationEngine: automationEngine,
            autoSwitchCoordinator: autoSwitchCoordinator,
            routineTrainer: routineTrainer
        )
        // Set once every stored property exists: the observer on `selectedTab` talks to the worker.
        self.selectedTab = initialTab

        // Without the daemon, drive macOS's own charge limit directly (works on macOS 27, no root).
        if !demoMode {
            BatteryBulletIPCClient.localFallback = { LocalNativeControl.shared.handle($0) }
        }

        // Restore saved UI preferences (CLI `initialTheme` overrides without overwriting UserDefaults)
        let defaults = UserDefaults.standard
        self.suppressThemePersistence = true
        if let explicitTheme = initialTheme {
            self.appTheme = explicitTheme
        } else if let savedTheme = defaults.string(forKey: Self.appThemeKey),
                  let parsedTheme = AppTheme(rawValue: savedTheme) {
            self.appTheme = parsedTheme
        } else {
            self.appTheme = .systemSettings
        }
        self.suppressThemePersistence = false

        if let savedStyle = defaults.string(forKey: "BatteryBullet.menuBarStyle"),
           let parsed = MenuBarStyle(rawValue: savedStyle) {
            self.menuBarStyle = parsed
        }
        if defaults.object(forKey: Self.autoSwitchKey) != nil {
            self.autoSwitchProfiles = defaults.bool(forKey: Self.autoSwitchKey)
        }
        self.autoSwitchCoordinator.isEnabled = self.autoSwitchProfiles

        if defaults.object(forKey: Self.hudHotkeyKey) != nil {
            self.hudHotkeyEnabled = defaults.bool(forKey: Self.hudHotkeyKey)
        }
        if let data = defaults.data(forKey: Self.notificationPrefsKey),
           let decoded = try? JSONDecoder().decode(NotificationPreferences.self, from: data) {
            self.notificationPrefs = decoded
        }

        self.launchAtLoginEnabled = (SMAppService.mainApp.status == .enabled)

        // Keep HUD visibility state synchronized
        FloatingHUDController.shared.onVisibilityChanged = { [weak self] visible in
            self?.setHUDVisible(visible)
        }
        self.isHUDVisible = FloatingHUDController.shared.isVisible
        self.isUIActive = self.isPopoverVisible || self.isDashboardVisible || self.isHUDVisible

        // Load initial profiles once from disk
        let loaded = automationEngine.loadProfiles()
        self.profiles = loaded.isEmpty ? Self.fallbackDefaultProfiles() : loaded

        syncSharedPollConfig()
        registerSleepWakeObservers()

        if demoMode {
            populateRichSampleData(preserveLiveIfPresent: false)
        } else if !startPolling {
            // Headless synchronous render mode (e.g. SnapshotRenderer without demoMode)
            let snap = telemetryProvider.readSnapshot()
            if Self.snapshotHasLiveHardware(snap) {
                self.snapshot = snap
                self.powerRails = telemetryProvider.readPowerRails()
                self.connectedDevices = telemetryProvider.readConnectedDevices()
                self.sleepForensics = telemetryProvider.readSleepForensics()
                self.currentCharger = telemetryProvider.currentChargerFingerprint(snapshot: snap)
                self.savedChargers = telemetryProvider.allSavedChargers()
                self.dailySummaries = longevityStore.dailySummaries(days: 30)
                self.calibrationRecords = longevityStore.calibrationRecords()
                self.longevityReport = longevityAnalyzer.analyze(
                    snapshot: snap,
                    samples: longevityStore.recentSamples(hours: 24),
                    dailies: self.dailySummaries,
                    calibrations: self.calibrationRecords
                )
            } else {
                populateRichSampleData(preserveLiveIfPresent: true)
                self.isUsingSampleFallback = true
            }
        } else {
            // Ultra-lightweight menu-bar bootstrap off the main thread (0 subprocesses!)
            dispatchPoll(forceDeep: false, bypassChangeGate: true)
        }

        if startPolling {
            startAdaptivePolling()
        }
    }

    deinit {
        worker.stopTimer()
        toastDismissTask?.cancel()
        if let sleepObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(sleepObserver)
        }
        if let wakeObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver)
        }
    }

    // MARK: - Surface Visibility & Tab Lifecycle Hooks

    public func setDashboardVisible(_ visible: Bool) {
        let wasVisible = isDashboardVisible
        if isDashboardVisible != visible {
            isDashboardVisible = visible
        }
        recomputeUIActivityAndReschedule()

        if visible && !wasVisible {
            // Hydrate live oscilloscope from compact idle ring buffer before fresh tick arrives
            hydrateLiveSeriesFromIdleBuffer()
            dispatchPoll(forceDeep: false, tabTrigger: true, bypassChangeGate: true)
        } else if !visible && wasVisible {
            releaseTransientDashboardMemory()
        }
    }

    public func setPopoverVisible(_ visible: Bool) {
        let wasVisible = isPopoverVisible
        if isPopoverVisible != visible {
            isPopoverVisible = visible
        }
        recomputeUIActivityAndReschedule()

        if visible && !wasVisible {
            dispatchPoll(forceDeep: false, tabTrigger: true, bypassChangeGate: true)
        }
    }

    public func setHUDVisible(_ visible: Bool) {
        let wasVisible = isHUDVisible
        if isHUDVisible != visible {
            isHUDVisible = visible
        }
        recomputeUIActivityAndReschedule()

        if visible && !wasVisible {
            dispatchPoll(forceDeep: false, tabTrigger: true, bypassChangeGate: true)
        }
    }

    public func setActiveDashboardTab(_ tab: DashboardTab) {
        if selectedTab != tab {
            selectedTab = tab
        } else if isDashboardVisible {
            triggerTabScopedRefresh()
        }
    }

    public func setAppTheme(_ theme: AppTheme) {
        if appTheme != theme {
            appTheme = theme
        }
        UserDefaults.standard.set(theme.rawValue, forKey: Self.appThemeKey)
    }

    private func triggerTabScopedRefresh() {
        guard !isDemoMode else { return }
        dispatchPoll(forceDeep: false, tabTrigger: true, bypassChangeGate: true)
    }

    private func recomputeUIActivityAndReschedule() {
        let active = isPopoverVisible || isDashboardVisible || isHUDVisible
        if isUIActive != active {
            isUIActive = active
        }
        syncSharedPollConfig()
        if isPollingStarted {
            schedulePollTimer(forceReset: false)
        }
    }

    /// Releases transient Dashboard-only arrays when the Dashboard window closes so RSS returns to ~18-25 MB.
    private func releaseTransientDashboardMemory() {
        if !topEnergyApps.isEmpty {
            topEnergyApps = []
        }
        if liveSeries.count > 30 {
            let tail = Array(liveSeries.suffix(30))
            idleSeriesBuffer = tail
            liveSeries = tail
        } else if !liveSeries.isEmpty {
            idleSeriesBuffer = liveSeries
        }
        if !sleepForensics.sessions.isEmpty || !sleepForensics.activeAssertions.isEmpty {
            sleepForensics = SleepForensicsReport()
        }
        if !dailySummaries.isEmpty {
            dailySummaries = []
        }
        if !resistanceSamples.isEmpty {
            resistanceSamples = []
        }
        if !isPopoverVisible && !connectedDevices.isEmpty {
            connectedDevices = []
        }

        // Reset tab-scoped timestamps so next Dashboard open refreshes fresh data immediately
        worker.resetDashboardTabTimers()
    }

    // MARK: - Sleep / Wake Pause

    private func registerSleepWakeObservers() {
        let nc = NSWorkspace.shared.notificationCenter
        sleepObserver = nc.addObserver(
            forName: NSWorkspace.willSleepNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.isSystemSleeping = true
                self.syncSharedPollConfig()
                self.pausePollTimer()
            }
        }

        wakeObserver = nc.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.isSystemSleeping = false
                self.syncSharedPollConfig()
                if self.isPollingStarted {
                    self.schedulePollTimer(forceReset: true)
                    self.dispatchPoll(forceDeep: false, tabTrigger: false, bypassChangeGate: true, delay: 0.5)
                }
            }
        }
    }

    // MARK: - Visibility-Driven Adaptive DispatchSourceTimer (2.5s active, 10s AC / 15s Battery idle)

    public func startAdaptivePolling() {
        isPollingStarted = true
        schedulePollTimer(forceReset: true)
    }

    private func pausePollTimer() {
        worker.stopTimer()
    }

    private func desiredPollSchedule() -> (interval: TimeInterval, leeway: DispatchTimeInterval) {
        if isPopoverVisible || isDashboardVisible || isHUDVisible {
            return (2.5, .milliseconds(300))
        }
        if !snapshot.isExternalConnected {
            return (15.0, .seconds(2))
        }
        return (10.0, .seconds(2))
    }

    private func schedulePollTimer(forceReset: Bool) {
        guard !isSystemSleeping else {
            pausePollTimer()
            return
        }

        let (targetInterval, leeway) = desiredPollSchedule()
        worker.scheduleTimer(interval: targetInterval, leeway: leeway, forceReset: forceReset) { [weak self] in
            self?.worker.runPoll(
                forceDeep: false,
                tabTrigger: false,
                bypassChangeGate: false,
                onDemoTick: { [weak self] in
                    Task { @MainActor [weak self] in
                        self?.advanceDemoTelemetry()
                    }
                },
                onResult: { [weak self] result in
                    Task { @MainActor [weak self] in
                        self?.applyBackgroundPollResult(result)
                    }
                }
            )
        }
    }

    public func refreshNow(forceDeep: Bool = true) {
        if isDemoMode {
            advanceDemoTelemetry()
            return
        }
        syncSharedPollConfig()
        dispatchPoll(forceDeep: forceDeep, tabTrigger: forceDeep, bypassChangeGate: true)
    }

    private func dispatchPoll(
        forceDeep: Bool,
        tabTrigger: Bool = false,
        bypassChangeGate: Bool = false,
        delay: TimeInterval = 0
    ) {
        syncSharedPollConfig()
        worker.dispatchPoll(
            forceDeep: forceDeep,
            tabTrigger: tabTrigger,
            bypassChangeGate: bypassChangeGate,
            delay: delay,
            onDemoTick: { [weak self] in
                Task { @MainActor [weak self] in
                    self?.advanceDemoTelemetry()
                }
            },
            onResult: { [weak self] result in
                Task { @MainActor [weak self] in
                    self?.applyBackgroundPollResult(result)
                }
            }
        )
    }

    private func syncSharedPollConfig() {
        let popover = isPopoverVisible
        let dashboard = isDashboardVisible
        let hud = isHUDVisible
        let tab = selectedTab
        let style = menuBarStyle
        let autoSwitch = autoSwitchProfiles
        let notifPrefs = notificationPrefs
        let pol = policy
        let cal = calibration
        let fan = fanControl
        let lpm = lowPowerPolicy
        let profs = profiles
        let demo = isDemoMode
        let sleeping = isSystemSleeping
        let cmdEpoch = latestCommandID

        worker.updateConfig { cfg in
            cfg.isPopoverVisible = popover
            cfg.isDashboardVisible = dashboard
            cfg.isHUDVisible = hud
            cfg.selectedTab = tab
            cfg.menuBarStyle = style
            cfg.autoSwitchProfiles = autoSwitch
            cfg.notificationPrefs = notifPrefs
            cfg.policy = pol
            cfg.calibration = cal
            cfg.fanControl = fan
            cfg.lowPowerPolicy = lpm
            cfg.profiles = profs
            cfg.isDemoMode = demo
            cfg.isSystemSleeping = sleeping
            if cmdEpoch > cfg.commandEpoch {
                cfg.commandEpoch = cmdEpoch
            }
        }
    }

    // MARK: - Equatable Change-Gated UI Application on @MainActor

    private func applyDaemonStatusFields(_ status: DaemonStatus) {
        if !Self.daemonStatusesVisuallyEqual(self.daemonStatus, status) {
            self.daemonStatus = status
        }
        if self.policy != status.activePolicy {
            self.policy = status.activePolicy
        }
        if self.calibration != status.calibration {
            self.calibration = status.calibration
        }
        if self.fanControl != status.fanControl {
            self.fanControl = status.fanControl
        }
        if self.fanOverrideActive != status.fanOverrideActive {
            self.fanOverrideActive = status.fanOverrideActive
        }
        if self.lowPowerPolicy != status.lowPowerPolicy {
            self.lowPowerPolicy = status.lowPowerPolicy
        }
        if self.lowPowerModeActive != status.lowPowerModeActive {
            self.lowPowerModeActive = status.lowPowerModeActive
        }
    }

    private func applyBackgroundPollResult(_ res: BackgroundPollResult) {
        if res.hasRealHardware {
            if !Self.snapshotsVisuallyEqual(self.snapshot, res.snapshot) {
                self.snapshot = res.snapshot
            }
            if self.isUsingSampleFallback {
                self.isUsingSampleFallback = false
            }
            appendLivePoint(from: res.snapshot)
        } else {
            if !isUsingSampleFallback {
                populateRichSampleData(preserveLiveIfPresent: true)
                isUsingSampleFallback = true
            } else if isUIActive {
                advanceDemoTelemetry()
            }
        }

        if let installed = res.daemonInstalled, self.isDaemonInstalled != installed {
            self.isDaemonInstalled = installed
        }

        // Ignore stale daemon state & auto-switch decisions if a command is in flight OR was
        // issued after this poll captured its pre-`.getStatus` epoch.
        let pollPredatesCommand = (commandsInFlight > 0) || (res.commandEpoch < latestCommandID)

        if !pollPredatesCommand {
            if self.isDaemonReachable != res.daemonReachable {
                self.isDaemonReachable = res.daemonReachable
            }
            if self.isUsingLocalFallback != res.answeredLocally {
                self.isUsingLocalFallback = res.answeredLocally
            }
            if self.activeSocketPath != res.activeSocketPath {
                self.activeSocketPath = res.activeSocketPath
            }
        }

        if pollPredatesCommand {
            // A command was issued during or after this poll started; leave the newer choice on screen.
        } else if let status = res.daemonStatus {
            applyDaemonStatusFields(status)
        } else {
            var localStatus = daemonStatus
            localStatus.isConnectedToHardware = res.hasRealHardware
            localStatus.smcCapabilities = snapshot.smcCapabilities
            localStatus.activePolicy = policy
            localStatus.calibration = calibration
            localStatus.controlState = inferredControlState()
            localStatus.latestTelemetry = snapshot
            localStatus.fanControl = fanControl
            localStatus.lowPowerPolicy = lowPowerPolicy
            if !Self.daemonStatusesVisuallyEqual(self.daemonStatus, localStatus) {
                self.daemonStatus = localStatus
            }
        }

        if let rails = res.powerRails, !Self.powerRailsVisuallyEqual(self.powerRails, rails) {
            self.powerRails = rails
        }
        if let apps = res.topEnergyApps {
            if !apps.isEmpty {
                if self.topEnergyApps != apps { self.topEnergyApps = apps }
            } else if !res.hasRealHardware && self.topEnergyApps.isEmpty {
                self.topEnergyApps = Self.sampleEnergyApps()
            }
        }
        if let sf = res.sleepForensics, !Self.sleepForensicsVisuallyEqual(self.sleepForensics, sf) {
            self.sleepForensics = sf
        }
        if let devs = res.connectedDevices, self.connectedDevices != devs {
            self.connectedDevices = devs
        }
        if let conflicts = res.conflicts, self.conflicts != conflicts {
            self.conflicts = conflicts
        }
        if let curCharger = res.currentCharger, self.currentCharger != curCharger {
            self.currentCharger = curCharger
        } else if res.hasRealHardware && !res.snapshot.isExternalConnected && self.currentCharger != nil {
            self.currentCharger = nil
        }
        if let saved = res.savedChargers, self.savedChargers != saved {
            self.savedChargers = saved
        }
        if let ssidWrap = res.currentWiFiSSID, self.currentWiFiSSID != ssidWrap {
            self.currentWiFiSSID = ssidWrap
        }
        if let reloadedProfiles = res.reloadedProfiles, self.profiles != reloadedProfiles {
            self.profiles = reloadedProfiles
        }
        if let decision = res.autoSwitchDecision, !pollPredatesCommand {
            if self.activeAutomationMatch != decision.match {
                self.activeAutomationMatch = decision.match
            }
            if self.manualOverridePinned != decision.isManualOverridePinned {
                self.manualOverridePinned = decision.isManualOverridePinned
            }
            if decision.shouldApply, let newPolicy = decision.appliedPolicy, let matched = decision.match {
                self.policy = newPolicy
                executeDaemonCommand(.setPolicy(newPolicy), label: "Auto-switched → \(matched.profile.name)")
            }
        }
        if let slots = res.routineSlots, self.routineSlots != slots {
            self.routineSlots = slots
        }
        if let pred = res.routinePrediction, self.routinePrediction != pred {
            self.routinePrediction = pred
        }
        if let rSamples = res.resistanceSamples, self.resistanceSamples != rSamples {
            self.resistanceSamples = rSamples
        }
        if let rInterp = res.resistanceInterpretation, self.resistanceInterpretation != rInterp {
            self.resistanceInterpretation = rInterp
        }
        if let dailies = res.dailySummaries, self.dailySummaries != dailies {
            self.dailySummaries = dailies
        }
        if let cals = res.calibrationRecords, self.calibrationRecords != cals {
            self.calibrationRecords = cals
        }
        if let report = res.longevityReport, self.longevityReport != report {
            self.longevityReport = report
        }

        // Reschedule idle timer if AC <-> Battery changed while hidden (10s AC <-> 15s Battery)
        if res.didPowerSourceChange && !isUIActive && isPollingStarted {
            schedulePollTimer(forceReset: false)
        }
        syncSharedPollConfig()
    }

    // MARK: - Visual Equality Comparators (Prevent Spurious SwiftUI View Re-Diffs)

    private static func snapshotsVisuallyEqual(_ a: BatteryTelemetrySnapshot, _ b: BatteryTelemetrySnapshot) -> Bool {
        a.stateOfCharge == b.stateOfCharge &&
        Int((a.exactStateOfCharge * 10.0).rounded()) == Int((b.exactStateOfCharge * 10.0).rounded()) &&
        a.isExternalConnected == b.isExternalConnected &&
        a.isCharging == b.isCharging &&
        a.isFullyCharged == b.isFullyCharged &&
        a.timeRemainingMinutes == b.timeRemainingMinutes &&
        a.timeToFullMinutes == b.timeToFullMinutes &&
        a.capacity == b.capacity &&
        a.cells == b.cells &&
        Int((a.thermals.batteryTempC * 10.0).rounded()) == Int((b.thermals.batteryTempC * 10.0).rounded()) &&
        Int((a.powerFlow.wallInputWatts * 20.0).rounded()) == Int((b.powerFlow.wallInputWatts * 20.0).rounded()) &&
        Int((a.powerFlow.systemLoadWatts * 20.0).rounded()) == Int((b.powerFlow.systemLoadWatts * 20.0).rounded()) &&
        Int((a.powerFlow.batteryPowerWatts * 20.0).rounded()) == Int((b.powerFlow.batteryPowerWatts * 20.0).rounded()) &&
        Int((a.powerFlow.inputVoltageVolts * 20.0).rounded()) == Int((b.powerFlow.inputVoltageVolts * 20.0).rounded()) &&
        Int((a.powerFlow.batteryVoltageVolts * 100.0).rounded()) == Int((b.powerFlow.batteryVoltageVolts * 100.0).rounded()) &&
        a.adapter == b.adapter &&
        a.charger == b.charger &&
        Int((a.fan.rpmActual / 25.0).rounded()) == Int((b.fan.rpmActual / 25.0).rounded()) &&
        a.smcCapabilities == b.smcCapabilities
    }

    private static func powerRailsVisuallyEqual(_ a: PowerRailBreakdown, _ b: PowerRailBreakdown) -> Bool {
        a.source == b.source &&
        Int((a.cpuWatts * 20.0).rounded()) == Int((b.cpuWatts * 20.0).rounded()) &&
        Int((a.gpuWatts * 20.0).rounded()) == Int((b.gpuWatts * 20.0).rounded()) &&
        Int((a.aneWatts * 20.0).rounded()) == Int((b.aneWatts * 20.0).rounded()) &&
        Int((a.dramWatts * 20.0).rounded()) == Int((b.dramWatts * 20.0).rounded()) &&
        Int((a.otherWatts * 20.0).rounded()) == Int((b.otherWatts * 20.0).rounded()) &&
        Int((a.totalWatts * 20.0).rounded()) == Int((b.totalWatts * 20.0).rounded())
    }

    private static func daemonStatusesVisuallyEqual(_ a: DaemonStatus, _ b: DaemonStatus) -> Bool {
        a.daemonVersion == b.daemonVersion &&
        a.isRunningAsRoot == b.isRunningAsRoot &&
        a.isConnectedToHardware == b.isConnectedToHardware &&
        a.controlState == b.controlState &&
        a.activePolicy == b.activePolicy &&
        a.calibration == b.calibration &&
        a.lastHardwareAction == b.lastHardwareAction &&
        a.lastError == b.lastError &&
        a.smcCapabilities == b.smcCapabilities &&
        a.fanControl == b.fanControl &&
        a.fanOverrideActive == b.fanOverrideActive &&
        a.lowPowerPolicy == b.lowPowerPolicy &&
        a.lowPowerModeActive == b.lowPowerModeActive
    }

    private static func sleepForensicsVisuallyEqual(_ a: SleepForensicsReport, _ b: SleepForensicsReport) -> Bool {
        a.totalDarkWakes24h == b.totalDarkWakes24h &&
        a.totalPercentLostAsleep24h == b.totalPercentLostAsleep24h &&
        a.topWakeReason == b.topWakeReason &&
        a.sessions == b.sessions &&
        a.activeAssertions == b.activeAssertions
    }

    // MARK: - Computed Display Status

    public var effectiveControlState: DaemonControlState {
        if isDaemonReachable || daemonStatus.isConnectedToHardware {
            return daemonStatus.controlState
        }
        return inferredControlState()
    }

    private func inferredControlState() -> DaemonControlState {
        Self.inferredControlState(snapshot: snapshot, policy: policy, calibration: calibration)
    }

    nonisolated fileprivate static func inferredControlState(
        snapshot: BatteryTelemetrySnapshot,
        policy: ChargePolicy,
        calibration: CalibrationState
    ) -> DaemonControlState {
        if calibration.isRunning { return .calibrating }
        if policy.activeDischargeEnabled { return .discharging }
        if policy.manualChargePaused { return .manualPaused }
        if policy.heatProtection.enabled && snapshot.thermals.batteryTempC >= policy.heatProtection.maxTempC {
            return .heatPaused
        }
        if !snapshot.isExternalConnected { return .onBattery }
        if policy.topUpActive { return .toppingUp }
        if snapshot.powerFlow.flowMode == .directWallBypass {
            if policy.sailing.enabled && snapshot.stateOfCharge < policy.chargeLimit && snapshot.stateOfCharge >= policy.sailingFloorPercent {
                return .sailingDrifting
            }
            return .holdingAtLimit
        }
        if snapshot.isCharging { return .chargingToLimit }
        return .holdingAtLimit
    }

    public var statusBadgeText: String {
        switch effectiveControlState {
        case .holdingAtLimit: return "WALL BYPASS"
        case .sailingDrifting: return "SAILING"
        case .chargingToLimit: return "CHARGING"
        case .toppingUp: return "TOP-UP 100%"
        case .discharging: return "DISCHARGING"
        case .heatPaused: return "HEAT GUARD"
        case .manualPaused: return "PAUSED"
        case .calibrating: return "CALIBRATING"
        case .onBattery: return "ON BATTERY"
        case .monitoringOnly:
            return snapshot.powerFlow.flowMode.displayLabel
        }
    }

    public var statusBadgeColor: Color {
        if effectiveControlState == .monitoringOnly {
            return BBColors.color(for: snapshot.powerFlow.flowMode)
        }
        return BBColors.color(for: effectiveControlState)
    }

    public var activeProfileDisplayName: String {
        activeAutomationMatch?.profile.name ?? policy.activeProfileName ?? "Precision Desk"
    }

    // MARK: - Daemon Commands & URL Scheme Handling

    public func handleIncomingURL(_ url: URL) {
        guard let route = URLSchemeRouter.parseRoute(url: url) else {
            showToast("Unrecognized URL action: \(url.absoluteString)", isError: true)
            return
        }
        switch route {
        case .appAction(let action):
            switch action {
            case .toggleHUD:
                toggleFloatingHUD()
            case .showHUD:
                FloatingHUDController.shared.show(viewModel: self)
                setHUDVisible(true)
            case .hideHUD:
                FloatingHUDController.shared.hide()
                setHUDVisible(false)
            case .openDashboard:
                onOpenDashboardRequested?()
            }
        case .daemonCommand(let command):
            executeDaemonCommand(command, label: "Shortcut \(url.host ?? "command")")
        }
    }

    public func setChargeLimit(_ limit: Int, isManualUserAction: Bool = true) {
        let clamped = min(100, max(20, limit))
        policy.chargeLimit = clamped
        policy.topUpActive = false
        if isManualUserAction && autoSwitchProfiles {
            autoSwitchCoordinator.pinManualOverride()
            manualOverridePinned = true
        }
        syncSharedPollConfig()
        executeDaemonCommand(.setLimit(clamped), label: "Charge limit → \(clamped)%")
    }

    public func nudgeChargeLimit(by delta: Int) {
        setChargeLimit(policy.chargeLimit + delta, isManualUserAction: true)
    }

    public func setAutoSwitchEnabled(_ enabled: Bool) {
        autoSwitchProfiles = enabled
        autoSwitchCoordinator.isEnabled = enabled
        UserDefaults.standard.set(enabled, forKey: Self.autoSwitchKey)
        syncSharedPollConfig()
        if enabled && !manualOverridePinned {
            refreshNow(forceDeep: true)
        }
        showToast(enabled ? "Smart Profile auto-switching enabled" : "Smart Profile auto-switching paused")
    }

    public func resumeAutoSwitch() {
        autoSwitchCoordinator.unpinManualOverride()
        manualOverridePinned = false
        if let match = activeAutomationMatch {
            applyProfileImmediately(match.profile, clearManualPin: true)
        } else {
            showToast("Manual pin cleared · Auto-switching resumed")
        }
    }

    public func setSailing(enabled: Bool, dropPercent: Int) {
        let clampedDrop = min(30, max(1, dropPercent))
        policy.sailing = SailingConfig(enabled: enabled, dropPercent: clampedDrop)
        syncSharedPollConfig()
        executeDaemonCommand(
            .setSailing(enabled: enabled, dropPercent: clampedDrop),
            label: enabled ? "Sailing band \(policy.sailingFloorPercent)%–\(policy.chargeLimit)%" : "Sailing disabled"
        )
    }

    public func setHeatProtection(enabled: Bool, maxTempC: Double, resumeTempC: Double) {
        let safeResume = min(maxTempC - 1.0, resumeTempC)
        policy.heatProtection = HeatProtectionConfig(enabled: enabled, maxTempC: maxTempC, resumeTempC: safeResume)
        syncSharedPollConfig()
        executeDaemonCommand(
            .setHeatProtection(enabled: enabled, maxTempC: maxTempC, resumeTempC: safeResume),
            label: enabled ? "Heat Guard ≤ \(Int(maxTempC))°C" : "Heat Guard paused"
        )
    }

    public func setFanControl(_ config: CoolChargeFanConfig) {
        fanControl = config
        syncSharedPollConfig()
        executeDaemonCommand(
            .setFanControl(config),
            label: config.enabled ? "Cool-Charge Fan → \(config.targetRPM) RPM @ \(Int(config.triggerTempC))°C" : "Cool-Charge Fan automatic"
        )
    }

    public func setLowPowerPolicy(_ newPolicy: LowPowerModePolicy) {
        lowPowerPolicy = newPolicy
        syncSharedPollConfig()
        executeDaemonCommand(
            .setLowPowerPolicy(newPolicy),
            label: newPolicy.autoEnableOnBattery
                ? "Auto Low Power Mode ≤ \(newPolicy.batteryThresholdPercent)%"
                : "Auto Low Power Mode disabled"
        )
    }

    public func renameCharger(signature: String, name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if isDemoMode {
            if currentCharger?.signature == signature {
                currentCharger?.customName = trimmed
            }
            if let idx = savedChargers.firstIndex(where: { $0.signature == signature }) {
                savedChargers[idx].customName = trimmed
            }
            showToast("Charger renamed → \(trimmed)")
            return
        }
        if let updated = telemetryProvider.renameCharger(signature: signature, name: trimmed) {
            currentCharger = updated
            savedChargers = telemetryProvider.allSavedChargers()
            showToast("Charger renamed → \(trimmed)")
        }
    }

    public func bindCharger(signature: String, profileID: UUID?) {
        if isDemoMode {
            if currentCharger?.signature == signature {
                currentCharger?.boundProfileID = profileID
            }
            if let idx = savedChargers.firstIndex(where: { $0.signature == signature }) {
                savedChargers[idx].boundProfileID = profileID
            }
            let profName = profiles.first(where: { $0.id == profileID })?.name
            showToast(profName.map { "Charger locked to \"\($0)\"" } ?? "Cleared charger profile lock")
            return
        }
        if let updated = telemetryProvider.bindCharger(signature: signature, profileID: profileID) {
            currentCharger = updated
            savedChargers = telemetryProvider.allSavedChargers()
            let profName = profiles.first(where: { $0.id == profileID })?.name
            showToast(profName.map { "Charger locked to \"\($0)\"" } ?? "Cleared charger profile lock")
            refreshNow(forceDeep: true)
        }
    }

    public func toggleFloatingHUD() {
        let visible = FloatingHUDController.shared.toggle(viewModel: self)
        setHUDVisible(visible)
    }

    public func setHUDHotkeyEnabled(_ enabled: Bool) {
        hudHotkeyEnabled = enabled
        UserDefaults.standard.set(enabled, forKey: Self.hudHotkeyKey)
        if enabled {
            FloatingHUDController.shared.registerGlobalHotkey { [weak self] in
                self?.toggleFloatingHUD()
            }
            showToast("Global HUD hotkey ⌘⇧B enabled")
        } else {
            FloatingHUDController.shared.unregisterGlobalHotkey()
            showToast("Global HUD hotkey disabled")
        }
    }

    public func setLaunchAtLogin(_ enabled: Bool) {
        if isDemoMode {
            launchAtLoginEnabled = enabled
            showToast(enabled ? "Launch at Login enabled" : "Launch at Login disabled")
            return
        }
        do {
            if enabled {
                try SMAppService.mainApp.register()
                launchAtLoginEnabled = true
                showToast("BatteryBullet will launch at login")
            } else {
                try SMAppService.mainApp.unregister()
                launchAtLoginEnabled = false
                showToast("Launch at Login disabled")
            }
        } catch {
            launchAtLoginEnabled = (SMAppService.mainApp.status == .enabled)
            showToast("Launch at Login requires running from /Applications/BatteryBullet.app", isError: true)
        }
    }

    public func updateNotificationPrefs(_ update: (inout NotificationPreferences) -> Void) {
        var next = notificationPrefs
        update(&next)
        notificationPrefs = next
        syncSharedPollConfig()
        if let encoded = try? JSONEncoder().encode(next) {
            UserDefaults.standard.set(encoded, forKey: Self.notificationPrefsKey)
        }
        if next.enabled {
            SmartNotificationManager.shared.requestAuthorizationIfNeeded()
        }
    }

    public func sendTestNotification() {
        SmartNotificationManager.shared.requestAuthorizationIfNeeded()
        SmartNotificationManager.shared.sendTestAlert()
        showToast("Test notification dispatched")
    }

    public func toggleTopUp() {
        let enable = !policy.topUpActive
        policy.topUpActive = enable
        if enable {
            policy.activeDischargeEnabled = false
            policy.manualChargePaused = false
        }
        syncSharedPollConfig()
        executeDaemonCommand(enable ? .startTopUp : .cancelTopUp, label: enable ? "Top-Up to 100% active" : "Top-Up cancelled")
    }

    public func toggleActiveDischarge(targetPercent: Int? = nil) {
        let enable = !policy.activeDischargeEnabled
        let safeTarget = max(15, targetPercent ?? policy.dischargeTargetPercent ?? max(20, policy.chargeLimit - 15))
        policy.activeDischargeEnabled = enable
        policy.dischargeTargetPercent = safeTarget
        if enable {
            policy.topUpActive = false
        }
        syncSharedPollConfig()
        executeDaemonCommand(
            enable ? .startDischarge(targetPercent: safeTarget) : .stopDischarge,
            label: enable ? "Discharging to \(safeTarget)%" : "Active discharge stopped"
        )
    }

    public func setDischargeTarget(_ target: Int) {
        let safeTarget = min(95, max(15, target))
        policy.dischargeTargetPercent = safeTarget
        syncSharedPollConfig()
        if policy.activeDischargeEnabled {
            executeDaemonCommand(.startDischarge(targetPercent: safeTarget), label: "Discharge target → \(safeTarget)%")
        }
    }

    public func toggleManualPause() {
        let next = !policy.manualChargePaused
        policy.manualChargePaused = next
        if next { policy.topUpActive = false }
        syncSharedPollConfig()
        executeDaemonCommand(.setManualPause(next), label: next ? "Charging paused" : "Charging resumed")
    }

    public func setMagSafeLED(_ mode: MagSafeLEDMode) {
        policy.magSafeLED = mode
        syncSharedPollConfig()
        executeDaemonCommand(.setMagSafeLED(mode), label: "MagSafe LED → \(mode.displayName)")
    }

    public func cycleMagSafeLED() {
        let all = MagSafeLEDMode.allCases
        let idx = all.firstIndex(of: policy.magSafeLED) ?? 0
        let next = all[(idx + 1) % all.count]
        setMagSafeLED(next)
    }

    public func startCalibration(lowTarget: Int = 15, holdMinutes: Int = 45, restMinutes: Int = 30) {
        let safeLow = max(15, min(30, lowTarget))
        calibration = CalibrationState(
            phase: .chargingToFull,
            startedAt: Date(),
            phaseStartedAt: Date(),
            lowTargetPercent: safeLow,
            holdMinutesAtFull: holdMinutes,
            restMinutesAtLow: restMinutes,
            progressPercent: 8,
            statusMessage: "Step 1/6 — Charging pack to 100% saturation"
        )
        syncSharedPollConfig()
        executeDaemonCommand(
            .startCalibration(lowTargetPercent: safeLow, holdMinutesAtFull: holdMinutes, restMinutesAtLow: restMinutes),
            label: "Guided calibration started"
        )
    }

    public func cancelCalibration() {
        calibration.phase = .cancelled
        calibration.progressPercent = 0
        calibration.statusMessage = "Calibration cancelled · normal policy restored"
        syncSharedPollConfig()
        executeDaemonCommand(.cancelCalibration, label: "Calibration cancelled")
    }

    public func updateSleepPolicy(_ update: (inout SleepPolicyConfig) -> Void) {
        update(&policy.sleepPolicy)
        syncSharedPollConfig()
        executeDaemonCommand(.setPolicy(policy), label: "Sleep & clamshell policy saved")
    }

    public func restoreDefaults() {
        policy = ChargePolicy()
        fanControl = CoolChargeFanConfig()
        lowPowerPolicy = LowPowerModePolicy()
        autoSwitchCoordinator.unpinManualOverride()
        manualOverridePinned = false
        syncSharedPollConfig()
        executeDaemonCommand(.restoreDefaults, label: "Restored factory charging defaults")
    }

    /// Sends a command to the daemon without blocking the main thread.
    ///
    /// Callers update their own state first (the new limit, the toggled switch), so the interface
    /// reflects the choice at once; the daemon's reply then confirms or corrects it.
    private func executeDaemonCommand(_ command: DaemonCommand, label: String) {
        if isDemoMode {
            showToast(label, isError: false)
            return
        }

        commandsInFlight += 1
        latestCommandID += 1
        let commandID = latestCommandID
        worker.setCommandEpoch(commandID)
        let client = ipcClient
        commandQueue.async { [weak self] in
            let result = client.sendWithMetadata(command, timeout: 8.0)
            Task { @MainActor [weak self] in
                self?.finishDaemonCommand(
                    result.response,
                    label: label,
                    commandID: commandID,
                    answeredLocally: result.answeredLocally,
                    daemonBusy: result.daemonBusy
                )
            }
        }
        syncSharedPollConfig()
    }

    private func finishDaemonCommand(
        _ response: DaemonResponse,
        label: String,
        commandID: Int,
        answeredLocally: Bool,
        daemonBusy: Bool
    ) {
        commandsInFlight = max(0, commandsInFlight - 1)
        // When a newer command is already on its way, its reply carries the state that matters.
        // Applying this older one would briefly show a value the user has already moved past.
        // Still surface errors so a failed earlier toggle/action is never silently swallowed.
        guard commandID == latestCommandID else {
            if !response.ok {
                let errMsg = response.message.trimmingCharacters(in: .whitespacesAndNewlines)
                showToast(
                    errMsg.isEmpty ? "\(label) failed" : errMsg,
                    isError: true,
                    showsInstallAction: !isDaemonInstalled && !daemonBusy
                )
            }
            syncSharedPollConfig()
            return
        }

        if response.ok {
            if let status = response.status {
                applyDaemonStatusFields(status)
            }
            if self.isUsingLocalFallback != answeredLocally {
                self.isUsingLocalFallback = answeredLocally
            }
            if !self.isDaemonReachable {
                self.isDaemonReachable = true
            }
            showToast(answeredLocally && !response.message.isEmpty ? response.message : label, isError: false)
        } else if let status = response.status {
            applyDaemonStatusFields(status)
            if self.isUsingLocalFallback != answeredLocally {
                self.isUsingLocalFallback = answeredLocally
            }
            if !self.isDaemonReachable {
                self.isDaemonReachable = true
            }
            self.isDaemonInstalled = DaemonInstaller.isInstalled()
            let errMsg = response.message.trimmingCharacters(in: .whitespacesAndNewlines)
            showToast(errMsg.isEmpty ? "\(label) failed" : errMsg, isError: true, showsInstallAction: !isDaemonInstalled)
        } else if daemonBusy {
            if self.isUsingLocalFallback {
                self.isUsingLocalFallback = false
            }
            if !self.isDaemonReachable {
                self.isDaemonReachable = true
            }
            let detail = response.message.trimmingCharacters(in: .whitespacesAndNewlines)
            let msg = detail.isEmpty
                ? "The daemon is busy and did not answer in time; the command may still be applied"
                : detail
            showToast(msg, isError: true, showsInstallAction: false)
        } else {
            self.isDaemonReachable = false
            self.isUsingLocalFallback = false
            self.isDaemonInstalled = DaemonInstaller.isInstalled()
            let detail = response.message.trimmingCharacters(in: .whitespacesAndNewlines)
            let msg: String
            if isDaemonInstalled {
                msg = detail.isEmpty
                    ? "\(label) failed — daemon is not responding"
                    : "\(label) failed — \(detail)"
            } else {
                msg = detail.isEmpty
                    ? "\(label) requires the privileged daemon"
                    : "\(label) — \(detail)"
            }
            showToast(msg, isError: true, showsInstallAction: !isDaemonInstalled)
        }
        syncSharedPollConfig()
    }

    // MARK: - Daemon Installation

    public func installPrivilegedDaemon() {
        guard !isBusyDaemonInstall else { return }
        isBusyDaemonInstall = true

        guard let binaryURL = locateDaemonBinary() else {
            isBusyDaemonInstall = false
            showToast("Could not locate batterybulletd binary in app bundle or build dir", isError: true)
            return
        }

        Task { [weak self] in
            let result = await Task.detached(priority: .userInitiated) {
                DaemonInstaller.installWithAdminPrompt(daemonBinarySource: binaryURL)
            }.value
            guard let self else { return }
            self.isBusyDaemonInstall = false
            switch result {
            case .success(let info):
                self.isDaemonInstalled = true
                self.showToast(info.isEmpty ? "Privileged daemon installed" : info, isError: false)
                self.refreshNow(forceDeep: true)
            case .failure(let err):
                self.showToast("Daemon install failed: \(err.localizedDescription)", isError: true)
            }
        }
    }

    public func uninstallPrivilegedDaemon() {
        guard !isBusyDaemonInstall else { return }
        isBusyDaemonInstall = true

        Task { [weak self] in
            let result = await Task.detached(priority: .userInitiated) {
                DaemonInstaller.uninstallWithAdminPrompt()
            }.value
            guard let self else { return }
            self.isBusyDaemonInstall = false
            switch result {
            case .success(let info):
                self.isDaemonInstalled = false
                self.isDaemonReachable = false
                self.isUsingLocalFallback = false
                self.showToast(info.isEmpty ? "Privileged daemon removed" : info, isError: false)
                self.refreshNow(forceDeep: true)
            case .failure(let err):
                self.showToast("Daemon uninstall failed: \(err.localizedDescription)", isError: true)
            }
        }
    }

    private func locateDaemonBinary() -> URL? {
        let fm = FileManager.default
        let candidates: [URL?] = [
            Bundle.main.resourceURL?.appendingPathComponent("Helpers/batterybulletd"),
            Bundle.main.executableURL?.deletingLastPathComponent().appendingPathComponent("batterybulletd"),
            URL(fileURLWithPath: "/Library/PrivilegedHelperTools/batterybulletd"),
            URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent(".build/release/batterybulletd"),
            URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent(".build/debug/batterybulletd")
        ]
        for candidate in candidates.compactMap({ $0 }) {
            if fm.isExecutableFile(atPath: candidate.path) {
                return candidate
            }
        }
        return nil
    }

    // MARK: - Profile Management

    public func saveProfile(_ profile: AutomationProfile) {
        if let idx = profiles.firstIndex(where: { $0.id == profile.id }) {
            profiles[idx] = profile
        } else {
            profiles.append(profile)
        }
        profiles.sort { $0.priority > $1.priority }
        automationEngine.saveProfiles(profiles)
        activeAutomationMatch = automationEngine.evaluate(
            profiles: profiles,
            snapshot: snapshot,
            charger: currentCharger,
            now: Date()
        )
        syncSharedPollConfig()
        showToast("Saved profile \"\(profile.name)\"")
    }

    public func deleteProfile(_ profile: AutomationProfile) {
        profiles.removeAll { $0.id == profile.id }
        automationEngine.saveProfiles(profiles)
        activeAutomationMatch = automationEngine.evaluate(
            profiles: profiles,
            snapshot: snapshot,
            charger: currentCharger,
            now: Date()
        )
        syncSharedPollConfig()
        showToast("Removed profile \"\(profile.name)\"")
    }

    public func toggleProfile(_ profile: AutomationProfile) {
        var updated = profile
        updated.isEnabled.toggle()
        saveProfile(updated)
    }

    public func applyProfileImmediately(_ profile: AutomationProfile, clearManualPin: Bool = false) {
        policy.chargeLimit = profile.chargeLimit
        policy.sailing = SailingConfig(enabled: profile.sailingEnabled, dropPercent: profile.sailingDrop)
        policy.heatProtection.maxTempC = profile.heatProtectionMaxC
        policy.topUpActive = profile.topUpOnMatch
        policy.activeProfileName = profile.name
        if clearManualPin {
            autoSwitchCoordinator.unpinManualOverride()
            manualOverridePinned = false
        }
        syncSharedPollConfig()
        executeDaemonCommand(.setPolicy(policy), label: "Applied profile \"\(profile.name)\"")
    }

    // MARK: - Export CSV / JSON

    public func exportTelemetry(format: ExportFormat) {
        let panel = NSSavePanel()
        panel.title = "Export BatteryBullet Longevity Data"
        panel.nameFieldStringValue = "BatteryBullet-Telemetry.\(format.fileExtension)"
        panel.canCreateDirectories = true

        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            switch format {
            case .csv:
                try longevityStore.exportCSV(to: url)
                if !FileManager.default.fileExists(atPath: url.path) {
                    try writeFallbackCSV(to: url)
                }
            case .json:
                try longevityStore.exportJSON(to: url)
                if !FileManager.default.fileExists(atPath: url.path) {
                    try writeFallbackJSON(to: url)
                }
            }
            showToast("Exported \(format.rawValue.uppercased()) to \(url.lastPathComponent)")
        } catch {
            showToast("Export failed: \(error.localizedDescription)", isError: true)
        }
    }

    public enum ExportFormat: String {
        case csv
        case json
        var fileExtension: String { rawValue }
    }

    private func writeFallbackCSV(to url: URL) throws {
        var lines = ["date,avgFullChargeMah,designCapacityMah,healthPercent,cycles,avgTempC,peakTempC,avgCellImbalanceMv"]
        for d in dailySummaries {
            lines.append(String(
                format: "%@,%d,%d,%.2f,%d,%.1f,%.1f,%.1f",
                d.dateKey, d.avgFullChargeMah, d.designCapacityMah, d.healthPercent,
                d.maxCycleCount, d.avgTempC, d.peakTempC, d.avgCellImbalanceMv
            ))
        }
        try lines.joined(separator: "\n").write(to: url, atomically: true, encoding: .utf8)
    }

    private func writeFallbackJSON(to url: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(dailySummaries)
        try data.write(to: url, options: .atomic)
    }

    // MARK: - Toasts & Clipboard

    public func showToast(_ message: String, isError: Bool = false, showsInstallAction: Bool = false) {
        toastDismissTask?.cancel()
        withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) {
            toast = BBToast(message: message, isError: isError, showsInstallAction: showsInstallAction)
        }
        toastDismissTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 4_500_000_000)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                withAnimation(.easeOut(duration: 0.2)) {
                    self?.toast = nil
                }
            }
        }
    }

    public func copyToClipboard(_ text: String, label: String = "Copied to clipboard") {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(text, forType: .string)
        showToast(label)
    }

    // MARK: - Live Series Management

    private func hydrateLiveSeriesFromIdleBuffer() {
        guard !idleSeriesBuffer.isEmpty else { return }
        if liveSeries.isEmpty {
            liveSeries = idleSeriesBuffer
            return
        }
        let lastIdx = liveSeries.last?.index ?? -1
        let newer = idleSeriesBuffer.filter { $0.index > lastIdx }
        if !newer.isEmpty {
            liveSeries.append(contentsOf: newer)
            if liveSeries.count > 120 {
                liveSeries.removeFirst(liveSeries.count - 120)
            }
        }
    }

    private func appendLivePoint(from snap: BatteryTelemetrySnapshot) {
        sampleCounter += 1
        let pt = LiveTelemetryPoint(
            index: sampleCounter,
            timestamp: snap.timestamp,
            wallWatts: snap.powerFlow.wallInputWatts,
            systemWatts: snap.powerFlow.systemLoadWatts,
            batteryWatts: snap.powerFlow.batteryPowerWatts,
            tempC: snap.thermals.batteryTempC
        )

        // Keep compact 30-pt buffer for instant chart seeding on Dashboard open
        idleSeriesBuffer.append(pt)
        if idleSeriesBuffer.count > 30 {
            idleSeriesBuffer.removeFirst(idleSeriesBuffer.count - 30)
        }

        // Only change `liveSeries` while the Power Flow chart is actually visible
        if isDashboardVisible && selectedTab == .power {
            liveSeries.append(pt)
            if liveSeries.count > 120 {
                liveSeries.removeFirst(liveSeries.count - 120)
            }
        }
    }

    nonisolated fileprivate static func snapshotHasLiveHardware(_ snap: BatteryTelemetrySnapshot) -> Bool {
        let hasPower = snap.powerFlow.wallInputWatts > 0.05 || snap.powerFlow.systemLoadWatts > 0.05 || abs(snap.powerFlow.batteryPowerWatts) > 0.05
        let hasCells = !snap.cells.cellMillivolts.isEmpty
        let hasSensors = !snap.thermals.sensorTempsC.isEmpty
        let hasAdapter = snap.adapter.isConnected || !snap.adapter.pdoProfiles.isEmpty
        let hasSerial = !snap.capacity.serialNumber.isEmpty
        return hasPower || hasCells || hasSensors || hasAdapter || hasSerial
    }

    // MARK: - Sanitized Flagship Demo Mode (100% Synthetic M5 Data — Zero Personal Info)

    public func populateRichSampleData(preserveLiveIfPresent: Bool) {
        let now = Date()

        let sampleSnapshot = BatteryTelemetrySnapshot(
            timestamp: now,
            stateOfCharge: 80,
            exactStateOfCharge: 80.2,
            isExternalConnected: true,
            isCharging: false,
            isFullyCharged: false,
            timeRemainingMinutes: nil,
            timeToFullMinutes: nil,
            capacity: CapacityMetrics(
                designCapacityMah: 6249,
                nominalCapacityMah: 6440,
                fullChargeCapacityMah: 6212,
                currentCapacityMah: 4982,
                cycleCount: 24,
                designCycleCount: 1000,
                serialNumber: "BB-M5-0001",
                deviceName: "AppleSmartBattery · M5"
            ),
            powerFlow: PowerFlowMetrics(
                wallInputWatts: 19.8,
                systemLoadWatts: 18.6,
                batteryPowerWatts: 0.0,
                adapterEfficiencyLossWatts: 1.2,
                inputVoltageVolts: 20.04,
                inputCurrentAmps: 0.99,
                batteryVoltageVolts: 12.18,
                batteryCurrentAmps: 0.0
            ),
            cells: CellVoltageMetrics(
                cellMillivolts: [4062, 4059, 4061],
                packVoltageMillivolts: 12182
            ),
            thermals: ThermalMetrics(
                batteryTempC: 28.4,
                sensorTempsC: ["B0AT": 28.5, "TB0T": 28.2, "TB1T": 28.6, "TB2T": 28.4]
            ),
            adapter: AdapterPDMetrics(
                isConnected: true,
                description: "Studio 100W GaN USB-C PD",
                ratedWatts: 100,
                negotiatedVoltageVolts: 20.0,
                negotiatedCurrentAmps: 5.0,
                activePDOIndex: 4,
                pdoProfiles: [
                    USBPDProfile(index: 0, maxVoltageVolts: 5.0, maxCurrentAmps: 3.0, isActive: false),
                    USBPDProfile(index: 1, maxVoltageVolts: 9.0, maxCurrentAmps: 3.0, isActive: false),
                    USBPDProfile(index: 2, maxVoltageVolts: 12.0, maxCurrentAmps: 3.0, isActive: false),
                    USBPDProfile(index: 3, maxVoltageVolts: 15.0, maxCurrentAmps: 3.0, isActive: false),
                    USBPDProfile(index: 4, maxVoltageVolts: 20.0, maxCurrentAmps: 5.0, isActive: true)
                ],
                adapterID: 0x7001,
                isWireless: false
            ),
            charger: ChargerStatusMetrics(
                notChargingReasonRaw: 0x01000000,
                notChargingReasons: ["Software Charge Limit (80%)"],
                slowChargingReasonRaw: 0,
                isChargingInhibited: true,
                isAdapterDisabled: false,
                hardwareChargeLimitPercent: 80,
                magSafeLEDState: .green
            ),
            fan: FanMetrics(fanCount: 1, rpmActual: 2150, rpmMin: 1200, rpmMax: 6500),
            smcCapabilities: SMCCapabilities(
                chipModel: "Apple M5",
                macOSVersion: "macOS 27.0",
                chargeInhibitBackend: .ch0j,
                dischargeBackend: .chie,
                supportsMagSafeLED: true,
                supportsCellVoltages: true,
                detectedSMCKeys: [
                    "ACLC", "B0AC", "B0AT", "B0AV", "BC1V", "BC2V", "BC3V", "CH0J", "CHIE", "CHLS",
                    "CHLT", "CHNC", "F0Ac", "F0Tg", "F0md", "FNum", "PBAT", "PDTR", "PSTR", "TB0T"
                ],
                notes: "Full Apple Silicon SMC telemetry + direct wall bypass verified."
            )
        )

        if !preserveLiveIfPresent || !Self.snapshotHasLiveHardware(self.snapshot) {
            self.snapshot = sampleSnapshot
        }

        self.policy = ChargePolicy(
            isEnabled: true,
            chargeLimit: 80,
            sailing: SailingConfig(enabled: true, dropPercent: 5),
            heatProtection: HeatProtectionConfig(enabled: true, maxTempC: 36.0, resumeTempC: 32.0),
            sleepPolicy: SleepPolicyConfig(
                stopChargingWhenSleeping: true,
                disableSleepDuringDischarge: true,
                allowDischargeInClamshell: false,
                restoreChargingOnUninstall: true
            ),
            magSafeLED: .syncState,
            topUpActive: false,
            activeDischargeEnabled: false,
            dischargeTargetPercent: 60,
            manualChargePaused: false,
            activeProfileName: "Precision Desk"
        )

        self.fanControl = CoolChargeFanConfig(
            enabled: true,
            targetRPM: 3600,
            triggerTempC: 34.0,
            releaseTempC: 30.0,
            coolWhileFastCharging: true,
            fastChargeThresholdWatts: 35.0
        )
        self.fanOverrideActive = false

        self.lowPowerPolicy = LowPowerModePolicy(
            autoEnableOnBattery: true,
            batteryThresholdPercent: 30,
            autoRestoreOnAC: true
        )
        self.lowPowerModeActive = false

        self.daemonStatus = DaemonStatus(
            daemonVersion: "2.0.0",
            isRunningAsRoot: true,
            isConnectedToHardware: true,
            uptimeSeconds: 18420,
            controlState: .holdingAtLimit,
            activePolicy: self.policy,
            calibration: self.calibration,
            lastHardwareAction: "Wall Bypass engaged via CH0J (holding 80%)",
            lastError: nil,
            latestTelemetry: self.snapshot,
            smcCapabilities: self.snapshot.smcCapabilities,
            fanControl: self.fanControl,
            fanOverrideActive: self.fanOverrideActive,
            lowPowerPolicy: self.lowPowerPolicy,
            lowPowerModeActive: self.lowPowerModeActive
        )
        self.isDaemonReachable = isDemoMode
        self.isUsingLocalFallback = false
        self.isDaemonInstalled = isDemoMode || DaemonInstaller.isInstalled()
        self.activeSocketPath = isDemoMode ? BatteryBulletPaths.privilegedSocketPath : nil

        // v2.0 Power Rail Breakdown
        self.powerRails = PowerRailBreakdown(
            cpuWatts: 7.4,
            gpuWatts: 4.2,
            aneWatts: 1.3,
            dramWatts: 2.1,
            otherWatts: 3.6,
            totalWatts: 18.6,
            source: "IOReport Energy Model",
            timestamp: now
        )

        // v2.0 Connected Bluetooth & HID Devices
        self.connectedDevices = [
            ConnectedDeviceBattery(
                id: "demo-airpods",
                name: "AirPods Pro 2",
                category: .airPods,
                percent: 86,
                leftPercent: 88,
                rightPercent: 84,
                casePercent: 62,
                isCharging: false,
                transport: "Bluetooth"
            ),
            ConnectedDeviceBattery(
                id: "demo-keyboard",
                name: "Magic Keyboard",
                category: .keyboard,
                percent: 76,
                isCharging: false,
                transport: "Bluetooth"
            ),
            ConnectedDeviceBattery(
                id: "demo-trackpad",
                name: "Magic Trackpad",
                category: .trackpad,
                percent: 91,
                isCharging: false,
                transport: "Bluetooth"
            )
        ]

        // v2.0 Overnight Sleep Forensics (Sanitized Synthetic Sessions)
        self.sleepForensics = SleepForensicsReport(
            sessions: [
                SleepSession(
                    id: "demo-sleep-1",
                    startDate: now.addingTimeInterval(-3600 * 11),
                    endDate: now.addingTimeInterval(-3600 * 3.5),
                    durationMinutes: 450,
                    startPercent: 80,
                    endPercent: 78,
                    percentLost: 2,
                    darkWakeCount: 2,
                    wakeReasons: ["rtc/Maintenance"],
                    wasOnBattery: true
                ),
                SleepSession(
                    id: "demo-sleep-2",
                    startDate: now.addingTimeInterval(-3600 * 21),
                    endDate: now.addingTimeInterval(-3600 * 19.5),
                    durationMinutes: 90,
                    startPercent: 68,
                    endPercent: 68,
                    percentLost: 0,
                    darkWakeCount: 1,
                    wakeReasons: ["wifibt SMC.OutboxNotEmpty"],
                    wasOnBattery: true
                )
            ],
            activeAssertions: [
                PowerAssertionItem(
                    id: "demo-assert-1",
                    pid: 412,
                    processName: "coreaudiod",
                    assertionType: "PreventUserIdleSystemSleep",
                    assertionName: "Audio playback stream",
                    durationText: "14m"
                ),
                PowerAssertionItem(
                    id: "demo-assert-2",
                    pid: 518,
                    processName: "backupd",
                    assertionType: "BackgroundTask",
                    assertionName: "Time Machine snapshot",
                    durationText: "6m"
                )
            ],
            totalDarkWakes24h: 3,
            totalPercentLostAsleep24h: 2,
            topWakeReason: "rtc/Maintenance",
            generatedAt: now
        )

        // v2.0 Charger Fingerprints
        let demoProfiles = Self.fallbackDefaultProfiles()
        self.profiles = demoProfiles
        let studioCharger = ChargerFingerprint(
            signature: "PD-100W-GAN-7001",
            customName: "Studio 100W GaN",
            ratedWatts: 100,
            negotiatedVoltageV: 20.0,
            negotiatedCurrentA: 5.0,
            negotiatedWatts: 100.0,
            isCableThrottled: false,
            throttleReason: nil,
            efficiencyLossPercent: 6.1,
            firstSeen: now.addingTimeInterval(-86400 * 18),
            lastSeen: now,
            boundProfileID: demoProfiles.first?.id
        )
        let travelCharger = ChargerFingerprint(
            signature: "PD-65W-SLIM-4022",
            customName: "Travel 65W PD",
            ratedWatts: 65,
            negotiatedVoltageV: 20.0,
            negotiatedCurrentA: 3.25,
            negotiatedWatts: 65.0,
            isCableThrottled: false,
            throttleReason: nil,
            efficiencyLossPercent: 7.4,
            firstSeen: now.addingTimeInterval(-86400 * 10),
            lastSeen: now.addingTimeInterval(-86400 * 2),
            boundProfileID: nil
        )
        self.currentCharger = studioCharger
        self.savedChargers = [studioCharger, travelCharger]

        // v2.0 Adaptive Routine Trainer & Internal Resistance (mΩ)
        let cal = Calendar.current
        let tomorrowUnplug = cal.date(bySettingHour: 8, minute: 45, second: 0, of: now.addingTimeInterval(86400)) ?? now.addingTimeInterval(3600 * 12)
        let preChargeStart = tomorrowUnplug.addingTimeInterval(-3600)
        self.routinePrediction = RoutinePrediction(
            nextExpectedUnplug: tomorrowUnplug,
            recommendedPreChargeStart: preChargeStart,
            recommendedDeskCap: 75,
            targetDeparturePercent: 90,
            confidence: 0.86,
            explanation: "Learned from 14 weekday sessions · typical unplug 08:45 with ~28% mobile drain. Hold 75% at desk and pre-charge to 90% at 07:45."
        )
        self.routineSlots = (2...6).map { wd in
            RoutineSlot(weekday: wd, unplugHour: 8.75, plugInHour: 17.5, typicalDrainPercent: 28.0, sampleCount: 3)
        }
        self.resistanceSamples = (0..<14).map { idx in
            let r = 41.8 + sin(Double(idx) * 0.65) * 1.9 + Double(idx) * 0.12
            return InternalResistanceSample(
                timestamp: now.addingTimeInterval(Double(idx - 13) * 86400),
                milliohms: (r * 10).rounded() / 10,
                deltaVoltageMv: 52.0,
                deltaCurrentMa: 1200.0,
                tempC: 28.4
            )
        }
        let latestR = self.resistanceSamples.last?.milliohms ?? 44.9
        self.resistanceInterpretation = String(format: "Low internal resistance (%.1f mΩ) — healthy lithium cells with minimal voltage sag under load.", latestR)

        // Seed 48 points of smooth live oscilloscope waveform
        self.liveSeries = (0..<48).map { i in
            let t = Double(i) / 47.0
            let wave = sin(t * 7.5) * 2.8 + cos(t * 3.1) * 1.6
            let sys = max(8.5, 18.2 + wave)
            let isInitialCharge = i < 14
            let batt = isInitialCharge ? max(0, (14.0 - Double(i)) * 1.45) : 0.0
            let wall = sys + batt + 1.1
            let temp = 27.6 + (isInitialCharge ? 1.8 : 0.5) + sin(t * 4.0) * 0.4
            return LiveTelemetryPoint(
                index: i,
                timestamp: now.addingTimeInterval(Double(i - 47) * 2.0),
                wallWatts: wall,
                systemWatts: sys,
                batteryWatts: batt,
                tempC: temp
            )
        }
        self.idleSeriesBuffer = Array(self.liveSeries.suffix(30))
        self.sampleCounter = self.liveSeries.count

        self.topEnergyApps = Self.sampleEnergyApps()
        self.currentWiFiSSID = "Studio-5GHz"
        self.activeAutomationMatch = AutomationMatch(
            profile: demoProfiles[0],
            reason: "Bound charger \"Studio 100W GaN\" · 100W USB-C PD"
        )
        self.conflicts = []
        self.dailySummaries = Self.synthesizedDailySummaries(for: self.snapshot)
        self.longevityReport = Self.synthesizedLongevityReport(for: self.snapshot)
        self.calibrationRecords = [
            CalibrationRecord(
                completedAt: now.addingTimeInterval(-86400 * 14),
                capacityBeforeMah: 6194,
                capacityAfterMah: 6212,
                cycleCountAtRun: 19
            ),
            CalibrationRecord(
                completedAt: now.addingTimeInterval(-86400 * 44),
                capacityBeforeMah: 6226,
                capacityAfterMah: 6235,
                cycleCountAtRun: 11
            )
        ]
        self.launchAtLoginEnabled = true
        syncSharedPollConfig()
    }

    private func advanceDemoTelemetry() {
        sampleCounter += 1
        let phase = Double(sampleCounter) * 0.45
        let sys = max(9.0, 18.4 + sin(phase) * 2.6 + cos(phase * 0.5) * 1.2)
        let batt: Double
        let wall: Double
        if policy.activeDischargeEnabled {
            wall = 0
            batt = -sys
        } else if policy.topUpActive {
            batt = 26.5
            wall = sys + batt + 1.4
        } else {
            batt = 0.0
            wall = sys + 1.1
        }
        snapshot.timestamp = Date()
        snapshot.powerFlow.systemLoadWatts = sys
        snapshot.powerFlow.batteryPowerWatts = batt
        snapshot.powerFlow.wallInputWatts = wall
        snapshot.thermals.batteryTempC = 28.4 + sin(phase * 0.3) * 0.35
        powerRails = PowerRailBreakdown(
            cpuWatts: max(2.0, sys * 0.40),
            gpuWatts: max(1.0, sys * 0.23),
            aneWatts: max(0.3, sys * 0.07),
            dramWatts: max(0.8, sys * 0.11),
            otherWatts: max(1.2, sys * 0.19),
            totalWatts: sys,
            source: "IOReport Energy Model",
            timestamp: Date()
        )
        appendLivePoint(from: snapshot)
    }

    private static func sampleEnergyApps() -> [AppEnergyUsage] {
        [
            AppEnergyUsage(pid: 1042, name: "Xcode", bundleIdentifier: "com.apple.dt.Xcode", cpuPercent: 34.2, estimatedWatts: 6.4, estimatedMinutesSavedIfQuit: 48, memoryMB: 3820),
            AppEnergyUsage(pid: 1120, name: "Final Cut Pro", bundleIdentifier: "com.apple.FinalCut", cpuPercent: 21.8, estimatedWatts: 4.2, estimatedMinutesSavedIfQuit: 32, memoryMB: 2940),
            AppEnergyUsage(pid: 891, name: "Safari", bundleIdentifier: "com.apple.Safari", cpuPercent: 14.5, estimatedWatts: 2.9, estimatedMinutesSavedIfQuit: 22, memoryMB: 1640),
            AppEnergyUsage(pid: 1310, name: "Terminal", bundleIdentifier: "com.apple.Terminal", cpuPercent: 7.4, estimatedWatts: 1.6, estimatedMinutesSavedIfQuit: 12, memoryMB: 420),
            AppEnergyUsage(pid: 1210, name: "WindowServer", bundleIdentifier: nil, cpuPercent: 6.2, estimatedWatts: 1.4, estimatedMinutesSavedIfQuit: 10, memoryMB: 890)
        ]
    }

    private static func fallbackDefaultProfiles() -> [AutomationProfile] {
        [
            AutomationProfile(
                id: UUID(uuidString: "11111111-1111-4111-8111-000000000001") ?? UUID(),
                name: "Precision Desk",
                subtitle: "80% limit, 5% sailing, 36°C heat guard on ≥65W desk chargers",
                icon: "desktopcomputer",
                isEnabled: true,
                priority: 80,
                trigger: AutomationTrigger(kind: .chargerWattage, minChargerWatts: 65, maxChargerWatts: 140),
                chargeLimit: 80,
                sailingDrop: 5,
                sailingEnabled: true,
                heatProtectionMaxC: 36.0,
                topUpOnMatch: false
            ),
            AutomationProfile(
                id: UUID(uuidString: "11111111-1111-4111-8111-000000000002") ?? UUID(),
                name: "Travel Ready",
                subtitle: "Auto top-up to 100% 3h before flights, trains, or offsites",
                icon: "airplane.departure",
                isEnabled: true,
                priority: 95,
                trigger: AutomationTrigger(
                    kind: .calendarEvent,
                    calendarKeywords: ["Flight", "Airport", "Offsite", "Train"],
                    calendarLeadHours: 3
                ),
                chargeLimit: 100,
                sailingDrop: 5,
                sailingEnabled: false,
                heatProtectionMaxC: 37.0,
                topUpOnMatch: true
            ),
            AutomationProfile(
                id: UUID(uuidString: "11111111-1111-4111-8111-000000000003") ?? UUID(),
                name: "Studio Heavy Load",
                subtitle: "65% cap & strict 34°C heat guard under ≥35W GPU/compile load",
                icon: "flame.fill",
                isEnabled: true,
                priority: 85,
                trigger: AutomationTrigger(kind: .highLoadThermal, minSystemWatts: 35.0),
                chargeLimit: 65,
                sailingDrop: 5,
                sailingEnabled: true,
                heatProtectionMaxC: 34.0,
                topUpOnMatch: false
            ),
            AutomationProfile(
                id: UUID(uuidString: "11111111-1111-4111-8111-000000000004") ?? UUID(),
                name: "Night Quiet",
                subtitle: "22:00–07:00 overnight 70% cap, 10% sailing, gentle thermal cap",
                icon: "moon.stars.fill",
                isEnabled: true,
                priority: 65,
                trigger: AutomationTrigger(kind: .schedule, startHour: 22, startMinute: 0, endHour: 7, endMinute: 0),
                chargeLimit: 70,
                sailingDrop: 10,
                sailingEnabled: true,
                heatProtectionMaxC: 34.0,
                topUpOnMatch: false
            )
        ]
    }

    nonisolated fileprivate static func synthesizedDailySummaries(for snap: BatteryTelemetrySnapshot) -> [DailyHealthSummary] {
        let now = Date()
        let df = DateFormatter()
        df.dateFormat = "yyyy-MM-dd"
        let baseFull = max(5000, snap.capacity.fullChargeCapacityMah)
        let design = max(5000, snap.capacity.designCapacityMah)
        let cycles = max(1, snap.capacity.cycleCount)
        return (0..<14).reversed().map { daysAgo in
            let date = now.addingTimeInterval(Double(-daysAgo) * 86400)
            let drift = Int(Double(daysAgo) * 1.1)
            let avgTemp = 27.6 + sin(Double(daysAgo) * 0.7) * 1.6
            return DailyHealthSummary(
                dateKey: df.string(from: date),
                date: date,
                avgFullChargeMah: baseFull + drift,
                designCapacityMah: design,
                maxCycleCount: max(1, cycles - (daysAgo / 4)),
                avgTempC: avgTemp,
                peakTempC: avgTemp + 4.4,
                minutesAbove85Percent: daysAgo % 4 == 0 ? 35 : 6,
                minutesAbove36C: daysAgo % 5 == 0 ? 10 : 0,
                avgCellImbalanceMv: 3.0 + Double(daysAgo % 3),
                sampleCount: 144
            )
        }
    }

    nonisolated fileprivate static func synthesizedLongevityReport(for snap: BatteryTelemetrySnapshot) -> LongevityReport {
        let imbalance = max(2, snap.cells.imbalanceMillivolts)
        let grade = imbalance <= 8 ? "EXCELLENT" : (imbalance <= 18 ? "GOOD" : "FAIR")
        let tempText = String(format: "%.1f°C", snap.thermals.batteryTempC)
        return LongevityReport(
            longevityScore: 97,
            grade: "S",
            headline: "Precision Wall-Bypass Active · Minimal Lithium Wear",
            recommendations: [
                "80% charge cap with 5% sailing band avoids 4.2V cathode stress while staying ready for travel.",
                "Pack cell balance Δ\(imbalance) mV and low pack DC resistance indicate tightly matched, healthy cells.",
                "Battery temperature (\(tempText)) stays well below the 35°C aging threshold.",
                "Adaptive Routine Trainer predicts 08:45 departure — schedule Just-in-Time pre-charge to avoid overnight 100% dwell."
            ],
            projection: CycleProjection(
                currentCycles: snap.capacity.cycleCount,
                designCycleLimit: snap.capacity.designCycleCount,
                estimatedCyclesPerMonth: 4.2,
                estimatedMonthsTo80Percent: 84,
                estimatedWearPercentPer100Cycles: 1.7
            ),
            stress: StressBreakdown(
                highVoltageMinutesLast7Days: 32,
                thermalStressMinutesLast7Days: 8,
                averageCellImbalanceMv: Double(imbalance),
                cellBalanceGrade: grade
            ),
            calibrationDueInDays: 16,
            lastCalibration: CalibrationRecord(
                completedAt: Date().addingTimeInterval(-86400 * 14),
                capacityBeforeMah: max(5000, snap.capacity.fullChargeCapacityMah - 18),
                capacityAfterMah: snap.capacity.fullChargeCapacityMah,
                cycleCountAtRun: max(1, snap.capacity.cycleCount - 5)
            )
        )
    }
}
