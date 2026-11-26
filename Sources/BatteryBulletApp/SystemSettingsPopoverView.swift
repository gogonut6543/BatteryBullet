import SwiftUI
import AppKit
import BatteryBulletCore

/// Authentic macOS Control Center style Battery popover (300pt wide).
/// Calm, native SF Pro typography, semantic macOS colors, zero decorative borders or badges.
public struct SystemSettingsPopoverView: View {
    @ObservedObject public var vm: BatteryBulletViewModel
    public var onOpenDashboard: () -> Void
    public var isSnapshot: Bool

    @State private var sliderValue: Double = 80

    public init(
        vm: BatteryBulletViewModel,
        onOpenDashboard: @escaping () -> Void,
        isSnapshot: Bool = false
    ) {
        self.vm = vm
        self.onOpenDashboard = onOpenDashboard
        self.isSnapshot = isSnapshot
        self._sliderValue = State(initialValue: Double(vm.policy.chargeLimit))
    }

    private var batteryFillColor: Color {
        if vm.snapshot.stateOfCharge <= 15 { return .red }
        if vm.snapshot.stateOfCharge <= 25 { return .orange }
        return .green
    }

    private var statusSubtitle: String {
        let source = vm.snapshot.isExternalConnected ? "Power Adapter" : "Battery"
        switch vm.effectiveControlState {
        case .holdingAtLimit:
            return "Power Source: \(source) · Holding at \(vm.policy.chargeLimit)%"
        case .sailingDrifting:
            return "Power Source: \(source) · Sailing (\(vm.policy.sailingFloorPercent)–\(vm.policy.chargeLimit)%)"
        case .chargingToLimit:
            if let ttf = vm.snapshot.timeToFullMinutes, ttf > 0 {
                return "Charging to \(vm.policy.chargeLimit)% · \(BBFormat.duration(minutes: ttf))"
            }
            return "Power Source: \(source) · Charging to \(vm.policy.chargeLimit)%"
        case .toppingUp:
            return "Charging to Full (100%)"
        case .discharging:
            return "Discharging to \(vm.policy.dischargeTargetPercent ?? vm.policy.chargeLimit)%"
        case .heatPaused:
            return "Charging Paused · Battery Warm (\(BBFormat.tempC(vm.snapshot.thermals.batteryTempC)))"
        case .manualPaused:
            return "Power Source: \(source) · Charging Paused"
        case .calibrating:
            return "Calibrating Battery · \(Int(vm.calibration.progressPercent))%"
        case .onBattery:
            if let rem = vm.snapshot.timeRemainingMinutes, rem > 0 {
                return "Power Source: Battery · \(BBFormat.duration(minutes: rem)) remaining"
            }
            return "Power Source: Battery"
        case .monitoringOnly:
            return "Power Source: \(source)"
        }
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // 1. Header: "Battery" + "80%" + calm level bar + quiet subtitle
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline) {
                    Text("Battery")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.primary)
                    Spacer()
                    Text("\(vm.snapshot.stateOfCharge)%")
                        .font(.system(size: 13, weight: .regular))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }

                // Subtle horizontal battery capsule with quiet charge-limit mark
                GeometryReader { geo in
                    let socFrac = min(1.0, max(0.03, Double(vm.snapshot.stateOfCharge) / 100.0))
                    let capFrac = min(1.0, max(0.0, Double(vm.policy.chargeLimit) / 100.0))
                    ZStack(alignment: .leading) {
                        Capsule()
                            .fill(Color.primary.opacity(0.11))
                            .frame(height: 6)
                        Capsule()
                            .fill(batteryFillColor)
                            .frame(width: CGFloat(SegmentedBarLayout.clampedBarWidth(fraction: socFrac, totalWidth: Double(geo.size.width), minWidth: 6)), height: 6)
                        if vm.policy.chargeLimit < 100 {
                            Rectangle()
                                .fill(Color.primary.opacity(0.45))
                                .frame(width: 1.5, height: 10)
                                .offset(x: CGFloat(SegmentedBarLayout.clampedMarkerOffset(fraction: capFrac, totalWidth: Double(geo.size.width), markerWidth: 1.5)))
                        }
                    }
                }
                .frame(height: 10)

                Text(statusSubtitle)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)

                if let firstConflict = vm.conflicts.first {
                    HStack(spacing: 5) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 10))
                            .foregroundStyle(.orange)
                        Text(vm.conflicts.count == 1 ? firstConflict.name : "\(vm.conflicts.count) power managers detected")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    .padding(.top, 1)
                }

                if let toast = vm.toast {
                    Text(toast.message)
                        .font(.system(size: 11))
                        .foregroundStyle(toast.isError ? .orange : .secondary)
                        .lineLimit(2)
                        .padding(.top, 1)
                }
            }
            .padding(.horizontal, 14)
            .padding(.top, 12)
            .padding(.bottom, 10)

            Divider().padding(.horizontal, 12)

            // 2. Native Charge Limit Slider
            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    Text("Charge Limit")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.primary)
                    Spacer()
                    Text("\(Int(sliderValue))%")
                        .font(.system(size: 12))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }

                Slider(value: $sliderValue, in: 20...100, step: 5) { editing in
                    if !editing {
                        vm.setChargeLimit(Int(sliderValue), isManualUserAction: true)
                    }
                }
                .labelsHidden()
                .controlSize(.small)

                // Exact mathematical stop positions on the 20...100 track
                GeometryReader { geo in
                    let w = geo.size.width
                    ZStack(alignment: .leading) {
                        stopLabel(20)
                            .position(x: 12, y: 7)
                        stopLabel(60)
                            .position(x: w * 0.50, y: 7)
                        stopLabel(80)
                            .position(x: w * 0.75, y: 7)
                        stopLabel(100)
                            .position(x: w - 15, y: 7)
                    }
                }
                .frame(height: 14)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 9)

            Divider().padding(.horizontal, 12)

            // 3. Native Hover-Highlighted Menu Actions
            VStack(spacing: 1) {
                ControlCenterMenuRow(
                    symbol: vm.policy.topUpActive ? "bolt.slash" : "bolt.fill",
                    title: vm.policy.topUpActive ? "Cancel Top-Up" : "Charge to Full Now",
                    trailing: vm.policy.topUpActive ? "Active" : nil,
                    isHighlightedAccent: vm.policy.topUpActive
                ) {
                    vm.toggleTopUp()
                }

                ControlCenterMenuRow(
                    symbol: vm.policy.activeDischargeEnabled ? "stop.circle" : "arrow.down.circle",
                    title: vm.policy.activeDischargeEnabled ? "Stop Discharge" : "Discharge to Limit",
                    trailing: vm.policy.activeDischargeEnabled ? "\(vm.policy.dischargeTargetPercent ?? vm.policy.chargeLimit)%" : nil,
                    isHighlightedAccent: vm.policy.activeDischargeEnabled
                ) {
                    vm.toggleActiveDischarge()
                }

                ControlCenterMenuRow(
                    symbol: vm.policy.manualChargePaused ? "play.circle" : "pause.circle",
                    title: vm.policy.manualChargePaused ? "Resume Charging" : "Pause Charging",
                    trailing: vm.policy.manualChargePaused ? "Paused" : nil,
                    isHighlightedAccent: vm.policy.manualChargePaused
                ) {
                    vm.toggleManualPause()
                }

                ControlCenterMenuRow(
                    symbol: "macwindow.on.rectangle",
                    title: "Floating Power HUD",
                    trailing: vm.isHUDVisible ? "Shown" : "⌘⇧B",
                    isHighlightedAccent: vm.isHUDVisible
                ) {
                    vm.toggleFloatingHUD()
                }
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 5)

            Divider().padding(.horizontal, 12)

            // 4. Compact Quiet Telemetry & Connected Devices Summary
            VStack(alignment: .leading, spacing: 4) {
                telemetryLine(
                    label: "Power",
                    value: String(
                        format: "%.1f W in · %.1f W mac · %.1f W bat",
                        vm.snapshot.powerFlow.wallInputWatts,
                        vm.snapshot.powerFlow.systemLoadWatts,
                        vm.snapshot.powerFlow.batteryPowerWatts
                    )
                )
                telemetryLine(
                    label: "Status",
                    value: String(
                        format: "%.1f°C · %.0f%% Health · %d Cycles",
                        vm.snapshot.thermals.batteryTempC,
                        vm.snapshot.capacity.healthPercentDesign,
                        vm.snapshot.capacity.cycleCount
                    )
                )

                if !vm.connectedDevices.isEmpty {
                    ForEach(vm.connectedDevices.prefix(3)) { device in
                        HStack(spacing: 6) {
                            Image(systemName: deviceIcon(device.category))
                                .font(.system(size: 10.5))
                                .foregroundStyle(.secondary)
                                .frame(width: 14)
                            Text(device.name)
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                            Spacer()
                            Text("\(device.percent)%")
                                .font(.system(size: 11))
                                .monospacedDigit()
                                .foregroundStyle(device.percent <= 15 ? .red : .secondary)
                        }
                        .padding(.top, 2)
                    }
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)

            Divider().padding(.horizontal, 12)

            // 5. Bottom Settings & Quit Row
            HStack(spacing: 4) {
                ControlCenterFooterButton(title: "BatteryBullet Settings…") {
                    onOpenDashboard()
                }
                Spacer(minLength: 4)
                ControlCenterFooterButton(title: "Quit", subtle: true) {
                    NSApp.terminate(nil)
                }
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 5)
        }
        .frame(width: 300)
        .onAppear {
            sliderValue = Double(vm.policy.chargeLimit)
            if !isSnapshot {
                vm.setPopoverVisible(true)
            }
        }
        .onDisappear {
            if !isSnapshot {
                vm.setPopoverVisible(false)
            }
        }
        .onChange(of: vm.policy.chargeLimit) { _, newValue in
            if Int(sliderValue) != newValue {
                sliderValue = Double(newValue)
            }
        }
    }

    private func stopLabel(_ pct: Int) -> some View {
        let active = Int(sliderValue) == pct
        return Button {
            sliderValue = Double(pct)
            vm.setChargeLimit(pct, isManualUserAction: true)
        } label: {
            Text("\(pct)%")
                .font(.system(size: 10.5, weight: active ? .medium : .regular))
                .monospacedDigit()
                .foregroundStyle(active ? .primary : .secondary)
        }
        .buttonStyle(.plain)
    }

    private func telemetryLine(label: String, value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(label)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: 42, alignment: .leading)
            Spacer(minLength: 4)
            Text(value)
                .font(.system(size: 11))
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.9)
        }
    }

    private func deviceIcon(_ category: DeviceBatteryCategory) -> String {
        switch category {
        case .airPods: return "airpodspro"
        case .keyboard: return "keyboard"
        case .mouse: return "magicmouse"
        case .trackpad: return "rectangle.and.hand.point.up.left"
        case .controller: return "gamecontroller"
        case .other: return "dot.radiowaves.left.and.right"
        }
    }
}

// MARK: - Native Control Center Menu Row Helpers

private struct ControlCenterMenuRow: View {
    let symbol: String
    let title: String
    var trailing: String? = nil
    var isHighlightedAccent: Bool = false
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: symbol)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(isHighlightedAccent ? Color.accentColor : .secondary)
                    .frame(width: 18, alignment: .center)

                Text(title)
                    .font(.system(size: 12.5, weight: .regular))
                    .foregroundStyle(.primary)
                    .lineLimit(1)

                Spacer(minLength: 6)

                if let trailing {
                    Text(trailing)
                        .font(.system(size: 11))
                        .monospacedDigit()
                        .foregroundStyle(isHighlightedAccent ? Color.accentColor : .secondary)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5.5)
            .contentShape(Rectangle())
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(isHovered ? Color.primary.opacity(0.08) : Color.clear)
            )
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            isHovered = hovering
        }
    }
}

private struct ControlCenterFooterButton: View {
    let title: String
    var subtle: Bool = false
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 12.5, weight: .regular))
                .foregroundStyle(subtle ? .secondary : .primary)
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(isHovered ? Color.primary.opacity(0.08) : Color.clear)
                )
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            isHovered = hovering
        }
    }
}
