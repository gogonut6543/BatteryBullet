import SwiftUI
import BatteryBulletCore

/// Dashboard Tab 5: Privileged Helper Daemon Card, Conflict Detector Panel,
/// Live Menu Bar Style Visual Picker & Copyable CLI / Shortcuts Hub
public struct SystemDaemonTabView: View {
    @ObservedObject public var vm: BatteryBulletViewModel

    public init(vm: BatteryBulletViewModel) {
        self.vm = vm
    }

    public var body: some View {
        ScrollView {
            VStack(spacing: 14) {
                // 1. Privileged Helper Daemon & SMC Capabilities
                daemonAndSMCCard

                // 2. Conflict Detector Panel
                conflictDetectorCard

                // 3. Menu Bar Visual Style Picker
                menuBarStylePickerCard

                // 4. CLI & Apple Shortcuts / Raycast Hub
                cliAndShortcutsHubCard
            }
            .padding(18)
        }
    }

    // MARK: - 1. Privileged Helper Daemon & SMC Capabilities

    private var daemonAndSMCCard: some View {
        let caps = vm.daemonStatus.smcCapabilities.detectedSMCKeys.isEmpty
            ? vm.snapshot.smcCapabilities
            : vm.daemonStatus.smcCapabilities

        return InstrumentCard(
            padding: 15,
            showDotGrid: true,
            accentBorder: vm.isDaemonReachable ? BBColors.bypassEmerald : BBColors.thermalAmber
        ) {
            VStack(alignment: .leading, spacing: 12) {
                CardHeaderRow(
                    title: "PRIVILEGED HELPER DAEMON · batterybulletd",
                    subtitle: vm.isDaemonReachable
                        ? "Root LaunchDaemon connected via \(vm.activeSocketPath ?? BatteryBulletPaths.privilegedSocketPath)"
                        : "Unprivileged telemetry mode — install LaunchDaemon for root AppleSMC charge control",
                    icon: "lock.shield.fill",
                    iconColor: vm.isDaemonReachable ? BBColors.bypassEmerald : BBColors.thermalAmber
                ) {
                    HStack(spacing: 8) {
                        InstrumentPill(
                            vm.isDaemonReachable ? (vm.daemonStatus.isRunningAsRoot ? "ROOT ACTIVE" : "CONNECTED") : "NOT RUNNING",
                            color: vm.isDaemonReachable ? BBColors.bypassEmerald : BBColors.thermalAmber
                        )

                        if vm.isDaemonInstalled {
                            Button(vm.isBusyDaemonInstall ? "Working…" : "Reinstall") {
                                vm.installPrivilegedDaemon()
                            }
                            .buttonStyle(TactileInstrumentButtonStyle(compact: true))
                            .foregroundStyle(BBColors.textPrimary)
                            .disabled(vm.isBusyDaemonInstall)

                            Button("Uninstall") {
                                vm.uninstallPrivilegedDaemon()
                            }
                            .buttonStyle(TactileInstrumentButtonStyle(isActive: true, accent: BBColors.alertCrimson, compact: true))
                            .foregroundStyle(BBColors.alertCrimson)
                            .disabled(vm.isBusyDaemonInstall)
                        } else {
                            Button(vm.isBusyDaemonInstall ? "Installing…" : "Install Privileged Daemon") {
                                vm.installPrivilegedDaemon()
                            }
                            .buttonStyle(PrimarySignalButtonStyle())
                            .disabled(vm.isBusyDaemonInstall)
                        }
                    }
                }

                // Hardware Matrix Grid
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 4), spacing: 10) {
                    hwTile(label: "HARDWARE", value: caps.chipModel.isEmpty ? "Apple Silicon" : caps.chipModel)
                    hwTile(label: "INHIBIT BACKEND", value: caps.chargeInhibitBackend.rawValue.uppercased(), accent: BBColors.signalOrange)
                    hwTile(label: "DISCHARGE KEY", value: caps.dischargeBackend.rawValue.uppercased(), accent: BBColors.voltageCyan)
                    hwTile(label: "UPTIME", value: vm.isDaemonReachable ? BBFormat.uptime(vm.daemonStatus.uptimeSeconds) : "Standby", accent: BBColors.bypassEmerald)
                }

                // Detected SMC Keys Grid (shows all detected keys cleanly with zero clipping)
                if !caps.detectedSMCKeys.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        MicroLabel("DETECTED APPLESMC KEYS (\(caps.detectedSMCKeys.count))")
                        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 5), count: 10), spacing: 5) {
                            ForEach(caps.detectedSMCKeys, id: \.self) { key in
                                Text(key)
                                    .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                                    .foregroundStyle(BBColors.textPrimary)
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 3.5)
                                    .background(
                                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                                            .fill(BBColors.recessedWell)
                                    )
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                                            .strokeBorder(BBColors.hairline, lineWidth: 0.75)
                                    )
                            }
                        }
                    }
                }

                if !vm.daemonStatus.lastHardwareAction.isEmpty {
                    HStack(spacing: 6) {
                        Text("LAST ACTION")
                            .font(.system(size: 8.5, weight: .bold, design: .monospaced))
                            .foregroundStyle(BBColors.textTertiary)
                        Text(vm.daemonStatus.lastHardwareAction)
                            .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                            .foregroundStyle(BBColors.textSecondary)
                            .lineLimit(1)
                        Spacer()
                        Button("Restore Defaults") {
                            vm.restoreDefaults()
                        }
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(BBColors.textSecondary)
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    private func hwTile(label: String, value: String, accent: Color = BBColors.textPrimary) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label)
                .font(.system(size: 8.5, weight: .bold, design: .monospaced))
                .foregroundStyle(BBColors.textTertiary)
            Text(value)
                .font(.system(size: 12, weight: .bold, design: .monospaced))
                .foregroundStyle(accent)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .padding(9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8).fill(BBColors.recessedWell))
    }

    // MARK: - 2. Conflict Detector Panel

    private var conflictDetectorCard: some View {
        InstrumentCard(padding: 15) {
            VStack(alignment: .leading, spacing: 11) {
                CardHeaderRow(
                    title: "POWER MANAGER CONFLICT DETECTOR",
                    subtitle: "Scans for AlDente, BatFi, batt CLI, and macOS charge limit contention",
                    icon: vm.conflicts.isEmpty ? "checkmark.shield.fill" : "exclamationmark.triangle.fill",
                    iconColor: vm.conflicts.isEmpty ? BBColors.bypassEmerald : BBColors.thermalAmber
                ) {
                    InstrumentPill(
                        vm.conflicts.isEmpty ? "ALL CLEAR" : "\(vm.conflicts.count) FOUND",
                        color: vm.conflicts.isEmpty ? BBColors.bypassEmerald : BBColors.thermalAmber
                    )
                }

                if vm.conflicts.isEmpty {
                    HStack(spacing: 10) {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(BBColors.bypassEmerald)
                        Text("Zero competing SMC charge controllers detected. BatteryBullet has clean exclusive control.")
                            .font(.system(size: 11.5))
                            .foregroundStyle(BBColors.textSecondary)
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 8).fill(BBColors.bypassEmerald.opacity(0.09)))
                } else {
                    VStack(spacing: 8) {
                        ForEach(vm.conflicts) { item in
                            let color = BBColors.color(for: item.severity)
                            VStack(alignment: .leading, spacing: 5) {
                                HStack(spacing: 8) {
                                    InstrumentPill(item.severity.rawValue, color: color, showDot: false)
                                    Text(item.name)
                                        .font(.system(size: 12.5, weight: .semibold))
                                        .foregroundStyle(BBColors.textPrimary)
                                    Spacer()
                                    if item.isRunning {
                                        Text("RUNNING")
                                            .font(.system(size: 9, weight: .bold, design: .monospaced))
                                            .foregroundStyle(color)
                                    }
                                }
                                Text(item.detail)
                                    .font(.system(size: 11))
                                    .foregroundStyle(BBColors.textSecondary)
                                HStack(spacing: 6) {
                                    Text("FIX:")
                                        .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                                        .foregroundStyle(color)
                                    Text(item.remediation)
                                        .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                                        .foregroundStyle(BBColors.textPrimary)
                                    Spacer()
                                    Button("Copy") {
                                        vm.copyToClipboard(item.remediation, label: "Copied remediation step")
                                    }
                                    .font(.system(size: 9.5, weight: .semibold))
                                    .buttonStyle(TactileInstrumentButtonStyle(compact: true))
                                }
                            }
                            .padding(10)
                            .background(RoundedRectangle(cornerRadius: 8).fill(color.opacity(0.08)))
                            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(color.opacity(0.28), lineWidth: 0.75))
                        }
                    }
                }
            }
        }
    }

    // MARK: - 3. Menu Bar Visual Style Picker

    private var menuBarStylePickerCard: some View {
        InstrumentCard(padding: 15) {
            VStack(alignment: .leading, spacing: 11) {
                CardHeaderRow(
                    title: "DYNAMIC MENU BAR INSTRUMENT STYLE",
                    subtitle: "Live preview rendered with your current telemetry state",
                    icon: "menubar.rectangle",
                    iconColor: BBColors.signalOrange
                )

                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 9), count: 5), spacing: 9) {
                    ForEach(MenuBarStyle.allCases, id: \.self) { style in
                        let selected = vm.menuBarStyle == style
                        Button {
                            vm.menuBarStyle = style
                            vm.showToast("Menu bar style → \(style.displayName)")
                        } label: {
                            VStack(spacing: 8) {
                                // Simulated miniature macOS menu bar strip
                                ZStack {
                                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                                        .fill(BBColors.recessedWell)
                                        .frame(height: 30)
                                    MenuBarLabelView(
                                        style: style,
                                        snapshot: vm.snapshot,
                                        controlState: vm.effectiveControlState,
                                        isPreview: true
                                    )
                                    .scaleEffect(0.88)
                                }

                                Text(style.displayName)
                                    .font(.system(size: 10.5, weight: selected ? .bold : .medium))
                                    .foregroundStyle(selected ? BBColors.signalOrange : BBColors.textSecondary)
                                    .lineLimit(1)
                            }
                            .padding(8)
                            .frame(maxWidth: .infinity)
                            .background(
                                RoundedRectangle(cornerRadius: 9, style: .continuous)
                                    .fill(selected ? BBColors.signalOrange.opacity(0.10) : BBColors.cardSurfaceElevated.opacity(0.5))
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 9, style: .continuous)
                                    .strokeBorder(selected ? BBColors.signalOrange : BBColors.hairline, lineWidth: selected ? 1.25 : 0.75)
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    // MARK: - 4. CLI & Shortcuts Hub

    private var cliAndShortcutsHubCard: some View {
        let commands: [(String, String, String)] = [
            ("Live Status (JSON)", "bb status --json", "CLI"),
            ("Set 80% Charge Limit", "bb limit 80", "CLI"),
            ("Enable 5% Sailing Band", "bb sail on 5", "CLI"),
            ("Active Discharge to 60%", "bb discharge --to 60", "CLI"),
            ("Shortcut: Set 80% Cap", "batterybullet://limit?percent=80", "URL"),
            ("Shortcut: Top-Up 100%", "batterybullet://topup", "URL"),
            ("Shortcut: Discharge 60%", "batterybullet://discharge?to=60", "URL"),
            ("Shortcut: MagSafe Green", "batterybullet://led?mode=green", "URL")
        ]

        return InstrumentCard(padding: 15) {
            VStack(alignment: .leading, spacing: 11) {
                CardHeaderRow(
                    title: "CLI & APPLE SHORTCUTS / RAYCAST HUB",
                    subtitle: "Scriptable automation via terminal bb CLI or native batterybullet:// URL scheme",
                    icon: "terminal.fill",
                    iconColor: BBColors.voltageCyan
                )

                LazyVGrid(columns: [GridItem(.flexible(), spacing: 9), GridItem(.flexible(), spacing: 9)], spacing: 7) {
                    ForEach(commands, id: \.1) { title, cmd, kind in
                        HStack(spacing: 8) {
                            Text(kind)
                                .font(.system(size: 8.5, weight: .heavy, design: .monospaced))
                                .foregroundStyle(kind == "CLI" ? BBColors.signalOrange : BBColors.voltageCyan)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 2)
                                .background(
                                    RoundedRectangle(cornerRadius: 4)
                                        .fill((kind == "CLI" ? BBColors.signalOrange : BBColors.voltageCyan).opacity(0.14))
                                )

                            VStack(alignment: .leading, spacing: 1) {
                                Text(title)
                                    .font(.system(size: 10.5, weight: .semibold))
                                    .foregroundStyle(BBColors.textPrimary)
                                    .lineLimit(1)
                                Text(cmd)
                                    .font(.system(size: 10, weight: .medium, design: .monospaced))
                                    .foregroundStyle(BBColors.textSecondary)
                                    .lineLimit(1)
                            }

                            Spacer(minLength: 4)

                            Button {
                                vm.copyToClipboard(cmd, label: "Copied: \(cmd)")
                            } label: {
                                Image(systemName: "doc.on.doc")
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(BBColors.textSecondary)
                            }
                            .buttonStyle(.plain)
                            .help("Copy command")
                        }
                        .padding(.horizontal, 9)
                        .padding(.vertical, 7)
                        .background(RoundedRectangle(cornerRadius: 8).fill(BBColors.recessedWell))
                        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(BBColors.hairline, lineWidth: 0.7))
                    }
                }
            }
        }
    }
}
