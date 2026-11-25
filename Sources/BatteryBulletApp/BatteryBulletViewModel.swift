import Foundation
import SwiftUI
import AppKit
import Combine
import ServiceManagement
import BatteryBulletCore
import BatteryBulletHardware
import BatteryBulletIPC
import BatteryBulletIntelligence

// MARK: - Dashboard Navigation Tabs

public enum DashboardTab: String, CaseIterable, Identifiable {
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

public struct LiveTelemetryPoint: Identifiable, Equatable {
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

// MARK: - Primary ViewModel

@MainActor
public final class BatteryBulletViewModel: ObservableObject {
    // Live Telemetry & Daemon State
    @Published public var snapshot: BatteryTelemetrySnapshot = BatteryTelemetrySnapshot()
    @Published public var daemonStatus: DaemonStatus = DaemonStatus()
    @Published public var isDaemonReachable: Bool = false
    @Published public var isDaemonInstalled: Bool = DaemonInstaller.isInstalled()
    @Published public var activeSocketPath: String? = nil

    // Editable local policy mirrors (synced to daemon / native fallback)
    @Published public var policy: ChargePolicy = ChargePolicy()
    @Published public var calibration: CalibrationState = CalibrationState()

    // Live Sparkline History (up to 120 samples)
    @Published public var liveSeries: [LiveTelemetryPoint] = []

    // Energy Hogs & Conflicts
    @Published public var topEnergyApps: [AppEnergyUsage] = []
    @Published public var conflicts: [ConflictItem] = []

    // v2.0 Hardware Telemetry (Apple Silicon Power Rails, Peripherals, Sleep Forensics, Chargers)
    @Published public var powerRails: PowerRailBreakdown = .init()
    @Published public var connectedDevices: [ConnectedDeviceBattery] = []
    @Published public var sleepForensics: SleepForensicsReport = .init()
    @Published public var currentCharger: ChargerFingerprint? = nil
    @Published public var savedChargers: [ChargerFingerprint] = []

    // v2.0 Daemon Hardware Control (Cool-Charge Fan Curve & Auto Low Power Mode)
    @Published public var fanControl: CoolChargeFanConfig = .init()
    @Published public var fanOverrideActive: Bool = false
    @Published public var lowPowerPolicy: LowPowerModePolicy = .init()
    @Published public var lowPowerModeActive: Bool = false

    // Automation Profiles & True Auto-Switching
    @Published public var profiles: [AutomationProfile] = []
    @Published public var activeAutomationMatch: AutomationMatch? = nil
    @Published public var currentWiFiSSID: String? = nil
    @Published public var autoSwitchProfiles: Bool = true
    @Published public var manualOverridePinned: Bool = false

    // v2.0 Adaptive Routine Trainer & Internal Resistance (mΩ)
    @Published public var routinePrediction: RoutinePrediction = .init()
    @Published public var routineSlots: [RoutineSlot] = []
    @Published public var resistanceSamples: [InternalResistanceSample] = []
    @Published public var resistanceInterpretation: String = "Collecting load-step impedance samples"

    // Longevity & Health
    @Published public var longevityReport: LongevityReport = LongevityReport()
    @Published public var dailySummaries: [DailyHealthSummary] = []
    @Published public var calibrationRecords: [CalibrationRecord] = []

    // v2.0 App Preferences (Launch at Login, Floating HUD, Smart Notifications)
    @Published public var launchAtLoginEnabled: Bool = false
    @Published public var isHUDVisible: Bool = false
    @Published public var hudHotkeyEnabled: Bool = true
    @Published public var notificationPrefs: NotificationPreferences = .init()

    // UI Preferences & State
    @Published public var selectedTab: DashboardTab = .power
    @Published public var menuBarStyle: MenuBarStyle = .precisionPill {
        didSet {
            UserDefaults.standard.set(menuBarStyle.rawValue, forKey: "BatteryBullet.menuBarStyle")
        }
    }
    @Published public var toast: BBToast? = nil
    @Published public var isBusyDaemonInstall: Bool = false
    @Published public var isUIActive: Bool = true
    @Published public var isDemoMode: Bool
    @Published public var isUsingSampleFallback: Bool = false

    /// Callback hooked by App entry so `batterybullet://dashboard` opens the Dashboard window cleanly.
    public var onOpenDashboardRequested: (() -> Void)?

