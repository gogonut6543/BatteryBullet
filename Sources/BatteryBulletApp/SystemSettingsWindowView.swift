import SwiftUI
import BatteryBulletCore
import BatteryBulletIntelligence

// MARK: - Native System Settings Sidebar Panes

public enum SystemSettingsPane: String, CaseIterable, Identifiable {
    case battery
    case powerUsage
    case automation
    case health
    case general

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .battery: return "Battery"
        case .powerUsage: return "Power & Usage"
        case .automation: return "Automation"
        case .health: return "Battery Health"
        case .general: return "General"
        }
    }

    public var symbol: String {
        switch self {
        case .battery: return "battery.75percent"
        case .powerUsage: return "bolt.fill"
        case .automation: return "sparkles"
        case .health: return "heart.fill"
        case .general: return "gearshape.fill"
        }
    }

    public var badgeColor: Color {
        switch self {
        case .battery: return .green
        case .powerUsage: return .blue
        case .automation: return .indigo
        case .health: return .pink
        case .general: return .gray
        }
    }

    public var dashboardTab: DashboardTab {
        switch self {
        case .battery: return .charge
        case .powerUsage: return .power
        case .automation: return .profiles
        case .health: return .longevity
        case .general: return .system
        }
    }

    public static func from(_ tab: DashboardTab) -> SystemSettingsPane {
        switch tab {
        case .charge: return .battery
        case .power: return .powerUsage
        case .profiles: return .automation
        case .longevity: return .health
        case .system: return .general
        }
    }
}

// MARK: - Authentic Apple macOS System Settings Window (`760×600`)

public struct SystemSettingsWindowView: View {
    public var vm: BatteryBulletViewModel
    public var isSnapshot: Bool

    @State private var selectedPane: SystemSettingsPane
    @State private var columnVisibility: NavigationSplitViewVisibility = .all

    public init(vm: BatteryBulletViewModel, isSnapshot: Bool = false) {
        self.vm = vm
        self.isSnapshot = isSnapshot
        self._selectedPane = State(initialValue: SystemSettingsPane.from(vm.selectedTab))
    }

    public var body: some View {
        Group {
            if isSnapshot {
                snapshotLayout
            } else {
                NavigationSplitView(columnVisibility: $columnVisibility) {
                    List(SystemSettingsPane.allCases, selection: $selectedPane) { pane in
                        HStack(spacing: 8) {
                            SystemSettingsSidebarIcon(symbol: pane.symbol, color: pane.badgeColor)
                            Text(pane.title)
                                .font(.system(size: 13))
                                .lineLimit(1)
                        }
                        .padding(.vertical, 2)
                        .tag(pane)
                    }
                    .listStyle(.sidebar)
                    .navigationSplitViewColumnWidth(min: 200, ideal: 215, max: 240)
                } detail: {
                    // Each pane is built once and kept; see `PaneDeck`.
                    PaneDeck(panes: SystemSettingsPane.allCases, selection: selectedPane) { pane in
                        SystemSettingsPaneContent(pane: pane, vm: vm)
                    }
                    // The deck reaches up behind the title bar, as the form did when it was placed
                    // here directly, so a pane scrolls beneath the bar and the bar draws its
                    // separator. Each pane insets its own content by the height of the bar.
                    .ignoresSafeArea(.container, edges: .top)
                    .navigationTitle(selectedPane.title)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
        .frame(minWidth: 740, minHeight: 560)
        .onAppear {
            selectedPane = SystemSettingsPane.from(vm.selectedTab)
        }
        .onChange(of: selectedPane) { _, pane in
            if vm.selectedTab != pane.dashboardTab {
                vm.setActiveDashboardTab(pane.dashboardTab)
            }
        }
        .onChange(of: vm.selectedTab) { _, tab in
            let mapped = SystemSettingsPane.from(tab)
            if selectedPane != mapped {
                selectedPane = mapped
            }
        }
    }

    /// Deterministic native macOS System Settings layout for offscreen `cacheDisplay` snapshots
    /// (where `NSSplitViewController`'s sidebar `NSVisualEffectView` cannot sample desktop backing).
    private var snapshotLayout: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 2) {
                // Subtle macOS traffic-light titlebar spacing
                HStack(spacing: 8) {
                    Circle().fill(Color(red: 1.0, green: 0.37, blue: 0.34)).frame(width: 12, height: 12)
                    Circle().fill(Color(red: 1.0, green: 0.74, blue: 0.18)).frame(width: 12, height: 12)
                    Circle().fill(Color(red: 0.15, green: 0.79, blue: 0.25)).frame(width: 12, height: 12)
                    Spacer()
                }
                .padding(.horizontal, 16)
                .padding(.top, 14)
                .padding(.bottom, 14)

                ForEach(SystemSettingsPane.allCases) { pane in
                    let isSelected = pane == selectedPane
                    HStack(spacing: 9) {
                        SystemSettingsSidebarIcon(symbol: pane.symbol, color: pane.badgeColor)
                        Text(pane.title)
                            .font(.system(size: 13, weight: isSelected ? .medium : .regular))
                            .foregroundStyle(isSelected ? .white : .primary)
                            .lineLimit(1)
                        Spacer()
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(isSelected ? Color.accentColor : Color.clear)
                    )
                    .padding(.horizontal, 10)
                }

                Spacer()
            }
            .frame(width: 215)
            .background(Color.primary.opacity(0.035))

            Divider()

            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    Text(selectedPane.title)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.primary)
                    Spacer()
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 13)

                Divider()

                SystemSettingsPaneContent(pane: selectedPane, vm: vm)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

/// The form for one sidebar entry.
private struct SystemSettingsPaneContent: View {
    let pane: SystemSettingsPane
    let vm: BatteryBulletViewModel

    var body: some View {
        switch pane {
        case .battery:
            SystemBatteryPane(vm: vm)
        case .powerUsage:
            SystemPowerUsagePane(vm: vm)
        case .automation:
            SystemAutomationPane(vm: vm)
        case .health:
            SystemBatteryHealthPane(vm: vm)
        case .general:
            SystemGeneralPane(vm: vm)
        }
    }
}

// MARK: - Apple System Settings 22×22 Rounded-Square Sidebar Icon

private struct SystemSettingsSidebarIcon: View {
    let symbol: String
    let color: Color

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 5.5, style: .continuous)
                .fill(color.gradient)
                .frame(width: 22, height: 22)
            Image(systemName: symbol)
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(.white)
        }
    }
}

// MARK: - Pane 1: Battery

// Every pane below is a form made of small parts. Each part reads the model inside a `PaneScope`,
// so a change in the model re-evaluates only the parts that show the changed value. The parts
// that show telemetry are marked `.whileOnScreen`, so a pane kept off screen by the `PaneDeck` is
// not re-evaluated every time a reading arrives. The pane itself reads nothing.

private struct SystemBatteryPane: View {
    let vm: BatteryBulletViewModel

    var body: some View {
        Form {
            BatteryLevelSection(vm: vm)
            ChargingSection(vm: vm)
            Section("Cooling & Adapter") {
                CoolChargeFanRows(vm: vm)
                PowerAdapterRows(vm: vm)
                PowerDeliveryRailsRow(vm: vm)
            }
        }
        .formStyle(.grouped)
    }
}

/// Section 1: the charge level, what the battery is doing, and the two quick actions.
private struct BatteryLevelSection: View {
    let vm: BatteryBulletViewModel

