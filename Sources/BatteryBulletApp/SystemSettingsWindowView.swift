import SwiftUI
import Charts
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
    @ObservedObject public var vm: BatteryBulletViewModel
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
                    detailPane(for: selectedPane)
                        .id(selectedPane)
                        .navigationTitle(selectedPane.title)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
        .frame(minWidth: 740, minHeight: 560)
        .onAppear {
            selectedPane = SystemSettingsPane.from(vm.selectedTab)
            if !isSnapshot {
                vm.setDashboardVisible(true)
            }
        }
        .onDisappear {
            if !isSnapshot {
                vm.setDashboardVisible(false)
            }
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

                detailPane(for: selectedPane)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    @ViewBuilder
    private func detailPane(for pane: SystemSettingsPane) -> some View {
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

private struct SystemBatteryPane: View {
    @ObservedObject var vm: BatteryBulletViewModel

    @State private var limitDraft: Double = 80
    @State private var fanRPMDraft: Double = 3600
    @State private var adapterNameDraft: String = ""
    @State private var lastChargerSig: String = ""
    @State private var showPDRails: Bool = false

    private var levelColor: Color {
        if vm.snapshot.stateOfCharge <= 15 { return .red }
        if vm.snapshot.stateOfCharge <= 25 { return .orange }
        return .green
    }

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
        Form {
            // Section 1: Hero Battery Level Summary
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

                    // Calm horizontal level bar with subtle charge-cap tick
                    GeometryReader { geo in
                        let socFrac = min(1.0, max(0.03, Double(vm.snapshot.stateOfCharge) / 100.0))
                        let capFrac = min(1.0, max(0.0, Double(vm.policy.chargeLimit) / 100.0))
                        ZStack(alignment: .leading) {
                            Capsule()
                                .fill(Color.primary.opacity(0.10))
                                .frame(height: 8)
                            Capsule()
                                .fill(levelColor)
                                .frame(width: CGFloat(SegmentedBarLayout.clampedBarWidth(fraction: socFrac, totalWidth: Double(geo.size.width), minWidth: 8)), height: 8)
                            if vm.policy.chargeLimit < 100 {
                                Rectangle()
                                    .fill(Color.primary.opacity(0.45))
                                    .frame(width: 1.5, height: 12)
                                    .offset(x: CGFloat(SegmentedBarLayout.clampedMarkerOffset(fraction: capFrac, totalWidth: Double(geo.size.width), markerWidth: 1.5)))
                            }
                        }
                    }
                    .frame(height: 12)
                }
                .padding(.vertical, 4)
            }

            // Section 2: Charging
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

                    LabeledContent("Resume Below") {
                        Text("\(Int(vm.policy.heatProtection.resumeTempC))°C (Currently \(BBFormat.tempC(vm.snapshot.thermals.batteryTempC)))")
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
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

            // Section 3: Cooling & Adapter
            Section("Cooling & Adapter") {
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

                if vm.fanControl.enabled {
                    let minRPM = max(1200.0, vm.snapshot.fan.rpmMin)
                    let maxRPM = max(minRPM + 500, vm.snapshot.fan.rpmMax)
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text("Target Fan Speed")
                            Spacer()
                            Text("\(Int(fanRPMDraft)) RPM (Now \(Int(vm.snapshot.fan.rpmActual)) RPM)")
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
                    LabeledContent("Power Adapter", value: vm.snapshot.adapter.isConnected ? "\(vm.snapshot.adapter.description) (\(vm.snapshot.adapter.ratedWatts)W)" : "Not Connected")
                }

                if !vm.snapshot.adapter.pdoProfiles.isEmpty {
                    DisclosureGroup("USB-C Power Delivery Rails (\(vm.snapshot.adapter.pdoProfiles.count))", isExpanded: $showPDRails) {
                        ForEach(vm.snapshot.adapter.pdoProfiles) { pdo in
                            let active = pdo.isActive || pdo.index == vm.snapshot.adapter.activePDOIndex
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
        .formStyle(.grouped)
        .onAppear {
            limitDraft = Double(vm.policy.chargeLimit)
            fanRPMDraft = Double(vm.fanControl.targetRPM)
            syncAdapterDraft()
        }
        .onChange(of: vm.policy.chargeLimit) { _, v in
            limitDraft = Double(v)
        }
        .onChange(of: vm.currentCharger?.signature) { _, _ in
            syncAdapterDraft()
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

    private func syncAdapterDraft() {
        if let charger = vm.currentCharger, charger.signature != lastChargerSig {
            lastChargerSig = charger.signature
            adapterNameDraft = charger.customName
        }
    }
}

// MARK: - Pane 2: Power & Usage

private struct SystemPowerUsagePane: View {
    @ObservedObject var vm: BatteryBulletViewModel

    @State private var chartMode: PowerChartMode = .power
    @State private var showSleepDetails: Bool = false

    private enum PowerChartMode: String, CaseIterable {
        case power = "Power"
        case temperature = "Temperature"
    }

    var body: some View {
        Form {
            // Section 1: Live Power + Calm Apple-style Swift Chart
            Section("Live Power") {
                HStack(spacing: 0) {
                    powerMetricColumn(title: "Adapter", value: String(format: "%.1f W", vm.snapshot.powerFlow.wallInputWatts))
                    Divider().frame(height: 30)
                    powerMetricColumn(title: "System", value: String(format: "%.1f W", vm.snapshot.powerFlow.systemLoadWatts))
                    Divider().frame(height: 30)
                    powerMetricColumn(title: "Battery", value: String(format: "%.1f W", vm.snapshot.powerFlow.batteryPowerWatts))
                }
                .padding(.vertical, 4)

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
                        Chart(vm.liveSeries) { pt in
                            AreaMark(
                                x: .value("Time", pt.index),
                                y: .value("System", pt.systemWatts)
                            )
                            .foregroundStyle(Color.accentColor.opacity(0.14))
                            .interpolationMethod(.catmullRom)

                            LineMark(
                                x: .value("Time", pt.index),
                                y: .value("System", pt.systemWatts)
                            )
                            .foregroundStyle(Color.accentColor)
                            .lineStyle(StrokeStyle(lineWidth: 1.75))
                            .interpolationMethod(.catmullRom)

                            LineMark(
                                x: .value("Time", pt.index),
                                y: .value("Adapter", pt.wallWatts),
                                series: .value("Series", "Adapter")
                            )
                            .foregroundStyle(Color.green.opacity(0.75))
                            .lineStyle(StrokeStyle(lineWidth: 1.25, dash: [3, 3]))
                            .interpolationMethod(.catmullRom)
                        }
                        .chartXAxis(.hidden)
                        .chartYAxis {
                            AxisMarks(position: .leading, values: .automatic(desiredCount: 4)) { val in
                                AxisGridLine()
                                AxisValueLabel {
                                    if let v = val.as(Double.self) {
                                        Text(String(format: "%.0f W", v))
                                            .font(.caption2)
                                            .monospacedDigit()
                                    }
                                }
                            }
                        }
                        .frame(height: 126)
                    } else {
                        let minT = max(15.0, (vm.liveSeries.map(\.tempC).min() ?? 24.0) - 2.0)
                        let maxT = max(38.0, (vm.liveSeries.map(\.tempC).max() ?? 34.0) + 2.0)
                        Chart(vm.liveSeries) { pt in
                            AreaMark(
                                x: .value("Time", pt.index),
                                yStart: .value("Min", minT),
                                yEnd: .value("Temp", pt.tempC)
                            )
                            .foregroundStyle(Color.orange.opacity(0.14))
                            .interpolationMethod(.catmullRom)

                            LineMark(
                                x: .value("Time", pt.index),
                                y: .value("Temp", pt.tempC)
                            )
                            .foregroundStyle(Color.orange)
                            .lineStyle(StrokeStyle(lineWidth: 1.75))
                            .interpolationMethod(.catmullRom)
                        }
                        .chartYScale(domain: minT...maxT)
                        .chartXAxis(.hidden)
                        .chartYAxis {
                            AxisMarks(position: .leading, values: .automatic(desiredCount: 4)) { val in
                                AxisGridLine()
                                AxisValueLabel {
                                    if let v = val.as(Double.self) {
                                        Text(String(format: "%.0f°C", v))
                                            .font(.caption2)
                                            .monospacedDigit()
                                    }
                                }
                            }
                        }
                        .frame(height: 126)
                    }
                }
                .padding(.vertical, 2)
            }

            // Section 2: Apple Silicon Power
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

            // Section 3: Energy Consumers
            Section("Energy Consumers") {
                if vm.topEnergyApps.isEmpty {
                    Text("Sampling active processes…")
                        .foregroundStyle(.secondary)
                } else {
                    let maxW = max(1.0, vm.topEnergyApps.map(\.estimatedWatts).max() ?? 6.0)
                    ForEach(vm.topEnergyApps.prefix(5)) { app in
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

            // Section 4: Sleep History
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
        .formStyle(.grouped)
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

// MARK: - Pane 3: Automation

private struct SystemAutomationPane: View {
    @ObservedObject var vm: BatteryBulletViewModel

    @State private var editingProfile: AutomationProfile? = nil
    @State private var isCreatingNew: Bool = false

    var body: some View {
        Form {
            // Section 1: Automatic Switching
            Section("Automatic Switching") {
                Toggle("Switch Profiles Automatically", isOn: Binding(
                    get: { vm.autoSwitchProfiles },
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

            // Section 2: Adaptive Routine
            Section {
                let pred = vm.routinePrediction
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
                Text(vm.routinePrediction.explanation)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            // Section 3: Low Power Mode & Sleep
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
                    get: { vm.policy.sleepPolicy.stopChargingWhenSleeping },
                    set: { v in vm.updateSleepPolicy { $0.stopChargingWhenSleeping = v } }
                ))

                Toggle("Prevent Sleep During Discharge", isOn: Binding(
                    get: { vm.policy.sleepPolicy.disableSleepDuringDischarge },
                    set: { v in vm.updateSleepPolicy { $0.disableSleepDuringDischarge = v } }
                ))

                Toggle("Allow Clamshell Discharge", isOn: Binding(
                    get: { vm.policy.sleepPolicy.allowDischargeInClamshell },
                    set: { v in vm.updateSleepPolicy { $0.allowDischargeInClamshell = v } }
                ))
            }

            // Section 4: Profiles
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
    @ObservedObject var vm: BatteryBulletViewModel

    @State private var trendMode: HealthTrendMode = .capacity
    @State private var showCellVoltages: Bool = false

    private enum HealthTrendMode: String, CaseIterable {
        case capacity = "Capacity"
        case temperature = "Temperature"
        case resistance = "Resistance"
    }

    var body: some View {
        let cap = vm.snapshot.capacity
        let latestOhm = vm.resistanceSamples.last?.milliohms

        Form {
            // Section 1: Apple-Battery-Health Style Condition Table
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

            // Section 2: 14-Day Trend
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

            // Section 3: Cell Balance & Calibration
            Section("Cell Balance & Calibration") {
                let cells = vm.snapshot.cells.cellMillivolts
                let delta = vm.snapshot.cells.imbalanceMillivolts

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
                            Text("\(vm.snapshot.cells.packVoltageMillivolts) mV (\(BBFormat.volts(Double(vm.snapshot.cells.packVoltageMillivolts) / 1000.0)))")
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                        }
                    }
                }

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

    @ViewBuilder
    private var trendChart: some View {
        switch trendMode {
        case .capacity:
            let dailies = vm.dailySummaries
            let minH = max(70.0, (dailies.map(\.healthPercent).min() ?? 95.0) - 2.0)
            let maxH = min(106.0, (dailies.map(\.healthPercent).max() ?? 100.0) + 1.5)
            Chart(dailies) { item in
                AreaMark(
                    x: .value("Date", item.date),
                    yStart: .value("Base", minH),
                    yEnd: .value("Health", item.healthPercent)
                )
                .foregroundStyle(Color.green.opacity(0.14))
                .interpolationMethod(.catmullRom)

                LineMark(
                    x: .value("Date", item.date),
                    y: .value("Health", item.healthPercent)
                )
                .foregroundStyle(Color.green)
                .lineStyle(StrokeStyle(lineWidth: 1.75))
                .interpolationMethod(.catmullRom)
            }
            .chartYScale(domain: minH...maxH)
            .chartYAxis {
                AxisMarks(position: .leading, values: .automatic(desiredCount: 4)) { val in
                    AxisGridLine()
                    AxisValueLabel {
                        if let v = val.as(Double.self) {
                            Text(String(format: "%.0f%%", v))
                                .font(.caption2)
                                .monospacedDigit()
                        }
                    }
                }
            }

        case .temperature:
            Chart(vm.dailySummaries) { item in
                LineMark(
                    x: .value("Date", item.date),
                    y: .value("Avg", item.avgTempC)
                )
                .foregroundStyle(Color.orange)
                .lineStyle(StrokeStyle(lineWidth: 1.75))
                .interpolationMethod(.catmullRom)
            }
            .chartYScale(domain: 18...44)
            .chartYAxis {
                AxisMarks(position: .leading, values: .automatic(desiredCount: 4)) { val in
                    AxisGridLine()
                    AxisValueLabel {
                        if let v = val.as(Double.self) {
                            Text(String(format: "%.0f°C", v))
                                .font(.caption2)
                                .monospacedDigit()
                        }
                    }
                }
            }

        case .resistance:
            if vm.resistanceSamples.count >= 2 {
                let minR = max(0, (vm.resistanceSamples.map(\.milliohms).min() ?? 30) - 6)
                let maxR = max(minR + 15, (vm.resistanceSamples.map(\.milliohms).max() ?? 60) + 6)
                Chart(Array(vm.resistanceSamples.enumerated()), id: \.offset) { idx, pt in
                    AreaMark(
                        x: .value("Sample", idx),
                        yStart: .value("Base", minR),
                        yEnd: .value("mOhm", pt.milliohms)
                    )
                    .foregroundStyle(Color.accentColor.opacity(0.14))
                    .interpolationMethod(.catmullRom)

                    LineMark(
                        x: .value("Sample", idx),
                        y: .value("mOhm", pt.milliohms)
                    )
                    .foregroundStyle(Color.accentColor)
                    .lineStyle(StrokeStyle(lineWidth: 1.75))
                    .interpolationMethod(.catmullRom)
                }
                .chartYScale(domain: minR...maxR)
                .chartXAxis(.hidden)
            } else {
                Text("Waiting for load steps to record DC internal resistance.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
            }
        }
    }
}

// MARK: - Pane 5: General

private struct SystemGeneralPane: View {
    @ObservedObject var vm: BatteryBulletViewModel

    @State private var showNotificationOptions: Bool = false
    @State private var showSMCKeys: Bool = false
    @State private var showCLIReference: Bool = false

    var body: some View {
        let caps = vm.daemonStatus.smcCapabilities.detectedSMCKeys.isEmpty
            ? vm.snapshot.smcCapabilities
            : vm.daemonStatus.smcCapabilities

        Form {
            // Section 1: Appearance
            Section("Appearance") {
                Picker("Interface Theme", selection: Binding(
                    get: { vm.appTheme },
                    set: { vm.setAppTheme($0) }
                )) {
                    ForEach(AppTheme.allCases) { theme in
                        Text(theme.displayName).tag(theme)
                    }
                }

                Picker("Menu Bar Display", selection: $vm.menuBarStyle) {
                    ForEach(MenuBarStyle.allCases, id: \.self) { style in
                        Text(style.displayName).tag(style)
                    }
                }

                LabeledContent("Menu Bar Preview") {
                    MenuBarLabelView(
                        style: vm.menuBarStyle,
                        snapshot: vm.snapshot,
                        controlState: vm.effectiveControlState,
                        isPreview: false
                    )
                }
            }

            // Section 2: Startup & Shortcuts
            Section("Startup & Shortcuts") {
                Toggle("Launch at Login", isOn: Binding(
                    get: { vm.launchAtLoginEnabled },
                    set: { vm.setLaunchAtLogin($0) }
                ))

                Toggle("Floating Power HUD Hotkey (⌘⇧B)", isOn: Binding(
                    get: { vm.hudHotkeyEnabled },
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
                        get: { vm.notificationPrefs.enabled },
                        set: { v in vm.updateNotificationPrefs { $0.enabled = v } }
                    ))
                    Toggle("Throttled USB-C Cable", isOn: Binding(
                        get: { vm.notificationPrefs.throttledCableAlert },
                        set: { v in vm.updateNotificationPrefs { $0.throttledCableAlert = v } }
                    ))
                    .disabled(!vm.notificationPrefs.enabled)

                    Toggle("Heat Protection Paused Charging", isOn: Binding(
                        get: { vm.notificationPrefs.heatGuardAlert },
                        set: { v in vm.updateNotificationPrefs { $0.heatGuardAlert = v } }
                    ))
                    .disabled(!vm.notificationPrefs.enabled)

                    Toggle("High Energy Usage on Battery", isOn: Binding(
                        get: { vm.notificationPrefs.runawayHogAlert },
                        set: { v in vm.updateNotificationPrefs { $0.runawayHogAlert = v } }
                    ))
                    .disabled(!vm.notificationPrefs.enabled)

                    Toggle("Travel Pre-Charge Started", isOn: Binding(
                        get: { vm.notificationPrefs.travelTopUpAlert },
                        set: { v in vm.updateNotificationPrefs { $0.travelTopUpAlert = v } }
                    ))
                    .disabled(!vm.notificationPrefs.enabled)

                    Toggle("Connected Accessory Battery Low", isOn: Binding(
                        get: { vm.notificationPrefs.lowDeviceBatteryAlert },
                        set: { v in vm.updateNotificationPrefs { $0.lowDeviceBatteryAlert = v } }
                    ))
                    .disabled(!vm.notificationPrefs.enabled)

                    HStack {
                        Spacer()
                        Button("Send Test Notification") {
                            vm.sendTestNotification()
                        }
                        .controlSize(.small)
                    }
                }
            }

            // Section 3: Privileged Helper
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

            // Section 4: Conflicts & Automation
            Section("Conflicts & Automation") {
                if vm.conflicts.isEmpty {
                    HStack(spacing: 8) {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                        Text("No conflicting power managers detected.")
                            .foregroundStyle(.secondary)
                    }
                } else {
                    ForEach(vm.conflicts) { item in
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
        .formStyle(.grouped)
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
