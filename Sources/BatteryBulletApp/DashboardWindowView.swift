import SwiftUI
import BatteryBulletCore

/// Expandable Native macOS Instrument Dashboard Window (1000×700 default)
public struct DashboardWindowView: View {
    public var vm: BatteryBulletViewModel
    public var staticPhase: Double?

    public init(vm: BatteryBulletViewModel, staticPhase: Double? = nil) {
        self.vm = vm
        self.staticPhase = staticPhase
    }

    public var body: some View {
        ZStack(alignment: .top) {
            HStack(spacing: 0) {
                StudioSidebar(vm: vm)
                    .frame(width: 224)

                Rectangle()
                    .fill(BBColors.hairline)
                    .frame(width: 1)

                StudioMainViewport(vm: vm, staticPhase: staticPhase)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .background(
                ZStack {
                    VisualEffectBackground(material: .underWindowBackground, blendingMode: .behindWindow, state: .followsWindowActiveState)
                    BBColors.windowBackdrop.opacity(0.86)
                }
            )

            StudioToastOverlay(vm: vm)
        }
        .frame(minWidth: 940, minHeight: 640)
        .onAppear {
            if staticPhase == nil {
                vm.setDashboardVisible(true)
            }
        }
        .onDisappear {
            if staticPhase == nil {
                vm.setDashboardVisible(false)
            }
        }
    }
}

// The window is made of the views below. Each reads the model in its own body, so a change in the
// model re-evaluates the views that show the changed value and not the whole window.

// MARK: - Floating Precision Toast Overlay

private struct StudioToastOverlay: View {
    let vm: BatteryBulletViewModel