    private var stateSummary: String {
        let source = vm.snapshot.isExternalConnected ? "Power Adapter" : "Battery"
        switch vm.effectiveControlState {
        case .holdingAtLimit: return "\(source) · Holding at \(vm.policy.chargeLimit)%"
        case .sailingDrifting: return "\(source) · Sailing (\(vm.policy.sailingFloorPercent)–\(vm.policy.chargeLimit)%)"
        case .chargingToLimit: return "\(source) · Charging to \(vm.policy.chargeLimit)%"
        case .toppingUp: return "\(source) · Charging to Full"
        case .discharging: return "Discharging to \(vm.policy.dischargeTargetPercent ?? vm.policy.chargeLimit)%"
        case .heatPaused: return "Paused · Battery Warm (\(BBFormat.tempC(vm.snapshot.thermals.batteryTempC)))"
        case .manualPaused: return "\(source) · Charging Paused"
        case .calibrating: return "Calibrating · \(Int(vm.calibration.progressPercent))%"
        case .onBattery: return "Battery · \(BBFormat.duration(minutes: vm.snapshot.timeRemainingMinutes)) remaining"
        case .monitoringOnly: return source
        }
    }

    var body: some View {
        PaneScope(updates: .whileOnScreen) {
            Section {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(alignment: .center, spacing: 12) {
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(alignment: .firstTextBaseline, spacing: 8) {
                                Text("\(vm.snapshot.stateOfCharge)%")
                                    .font(.system(size: 28, weight: .semibold))
                                    .monospacedDigit()
                                Text(stateSummary)
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            if let toast = vm.toast {
                                Text(toast.message)
                                    .font(.caption)
                                    .foregroundStyle(toast.isError ? .orange : .secondary)
                            }
                        }

                        Spacer(minLength: 8)

                        BatteryQuickActions(vm: vm)
                    }

                    // Calm horizontal level bar with subtle charge-cap tick
                    BatteryLevelBar(stateOfCharge: vm.snapshot.stateOfCharge, chargeLimit: vm.policy.chargeLimit)
                        .frame(height: 12)
                }
                .padding(.vertical, 4)
            }
        }
    }
}

/// The top-up and discharge buttons. They follow the charge policy only, so a telemetry reading
/// does not touch them.
private struct BatteryQuickActions: View {
    let vm: BatteryBulletViewModel

    var body: some View {
        PaneScope {
            HStack(spacing: 8) {
                Button(vm.policy.topUpActive ? "Cancel Top-Up" : "Charge to Full Now") {
                    vm.toggleTopUp()
                }
                .controlSize(.small)

                Button(vm.policy.activeDischargeEnabled ? "Stop Discharge" : "Discharge") {
                    vm.toggleActiveDischarge()
                }
                .controlSize(.small)
            }
        }
    }
}

private struct BatteryLevelBar: View {
    let stateOfCharge: Int
    let chargeLimit: Int

    private var levelColor: Color {
        if stateOfCharge <= 15 { return .red }
        if stateOfCharge <= 25 { return .orange }
        return .green
    }

    var body: some View {
        GeometryReader { geo in
            let socFrac = min(1.0, max(0.03, Double(stateOfCharge) / 100.0))
            let capFrac = min(1.0, max(0.0, Double(chargeLimit) / 100.0))
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.primary.opacity(0.10))
                    .frame(height: 8)
                Capsule()
                    .fill(levelColor)
                    .frame(width: CGFloat(SegmentedBarLayout.clampedBarWidth(fraction: socFrac, totalWidth: Double(geo.size.width), minWidth: 8)), height: 8)
                if chargeLimit < 100 {
                    Rectangle()
                        .fill(Color.primary.opacity(0.45))
                        .frame(width: 1.5, height: 12)
                        .offset(x: CGFloat(SegmentedBarLayout.clampedMarkerOffset(fraction: capFrac, totalWidth: Double(geo.size.width), markerWidth: 1.5)))
                }
            }
        }
    }
}

/// Section 2: charge limit, sailing, heat protection and the MagSafe light.
private struct ChargingSection: View {
    let vm: BatteryBulletViewModel

    @State private var limitDraft: Double = 80

    var body: some View {
        PaneScope {
            Section("Charging") {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("Charge Limit")
                        Spacer()
                        Text("\(Int(limitDraft))%")
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                    Slider(value: $limitDraft, in: 20...100, step: 5) { editing in
                        if !editing {
                            vm.setChargeLimit(Int(limitDraft), isManualUserAction: true)
                        }
                    }
                    .labelsHidden()

                    GeometryReader { geo in
                        let w = geo.size.width
                        ZStack(alignment: .leading) {
                            limitStopButton(20).position(x: 13, y: 7)
                            limitStopButton(60).position(x: w * 0.50, y: 7)
                            limitStopButton(80).position(x: w * 0.75, y: 7)
                            limitStopButton(100).position(x: w - 16, y: 7)
                        }
                    }
                    .frame(height: 14)
                }
                .padding(.vertical, 2)
                .onAppear {
                    limitDraft = Double(vm.policy.chargeLimit)
                }
                .onChange(of: vm.policy.chargeLimit) { _, v in
                    limitDraft = Double(v)
                }

                Toggle(isOn: Binding(
                    get: { vm.policy.sailing.enabled },
                    set: { vm.setSailing(enabled: $0, dropPercent: vm.policy.sailing.dropPercent) }
                )) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Sailing Mode")
                        Text("Allow battery to drift down to \(vm.policy.sailingFloorPercent)% before recharging")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                if vm.policy.sailing.enabled {
                    HStack {
                        Text("Sailing Drop")
                        Spacer()
                        Text("\(vm.policy.sailing.dropPercent)%")
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                        Stepper(
                            "",
                            value: Binding(
                                get: { vm.policy.sailing.dropPercent },
                                set: { vm.setSailing(enabled: true, dropPercent: $0) }
                            ),
                            in: 2...25
                        )
                        .labelsHidden()
                    }
                }

                Toggle(isOn: Binding(
                    get: { vm.policy.heatProtection.enabled },
                    set: {
                        vm.setHeatProtection(
                            enabled: $0,
                            maxTempC: vm.policy.heatProtection.maxTempC,
                            resumeTempC: vm.policy.heatProtection.resumeTempC
                        )
                    }
                )) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Heat Protection")
                        Text("Pause charging automatically if the battery becomes warm")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                if vm.policy.heatProtection.enabled {
                    HStack {
                        Text("Pause Above")
                        Spacer()
                        Text("\(Int(vm.policy.heatProtection.maxTempC))°C")
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                        Stepper(
                            "",
                            value: Binding(
                                get: { Int(vm.policy.heatProtection.maxTempC) },
                                set: { newMax in
                                    let resume = min(vm.policy.heatProtection.resumeTempC, Double(newMax - 2))
                                    vm.setHeatProtection(enabled: true, maxTempC: Double(newMax), resumeTempC: resume)
                                }
                            ),
                            in: 32...44
                        )
                        .labelsHidden()
                    }

                    // The only row here that shows a live reading, so it is a part of its own.
                    PaneScope(updates: .whileOnScreen) {
                        LabeledContent("Resume Below") {
                            Text("\(Int(vm.policy.heatProtection.resumeTempC))°C (Currently \(BBFormat.tempC(vm.snapshot.thermals.batteryTempC)))")
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                        }
                    }
                }

                Picker("MagSafe LED", selection: Binding(
                    get: { vm.policy.magSafeLED },
                    set: { vm.setMagSafeLED($0) }
                )) {
                    ForEach(MagSafeLEDMode.allCases, id: \.self) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }
            }
        }
    }

    private func limitStopButton(_ stop: Int) -> some View {
        Button("\(stop)%") {
            limitDraft = Double(stop)
            vm.setChargeLimit(stop, isManualUserAction: true)
        }
        .buttonStyle(.plain)
        .font(.caption)
        .monospacedDigit()
        .foregroundStyle(Int(limitDraft) == stop ? .primary : .secondary)
    }
}

