import SwiftUI
import BatteryBulletCore

/// Tactile 390pt Menu Bar Instrument Popover ("Apple meets Teenage Engineering")
public struct MenuBarPopoverView: View {
    @ObservedObject public var vm: BatteryBulletViewModel
    public var onOpenDashboard: () -> Void
    public var staticPhase: Double?

    @State private var conflictsExpanded: Bool = false

    public init(
        vm: BatteryBulletViewModel,
        onOpenDashboard: @escaping () -> Void,
        staticPhase: Double? = nil
    ) {
        self.vm = vm
        self.onOpenDashboard = onOpenDashboard
        self.staticPhase = staticPhase
    }

    public var body: some View {
        VStack(spacing: 10) {
            headerBar

            if !vm.conflicts.isEmpty {
                conflictAlertStrip
            }

            if let toast = vm.toast {
                toastBanner(toast)
            }

            // Live Power Flow Schematic Card
            InstrumentCard(padding: 11, showDotGrid: true) {
                PowerFlowDiagramView(
                    snapshot: vm.snapshot,
                    policy: vm.policy,
                    compact: true,
                    staticPhase: staticPhase
                )
            }

            // Compact Connected Devices Micro-Bar (when Bluetooth/HID peripherals present)
            if !vm.connectedDevices.isEmpty {
                connectedDevicesMicroBar
            }

            // Tactile Charge Limit & Sailing Control Card
            chargeLimitControlCard

            // 2x3 Tactile Quick Action Grid
            quickActionGrid

            // Footer Micro-Telemetry Strip
            footerTelemetryStrip
        }
        .padding(12)
        .frame(width: 390)
        .background(
            ZStack {
                VisualEffectBackground(material: .popover, blendingMode: .behindWindow, state: .followsWindowActiveState)
                BBColors.windowBackdrop.opacity(0.62)
            }
        )
        .onAppear {
            if staticPhase == nil {
                vm.setPopoverVisible(true)
            }
        }
        .onDisappear {
            if staticPhase == nil {
                vm.setPopoverVisible(false)
            }
        }
    }

    // MARK: - Header

    private var headerBar: some View {
        VStack(spacing: 7) {
            HStack(spacing: 7) {
                ZStack {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(BBColors.signalOrange)
                        .frame(width: 24, height: 24)
                    Image(systemName: "bolt.fill")
                        .font(.system(size: 12, weight: .black))
                        .foregroundStyle(Color.white)
                }

                Text("BATTERYBULLET")
                    .font(.system(size: 12, weight: .heavy, design: .monospaced))
                    .tracking(0.9)
                    .foregroundStyle(BBColors.textPrimary)
                    .fixedSize(horizontal: true, vertical: false)

                Spacer(minLength: 4)

                // Floating HUD Quick Toggle (⌘⇧B)
                Button {
                    vm.toggleFloatingHUD()
                } label: {
                    Image(systemName: vm.isHUDVisible ? "pip.fill" : "pip")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(vm.isHUDVisible ? BBColors.signalOrange : BBColors.textSecondary)
                }
                .buttonStyle(TactileInstrumentButtonStyle(isActive: vm.isHUDVisible, accent: BBColors.signalOrange, compact: true))
                .help("Toggle Floating Telemetry HUD (⌘⇧B)")

                Button {
                    onOpenDashboard()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "macwindow")
                            .font(.system(size: 10.5, weight: .semibold))
                        Text("Dashboard")
                            .font(.system(size: 10.5, weight: .semibold))
                    }
                    .foregroundStyle(BBColors.textPrimary)
                }
                .buttonStyle(TactileInstrumentButtonStyle(compact: true))
            }