    var body: some View {
        if let toast = vm.toast {
            HStack(spacing: 10) {
                Circle()
                    .fill(toast.isError ? BBColors.thermalAmber : BBColors.bypassEmerald)
                    .frame(width: 7, height: 7)
                Text(toast.message)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(BBColors.textPrimary)
                if toast.showsInstallAction {
                    Button("Install Daemon") {
                        vm.installPrivilegedDaemon()
                    }
                    .buttonStyle(PrimarySignalButtonStyle())
                    .controlSize(.small)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
            .background(
                Capsule(style: .continuous)
                    .fill(BBColors.cardSurfaceElevated)
                    .shadow(color: Color.black.opacity(0.18), radius: 4, y: 2)
            )
            .overlay(
                Capsule(style: .continuous)
                    .strokeBorder(
                        (toast.isError ? BBColors.thermalAmber : BBColors.bypassEmerald).opacity(0.45),
                        lineWidth: 1
                    )
            )
            .padding(.top, 14)
            .transition(.move(edge: .top).combined(with: .opacity))
        }
    }
}

// MARK: - Translucent Instrument Sidebar

private struct StudioSidebar: View {
    let vm: BatteryBulletViewModel

    var body: some View {
        VStack(spacing: 14) {
            // Brand Header
            HStack(spacing: 9) {
                ZStack {
                    RoundedRectangle(cornerRadius: 7.5, style: .continuous)
                        .fill(BBColors.signalOrange)
                        .frame(width: 28, height: 28)
                    Image(systemName: "bolt.fill")
                        .font(.system(size: 14, weight: .black))
                        .foregroundStyle(Color.white)
                }

                VStack(alignment: .leading, spacing: 1) {
                    Text("BATTERYBULLET")
                        .font(.system(size: 12, weight: .heavy, design: .monospaced))
                        .tracking(1.0)
                        .foregroundStyle(BBColors.textPrimary)
                    Text("PRECISION INSTRUMENT")
                        .font(.system(size: 8.5, weight: .semibold, design: .monospaced))
                        .tracking(0.9)
                        .foregroundStyle(BBColors.textTertiary)
                }
                Spacer()
            }
            .padding(.horizontal, 14)
            .padding(.top, 16)

            StudioSidebarGauge(vm: vm)

            StudioSidebarNavigation(vm: vm)

            Spacer()

            StudioSidebarDaemonStatus(vm: vm)
        }
        .background(BBColors.sidebarBackdrop.opacity(0.76))
    }
}

/// Live mini battery ring widget.
private struct StudioSidebarGauge: View {
    let vm: BatteryBulletViewModel

    var body: some View {
        VStack(spacing: 9) {
            BatteryGaugeRingView(
                stateOfCharge: vm.snapshot.stateOfCharge,
                chargeLimit: vm.policy.chargeLimit,
                sailingFloor: vm.policy.sailingFloorPercent,
                sailingEnabled: vm.policy.sailing.enabled,
                accentColor: vm.statusBadgeColor,
                size: 92,
                lineWidth: 7.5,
                subtitle: "CAP \(vm.policy.chargeLimit)%"
            )

            InstrumentPill(vm.statusBadgeText, color: vm.statusBadgeColor)

            HStack(spacing: 12) {
                VStack(spacing: 1) {
                    Text("SYS")
                        .font(.system(size: 8, weight: .bold, design: .monospaced))
                        .foregroundStyle(BBColors.textTertiary)
                    Text(BBFormat.watts(vm.snapshot.powerFlow.systemLoadWatts))
                        .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                        .foregroundStyle(BBColors.voltageCyan)
                }
                Rectangle().fill(BBColors.hairline).frame(width: 1, height: 18)
                VStack(spacing: 1) {
                    Text("TEMP")
                        .font(.system(size: 8, weight: .bold, design: .monospaced))
                        .foregroundStyle(BBColors.textTertiary)
                    Text(BBFormat.tempC(vm.snapshot.thermals.batteryTempC))
                        .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                        .foregroundStyle(BBColors.color(for: vm.snapshot.thermals.thermalState))
                }
                Rectangle().fill(BBColors.hairline).frame(width: 1, height: 18)
                VStack(spacing: 1) {
                    Text("HLTH")
                        .font(.system(size: 8, weight: .bold, design: .monospaced))
                        .foregroundStyle(BBColors.textTertiary)
                    Text(String(format: "%.0f%%", vm.snapshot.capacity.healthPercentDesign))
                        .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                        .foregroundStyle(BBColors.bypassEmerald)
                }
            }
        }
        .padding(.vertical, 12)
        .padding(.horizontal, 10)
        .frame(maxWidth: .infinity)
        .background(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(BBColors.cardSurface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(BBColors.hairline, lineWidth: 0.75)
        )
        .padding(.horizontal, 12)
    }
}

/// The tab buttons.
private struct StudioSidebarNavigation: View {
    let vm: BatteryBulletViewModel

    var body: some View {
        VStack(spacing: 4) {
            ForEach(DashboardTab.allCases) { tab in
                sidebarNavButton(tab)
            }
        }
        .padding(.horizontal, 10)
    }

    private func sidebarNavButton(_ tab: DashboardTab) -> some View {
        let selected = vm.selectedTab == tab
        return Button {
            withAnimation(.spring(response: 0.22, dampingFraction: 0.85)) {
                vm.setActiveDashboardTab(tab)
            }
        } label: {
            HStack(spacing: 9) {
                Image(systemName: tab.icon)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(selected ? BBColors.signalOrange : BBColors.textSecondary)
                    .frame(width: 18)

                Text(tab.title)
                    .font(.system(size: 12, weight: selected ? .semibold : .medium))
                    .foregroundStyle(selected ? BBColors.textPrimary : BBColors.textSecondary)

                Spacer()

                if tab == .system && !vm.conflicts.isEmpty {
                    Text("\(vm.conflicts.count)")
                        .font(.system(size: 9, weight: .bold, design: .monospaced))
                        .foregroundStyle(Color.white)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1.5)
                        .background(Capsule().fill(BBColors.thermalAmber))
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(selected ? BBColors.signalOrange.opacity(0.14) : Color.clear)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(selected ? BBColors.signalOrange.opacity(0.45) : Color.clear, lineWidth: 0.9)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// Daemon status footer card.
private struct StudioSidebarDaemonStatus: View {
    let vm: BatteryBulletViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Circle()
                    .fill(vm.isDaemonReachable ? BBColors.bypassEmerald : BBColors.thermalAmber)
                    .frame(width: 7, height: 7)
                Text(vm.isDaemonReachable ? "SMC DAEMON ACTIVE" : "MONITORING MODE")
                    .font(.system(size: 9, weight: .bold, design: .monospaced))
                    .foregroundStyle(vm.isDaemonReachable ? BBColors.bypassEmerald : BBColors.thermalAmber)
            }

            Text(vm.isDaemonReachable
                 ? "\(vm.snapshot.smcCapabilities.chipModel) · \(vm.daemonStatus.smcCapabilities.chargeInhibitBackend.rawValue.uppercased())"
                 : "Install daemon in System tab for SMC writes")
                .font(.system(size: 10, design: .monospaced))
                .foregroundStyle(BBColors.textSecondary)
                .lineLimit(2)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 9).fill(BBColors.recessedWell))
        .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(BBColors.hairline, lineWidth: 0.75))
        .padding(.horizontal, 12)
        .padding(.bottom, 14)
    }
}

// MARK: - Main Content Viewport

private struct StudioMainViewport: View {
    let vm: BatteryBulletViewModel
    let staticPhase: Double?

    var body: some View {
        VStack(spacing: 0) {
            StudioHeaderBar(vm: vm)

            Rectangle()
                .fill(BBColors.hairline)
                .frame(height: 1)

            StudioTabArea(vm: vm, staticPhase: staticPhase)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

/// Precision top header bar.
private struct StudioHeaderBar: View {
    let vm: BatteryBulletViewModel

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 1.5) {
                Text(vm.selectedTab.title)
                    .font(BBTypography.windowTitle)
                    .foregroundStyle(BBColors.textPrimary)
                Text(headerSubtitle)
                    .font(.system(size: 11.5))
                    .foregroundStyle(BBColors.textSecondary)
            }

            Spacer()

            // Quick Profile & Top-Up Pill Controls
            HStack(spacing: 8) {
                HStack(spacing: 5) {
                    Image(systemName: "sparkles")
                        .font(.system(size: 10))
                        .foregroundStyle(BBColors.signalOrange)
                    Text(vm.activeProfileDisplayName)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(BBColors.textPrimary)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 5.5)
                .background(Capsule().fill(BBColors.cardSurface))
                .overlay(Capsule().strokeBorder(BBColors.hairline, lineWidth: 0.75))

                Button {
                    vm.toggleTopUp()
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "bolt.fill")
                            .font(.system(size: 10))
                        Text(vm.policy.topUpActive ? "Cancel Top-Up" : "Top-Up 100%")
                            .font(.system(size: 11, weight: .semibold))
                    }
                    .foregroundStyle(vm.policy.topUpActive ? Color.white : BBColors.textPrimary)
                }
                .buttonStyle(TactileInstrumentButtonStyle(
                    isActive: vm.policy.topUpActive,
                    accent: BBColors.signalOrange,
                    compact: true
                ))

                Button {
                    vm.toggleFloatingHUD()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: vm.isHUDVisible ? "pip.fill" : "pip")
                            .font(.system(size: 10.5))
                        Text("HUD")
                            .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                    }
                    .foregroundStyle(vm.isHUDVisible ? BBColors.signalOrange : BBColors.textSecondary)
                }
                .buttonStyle(TactileInstrumentButtonStyle(
                    isActive: vm.isHUDVisible,
                    accent: BBColors.signalOrange,
                    compact: true
                ))
                .help("Toggle Floating Telemetry HUD (⌘⇧B)")

                Button {
                    vm.refreshNow(forceDeep: true)
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(BBColors.textSecondary)
                }
                .buttonStyle(TactileInstrumentButtonStyle(compact: true))
                .help("Refresh telemetry immediately")
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 13)
        .background(BBColors.cardSurface.opacity(0.45))
    }