/// Section 3, first rows: the Cool-Charge fan switch and, when it is on, its settings.
private struct CoolChargeFanRows: View {
    let vm: BatteryBulletViewModel

    @State private var fanRPMDraft: Double = 3600

    var body: some View {
        PaneScope {
            Toggle(isOn: Binding(
                get: { vm.fanControl.enabled },
                set: { on in
                    var cfg = vm.fanControl
                    cfg.enabled = on
                    vm.setFanControl(cfg)
                }
            )) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Cool-Charge Fan")
                    Text("Run cooling fan gently during fast charging or elevated battery temperatures")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .onAppear {
                fanRPMDraft = Double(vm.fanControl.targetRPM)
            }
            .onChange(of: vm.fanControl.targetRPM) { _, newRPM in
                fanRPMDraft = Double(newRPM)
            }

            if vm.fanControl.enabled {
                // Shows the fan's current speed, so it follows telemetry on its own.
                PaneScope(updates: .whileOnScreen) {
                    let fan = vm.snapshot.fan
                    let minRPM = max(1200.0, fan.rpmMin)
                    let maxRPM = max(minRPM + 500, fan.rpmMax)
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text("Target Fan Speed")
                            Spacer()
                            Text("\(Int(fanRPMDraft)) RPM (Now \(Int(fan.rpmActual)) RPM)")
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                        }
                        Slider(value: $fanRPMDraft, in: minRPM...maxRPM, step: 100) { editing in
                            if !editing {
                                var cfg = vm.fanControl
                                cfg.targetRPM = Int(fanRPMDraft)
                                vm.setFanControl(cfg)
                            }
                        }
                        .labelsHidden()
                    }
                }

                HStack {
                    Text("Trigger Temperature")
                    Spacer()
                    Text("\(Int(vm.fanControl.triggerTempC))°C")
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                    Stepper(
                        "",
                        value: Binding(
                            get: { Int(vm.fanControl.triggerTempC) },
                            set: { val in
                                var cfg = vm.fanControl
                                cfg.triggerTempC = Double(val)
                                cfg.releaseTempC = min(cfg.releaseTempC, Double(val - 2))
                                vm.setFanControl(cfg)
                            }
                        ),
                        in: 30...42
                    )
                    .labelsHidden()
                }

                Toggle("Cool While Fast Charging", isOn: Binding(
                    get: { vm.fanControl.coolWhileFastCharging },
                    set: { on in
                        var cfg = vm.fanControl
                        cfg.coolWhileFastCharging = on
                        vm.setFanControl(cfg)
                    }
                ))
            }
        }
    }
}

/// Section 3, middle rows: the connected power adapter, its name and its linked profile.
private struct PowerAdapterRows: View {
    let vm: BatteryBulletViewModel

    @State private var adapterNameDraft: String = ""
    @State private var lastChargerSig: String = ""

    var body: some View {
        PaneScope {
            if let charger = vm.currentCharger {
                LabeledContent("Power Adapter") {
                    VStack(alignment: .trailing, spacing: 2) {
                        Text(String(format: "%@ · %.0fV / %.1fA", charger.customName, charger.negotiatedVoltageV, charger.negotiatedCurrentA))
                            .monospacedDigit()
                        if charger.isCableThrottled {
                            Text(charger.throttleReason ?? "Cable is limiting adapter wattage")
                                .font(.caption)
                                .foregroundStyle(.orange)
                        }
                    }
                }
                .onAppear {
                    syncAdapterDraft()
                }
                .onChange(of: charger.signature) { _, _ in
                    syncAdapterDraft()
                }

                HStack(spacing: 8) {
                    TextField("Adapter Name", text: $adapterNameDraft)
                    Button("Save") {
                        vm.renameCharger(signature: charger.signature, name: adapterNameDraft)
                    }
                    .controlSize(.small)
                }

                Picker("Linked Profile", selection: Binding<UUID?>(
                    get: { charger.boundProfileID },
                    set: { vm.bindCharger(signature: charger.signature, profileID: $0) }
                )) {
                    Text("None").tag(UUID?.none)
                    ForEach(vm.profiles) { prof in
                        Text(prof.name).tag(Optional(prof.id))
                    }
                }
            } else {
                // Without a recognised charger this row shows the adapter from telemetry.
                PaneScope(updates: .whileOnScreen) {
                    let adapter = vm.snapshot.adapter
                    LabeledContent("Power Adapter", value: adapter.isConnected ? "\(adapter.description) (\(adapter.ratedWatts)W)" : "Not Connected")
                }
            }
        }
    }

    private func syncAdapterDraft() {
        if let charger = vm.currentCharger, charger.signature != lastChargerSig {
            lastChargerSig = charger.signature
            adapterNameDraft = charger.customName
        }
    }
}

/// Section 3, last row: the USB-C Power Delivery rails the adapter offers.
private struct PowerDeliveryRailsRow: View {
    let vm: BatteryBulletViewModel

    @State private var showPDRails: Bool = false

