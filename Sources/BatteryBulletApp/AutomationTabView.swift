import SwiftUI
import BatteryBulletCore
import BatteryBulletIntelligence

/// Dashboard Tab 3: Auto-Switching Smart Profiles, Adaptive Routine Trainer,
/// Auto Low Power Mode, Profile Editor Sheet & Sleep/Clamshell Policies
public struct AutomationTabView: View {
    public var vm: BatteryBulletViewModel

    @State private var editingProfile: AutomationProfile? = nil
    @State private var isCreatingNew: Bool = false

    public init(vm: BatteryBulletViewModel) {
        self.vm = vm
    }

    // Each card reads the model in a `PaneScope` of its own, so a change re-evaluates the cards that
    // show it and not the whole tab. Cards that show telemetry are paused while the tab is kept
    // off screen by the dashboard's `PaneDeck`.
    public var body: some View {
        ScrollView {
            VStack(spacing: 14) {
                // 1. Active Match Context Banner + Auto-Switch Master Toggle & Manual Pin Badge
                PaneScope(updates: .whileOnScreen) { activeMatchBanner }

                // 2. Two-Column v2.0 Intelligence Row: Adaptive Routine Trainer + Auto Low Power Mode
                HStack(alignment: .top, spacing: 14) {
                    PaneScope { routineTrainerCard }
                        .frame(maxWidth: .infinity)

                    PaneScope { lowPowerModeCard }
                        .frame(width: 328)
                }

                // 3. Profiles Header & Grid
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        MicroLabel("SMART AUTOMATION PROFILES", color: BBColors.textPrimary)
                        Text("Profiles evaluate by priority using bound charger, Wi-Fi, wattage, schedule, calendar & load")
                            .font(.system(size: 11))
                            .foregroundStyle(BBColors.textSecondary)
                    }
                    Spacer()
                    Button {
                        isCreatingNew = true
                        editingProfile = AutomationProfile(
                            name: "Custom Profile",
                            subtitle: "Tailored charge & thermal limits",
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
                        HStack(spacing: 5) {
                            Image(systemName: "plus")
                            Text("New Profile")
                        }
                    }
                    .buttonStyle(PrimarySignalButtonStyle())
                }

                PaneScope {
                    LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 12) {
                        ForEach(vm.profiles) { profile in
                            profileCard(profile)
                        }
                    }
                }

                // 4. Sleep & Clamshell Policy Card
                PaneScope { sleepPolicyCard }
            }
            .padding(16)
        }
        .sheet(item: $editingProfile) { profile in
            ProfileEditorSheet(
                initialProfile: profile,
                isNew: isCreatingNew,
                currentWiFiSSID: vm.currentWiFiSSID,
                onSave: { updated in
                    vm.saveProfile(updated)
                    editingProfile = nil
                },
                onCancel: {
                    editingProfile = nil
                }
            )
        }
    }

    // MARK: - 1. Active Match Banner + Auto-Switch Master Control

    private var activeMatchBanner: some View {
        let match = vm.activeAutomationMatch
        // Read here so the toggle follows external changes and stays within this PaneScope.
        let autoSwitch = vm.autoSwitchProfiles
        return InstrumentCard(
            padding: 14,
            showDotGrid: true,
            accentBorder: vm.manualOverridePinned ? BBColors.thermalAmber : (match != nil ? BBColors.bypassEmerald : nil)
        ) {
            VStack(spacing: 10) {
                HStack(spacing: 14) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .fill((match != nil ? BBColors.bypassEmerald : BBColors.textTertiary).opacity(0.16))
                            .frame(width: 40, height: 40)
                        Image(systemName: match?.profile.icon ?? "sparkles")
                            .font(.system(size: 17, weight: .semibold))
                            .foregroundStyle(match != nil ? BBColors.bypassEmerald : BBColors.textSecondary)
                    }

                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 7) {
                            MicroLabel("ACTIVE CONTEXT MATCH", color: match != nil ? BBColors.bypassEmerald : BBColors.textSecondary)
                            if let match {
                                InstrumentPill("LIMIT \(match.profile.chargeLimit)%", color: BBColors.signalOrange, showDot: false)
                            }
                            if vm.manualOverridePinned {
                                InstrumentPill("MANUAL PIN", color: BBColors.thermalAmber)
                            }
                        }
                        Text(match?.profile.name ?? "Manual Policy Active")
                            .font(.system(size: 14.5, weight: .semibold))
                            .foregroundStyle(BBColors.textPrimary)
                        Text(vm.manualOverridePinned
                             ? "Auto-switch paused while manual slider pin is active · clears on unplug or Resume Auto"
                             : (match?.reason ?? "No automation rule currently matched · using manual charge settings"))
                            .font(.system(size: 11.5))
                            .foregroundStyle(BBColors.textSecondary)
                            .lineLimit(2)
                    }

                    Spacer()

                    VStack(alignment: .trailing, spacing: 6) {
                        HStack(spacing: 8) {
                            if vm.manualOverridePinned {
                                Button("Resume Auto") {
                                    vm.resumeAutoSwitch()
                                }
                                .buttonStyle(PrimarySignalButtonStyle(accent: BBColors.bypassEmerald))
                                .controlSize(.small)
                            }

                            Toggle("Auto-Switch", isOn: Binding(
                                get: { autoSwitch },
                                set: { vm.setAutoSwitchEnabled($0) }
                            ))
                            .font(.system(size: 11, weight: .semibold))
                            .toggleStyle(.switch)
                            .controlSize(.small)
                        }

                        HStack(spacing: 10) {
                            HStack(spacing: 4) {
                                Image(systemName: "wifi")
                                    .font(.system(size: 9.5))
                                    .foregroundStyle(BBColors.voltageCyan)
                                Text(vm.currentWiFiSSID ?? "No Wi-Fi")
                                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                                    .foregroundStyle(BBColors.textSecondary)
                            }
                            HStack(spacing: 4) {
                                Image(systemName: "powerplug")
                                    .font(.system(size: 9.5))
                                    .foregroundStyle(BBColors.signalOrange)
                                Text(vm.snapshot.adapter.isConnected ? "\(vm.snapshot.adapter.ratedWatts)W Adapter" : "On Battery")
                                    .font(.system(size: 10, weight: .medium, design: .monospaced))
                                    .foregroundStyle(BBColors.textSecondary)
                            }
                        }
                    }
                }
            }
        }
    }

    // MARK: - 2A. Adaptive Routine Trainer Card

    private var routineTrainerCard: some View {
        let pred = vm.routinePrediction
        let confPct = Int(round(pred.confidence * 100))

        return InstrumentCard(padding: 15) {
            VStack(alignment: .leading, spacing: 11) {
                CardHeaderRow(
                    title: "ADAPTIVE ROUTINE TRAINER",
                    subtitle: "Learned from weekday plug/unplug cadence",
                    icon: "brain.head.profile",
                    iconColor: BBColors.bypassEmerald
                ) {
                    HStack(spacing: 6) {
                        InstrumentPill("\(confPct)% CONFIDENCE", color: confPct >= 60 ? BBColors.bypassEmerald : BBColors.thermalAmber, showDot: false)
                        Button("Apply \(pred.recommendedDeskCap)%") {
                            vm.setChargeLimit(pred.recommendedDeskCap, isManualUserAction: false)
                        }
                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                        .foregroundStyle(BBColors.signalOrange)
                        .buttonStyle(TactileInstrumentButtonStyle(isActive: true, accent: BBColors.signalOrange, compact: true))
                    }
                }

                // 3 Learned Prediction Metrics
                HStack(spacing: 8) {
                    routineTile(
                        label: "NEXT UNPLUG",
                        value: pred.nextExpectedUnplug.map { formatClock($0) } ?? "Learning…",
                        accent: BBColors.voltageCyan
                    )
                    routineTile(
                        label: "PRE-CHARGE AT",
                        value: pred.recommendedPreChargeStart.map { "\(formatClock($0)) → \(pred.targetDeparturePercent)%" } ?? "Standby",
                        accent: BBColors.signalOrange
                    )
                    routineTile(
                        label: "DESK CAP REC.",
                        value: "\(pred.recommendedDeskCap)%",
                        accent: BBColors.bypassEmerald
                    )
                }

                // Confidence Meter + Explanation
                VStack(alignment: .leading, spacing: 5) {
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Capsule().fill(BBColors.recessedWell)
                            Capsule()
                                .fill(
                                    LinearGradient(
                                        colors: [BBColors.voltageCyan, BBColors.bypassEmerald],
                                        startPoint: .leading,
                                        endPoint: .trailing
                                    )
                                )
                                .frame(width: CGFloat(SegmentedBarLayout.clampedBarWidth(fraction: max(0.05, pred.confidence), totalWidth: Double(geo.size.width), minWidth: 8)))
                        }
                    }
                    .frame(height: 5.5)

                    Text(pred.explanation)
                        .font(.system(size: 10.5))
                        .foregroundStyle(BBColors.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private func routineTile(label: String, value: String, accent: Color) -> some View {
        VStack(alignment: .leading, spacing: 2.5) {
            Text(label)
                .font(.system(size: 8.5, weight: .bold, design: .monospaced))
                .foregroundStyle(BBColors.textTertiary)
            Text(value)
                .font(.system(size: 12, weight: .bold, design: .monospaced))
                .monospacedDigit()
                .foregroundStyle(accent)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 7.5)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8).fill(BBColors.recessedWell))
    }

    private func formatClock(_ date: Date) -> String {
        let df = DateFormatter()
        df.dateFormat = "HH:mm"
        return df.string(from: date)
    }

    // MARK: - 2B. Auto Low Power Mode Card

    private var lowPowerModeCard: some View {
        InstrumentCard(
            padding: 15,
            accentBorder: vm.lowPowerModeActive ? BBColors.thermalAmber : nil
        ) {
            VStack(alignment: .leading, spacing: 11) {
                CardHeaderRow(
                    title: "AUTO LOW POWER MODE",
                    subtitle: "Automatic macOS pmset saving",
                    icon: "leaf.fill",
                    iconColor: BBColors.thermalAmber
                ) {
                    InstrumentPill(
                        vm.lowPowerModeActive ? "LPM ACTIVE" : "STANDBY",
                        color: vm.lowPowerModeActive ? BBColors.thermalAmber : BBColors.textSecondary,
                        showDot: vm.lowPowerModeActive
                    )
                }

                Toggle("Enable Automatically on Battery", isOn: Binding(
                    get: { vm.lowPowerPolicy.autoEnableOnBattery },
                    set: { on in
                        var p = vm.lowPowerPolicy
                        p.autoEnableOnBattery = on
                        vm.setLowPowerPolicy(p)
                    }
                ))
                .font(.system(size: 11.5, weight: .semibold))
                .toggleStyle(.switch)
                .controlSize(.small)

                VStack(spacing: 4) {
                    HStack {
                        Text("TRIGGER THRESHOLD")
                            .font(.system(size: 9, weight: .bold, design: .monospaced))
                            .foregroundStyle(BBColors.textTertiary)
                        Spacer()
                        Text(vm.lowPowerPolicy.batteryThresholdPercent >= 100
                             ? "On Unplug (100%)"
                             : "Below \(vm.lowPowerPolicy.batteryThresholdPercent)%")
                            .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                            .foregroundStyle(BBColors.thermalAmber)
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
                    .tint(BBColors.thermalAmber)
                    .controlSize(.small)
                }
                .opacity(vm.lowPowerPolicy.autoEnableOnBattery ? 1.0 : 0.45)

                Toggle("Restore Full Power on AC Plug-In", isOn: Binding(
                    get: { vm.lowPowerPolicy.autoRestoreOnAC },
                    set: { on in
                        var p = vm.lowPowerPolicy
                        p.autoRestoreOnAC = on
                        vm.setLowPowerPolicy(p)
                    }
                ))
                .font(.system(size: 11, weight: .medium))
                .toggleStyle(.switch)
                .controlSize(.small)
                .opacity(vm.lowPowerPolicy.autoEnableOnBattery ? 1.0 : 0.45)
            }
        }
    }

    // MARK: - 3. Profile Card

    private func profileCard(_ profile: AutomationProfile) -> some View {
        let isMatched = vm.activeAutomationMatch?.profile.id == profile.id

        return InstrumentCard(
            padding: 14,
            accentBorder: isMatched ? BBColors.bypassEmerald : nil
        ) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: profile.icon)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(isMatched ? BBColors.bypassEmerald : BBColors.signalOrange)
                        .frame(width: 30, height: 30)
                        .background(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .fill((isMatched ? BBColors.bypassEmerald : BBColors.signalOrange).opacity(0.14))
                        )

                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(profile.name)
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(BBColors.textPrimary)
                                .lineLimit(1)
                            if isMatched {
                                InstrumentPill("MATCHED", color: BBColors.bypassEmerald, showDot: false)
                            }
                        }
                        Text(profile.subtitle)
                            .font(.system(size: 11))
                            .foregroundStyle(BBColors.textSecondary)
                            .lineLimit(2)
                    }

                    Spacer(minLength: 4)

                    Toggle("", isOn: Binding(
                        get: { profile.isEnabled },
                        set: { _ in vm.toggleProfile(profile) }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
                }

                // Trigger Summary Pill & Spec Chips
                HStack(spacing: 6) {
                    triggerBadge(profile.trigger)
                    Spacer()
                    Text("P\(profile.priority)")
                        .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                        .foregroundStyle(BBColors.textTertiary)
                }

                HStack(spacing: 8) {
                    specChip("LIMIT", "\(profile.chargeLimit)%", accent: BBColors.signalOrange)
                    specChip("SAIL", profile.sailingEnabled ? "-\(profile.sailingDrop)%" : "OFF", accent: BBColors.thermalAmber)
                    specChip("HEAT", "≤\(Int(profile.heatProtectionMaxC))°C", accent: BBColors.voltageCyan)
                }

                Divider().overlay(BBColors.hairline)

                HStack(spacing: 8) {
                    Button("Apply Now") {
                        vm.applyProfileImmediately(profile)
                    }
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(BBColors.textPrimary)
                    .buttonStyle(TactileInstrumentButtonStyle(compact: true))

                    Button("Edit") {
                        isCreatingNew = false
                        editingProfile = profile
                    }
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(BBColors.textSecondary)
                    .buttonStyle(TactileInstrumentButtonStyle(compact: true))

                    Spacer()

                    Button {
                        vm.deleteProfile(profile)
                    } label: {
                        Image(systemName: "trash")
                            .font(.system(size: 10.5))
                            .foregroundStyle(BBColors.textTertiary)
                    }
                    .buttonStyle(.plain)
                    .help("Delete profile")
                }
            }
            .opacity(profile.isEnabled ? 1.0 : 0.56)
        }
    }

    private func triggerBadge(_ trigger: AutomationTrigger) -> some View {
        let (icon, label, color): (String, String, Color) = {
            switch trigger.kind {
            case .manual:
                return ("hand.tap", "Manual Activation", BBColors.textSecondary)
            case .schedule:
                let sh = trigger.startHour ?? 9
                let eh = trigger.endHour ?? 18
                return ("clock", String(format: "Schedule %02d:00–%02d:00", sh, eh), BBColors.voltageCyan)
            case .wifiSSID:
                return ("wifi", "Wi-Fi: \(trigger.wifiSSID ?? "Any")", BBColors.voltageCyan)
            case .chargerWattage:
                return ("bolt.fill", "Adapter \(trigger.minChargerWatts ?? 60)–\(trigger.maxChargerWatts ?? 140)W", BBColors.signalOrange)
            case .calendarEvent:
                let kw = trigger.calendarKeywords?.prefix(2).joined(separator: ", ") ?? "Travel"
                return ("calendar", "Calendar: \(kw)", BBColors.bypassEmerald)
            case .highLoadThermal:
                return ("flame", "Load ≥ \(Int(trigger.minSystemWatts ?? 35))W", BBColors.thermalAmber)
            }
        }()

        return HStack(spacing: 5) {
            Image(systemName: icon)
                .font(.system(size: 9.5, weight: .semibold))
            Text(label)
                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                .lineLimit(1)
        }
        .foregroundStyle(color)
        .padding(.horizontal, 8)
        .padding(.vertical, 3.5)
        .background(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(color.opacity(0.13))
        )
    }

    private func specChip(_ label: String, _ value: String, accent: Color) -> some View {
        HStack(spacing: 4) {
            Text(label)
                .font(.system(size: 8.5, weight: .bold, design: .monospaced))
                .foregroundStyle(BBColors.textTertiary)
            Text(value)
                .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                .foregroundStyle(accent)
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 4)
        .background(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(BBColors.recessedWell)
        )
    }

    // MARK: - 4. Sleep & Clamshell Policy Card

    private var sleepPolicyCard: some View {
        // Read here so the switches follow changes made elsewhere (e.g. CLI or Restore Defaults).
        let sleepPolicy = vm.policy.sleepPolicy
        return InstrumentCard(padding: 15) {
            VStack(alignment: .leading, spacing: 12) {
                CardHeaderRow(
                    title: "SLEEP & CLAMSHELL HARDWARE POLICY",
                    subtitle: "Enforced inside root batterybulletd across macOS sleep/wake transitions",
                    icon: "moon.zzz.fill",
                    iconColor: BBColors.voltageCyan
                )

                LazyVGrid(columns: [GridItem(.flexible(), spacing: 14), GridItem(.flexible(), spacing: 14)], spacing: 10) {
                    policyToggle(
                        title: "Stop Charging When Sleeping",
                        detail: "Maintain SMC inhibit while Mac sleeps so pack never creeps to 100% overnight",
                        binding: Binding(
                            get: { sleepPolicy.stopChargingWhenSleeping },
                            set: { v in vm.updateSleepPolicy { $0.stopChargingWhenSleeping = v } }
                        )
                    )

                    policyToggle(
                        title: "Prevent Sleep During Discharge",
                        detail: "Hold IOPMAssertion while Active Discharge or Calibration is draining pack",
                        binding: Binding(
                            get: { sleepPolicy.disableSleepDuringDischarge },
                            set: { v in vm.updateSleepPolicy { $0.disableSleepDuringDischarge = v } }
                        )
                    )

                    policyToggle(
                        title: "Allow Discharge in Clamshell",
                        detail: "Permit active discharge with lid closed on external display (safety floor 15%)",
                        binding: Binding(
                            get: { sleepPolicy.allowDischargeInClamshell },
                            set: { v in vm.updateSleepPolicy { $0.allowDischargeInClamshell = v } }
                        )
                    )

                    policyToggle(
                        title: "Restore Stock Charging on Uninstall",
                        detail: "Automatically reset all SMC inhibit & LED keys back to Apple defaults on removal",
                        binding: Binding(
                            get: { sleepPolicy.restoreChargingOnUninstall },
                            set: { v in vm.updateSleepPolicy { $0.restoreChargingOnUninstall = v } }
                        )
                    )
                }
            }
        }
    }

    private func policyToggle(title: String, detail: String, binding: Binding<Bool>) -> some View {
        HStack(alignment: .top, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(BBColors.textPrimary)
                Text(detail)
                    .font(.system(size: 10.5))
                    .foregroundStyle(BBColors.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 6)
            Toggle("", isOn: binding)
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(BBColors.recessedWell.opacity(0.8))
        )
    }
}