    private var headerSubtitle: String {
        switch vm.selectedTab {
        case .power:
            return "Live wall-to-system power topology, oscilloscope traces & per-app energy consumers"
        case .charge:
            return "Hardware SMC charge limiter, sailing band, heat guard, calibration & USB-PD rails"
        case .profiles:
            return "Context-aware profiles triggered by Wi-Fi, wattage, travel calendar & system load"
        case .longevity:
            return "Lithium longevity score, capacity degradation analytics, stress audit & export"
        case .system:
            return "Privileged root helper daemon, conflict scanner, menu bar styles & CLI/Shortcuts"
        }
    }
}

/// The tab on show.
private struct StudioTabArea: View {
    let vm: BatteryBulletViewModel
    let staticPhase: Double?

    var body: some View {
        if staticPhase != nil {
            // Offscreen snapshots draw the one tab they were asked for, directly.
            StudioTabContent(tab: vm.selectedTab, vm: vm, staticPhase: staticPhase)
                .id(vm.selectedTab)
        } else {
            // Each tab is built once and kept; see `PaneDeck`.
            PaneDeck(panes: DashboardTab.allCases, selection: vm.selectedTab) { tab in
                StudioTabContent(tab: tab, vm: vm, staticPhase: nil)
            }
        }
    }
}

private struct StudioTabContent: View {
    let tab: DashboardTab
    let vm: BatteryBulletViewModel
    let staticPhase: Double?

    var body: some View {
        switch tab {
        case .power:
            PowerFlowTabView(vm: vm, staticPhase: staticPhase)
        case .charge:
            ChargeHardwareTabView(vm: vm)
        case .profiles:
            AutomationTabView(vm: vm)
        case .longevity:
            LongevityTabView(vm: vm)
        case .system:
            SystemDaemonTabView(vm: vm)
        }
    }
}