    // Dependencies
    private let telemetryProvider = HardwareTelemetryProvider()
    private let ipcClient = BatteryBulletIPCClient()
    private let longevityStore = LongevityStore()
    private let longevityAnalyzer = LongevityAnalyzer()
    private let automationEngine = AutomationEngine()
    private let autoSwitchCoordinator = AutoSwitchCoordinator(cooldownSeconds: 60.0, isEnabled: true)
    private let routineTrainer = RoutineTrainer()

    private var pollTask: Task<Void, Never>?
    private var toastDismissTask: Task<Void, Never>?
    private var sampleCounter: Int = 0
    private var lastDeepRefreshAt: Date = .distantPast
    private var lastSlowHardwareRefreshAt: Date = .distantPast

    private static let autoSwitchKey = "BatteryBullet.v2.autoSwitchProfiles"
    private static let hudHotkeyKey = "BatteryBullet.v2.hudHotkeyEnabled"
    private static let notificationPrefsKey = "BatteryBullet.v2.notificationPrefs"

    public init(demoMode: Bool = false, initialTab: DashboardTab = .power, startPolling: Bool = true) {
        self.isDemoMode = demoMode
        self.selectedTab = initialTab

        // Without the daemon, drive macOS's own charge limit directly (works on macOS 27, no root).
        if !demoMode {
            BatteryBulletIPCClient.localFallback = { LocalNativeControl.shared.handle($0) }
        }

        // Restore saved UI preferences
        let defaults = UserDefaults.standard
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
            self?.isHUDVisible = visible
        }
        self.isHUDVisible = FloatingHUDController.shared.isVisible

        // Load initial profiles
        let loaded = automationEngine.loadProfiles()
        self.profiles = loaded.isEmpty ? Self.fallbackDefaultProfiles() : loaded

        if demoMode {
            populateRichSampleData(preserveLiveIfPresent: false)
        } else {
            refreshNow(forceDeep: true)
        }

        if startPolling {
            startAdaptivePolling()
        }
    }

    deinit {
        pollTask?.cancel()
        toastDismissTask?.cancel()
    }

    // MARK: - Adaptive Polling (2s active / HUD visible, 10s idle; 30s devices/sleep)