// MARK: - Profile Editor Sheet

private struct ProfileEditorSheet: View {
    @State private var profile: AutomationProfile
    let isNew: Bool
    let currentWiFiSSID: String?
    let onSave: (AutomationProfile) -> Void
    let onCancel: () -> Void

    @State private var keywordsText: String

    init(
        initialProfile: AutomationProfile,
        isNew: Bool,
        currentWiFiSSID: String?,
        onSave: @escaping (AutomationProfile) -> Void,
        onCancel: @escaping () -> Void
    ) {
        self._profile = State(initialValue: initialProfile)
        self.isNew = isNew
        self.currentWiFiSSID = currentWiFiSSID
        self.onSave = onSave
        self.onCancel = onCancel
        self._keywordsText = State(initialValue: (initialProfile.trigger.calendarKeywords ?? ["Flight", "Airport", "Offsite"]).joined(separator: ", "))
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    MicroLabel(isNew ? "CREATE AUTOMATION PROFILE" : "EDIT AUTOMATION PROFILE", color: BBColors.signalOrange)
                    Text(profile.name.isEmpty ? "Untitled Profile" : profile.name)
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(BBColors.textPrimary)
                }
                Spacer()
                Button("Cancel") { onCancel() }
                    .buttonStyle(TactileInstrumentButtonStyle(compact: true))
                Button("Save Profile") {
                    if profile.trigger.kind == .calendarEvent {
                        profile.trigger.calendarKeywords = keywordsText
                            .split(separator: ",")
                            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                            .filter { !$0.isEmpty }
                    }
                    onSave(profile)
                }
                .buttonStyle(PrimarySignalButtonStyle())
            }
            .padding(16)
            .background(BBColors.sidebarBackdrop)

            Divider().overlay(BBColors.hairline)

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 4) {
                            MicroLabel("PROFILE NAME")
                            TextField("e.g. Studio Desk", text: $profile.name)
                                .textFieldStyle(.roundedBorder)
                        }
                        VStack(alignment: .leading, spacing: 4) {
                            MicroLabel("PRIORITY (1–100)")
                            Stepper(value: $profile.priority, in: 1...100, step: 5) {
                                Text("\(profile.priority)")
                                    .font(.system(size: 12, weight: .bold, design: .monospaced))
                            }
                        }
                        .frame(width: 120)
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        MicroLabel("DESCRIPTION")
                        TextField("Short description", text: $profile.subtitle)
                            .textFieldStyle(.roundedBorder)
                    }

                    VStack(alignment: .leading, spacing: 8) {
                        MicroLabel("ACTIVATION TRIGGER")
                        Picker("", selection: $profile.trigger.kind) {
                            Text("Wi-Fi SSID").tag(AutomationTriggerKind.wifiSSID)
                            Text("Schedule").tag(AutomationTriggerKind.schedule)
                            Text("Charger W").tag(AutomationTriggerKind.chargerWattage)
                            Text("Calendar").tag(AutomationTriggerKind.calendarEvent)
                            Text("High Load").tag(AutomationTriggerKind.highLoadThermal)
                            Text("Manual").tag(AutomationTriggerKind.manual)
                        }
                        .pickerStyle(.segmented)

                        triggerDetailEditor
                            .padding(11)
                            .background(RoundedRectangle(cornerRadius: 8).fill(BBColors.recessedWell))
                    }

                    VStack(alignment: .leading, spacing: 8) {
                        MicroLabel("POLICY TARGETS")
                        HStack(spacing: 16) {
                            VStack(alignment: .leading, spacing: 3) {
                                Text("Charge Limit: \(profile.chargeLimit)%")
                                    .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                                Slider(
                                    value: Binding(
                                        get: { Double(profile.chargeLimit) },
                                        set: { profile.chargeLimit = Int($0) }
                                    ),
                                    in: 20...100,
                                    step: 5
                                )
                                .tint(BBColors.signalOrange)
                            }

                            VStack(alignment: .leading, spacing: 3) {
                                Text("Heat Max: \(Int(profile.heatProtectionMaxC))°C")
                                    .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                                Slider(value: $profile.heatProtectionMaxC, in: 32...44, step: 1)
                                    .tint(BBColors.thermalAmber)
                            }
                        }

                        HStack(spacing: 18) {
                            Toggle("Sailing Band (-\(profile.sailingDrop)%)", isOn: $profile.sailingEnabled)
                                .toggleStyle(.switch)
                                .controlSize(.small)
                            Stepper("", value: $profile.sailingDrop, in: 2...25)
                                .labelsHidden()
                                .disabled(!profile.sailingEnabled)
                            Spacer()
                            Toggle("Auto Top-Up 100% on Match", isOn: $profile.topUpOnMatch)
                                .toggleStyle(.switch)
                                .controlSize(.small)
                        }
                    }
                }
                .padding(16)
            }
        }
        .frame(width: 540, height: 470)
        .background(BBColors.windowBackdrop)
    }

    @ViewBuilder
    private var triggerDetailEditor: some View {
        switch profile.trigger.kind {
        case .wifiSSID:
            HStack(spacing: 8) {
                TextField(
                    "Wi-Fi Network Name (SSID)",
                    text: Binding(
                        get: { profile.trigger.wifiSSID ?? "" },
                        set: { profile.trigger.wifiSSID = $0 }
                    )
                )
                .textFieldStyle(.roundedBorder)

                Button("Use Current Wi-Fi") {
                    profile.trigger.wifiSSID = currentWiFiSSID ?? "Studio-5GHz"
                }
                .buttonStyle(TactileInstrumentButtonStyle(isActive: true, accent: BBColors.voltageCyan, compact: true))
                .foregroundStyle(BBColors.voltageCyan)
            }

        case .schedule:
            HStack(spacing: 14) {
                Stepper(
                    "Start: \(String(format: "%02d:00", profile.trigger.startHour ?? 9))",
                    value: Binding(
                        get: { profile.trigger.startHour ?? 9 },
                        set: { profile.trigger.startHour = $0 }
                    ),
                    in: 0...23
                )
                Stepper(
                    "End: \(String(format: "%02d:00", profile.trigger.endHour ?? 18))",
                    value: Binding(
                        get: { profile.trigger.endHour ?? 18 },
                        set: { profile.trigger.endHour = $0 }
                    ),
                    in: 0...23
                )
            }
            .font(.system(size: 11.5, weight: .semibold, design: .monospaced))

        case .chargerWattage:
            HStack(spacing: 14) {
                Stepper(
                    "Min: \(profile.trigger.minChargerWatts ?? 65)W",
                    value: Binding(
                        get: { profile.trigger.minChargerWatts ?? 65 },
                        set: { profile.trigger.minChargerWatts = $0 }
                    ),
                    in: 15...140,
                    step: 5
                )
                Stepper(
                    "Max: \(profile.trigger.maxChargerWatts ?? 140)W",
                    value: Binding(
                        get: { profile.trigger.maxChargerWatts ?? 140 },
                        set: { profile.trigger.maxChargerWatts = $0 }
                    ),
                    in: 20...240,
                    step: 5
                )
            }
            .font(.system(size: 11.5, weight: .semibold, design: .monospaced))

        case .calendarEvent:
            VStack(alignment: .leading, spacing: 8) {
                TextField("Keywords (comma-separated: Flight, Airport, Offsite)", text: $keywordsText)
                    .textFieldStyle(.roundedBorder)
                Stepper(
                    "Lead time before event: \(profile.trigger.calendarLeadHours ?? 3) hours",
                    value: Binding(
                        get: { profile.trigger.calendarLeadHours ?? 3 },
                        set: { profile.trigger.calendarLeadHours = $0 }
                    ),
                    in: 1...12
                )
                .font(.system(size: 11.5, weight: .medium, design: .monospaced))
            }

        case .highLoadThermal:
            Stepper(
                "Trigger when sustained system draw ≥ \(Int(profile.trigger.minSystemWatts ?? 35))W",
                value: Binding(
                    get: { profile.trigger.minSystemWatts ?? 35 },
                    set: { profile.trigger.minSystemWatts = $0 }
                ),
                in: 15...100,
                step: 5
            )
            .font(.system(size: 11.5, weight: .semibold, design: .monospaced))

        case .manual:
            Text("Activate manually from the Smart Profiles list, CLI (bb), or Apple Shortcuts.")
                .font(.system(size: 11))
                .foregroundStyle(BBColors.textSecondary)
        }
    }
}