            HStack(spacing: 6) {
                InstrumentPill(vm.statusBadgeText, color: vm.statusBadgeColor)

                HStack(spacing: 4) {
                    Image(systemName: "sparkles")
                        .font(.system(size: 8.5, weight: .semibold))
                        .foregroundStyle(BBColors.signalOrange)
                    Text(vm.activeProfileDisplayName)
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(BBColors.textSecondary)
                        .lineLimit(1)
                }

                if vm.manualOverridePinned {
                    Text("PINNED")
                        .font(.system(size: 8, weight: .bold, design: .monospaced))
                        .foregroundStyle(BBColors.thermalAmber)
                        .padding(.horizontal, 4.5)
                        .padding(.vertical, 1.5)
                        .background(RoundedRectangle(cornerRadius: 3.5).fill(BBColors.thermalAmber.opacity(0.16)))
                }

                Spacer(minLength: 0)

                Text(vm.snapshot.smcCapabilities.chipModel)
                    .font(.system(size: 9, weight: .semibold, design: .monospaced))
                    .foregroundStyle(BBColors.textTertiary)
            }
        }
    }

    // MARK: - Compact Connected Devices Micro-Bar

    private var connectedDevicesMicroBar: some View {
        HStack(spacing: 6) {
            ForEach(vm.connectedDevices.prefix(3)) { device in
                let accent: Color = device.percent <= 15
                    ? BBColors.alertCrimson
                    : (device.percent <= 30 ? BBColors.thermalAmber : BBColors.bypassEmerald)

                HStack(spacing: 5) {
                    Image(systemName: deviceSymbol(for: device.category))
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(accent)

                    Text(shortDeviceName(device.name))
                        .font(.system(size: 9.5, weight: .medium))
                        .foregroundStyle(BBColors.textSecondary)
                        .lineLimit(1)

                    Spacer(minLength: 2)

                    Text("\(device.percent)%")
                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                        .monospacedDigit()
                        .foregroundStyle(accent)
                }
                .padding(.horizontal, 7.5)
                .padding(.vertical, 5)
                .frame(maxWidth: .infinity)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(BBColors.recessedWell)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .strokeBorder(device.percent <= 15 ? BBColors.alertCrimson.opacity(0.45) : BBColors.hairline, lineWidth: 0.75)
                )
            }
        }
    }

    private func deviceSymbol(for category: DeviceBatteryCategory) -> String {
        switch category {
        case .airPods: return "airpodspro"
        case .keyboard: return "keyboard"
        case .mouse: return "magicmouse"
        case .trackpad: return "rectangle.and.hand.point.up.left"
        case .controller: return "gamecontroller"
        case .other: return "dot.radiowaves.left.and.right"
        }
    }

    private func shortDeviceName(_ name: String) -> String {
        if name.localizedCaseInsensitiveContains("airpods") { return "AirPods" }
        let trimmed = name
            .replacingOccurrences(of: "Apple ", with: "")
            .replacingOccurrences(of: "Magic ", with: "")
        if trimmed.count <= 9 { return trimmed }
        return String(trimmed.prefix(8)) + "…"
    }

    // MARK: - Conflict Alert Strip

    private var conflictAlertStrip: some View {
        let highest = vm.conflicts.first?.severity ?? .info
        let accent = BBColors.color(for: highest)

        return VStack(alignment: .leading, spacing: 6) {
            Button {
                withAnimation(.spring(response: 0.24, dampingFraction: 0.85)) {
                    conflictsExpanded.toggle()
                }
            } label: {
                HStack(spacing: 7) {
                    Image(systemName: highest == .high ? "exclamationmark.triangle.fill" : "info.circle.fill")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(accent)
                    Text(vm.conflicts.count == 1
                         ? "Conflict: \(vm.conflicts[0].name)"
                         : "\(vm.conflicts.count) Power Managers Detected")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(BBColors.textPrimary)
                        .lineLimit(1)
                    Spacer()
                    Image(systemName: conflictsExpanded ? "chevron.up" : "chevron.down")
                        .font(.system(size: 9.5, weight: .bold))
                        .foregroundStyle(BBColors.textSecondary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if conflictsExpanded {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(vm.conflicts) { item in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.name)
                                .font(.system(size: 10.5, weight: .semibold))
                                .foregroundStyle(BBColors.color(for: item.severity))
                            Text(item.remediation)
                                .font(.system(size: 10))
                                .foregroundStyle(BBColors.textSecondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                .padding(.top, 2)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(accent.opacity(0.11))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(accent.opacity(0.35), lineWidth: 0.8)
        )
    }

    // MARK: - Inline Toast Banner

    private func toastBanner(_ toast: BBToast) -> some View {
        let color = toast.isError ? BBColors.thermalAmber : BBColors.bypassEmerald
        return HStack(spacing: 8) {
            Circle()
                .fill(color)
                .frame(width: 6, height: 6)
            Text(toast.message)
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(BBColors.textPrimary)
                .lineLimit(2)
            Spacer(minLength: 4)
            if toast.showsInstallAction {
                Button("Install") {
                    vm.installPrivilegedDaemon()
                }
                .buttonStyle(PrimarySignalButtonStyle())
                .controlSize(.mini)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(color.opacity(0.14))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(color.opacity(0.35), lineWidth: 0.75)
        )
    }

    // MARK: - Charge Limit & Sailing Control

    private var chargeLimitControlCard: some View {
        InstrumentCard(padding: 12) {
            VStack(spacing: 10) {
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: 2) {
                        MicroLabel("CHARGE LIMIT")
                        HStack(spacing: 6) {
                            Text("\(vm.policy.chargeLimit)%")
                                .font(BBTypography.heroValue(24))
                                .monospacedDigit()
                                .foregroundStyle(BBColors.signalOrange)

                            if vm.policy.sailing.enabled {
                                Text("SAIL \(vm.policy.sailingFloorPercent)–\(vm.policy.chargeLimit)%")
                                    .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                                    .foregroundStyle(BBColors.thermalAmber)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2.5)
                                    .background(
                                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                                            .fill(BBColors.thermalAmber.opacity(0.14))
                                    )
                            }
                        }
                    }

                    Spacer()

                    // -5% / +5% tactile steppers
                    HStack(spacing: 5) {
                        Button {
                            vm.nudgeChargeLimit(by: -5)
                        } label: {
                            Text("-5%")
                                .font(.system(size: 11, weight: .bold, design: .monospaced))
                                .foregroundStyle(BBColors.textPrimary)
                        }
                        .buttonStyle(TactileInstrumentButtonStyle(compact: true))

                        Button {
                            vm.nudgeChargeLimit(by: 5)
                        } label: {
                            Text("+5%")
                                .font(.system(size: 11, weight: .bold, design: .monospaced))
                                .foregroundStyle(BBColors.textPrimary)
                        }
                        .buttonStyle(TactileInstrumentButtonStyle(compact: true))
                    }
                }

                TactileDetentSlider(
                    value: Binding(
                        get: { vm.policy.chargeLimit },
                        set: { vm.policy.chargeLimit = $0 }
                    ),
                    currentSoc: vm.snapshot.stateOfCharge,
                    sailingEnabled: vm.policy.sailing.enabled,
                    sailingDrop: vm.policy.sailing.dropPercent,
                    onCommit: { newLimit in
                        vm.setChargeLimit(newLimit, isManualUserAction: true)
                    }
                )
            }
        }
    }

    // MARK: - 2x3 Tactile Quick Action Grid

    private var quickActionGrid: some View {
        let columns = Array(repeating: GridItem(.flexible(), spacing: 7), count: 3)

        return LazyVGrid(columns: columns, spacing: 7) {
            quickActionButton(
                title: "Top-Up 100%",
                subtitle: vm.policy.topUpActive ? "ACTIVE" : "ONE-SHOT",
                icon: "bolt.badge.a.fill",
                isActive: vm.policy.topUpActive,
                accent: BBColors.signalOrange
            ) {
                vm.toggleTopUp()
            }

            quickActionButton(
                title: "Discharge",
                subtitle: vm.policy.activeDischargeEnabled
                    ? "TO \(vm.policy.dischargeTargetPercent ?? 60)%"
                    : "ISOLATE AC",
                icon: "arrow.down.circle.fill",
                isActive: vm.policy.activeDischargeEnabled,
                accent: BBColors.alertCrimson
            ) {
                vm.toggleActiveDischarge()
            }

            quickActionButton(
                title: "Pause Charge",
                subtitle: vm.policy.manualChargePaused ? "HOLDING" : "AUTO",
                icon: vm.policy.manualChargePaused ? "pause.circle.fill" : "pause.circle",
                isActive: vm.policy.manualChargePaused,
                accent: BBColors.thermalAmber
            ) {
                vm.toggleManualPause()
            }

            quickActionButton(
                title: "Heat Guard",
                subtitle: vm.policy.heatProtection.enabled
                    ? "≤ \(Int(vm.policy.heatProtection.maxTempC))°C"
                    : "OFF",
                icon: "thermometer.medium",
                isActive: vm.policy.heatProtection.enabled,
                accent: BBColors.bypassEmerald
            ) {
                vm.setHeatProtection(
                    enabled: !vm.policy.heatProtection.enabled,
                    maxTempC: vm.policy.heatProtection.maxTempC,
                    resumeTempC: vm.policy.heatProtection.resumeTempC
                )
            }

            quickActionButton(
                title: "MagSafe LED",
                subtitle: vm.policy.magSafeLED.displayName.uppercased(),
                icon: "lightbulb.led.fill",
                isActive: vm.policy.magSafeLED != .auto,
                accent: magSafeAccent
            ) {
                vm.cycleMagSafeLED()
            }

            quickActionButton(
                title: "Calibrate",
                subtitle: vm.calibration.isRunning
                    ? "\(Int(vm.calibration.progressPercent))%"
                    : "6-STEP",
                icon: "gauge.with.dots.needle.67percent",
                isActive: vm.calibration.isRunning,
                accent: BBColors.voltageCyan
            ) {
                if vm.calibration.isRunning {
                    vm.cancelCalibration()
                } else {
                    vm.selectedTab = .charge
                    onOpenDashboard()
                }
            }
        }
    }

    private var magSafeAccent: Color {
        switch vm.policy.magSafeLED {
        case .green: return BBColors.bypassEmerald
        case .amber: return BBColors.thermalAmber
        case .syncState: return BBColors.voltageCyan
        case .off: return BBColors.textSecondary
        case .auto: return BBColors.textSecondary
        }
    }

    private func quickActionButton(
        title: String,
        subtitle: String,
        icon: String,
        isActive: Bool,
        accent: Color,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    Image(systemName: icon)
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(isActive ? accent : BBColors.textSecondary)
                    Spacer()
                    Circle()
                        .fill(isActive ? accent : BBColors.textTertiary.opacity(0.35))
                        .frame(width: 5.5, height: 5.5)
                }
                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(BBColors.textPrimary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                    Text(subtitle)
                        .font(.system(size: 8.5, weight: .bold, design: .monospaced))
                        .foregroundStyle(isActive ? accent : BBColors.textTertiary)
                        .lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .buttonStyle(TactileInstrumentButtonStyle(isActive: isActive, accent: accent, compact: true))
    }

    // MARK: - Footer Micro-Telemetry Strip

    private var footerTelemetryStrip: some View {
        HStack(spacing: 0) {
            footerCell(label: "PACK", value: BBFormat.volts(vm.snapshot.powerFlow.batteryVoltageVolts))
            footerDivider
            footerCell(label: "CELL Δ", value: "\(vm.snapshot.cells.imbalanceMillivolts)mV")
            footerDivider
            footerCell(label: "CYCLES", value: "\(vm.snapshot.capacity.cycleCount)")
            footerDivider
            footerCell(
                label: "HEALTH",
                value: String(format: "%.0f%%", vm.snapshot.capacity.healthPercentDesign),
                accent: BBColors.bypassEmerald
            )
            footerDivider
            Button {
                vm.selectedTab = .system
                onOpenDashboard()
            } label: {
                HStack(spacing: 4) {
                    Circle()
                        .fill(vm.isDaemonReachable ? BBColors.bypassEmerald : BBColors.thermalAmber)
                        .frame(width: 6, height: 6)
                    Text(vm.isDaemonReachable ? "SMC" : "USER")
                        .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                        .foregroundStyle(vm.isDaemonReachable ? BBColors.bypassEmerald : BBColors.thermalAmber)
                }
                .padding(.horizontal, 6)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(vm.isDaemonReachable ? "Privileged SMC daemon active" : "Click to inspect or install privileged daemon")
        }
        .padding(.vertical, 7)
        .padding(.horizontal, 6)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(BBColors.recessedWell)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(BBColors.hairline, lineWidth: 0.75)
        )
    }

    private func footerCell(label: String, value: String, accent: Color = BBColors.textPrimary) -> some View {
        VStack(spacing: 1.5) {
            Text(label)
                .font(.system(size: 8, weight: .bold, design: .monospaced))
                .tracking(0.7)
                .foregroundStyle(BBColors.textTertiary)
            Text(value)
                .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                .monospacedDigit()
                .foregroundStyle(accent)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity)
    }

    private var footerDivider: some View {
        Rectangle()
            .fill(BBColors.hairline)
            .frame(width: 1, height: 20)
    }
}