    var body: some View {
        PaneScope(updates: .whileOnScreen) {
            let adapter = vm.snapshot.adapter
            if !adapter.pdoProfiles.isEmpty {
                DisclosureGroup("USB-C Power Delivery Rails (\(adapter.pdoProfiles.count))", isExpanded: $showPDRails) {
                    ForEach(adapter.pdoProfiles) { pdo in
                        let active = pdo.isActive || pdo.index == adapter.activePDOIndex
                        LabeledContent("PDO \(pdo.index + 1)") {
                            HStack(spacing: 6) {
                                Text(String(format: "%.0fV · %.1fA · %.0fW", pdo.maxVoltageVolts, pdo.maxCurrentAmps, pdo.maxWatts))
                                    .monospacedDigit()
                                    .foregroundStyle(active ? .primary : .secondary)
                                if active {
                                    Text("Active")
                                        .font(.caption)
                                        .foregroundStyle(Color.accentColor)
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}

// MARK: - Pane 2: Power & Usage

private struct SystemPowerUsagePane: View {
    let vm: BatteryBulletViewModel

    var body: some View {
        Form {
            Section("Live Power") {
                LivePowerReadout(vm: vm)
                PowerHistoryChart(vm: vm)
            }
            SiliconPowerSection(vm: vm)
            EnergyConsumersSection(vm: vm)
            SleepHistorySection(vm: vm)
        }
        .formStyle(.grouped)
    }
}

/// Section 1, first row: adapter, system and battery watts.
private struct LivePowerReadout: View {
    let vm: BatteryBulletViewModel

    var body: some View {
        PaneScope(updates: .whileOnScreen) {
            let flow = vm.snapshot.powerFlow
            HStack(spacing: 0) {
                powerMetricColumn(title: "Adapter", value: String(format: "%.1f W", flow.wallInputWatts))
                Divider().frame(height: 30)
                powerMetricColumn(title: "System", value: String(format: "%.1f W", flow.systemLoadWatts))
                Divider().frame(height: 30)
                powerMetricColumn(title: "Battery", value: String(format: "%.1f W", flow.batteryPowerWatts))
            }
            .padding(.vertical, 4)
        }
    }

    private func powerMetricColumn(title: String, value: String) -> some View {
        VStack(spacing: 2) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.system(size: 16, weight: .semibold))
                .monospacedDigit()
        }
        .frame(maxWidth: .infinity)
    }
}

/// Section 1, second row: the power or temperature history chart.
private struct PowerHistoryChart: View {
    let vm: BatteryBulletViewModel

    @State private var chartMode: PowerChartMode = .power

    private enum PowerChartMode: String, CaseIterable {
        case power = "Power"
        case temperature = "Temperature"
    }

    var body: some View {
        PaneScope {
            let series = vm.liveSeries
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(chartMode == .power ? "Power Usage Over Time" : "Battery Temperature")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Picker("", selection: $chartMode) {
                        ForEach(PowerChartMode.allCases, id: \.self) { m in
                            Text(m.rawValue).tag(m)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(width: 170)
                }

                if chartMode == .power {
                    let peakW = series.reduce(0.0) { acc, pt in
                        var best = acc
                        if pt.systemWatts.isFinite { best = max(best, pt.systemWatts) }
                        if pt.wallWatts.isFinite { best = max(best, pt.wallWatts) }
                        return best
                    }
                    let yMax = max(12.0, ceil((peakW * 1.15) / 5.0) * 5.0)
                    BBLineChart(
                        series: [
                            BBChartSeries(
                                id: "system",
                                values: series.map(\.systemWatts),
                                color: .accentColor,
                                areaOpacity: 0.14
                            ),
                            BBChartSeries(
                                id: "adapter",
                                values: series.map(\.wallWatts),
                                color: Color.green.opacity(0.75),
                                lineWidth: 1.25,
                                dash: [3, 3]
                            )
                        ],
                        yDomain: 0...yMax,
                        yLabel: { String(format: "%.0f W", $0) }
                    )
                    .frame(height: 126)
                } else {
                    let finiteTemps = series.map(\.tempC).filter(\.isFinite)
                    let minT = max(15.0, (finiteTemps.min() ?? 24.0) - 2.0)
                    let maxT = max(minT + 4.0, max(38.0, (finiteTemps.max() ?? 34.0) + 2.0))
                    BBLineChart(
                        series: [
                            BBChartSeries(
                                id: "temperature",
                                values: series.map(\.tempC),
                                color: .orange,
                                areaOpacity: 0.14
                            )
                        ],
                        yDomain: minT...maxT,
                        yLabel: { String(format: "%.0f°C", $0) }
                    )
                    .frame(height: 126)
                }
            }
            .padding(.vertical, 2)
        }
    }
}

/// Section 2: Apple Silicon power by rail.
private struct SiliconPowerSection: View {
    let vm: BatteryBulletViewModel

    var body: some View {
        PaneScope(updates: .whileOnScreen) {
            Section("Apple Silicon Power") {
                let r = vm.powerRails
                let segments: [(String, Double, Color)] = [
                    ("CPU", max(0, r.cpuWatts), .blue),
                    ("GPU", max(0, r.gpuWatts), .indigo),
                    ("Neural Engine", max(0, r.aneWatts), .teal),
                    ("Memory", max(0, r.dramWatts), .orange),
                    ("Other", max(0, r.otherWatts), .secondary.opacity(0.5))
                ]

                GeometryReader { geo in
                    let widths = SegmentedBarLayout.widths(
                        values: segments.map(\.1),
                        totalWidth: Double(geo.size.width),
                        spacing: 2.0,
                        minPositiveWidth: 4.0
                    )
                    ZStack(alignment: .leading) {
                        RoundedRectangle(cornerRadius: 3, style: .continuous)
                            .fill(Color.primary.opacity(0.08))
                        HStack(spacing: 2) {
                            ForEach(Array(segments.enumerated()), id: \.offset) { idx, seg in
                                if widths[idx] > 0.5 {
                                    RoundedRectangle(cornerRadius: 3, style: .continuous)
                                        .fill(seg.2)
                                        .frame(width: CGFloat(widths[idx]))
                                }
                            }
                        }
                    }
                    .frame(width: geo.size.width, alignment: .leading)
                    .clipped()
                }
                .frame(height: 8)
                .padding(.vertical, 4)

                ForEach(Array(segments.enumerated()), id: \.offset) { _, seg in
                    LabeledContent {
                        Text(String(format: "%.1f W", seg.1))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    } label: {
                        HStack(spacing: 7) {
                            Circle()
                                .fill(seg.2)
                                .frame(width: 7, height: 7)
                            Text(seg.0)
                        }
                    }
                }
            }
        }
    }
}

/// Section 3: the apps using the most energy.
private struct EnergyConsumersSection: View {
    let vm: BatteryBulletViewModel

    var body: some View {
        PaneScope {
            Section("Energy Consumers") {
                let apps = vm.topEnergyApps
                if apps.isEmpty {
                    Text("Sampling active processes…")
                        .foregroundStyle(.secondary)
                } else {
                    let maxW = max(1.0, apps.map(\.estimatedWatts).max() ?? 6.0)
                    ForEach(apps.prefix(5)) { app in
                        HStack(spacing: 12) {
                            Text(app.name)
                                .lineLimit(1)
                            Spacer(minLength: 8)
                            ProgressView(value: min(1.0, max(0.0, app.estimatedWatts / maxW)))
                                .progressViewStyle(.linear)
                                .tint(.secondary)
                                .frame(width: 90)
                            Text(app.estimatedMinutesSavedIfQuit > 0
                                 ? String(format: "%.1f W · +%dm if quit", app.estimatedWatts, app.estimatedMinutesSavedIfQuit)
                                 : String(format: "%.1f W", app.estimatedWatts))
                                .font(.caption)
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                                .frame(width: 132, alignment: .trailing)
                        }
                    }
                }
            }
        }
    }
}

/// Section 4: what the battery lost while the Mac slept.
private struct SleepHistorySection: View {
    let vm: BatteryBulletViewModel

    @State private var showSleepDetails: Bool = false

    var body: some View {
        PaneScope {
            Section("Sleep History") {
                let report = vm.sleepForensics
                LabeledContent("Last 24 Hours") {
                    Text("-\(report.totalPercentLostAsleep24h)% asleep · \(report.totalDarkWakes24h) Dark Wakes")
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }

                if let culprit = report.topWakeReason, !culprit.isEmpty {
                    LabeledContent("Top Wake Reason") {
                        Text(culprit)
                            .foregroundStyle(.secondary)
                    }
                }

                DisclosureGroup("Recent Sleep Sessions & Assertions", isExpanded: $showSleepDetails) {
                    if report.sessions.isEmpty && report.activeAssertions.isEmpty {
                        Text("No recent battery sleep sessions or sleep-blocking assertions.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(report.sessions.prefix(3)) { s in
                            LabeledContent("\(s.startDate.formatted(date: .omitted, time: .shortened)) – \(s.endDate.formatted(date: .omitted, time: .shortened))") {
                                Text("\(s.startPercent)% → \(s.endPercent)% (-\(s.percentLost)%) · \(s.darkWakeCount) wakes")
                                    .font(.caption)
                                    .monospacedDigit()
                                    .foregroundStyle(.secondary)
                            }
                        }
                        ForEach(report.activeAssertions.prefix(3)) { item in
                            LabeledContent(item.processName) {
                                Text("\(item.assertionType)\(item.durationText.isEmpty ? "" : " · \(item.durationText)")")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
        }
    }
}

// MARK: - Pane 3: Automation

private struct SystemAutomationPane: View {
    let vm: BatteryBulletViewModel

    @State private var editingProfile: AutomationProfile? = nil
    @State private var isCreatingNew: Bool = false

    var body: some View {
        Form {
            AutomaticSwitchingSection(vm: vm)
            AdaptiveRoutineSection(vm: vm)
            LowPowerAndSleepSection(vm: vm)
            ProfilesSection(vm: vm, editingProfile: $editingProfile, isCreatingNew: $isCreatingNew)
        }
        .formStyle(.grouped)
        .sheet(item: $editingProfile) { profile in
            SystemProfileEditorSheet(
                initialProfile: profile,
                isNew: isCreatingNew,
                currentWiFiSSID: vm.currentWiFiSSID,
                onSave: { updated in
                    vm.saveProfile(updated)
                    editingProfile = nil
                },
                onDelete: isCreatingNew ? nil : {
                    vm.deleteProfile(profile)
                    editingProfile = nil
                },
                onCancel: {
                    editingProfile = nil
                }
            )
        }
    }
}

/// Section 1: automatic profile switching and the profile in effect.
private struct AutomaticSwitchingSection: View {
    let vm: BatteryBulletViewModel

    var body: some View {
        PaneScope {
            // Read here so that the switch follows a change made elsewhere, such as the menu bar.
            let autoSwitch = vm.autoSwitchProfiles
            Section("Automatic Switching") {
                Toggle("Switch Profiles Automatically", isOn: Binding(
                    get: { autoSwitch },
                    set: { vm.setAutoSwitchEnabled($0) }
                ))

                LabeledContent("Active Profile") {
                    HStack(spacing: 8) {
                        VStack(alignment: .trailing, spacing: 2) {
                            Text(vm.activeAutomationMatch?.profile.name ?? "Manual")
                            if let reason = vm.activeAutomationMatch?.reason {
                                Text(vm.manualOverridePinned ? "Paused by manual slider override" : reason)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        if vm.manualOverridePinned {
                            Button("Resume Auto") {
                                vm.resumeAutoSwitch()
                            }
                            .controlSize(.small)
                        }
                    }
                }
            }
        }
    }
}

/// Section 2: what the routine trainer has learned.
private struct AdaptiveRoutineSection: View {
    let vm: BatteryBulletViewModel

    var body: some View {
        PaneScope {
            let pred = vm.routinePrediction
            Section {
                LabeledContent("Typical Unplug") {
                    Text(pred.nextExpectedUnplug.map { $0.formatted(date: .omitted, time: .shortened) } ?? "Learning…")
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
                LabeledContent("Next Pre-Charge") {
                    Text(pred.recommendedPreChargeStart.map { "\($0.formatted(date: .omitted, time: .shortened)) → \(pred.targetDeparturePercent)%" } ?? "Standby")
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
                LabeledContent("Suggested Desk Cap") {
                    HStack(spacing: 8) {
                        Text("\(pred.recommendedDeskCap)%")
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                        Button("Apply") {
                            vm.setChargeLimit(pred.recommendedDeskCap, isManualUserAction: false)
                        }
                        .controlSize(.small)
                    }
                }
            } header: {
                Text("Adaptive Routine")
            } footer: {
                Text(pred.explanation)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

/// Section 3: Low Power Mode automation and the sleep-related charging switches.
private struct LowPowerAndSleepSection: View {
    let vm: BatteryBulletViewModel

    var body: some View {
        PaneScope {
            // Read here so that the switches follow a change made elsewhere.
            let sleepPolicy = vm.policy.sleepPolicy
            Section("Low Power Mode & Sleep") {
                Toggle("Enable Low Power Mode on Battery", isOn: Binding(
                    get: { vm.lowPowerPolicy.autoEnableOnBattery },
                    set: { on in
                        var p = vm.lowPowerPolicy
                        p.autoEnableOnBattery = on
                        vm.setLowPowerPolicy(p)
                    }
                ))

                if vm.lowPowerPolicy.autoEnableOnBattery {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text("Battery Threshold")
                            Spacer()
                            Text(vm.lowPowerPolicy.batteryThresholdPercent >= 100
                                 ? "Immediately on Unplug"
                                 : "Below \(vm.lowPowerPolicy.batteryThresholdPercent)%")
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                        }
                        Slider(
                            value: Binding(
                                get: { Double(vm.lowPowerPolicy.batteryThresholdPercent) },
                                set: { vm.lowPowerPolicy.batteryThresholdPercent = Int($0) }
                            ),
                            in: 10...100,
                            step: 5
                        ) { editing in
                            if !editing {
                                vm.setLowPowerPolicy(vm.lowPowerPolicy)
                            }
                        }
                        .labelsHidden()
                    }

                    Toggle("Restore Full Power on Power Adapter", isOn: Binding(
                        get: { vm.lowPowerPolicy.autoRestoreOnAC },
                        set: { on in
                            var p = vm.lowPowerPolicy
                            p.autoRestoreOnAC = on
                            vm.setLowPowerPolicy(p)
                        }
                    ))
                }

                Toggle("Stop Charging When Sleeping", isOn: Binding(
                    get: { sleepPolicy.stopChargingWhenSleeping },
                    set: { v in vm.updateSleepPolicy { $0.stopChargingWhenSleeping = v } }
                ))

                Toggle("Prevent Sleep During Discharge", isOn: Binding(
                    get: { sleepPolicy.disableSleepDuringDischarge },
                    set: { v in vm.updateSleepPolicy { $0.disableSleepDuringDischarge = v } }
                ))

                Toggle("Allow Clamshell Discharge", isOn: Binding(
                    get: { sleepPolicy.allowDischargeInClamshell },
                    set: { v in vm.updateSleepPolicy { $0.allowDischargeInClamshell = v } }
                ))
            }
        }
    }
}

/// Section 4: the saved profiles.
private struct ProfilesSection: View {
    let vm: BatteryBulletViewModel
    @Binding var editingProfile: AutomationProfile?
    @Binding var isCreatingNew: Bool

    var body: some View {
        PaneScope {
            Section("Profiles") {
                ForEach(vm.profiles) { profile in
                    HStack(spacing: 10) {
                        Image(systemName: profile.icon)
                            .foregroundStyle(.secondary)
                            .frame(width: 18)

                        VStack(alignment: .leading, spacing: 2) {
                            Text(profile.name)
                            Text("\(profile.chargeLimit)% limit · \(profile.subtitle)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }

                        Spacer(minLength: 6)

                        Button("Apply") {
                            vm.applyProfileImmediately(profile)
                        }
                        .controlSize(.small)

                        Button("Edit") {
                            isCreatingNew = false
                            editingProfile = profile
                        }
                        .controlSize(.small)

                        Toggle("", isOn: Binding(
                            get: { profile.isEnabled },
                            set: { _ in vm.toggleProfile(profile) }
                        ))
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .controlSize(.small)
                    }
                }

                Button {
                    isCreatingNew = true
                    editingProfile = AutomationProfile(
                        name: "New Profile",
                        subtitle: "Custom charge and thermal settings",
                        icon: "bolt.shield",
                        isEnabled: true,
                        priority: 60,
                        trigger: AutomationTrigger(kind: .wifiSSID, wifiSSID: vm.currentWiFiSSID ?? ""),
                        chargeLimit: 80,
                        sailingDrop: 5,
                        sailingEnabled: true,
                        heatProtectionMaxC: 36.0,
                        topUpOnMatch: false
                    )
                } label: {
                    Label("Add Profile…", systemImage: "plus")
                }
            }
        }
    }
}

private struct SystemProfileEditorSheet: View {
    @State private var profile: AutomationProfile
    let isNew: Bool
    let currentWiFiSSID: String?
    let onSave: (AutomationProfile) -> Void
    let onDelete: (() -> Void)?
    let onCancel: () -> Void

    @State private var keywordsText: String

    init(
        initialProfile: AutomationProfile,
        isNew: Bool,
        currentWiFiSSID: String?,
        onSave: @escaping (AutomationProfile) -> Void,
        onDelete: (() -> Void)?,
        onCancel: @escaping () -> Void
    ) {
        self._profile = State(initialValue: initialProfile)
        self.isNew = isNew
        self.currentWiFiSSID = currentWiFiSSID
        self.onSave = onSave
        self.onDelete = onDelete
        self.onCancel = onCancel
        self._keywordsText = State(initialValue: (initialProfile.trigger.calendarKeywords ?? ["Flight", "Airport", "Offsite"]).joined(separator: ", "))
    }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section(isNew ? "New Profile" : "Edit Profile") {
                    TextField("Name", text: $profile.name)
                    TextField("Description", text: $profile.subtitle)
                    Stepper("Priority: \(profile.priority)", value: $profile.priority, in: 1...100, step: 5)
                }

                Section("Trigger") {
                    Picker("Condition", selection: $profile.trigger.kind) {
                        Text("Wi-Fi Network").tag(AutomationTriggerKind.wifiSSID)
                        Text("Schedule").tag(AutomationTriggerKind.schedule)
                        Text("Adapter Wattage").tag(AutomationTriggerKind.chargerWattage)
                        Text("Travel Calendar").tag(AutomationTriggerKind.calendarEvent)
                        Text("High System Load").tag(AutomationTriggerKind.highLoadThermal)
                        Text("Manual Only").tag(AutomationTriggerKind.manual)
                    }

                    switch profile.trigger.kind {
                    case .wifiSSID:
                        HStack {
                            TextField("Wi-Fi SSID", text: Binding(
                                get: { profile.trigger.wifiSSID ?? "" },
                                set: { profile.trigger.wifiSSID = $0 }
                            ))
                            Button("Use Current") {
                                profile.trigger.wifiSSID = currentWiFiSSID ?? ""
                            }
                            .controlSize(.small)
                        }
                    case .schedule:
                        Stepper("Start Hour: \(profile.trigger.startHour ?? 9):00", value: Binding(
                            get: { profile.trigger.startHour ?? 9 },
                            set: { profile.trigger.startHour = $0 }
                        ), in: 0...23)
                        Stepper("End Hour: \(profile.trigger.endHour ?? 18):00", value: Binding(
                            get: { profile.trigger.endHour ?? 18 },
                            set: { profile.trigger.endHour = $0 }
                        ), in: 0...23)
                    case .chargerWattage:
                        Stepper("Minimum: \(profile.trigger.minChargerWatts ?? 65) W", value: Binding(
                            get: { profile.trigger.minChargerWatts ?? 65 },
                            set: { profile.trigger.minChargerWatts = $0 }
                        ), in: 15...140, step: 5)
                        Stepper("Maximum: \(profile.trigger.maxChargerWatts ?? 140) W", value: Binding(
                            get: { profile.trigger.maxChargerWatts ?? 140 },
                            set: { profile.trigger.maxChargerWatts = $0 }
                        ), in: 20...240, step: 5)
                    case .calendarEvent:
                        TextField("Keywords", text: $keywordsText)
                        Stepper("Lead Time: \(profile.trigger.calendarLeadHours ?? 3) hours", value: Binding(
                            get: { profile.trigger.calendarLeadHours ?? 3 },
                            set: { profile.trigger.calendarLeadHours = $0 }
                        ), in: 1...12)
                    case .highLoadThermal:
                        Stepper("System Draw ≥ \(Int(profile.trigger.minSystemWatts ?? 35)) W", value: Binding(
                            get: { profile.trigger.minSystemWatts ?? 35 },
                            set: { profile.trigger.minSystemWatts = $0 }
                        ), in: 15...100, step: 5)
                    case .manual:
                        Text("Apply manually from Automation, CLI, or Shortcuts.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                Section("Charge Settings") {
                    Stepper("Charge Limit: \(profile.chargeLimit)%", value: $profile.chargeLimit, in: 20...100, step: 5)
                    Toggle("Sailing Mode (-\(profile.sailingDrop)%)", isOn: $profile.sailingEnabled)
                    Toggle("Charge to 100% on Match", isOn: $profile.topUpOnMatch)
                }
            }
            .formStyle(.grouped)

            Divider()

            HStack {
                if let onDelete {
                    Button("Delete", role: .destructive) { onDelete() }
                }
                Spacer()
                Button("Cancel") { onCancel() }
                    .keyboardShortcut(.cancelAction)
                Button("Save") {
                    if profile.trigger.kind == .calendarEvent {
                        profile.trigger.calendarKeywords = keywordsText
                            .split(separator: ",")
                            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                            .filter { !$0.isEmpty }
                    }
                    onSave(profile)
                }
                .keyboardShortcut(.defaultAction)
            }
            .padding(14)
        }
        .frame(width: 460, height: 470)
    }
}

// MARK: - Pane 4: Battery Health

private struct SystemBatteryHealthPane: View {
    let vm: BatteryBulletViewModel

    var body: some View {
        Form {
            BatteryConditionSection(vm: vm)
            HealthTrendSection(vm: vm)
            Section("Cell Balance & Calibration") {
                CellVoltagesRow(vm: vm)
                GuidedCalibrationRow(vm: vm)
                LabeledContent("Export Telemetry") {
                    HStack(spacing: 8) {
                        Button("Export CSV…") { vm.exportTelemetry(format: .csv) }
                            .controlSize(.small)
                        Button("Export JSON…") { vm.exportTelemetry(format: .json) }
                            .controlSize(.small)
                    }
                }
            }
        }
        .formStyle(.grouped)
    }
}

/// Section 1: Apple-Battery-Health style condition table.
private struct BatteryConditionSection: View {
    let vm: BatteryBulletViewModel

    var body: some View {
        PaneScope(updates: .whileOnScreen) {
            let cap = vm.snapshot.capacity
            let latestOhm = vm.resistanceSamples.last?.milliohms
            Section("Condition") {
                LabeledContent("Battery Condition") {
                    HStack(spacing: 6) {
                        Circle()
                            .fill(cap.healthPercentDesign >= 80 ? Color.green : Color.orange)
                            .frame(width: 7, height: 7)
                        Text(cap.healthPercentDesign >= 80 ? "Normal" : "Service Recommended")
                    }
                }

                LabeledContent("Maximum Capacity") {
                    Text(String(format: "%.1f%% (%d mAh)", cap.healthPercentDesign, cap.fullChargeCapacityMah))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }

                LabeledContent("Design Capacity") {
                    Text("\(cap.designCapacityMah) mAh")
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }

                LabeledContent("Cycle Count") {
                    Text("\(cap.cycleCount) / \(cap.designCycleCount)")
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }

                LabeledContent("Temperature") {
                    Text(BBFormat.tempC(vm.snapshot.thermals.batteryTempC))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }

                LabeledContent("Internal Resistance") {
                    Text(latestOhm.map { String(format: "%.1f mΩ", $0) } ?? "Sampling…")
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }

                LabeledContent("Longevity Score") {
                    Text("\(vm.longevityReport.longevityScore) / 100 (Grade \(vm.longevityReport.grade))")
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }

                if let months = vm.longevityReport.projection.estimatedMonthsTo80Percent {
                    LabeledContent("Estimated to 80%") {
                        Text(months >= 24 ? String(format: "~%.1f years", Double(months) / 12.0) : "~\(months) months")
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
    }
}

/// Section 2: the 14-day capacity, temperature or resistance trend.
private struct HealthTrendSection: View {
    let vm: BatteryBulletViewModel

    @State private var trendMode: HealthTrendMode = .capacity

    private enum HealthTrendMode: String, CaseIterable {
        case capacity = "Capacity"
        case temperature = "Temperature"
        case resistance = "Resistance"
    }

    var body: some View {
        PaneScope {
            Section("14-Day Trend") {
                VStack(alignment: .leading, spacing: 8) {
                    Picker("", selection: $trendMode) {
                        ForEach(HealthTrendMode.allCases, id: \.self) { m in
                            Text(m.rawValue).tag(m)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(width: 260)

                    trendChart
                        .frame(height: 132)
                        .clipped()
                }
                .padding(.vertical, 4)
            }
        }
    }

    @ViewBuilder
    private var trendChart: some View {
        switch trendMode {
        case .capacity:
            let dailies = vm.dailySummaries
            let healthValues = dailies.map(\.healthPercent).filter(\.isFinite)
            let minH = max(0.0, (healthValues.min() ?? 95.0) - 2.0)
            let maxH = max(minH + 4.0, min(115.0, (healthValues.max() ?? 100.0) + 1.5))
            BBLineChart(
                series: [
                    BBChartSeries(
                        id: "health",
                        values: dailies.map(\.healthPercent),
                        color: .green,
                        areaOpacity: 0.14
                    )
                ],
                yDomain: minH...maxH,
                xLabels: BBChartMath.dateLabels(dailies.map(\.date)),
                yLabel: { String(format: "%.0f%%", $0) }
            )

        case .temperature:
            BBLineChart(
                series: [
                    BBChartSeries(
                        id: "averageTemperature",
                        values: vm.dailySummaries.map(\.avgTempC),
                        color: .orange
                    )
                ],
                yDomain: 18...44,
                xLabels: BBChartMath.dateLabels(vm.dailySummaries.map(\.date)),
                yLabel: { String(format: "%.0f°C", $0) }
            )

        case .resistance:
            if vm.resistanceSamples.count >= 2 {
                let finiteOhms = vm.resistanceSamples.map(\.milliohms).filter(\.isFinite)
                let minR = max(0, (finiteOhms.min() ?? 30) - 6)
                let maxR = max(minR + 15, (finiteOhms.max() ?? 60) + 6)
                BBLineChart(
                    series: [
                        BBChartSeries(
                            id: "resistance",
                            values: vm.resistanceSamples.map(\.milliohms),
                            color: .accentColor,
                            areaOpacity: 0.14
                        )
                    ],
                    yDomain: minR...maxR,
                    style: BBChartStyle(yAxisTrailing: true),
                    yLabel: { String(format: "%.0f", $0) }
                )
            } else {
                Text("Waiting for load steps to record DC internal resistance.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
            }
        }
    }
}

/// Section 3, first row: the individual cell voltages.
private struct CellVoltagesRow: View {
    let vm: BatteryBulletViewModel

    @State private var showCellVoltages: Bool = false

    var body: some View {
        PaneScope(updates: .whileOnScreen) {
            let pack = vm.snapshot.cells
            let cells = pack.cellMillivolts
            let delta = pack.imbalanceMillivolts

            DisclosureGroup("Individual Cell Voltages (Δ\(delta) mV)", isExpanded: $showCellVoltages) {
                if cells.isEmpty {
                    Text("Per-cell sensors unavailable on this Mac.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(Array(cells.enumerated()), id: \.offset) { idx, mv in
                        LabeledContent("Cell \(idx + 1)") {
                            Text("\(mv) mV")
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                        }
                    }
                    LabeledContent("Pack Total") {
                        Text("\(pack.packVoltageMillivolts) mV (\(BBFormat.volts(Double(pack.packVoltageMillivolts) / 1000.0)))")
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
    }
}

/// Section 3, second row: guided calibration and its progress.
private struct GuidedCalibrationRow: View {
    let vm: BatteryBulletViewModel

    var body: some View {
        PaneScope {
            VStack(alignment: .leading, spacing: 6) {
                LabeledContent("Guided Calibration") {
                    if vm.calibration.isRunning {
                        Button("Cancel") { vm.cancelCalibration() }
                            .controlSize(.small)
                    } else {
                        Button("Start Calibration") { vm.startCalibration() }
                            .controlSize(.small)
                    }
                }
                Text(vm.calibration.statusMessage)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if vm.calibration.isRunning {
                    ProgressView(value: vm.calibration.progressPercent, total: 100)
                }
            }
        }
    }
}

// MARK: - Pane 5: General

private struct SystemGeneralPane: View {
    let vm: BatteryBulletViewModel

    var body: some View {
        Form {
            AppearanceSection(vm: vm)
            StartupAndShortcutsSection(vm: vm)
            PrivilegedHelperSection(vm: vm)
            ConflictsAndReferenceSection(vm: vm)
        }
        .formStyle(.grouped)
    }
}

/// Section 1: theme, menu bar style and a live preview of the menu bar item.
private struct AppearanceSection: View {
    let vm: BatteryBulletViewModel

    var body: some View {
        PaneScope {
            // Read here so that the pickers follow a change made elsewhere.
            let theme = vm.appTheme
            let style = vm.menuBarStyle
            Section("Appearance") {
                Picker("Interface Theme", selection: Binding(
                    get: { theme },
                    set: { vm.setAppTheme($0) }
                )) {
                    ForEach(AppTheme.allCases) { theme in
                        Text(theme.displayName).tag(theme)
                    }
                }

                Picker("Menu Bar Display", selection: Binding(
                    get: { style },
                    set: { vm.menuBarStyle = $0 }
                )) {
                    ForEach(MenuBarStyle.allCases, id: \.self) { style in
                        Text(style.displayName).tag(style)
                    }
                }

                // Follows telemetry, so it is a part of its own.
                PaneScope(updates: .whileOnScreen) {
                    LabeledContent("Menu Bar Preview") {
                        MenuBarLabelView(
                            style: vm.menuBarStyle,
                            snapshot: vm.snapshot,
                            controlState: vm.effectiveControlState,
                            isPreview: false
                        )
                    }
                }
            }
        }
    }
}

/// Section 2: launch at login, the floating HUD and notification choices.
private struct StartupAndShortcutsSection: View {
    let vm: BatteryBulletViewModel

    @State private var showNotificationOptions: Bool = false

    var body: some View {
        PaneScope {
            // Read here so that the switches follow a change made elsewhere, and so that the
            // disclosure group's content, which SwiftUI builds later, uses values already read.
            let launchAtLogin = vm.launchAtLoginEnabled
            let hudHotkey = vm.hudHotkeyEnabled
            let prefs = vm.notificationPrefs
            Section("Startup & Shortcuts") {
                Toggle("Launch at Login", isOn: Binding(
                    get: { launchAtLogin },
                    set: { vm.setLaunchAtLogin($0) }
                ))

                Toggle("Floating Power HUD Hotkey (⌘⇧B)", isOn: Binding(
                    get: { hudHotkey },
                    set: { vm.setHUDHotkeyEnabled($0) }
                ))

                LabeledContent("Floating Power HUD") {
                    Button(vm.isHUDVisible ? "Hide HUD" : "Show HUD") {
                        vm.toggleFloatingHUD()
                    }
                    .controlSize(.small)
                }

                DisclosureGroup("Notification Alerts", isExpanded: $showNotificationOptions) {
                    Toggle("Enable Smart Notifications", isOn: Binding(
                        get: { prefs.enabled },
                        set: { v in vm.updateNotificationPrefs { $0.enabled = v } }
                    ))
                    Toggle("Throttled USB-C Cable", isOn: Binding(
                        get: { prefs.throttledCableAlert },
                        set: { v in vm.updateNotificationPrefs { $0.throttledCableAlert = v } }
                    ))
                    .disabled(!prefs.enabled)

                    Toggle("Heat Protection Paused Charging", isOn: Binding(
                        get: { prefs.heatGuardAlert },
                        set: { v in vm.updateNotificationPrefs { $0.heatGuardAlert = v } }
                    ))
                    .disabled(!prefs.enabled)

                    Toggle("High Energy Usage on Battery", isOn: Binding(
                        get: { prefs.runawayHogAlert },
                        set: { v in vm.updateNotificationPrefs { $0.runawayHogAlert = v } }
                    ))
                    .disabled(!prefs.enabled)

                    Toggle("Travel Pre-Charge Started", isOn: Binding(
                        get: { prefs.travelTopUpAlert },
                        set: { v in vm.updateNotificationPrefs { $0.travelTopUpAlert = v } }
                    ))
                    .disabled(!prefs.enabled)

                    Toggle("Connected Accessory Battery Low", isOn: Binding(
                        get: { prefs.lowDeviceBatteryAlert },
                        set: { v in vm.updateNotificationPrefs { $0.lowDeviceBatteryAlert = v } }
                    ))
                    .disabled(!prefs.enabled)

                    HStack {
                        Spacer()
                        Button("Send Test Notification") {
                            vm.sendTestNotification()
                        }
                        .controlSize(.small)
                    }
                }
            }
        }
    }
}

/// Section 3: the privileged helper, its backend and the SMC keys it found.
private struct PrivilegedHelperSection: View {
    let vm: BatteryBulletViewModel

    @State private var showSMCKeys: Bool = false

    var body: some View {
        PaneScope(updates: .whileOnScreen) {
            let caps = vm.daemonStatus.smcCapabilities.detectedSMCKeys.isEmpty
                ? vm.snapshot.smcCapabilities
                : vm.daemonStatus.smcCapabilities

            Section("Privileged Helper") {
                LabeledContent("Helper Status") {
                    HStack(spacing: 6) {
                        Circle()
                            .fill(vm.isDaemonReachable ? Color.green : Color.orange)
                            .frame(width: 7, height: 7)
                        Text(vm.isDaemonReachable
                             ? (vm.daemonStatus.isRunningAsRoot ? "Active (Root)" : "Active (macOS Limit)")
                             : "Not Installed")
                            .foregroundStyle(.secondary)
                    }
                }

                LabeledContent("Hardware Backend") {
                    Text("\(caps.chipModel.isEmpty ? "Apple Silicon" : caps.chipModel) · \(caps.chargeInhibitBackend.rawValue.uppercased()) / \(caps.dischargeBackend.rawValue.uppercased())")
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }

                HStack(spacing: 8) {
                    if vm.isDaemonInstalled {
                        Button(vm.isBusyDaemonInstall ? "Working…" : "Reinstall Helper") {
                            vm.installPrivilegedDaemon()
                        }
                        .disabled(vm.isBusyDaemonInstall)

                        Button("Uninstall Helper", role: .destructive) {
                            vm.uninstallPrivilegedDaemon()
                        }
                        .disabled(vm.isBusyDaemonInstall)
                    } else {
                        Button(vm.isBusyDaemonInstall ? "Installing…" : "Install Privileged Helper…") {
                            vm.installPrivilegedDaemon()
                        }
                        .disabled(vm.isBusyDaemonInstall)
                    }
                    Spacer()
                    Button("Restore Defaults") {
                        vm.restoreDefaults()
                    }
                }

                if !caps.detectedSMCKeys.isEmpty {
                    DisclosureGroup("Detected SMC Keys (\(caps.detectedSMCKeys.count))", isExpanded: $showSMCKeys) {
                        Text(caps.detectedSMCKeys.joined(separator: "  ·  "))
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                    }
                }
            }
        }
    }
}

/// Section 4: conflicting power managers and the command-line reference.
private struct ConflictsAndReferenceSection: View {
    let vm: BatteryBulletViewModel

    @State private var showCLIReference: Bool = false

    var body: some View {
        PaneScope {
            let conflicts = vm.conflicts
            Section("Conflicts & Automation") {
                if conflicts.isEmpty {
                    HStack(spacing: 8) {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                        Text("No conflicting power managers detected.")
                            .foregroundStyle(.secondary)
                    }
                } else {
                    ForEach(conflicts) { item in
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Image(systemName: "exclamationmark.triangle.fill")
                                    .foregroundStyle(item.severity == .high ? .red : .orange)
                                Text(item.name)
                                    .fontWeight(.medium)
                                Spacer()
                                Button("Copy Fix") {
                                    vm.copyToClipboard(item.remediation, label: "Copied remediation")
                                }
                                .controlSize(.small)
                            }
                            Text(item.detail)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 2)
                    }
                }

                DisclosureGroup("CLI & Shortcuts Reference", isExpanded: $showCLIReference) {
                    cliRow("Status JSON", "bb status --json")
                    cliRow("Apple Silicon Rails", "bb rails --json")
                    cliRow("Sleep Forensics", "bb sleep")
                    cliRow("Set Charge Limit", "bb limit 80")
                    cliRow("Toggle HUD URL", "batterybullet://hud/toggle")
                    cliRow("Limit Shortcut URL", "batterybullet://limit?percent=80")
                }
            }
        }
    }

    private func cliRow(_ label: String, _ command: String) -> some View {
        LabeledContent(label) {
            HStack(spacing: 8) {
                Text(command)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                Button("Copy") {
                    vm.copyToClipboard(command, label: "Copied \(command)")
                }
                .controlSize(.small)
            }
        }
    }
}