    public func startAdaptivePolling() {
        pollTask?.cancel()
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                let fastPoll = self.isUIActive || self.isHUDVisible
                let intervalNs: UInt64 = fastPoll ? 2_000_000_000 : 10_000_000_000
                try? await Task.sleep(nanoseconds: intervalNs)
                if Task.isCancelled { break }
                self.refreshNow(forceDeep: false)
            }
        }
    }

    public func refreshNow(forceDeep: Bool = true) {
        let now = Date()
        let shouldDeep = forceDeep || now.timeIntervalSince(lastDeepRefreshAt) >= 10.0
        let shouldSlowHW = forceDeep || now.timeIntervalSince(lastSlowHardwareRefreshAt) >= 30.0

        if isDemoMode {
            advanceDemoTelemetry()
            return
        }

        // 1. Read live hardware snapshot + Apple Silicon power rails (2s when UI/HUD visible)
        let liveSnap = telemetryProvider.readSnapshot()
        let liveCaps = telemetryProvider.detectCapabilities()
        let hasRealHardware = Self.snapshotHasLiveHardware(liveSnap)

        if hasRealHardware {
            var enrichedSnap = liveSnap
            if enrichedSnap.smcCapabilities.detectedSMCKeys.isEmpty && !liveCaps.detectedSMCKeys.isEmpty {
                enrichedSnap.smcCapabilities = liveCaps
            }
            self.snapshot = enrichedSnap
            self.isUsingSampleFallback = false
            appendLivePoint(from: enrichedSnap)
            longevityStore.record(snapshot: enrichedSnap)
            routineTrainer.observe(snapshot: enrichedSnap)

            if isUIActive || isHUDVisible || forceDeep {
                self.powerRails = telemetryProvider.readPowerRails()
            }
        } else {
            if !isUsingSampleFallback {
                populateRichSampleData(preserveLiveIfPresent: true)
                isUsingSampleFallback = true
            } else {
                advanceDemoTelemetry()
            }
        }

        // 2. Query privileged daemon (or macOS 27 local native fallback) via IPC
        isDaemonInstalled = DaemonInstaller.isInstalled()
        let reachable = ipcClient.isDaemonReachable()
        isDaemonReachable = reachable
        activeSocketPath = ipcClient.activeSocketPath

        let statusResp = ipcClient.send(.getStatus, timeout: 1.5)
        if statusResp.ok, let status = statusResp.status {
            self.daemonStatus = status
            self.policy = status.activePolicy
            self.calibration = status.calibration
            self.fanControl = status.fanControl
            self.fanOverrideActive = status.fanOverrideActive
            self.lowPowerPolicy = status.lowPowerPolicy
            self.lowPowerModeActive = status.lowPowerModeActive
        } else {
            var localStatus = daemonStatus
            localStatus.isConnectedToHardware = hasRealHardware
            localStatus.smcCapabilities = snapshot.smcCapabilities
            localStatus.activePolicy = policy
            localStatus.calibration = calibration
            localStatus.controlState = inferredControlState()
            localStatus.latestTelemetry = snapshot
            localStatus.fanControl = fanControl
            localStatus.lowPowerPolicy = lowPowerPolicy
            self.daemonStatus = localStatus
        }

        // 3. Throttled slow hardware queries (Bluetooth/HID devices & pmset Sleep Forensics every 30s)
        if shouldSlowHW && hasRealHardware {
            lastSlowHardwareRefreshAt = now
            self.connectedDevices = telemetryProvider.readConnectedDevices()
            self.sleepForensics = telemetryProvider.readSleepForensics()
        }

        // 4. Deep periodic refresh (energy hogs, conflicts, chargers, auto-switch, routine, longevity, notifications)
        if shouldDeep {
            lastDeepRefreshAt = now
            refreshDeepAnalytics(hasRealHardware: hasRealHardware)
        }
    }

    private func refreshDeepAnalytics(hasRealHardware: Bool) {
        let remainingWh = Double(snapshot.capacity.currentCapacityMah) * snapshot.powerFlow.batteryVoltageVolts / 1000.0
        let liveApps = telemetryProvider.sampleTopEnergyApps(
            limit: 8,
            totalSystemWatts: max(4.0, snapshot.powerFlow.systemLoadWatts),
            batteryRemainingWh: max(5.0, remainingWh)
        )
        if !liveApps.isEmpty {
            self.topEnergyApps = liveApps
        } else if !hasRealHardware && self.topEnergyApps.isEmpty {
            self.topEnergyApps = Self.sampleEnergyApps()
        }

        let detectedConflicts = telemetryProvider.detectConflicts()
        if !detectedConflicts.isEmpty || hasRealHardware {
            self.conflicts = detectedConflicts
        }

        // Charger fingerprint & saved bricks
        if hasRealHardware {
            self.currentCharger = telemetryProvider.currentChargerFingerprint(snapshot: snapshot)
            self.savedChargers = telemetryProvider.allSavedChargers()
        }

        // Automation profiles & True Auto-Switching evaluation
        let ssid = automationEngine.currentWiFiSSID()
        self.currentWiFiSSID = ssid
        let loadedProfiles = automationEngine.loadProfiles()
        if !loadedProfiles.isEmpty {
            self.profiles = loadedProfiles
        } else if self.profiles.isEmpty {
            self.profiles = Self.fallbackDefaultProfiles()
        }

        let decision = autoSwitchCoordinator.evaluateSwitch(
            engine: automationEngine,
            profiles: self.profiles,
            snapshot: self.snapshot,
            currentPolicy: self.policy,
            charger: self.currentCharger,
            now: Date()
        )
        self.activeAutomationMatch = decision.match
        self.manualOverridePinned = decision.isManualOverridePinned

        if decision.shouldApply, let newPolicy = decision.appliedPolicy, let matched = decision.match {
            self.policy = newPolicy
            executeDaemonCommand(.setPolicy(newPolicy), label: "Auto-switched → \(matched.profile.name)")
        }

        // Routine Trainer & Internal Resistance (mΩ)
        let recent = longevityStore.recentSamples(hours: 24)
        if hasRealHardware {
            routineTrainer.observe(samples: recent)
            self.routineSlots = routineTrainer.routineSlots()
            self.routinePrediction = routineTrainer.predict(now: Date())
            self.resistanceSamples = routineTrainer.resistanceSamples(limit: 40)
            self.resistanceInterpretation = routineTrainer.resistanceHealthInterpretation()
        }

        // Longevity analytics
        let dailies = longevityStore.dailySummaries(days: 30)
        let calRecords = longevityStore.calibrationRecords()

        if !dailies.isEmpty {
            self.dailySummaries = dailies
            self.calibrationRecords = calRecords
            self.longevityReport = longevityAnalyzer.analyze(
                snapshot: snapshot,
                samples: recent,
                dailies: dailies,
                calibrations: calRecords
            )
        } else {
            let analyzed = longevityAnalyzer.analyze(
                snapshot: snapshot,
                samples: recent,
                dailies: dailies,
                calibrations: calRecords
            )
            self.longevityReport = analyzed.recommendations.isEmpty
                ? Self.synthesizedLongevityReport(for: snapshot)
                : analyzed
            if self.dailySummaries.isEmpty {
                self.dailySummaries = Self.synthesizedDailySummaries(for: snapshot)
            }
            if !calRecords.isEmpty {
                self.calibrationRecords = calRecords
            }
        }

        // Smart Native Notifications (rate-limited, safe outside .app bundle)
        if hasRealHardware && notificationPrefs.enabled {
            SmartNotificationManager.shared.evaluate(
                snapshot: snapshot,
                hogs: topEnergyApps,
                devices: connectedDevices,
                prefs: notificationPrefs,
                controlState: effectiveControlState,
                matchedProfile: activeAutomationMatch?.profile,
                charger: currentCharger
            )
        }
    }

    // MARK: - Computed Display Status

    public var effectiveControlState: DaemonControlState {
        if isDaemonReachable || daemonStatus.isConnectedToHardware {
            return daemonStatus.controlState
        }
        return inferredControlState()
    }

    private func inferredControlState() -> DaemonControlState {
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
                isHUDVisible = true
            case .hideHUD:
                FloatingHUDController.shared.hide()
                isHUDVisible = false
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
        executeDaemonCommand(.setLimit(clamped), label: "Charge limit → \(clamped)%")
    }

    public func nudgeChargeLimit(by delta: Int) {
        setChargeLimit(policy.chargeLimit + delta, isManualUserAction: true)
    }

    public func setAutoSwitchEnabled(_ enabled: Bool) {
        autoSwitchProfiles = enabled
        autoSwitchCoordinator.isEnabled = enabled
        UserDefaults.standard.set(enabled, forKey: Self.autoSwitchKey)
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
        executeDaemonCommand(
            .setSailing(enabled: enabled, dropPercent: clampedDrop),
            label: enabled ? "Sailing band \(policy.sailingFloorPercent)%–\(policy.chargeLimit)%" : "Sailing disabled"
        )
    }

    public func setHeatProtection(enabled: Bool, maxTempC: Double, resumeTempC: Double) {
        let safeResume = min(maxTempC - 1.0, resumeTempC)
        policy.heatProtection = HeatProtectionConfig(enabled: enabled, maxTempC: maxTempC, resumeTempC: safeResume)
        executeDaemonCommand(
            .setHeatProtection(enabled: enabled, maxTempC: maxTempC, resumeTempC: safeResume),
            label: enabled ? "Heat Guard ≤ \(Int(maxTempC))°C" : "Heat Guard paused"
        )
    }

    public func setFanControl(_ config: CoolChargeFanConfig) {
        fanControl = config
        executeDaemonCommand(
            .setFanControl(config),
            label: config.enabled ? "Cool-Charge Fan → \(config.targetRPM) RPM @ \(Int(config.triggerTempC))°C" : "Cool-Charge Fan automatic"
        )
    }

    public func setLowPowerPolicy(_ newPolicy: LowPowerModePolicy) {
        lowPowerPolicy = newPolicy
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
        isHUDVisible = visible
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
        executeDaemonCommand(
            enable ? .startDischarge(targetPercent: safeTarget) : .stopDischarge,
            label: enable ? "Discharging to \(safeTarget)%" : "Active discharge stopped"
        )
    }

    public func setDischargeTarget(_ target: Int) {
        let safeTarget = min(95, max(15, target))
        policy.dischargeTargetPercent = safeTarget
        if policy.activeDischargeEnabled {
            executeDaemonCommand(.startDischarge(targetPercent: safeTarget), label: "Discharge target → \(safeTarget)%")
        }
    }

    public func toggleManualPause() {
        let next = !policy.manualChargePaused
        policy.manualChargePaused = next
        if next { policy.topUpActive = false }
        executeDaemonCommand(.setManualPause(next), label: next ? "Charging paused" : "Charging resumed")
    }

    public func setMagSafeLED(_ mode: MagSafeLEDMode) {
        policy.magSafeLED = mode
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
        executeDaemonCommand(
            .startCalibration(lowTargetPercent: safeLow, holdMinutesAtFull: holdMinutes, restMinutesAtLow: restMinutes),
            label: "Guided calibration started"
        )
    }

    public func cancelCalibration() {
        calibration.phase = .cancelled
        calibration.progressPercent = 0
        calibration.statusMessage = "Calibration cancelled · normal policy restored"
        executeDaemonCommand(.cancelCalibration, label: "Calibration cancelled")
    }

    public func updateSleepPolicy(_ update: (inout SleepPolicyConfig) -> Void) {
        update(&policy.sleepPolicy)
        executeDaemonCommand(.setPolicy(policy), label: "Sleep & clamshell policy saved")
    }

    public func restoreDefaults() {
        policy = ChargePolicy()
        fanControl = CoolChargeFanConfig()
        lowPowerPolicy = LowPowerModePolicy()
        autoSwitchCoordinator.unpinManualOverride()
        manualOverridePinned = false
        executeDaemonCommand(.restoreDefaults, label: "Restored factory charging defaults")
    }

    private func executeDaemonCommand(_ command: DaemonCommand, label: String) {
        if isDemoMode {
            showToast(label, isError: false)
            return
        }

        let response = ipcClient.send(command, timeout: 2.0)
        if response.ok {
            if let status = response.status {
                self.daemonStatus = status
                self.policy = status.activePolicy
                self.calibration = status.calibration
                self.fanControl = status.fanControl
                self.fanOverrideActive = status.fanOverrideActive
                self.lowPowerPolicy = status.lowPowerPolicy
                self.lowPowerModeActive = status.lowPowerModeActive
            }
            self.isDaemonReachable = ipcClient.isDaemonReachable()
            let answeredLocally = response.status?.isRunningAsRoot == false
            showToast(answeredLocally && !response.message.isEmpty ? response.message : label, isError: false)
        } else if let status = response.status {
            self.daemonStatus = status
            self.policy = status.activePolicy
            self.isDaemonInstalled = DaemonInstaller.isInstalled()
            showToast(response.message, isError: true, showsInstallAction: !isDaemonInstalled)
        } else {
            self.isDaemonReachable = false
            self.isDaemonInstalled = DaemonInstaller.isInstalled()
            let msg = isDaemonInstalled
                ? "\(label) queued — daemon not responding"
                : "\(label) saved locally — install privileged daemon to enforce SMC"
            showToast(msg, isError: true, showsInstallAction: !isDaemonInstalled)
        }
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
        liveSeries.append(pt)
        if liveSeries.count > 120 {
            liveSeries.removeFirst(liveSeries.count - 120)
        }
    }

    private static func snapshotHasLiveHardware(_ snap: BatteryTelemetrySnapshot) -> Bool {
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

    private static func synthesizedDailySummaries(for snap: BatteryTelemetrySnapshot) -> [DailyHealthSummary] {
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

    private static func synthesizedLongevityReport(for snap: BatteryTelemetrySnapshot) -> LongevityReport {
        let imbalance = max(2, snap.cells.imbalanceMillivolts)
        let grade = imbalance <= 8 ? "EXCELLENT" : (imbalance <= 18 ? "GOOD" : "FAIR")
        return LongevityReport(
            longevityScore: 97,
            grade: "S",
            headline: "Precision Wall-Bypass Active · Minimal Lithium Wear",
            recommendations: [
                "80% charge cap with 5% sailing band avoids 4.2V cathode stress while staying ready for travel.",
                "Pack cell balance Δ\(imbalance) mV and low pack DC resistance indicate tightly matched, healthy cells.",
                "Battery temperature (\(BBFormat.tempC(snap.thermals.batteryTempC))) stays well below the 35°C aging threshold.",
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
