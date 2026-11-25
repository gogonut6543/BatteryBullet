import SwiftUI
import BatteryBulletCore

/// Dashboard Tab 2: Charge Limit Dial, Sailing Band, Heat Protection, Active Discharge,
/// 6-Stage Calibration Wizard, MagSafe LED Switch, USB-PD Rail Matrix & 3-Cell Voltage Balance Meter
public struct ChargeHardwareTabView: View {
    @ObservedObject public var vm: BatteryBulletViewModel

    @State private var dischargeTarget: Double = 60

    public init(vm: BatteryBulletViewModel) {
        self.vm = vm
    }

    public var body: some View {
        ScrollView {
            VStack(spacing: 14) {
                // Row 1: Precision Charge Limit & Sailing + Heat Protection & Active Discharge
                HStack(alignment: .top, spacing: 14) {
                    chargeLimitAndSailingCard
                        .frame(maxWidth: .infinity)

                    heatAndDischargeCard
                        .frame(width: 328)
                }

                // Row 2: Guided 6-Stage Calibration Wizard + MagSafe LED Hardware Switch
                HStack(alignment: .top, spacing: 14) {
                    calibrationWizardCard
                        .frame(maxWidth: .infinity)

                    magSafeLEDCard
                        .frame(width: 328)
                }

                // Row 3: USB-PD Voltage/Current Rail Matrix + 3-Cell Voltage Balance Meter
                HStack(alignment: .top, spacing: 14) {
                    usbPDMatrixCard
                        .frame(maxWidth: .infinity)

                    cellBalanceCard
                        .frame(width: 328)
                }
            }
            .padding(18)
        }
        .onAppear {
            dischargeTarget = Double(vm.policy.dischargeTargetPercent ?? 60)
        }
    }

    // MARK: - 1. Precision Charge Limit & Sailing Band Card

    private var chargeLimitAndSailingCard: some View {
        InstrumentCard(padding: 15, showDotGrid: true) {
            VStack(alignment: .leading, spacing: 14) {
                CardHeaderRow(
                    title: "CHARGE LIMIT & SAILING HYSTERESIS",
                    subtitle: "SMC bypass cap & hysteresis band",
                    icon: "dial.high.fill",
                    iconColor: BBColors.signalOrange
                ) {
                    HStack(spacing: 5) {
                        ForEach([60, 75, 80, 90], id: \.self) { preset in
                            Button("\(preset)%") {
                                vm.setChargeLimit(preset)
                            }
                            .font(.system(size: 10, weight: .bold, design: .monospaced))
                            .foregroundStyle(vm.policy.chargeLimit == preset ? BBColors.signalOrange : BBColors.textSecondary)
                            .buttonStyle(TactileInstrumentButtonStyle(
                                isActive: vm.policy.chargeLimit == preset,
                                accent: BBColors.signalOrange,
                                compact: true
                            ))
                        }
                    }
                }

                HStack(spacing: 18) {
                    BatteryGaugeRingView(
                        stateOfCharge: vm.snapshot.stateOfCharge,
                        chargeLimit: vm.policy.chargeLimit,
                        sailingFloor: vm.policy.sailingFloorPercent,
                        sailingEnabled: vm.policy.sailing.enabled,
                        accentColor: vm.statusBadgeColor,
                        size: 104,
                        lineWidth: 9,
                        subtitle: "CAP \(vm.policy.chargeLimit)%"
                    )

                    VStack(alignment: .leading, spacing: 10) {
                        HStack(alignment: .firstTextBaseline) {
                            MetricReadout(
                                label: "ACTIVE LIMIT",
                                value: "\(vm.policy.chargeLimit)",
                                unit: "%",
                                accent: BBColors.signalOrange,
                                valueSize: 22
                            )
                            Spacer()
                            MetricReadout(
                                label: "SAILING FLOOR",
                                value: vm.policy.sailing.enabled ? "\(vm.policy.sailingFloorPercent)" : "OFF",
                                unit: vm.policy.sailing.enabled ? "%" : "",
                                accent: BBColors.thermalAmber,
                                valueSize: 18,
                                alignment: .trailing
                            )
                        }

                        TactileDetentSlider(
                            value: Binding(
                                get: { vm.policy.chargeLimit },
                                set: { vm.policy.chargeLimit = $0 }
                            ),
                            currentSoc: vm.snapshot.stateOfCharge,
                            sailingEnabled: vm.policy.sailing.enabled,
                            sailingDrop: vm.policy.sailing.dropPercent,
                            onCommit: { vm.setChargeLimit($0) }
                        )
                    }
                }

                Divider().overlay(BBColors.hairline)

                // Sailing Band Editor Row
                HStack(spacing: 12) {
                    Toggle(isOn: Binding(
                        get: { vm.policy.sailing.enabled },
                        set: { vm.setSailing(enabled: $0, dropPercent: vm.policy.sailing.dropPercent) }
                    )) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text("Sailing Band Hysteresis")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(BBColors.textPrimary)
                            Text("Avoid micro-charging cycles between \(vm.policy.sailingFloorPercent)% and \(vm.policy.chargeLimit)%")
                                .font(.system(size: 10.5))
                                .foregroundStyle(BBColors.textSecondary)
                        }
                    }
                    .toggleStyle(.switch)
                    .controlSize(.small)

                    Spacer()

                    HStack(spacing: 6) {
                        Text("DROP")
                            .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                            .foregroundStyle(BBColors.textTertiary)
                        Stepper(
                            value: Binding(
                                get: { vm.policy.sailing.dropPercent },
                                set: { vm.setSailing(enabled: vm.policy.sailing.enabled, dropPercent: $0) }
                            ),
                            in: 2...25
                        ) {
                            Text("-\(vm.policy.sailing.dropPercent)%")
                                .font(.system(size: 11.5, weight: .bold, design: .monospaced))
                                .foregroundStyle(BBColors.thermalAmber)
                                .frame(width: 36, alignment: .trailing)
                        }
                        .disabled(!vm.policy.sailing.enabled)
                    }
                }
            }
        }
    }

    // MARK: - 2. Heat Protection & Active Discharge Card

    private var heatAndDischargeCard: some View {
        InstrumentCard(padding: 15) {
            VStack(alignment: .leading, spacing: 12) {
                // Heat Protection Section
                CardHeaderRow(
                    title: "HEAT GUARD",
                    subtitle: "Pause charge above temp limit",
                    icon: "thermometer.high",
                    iconColor: BBColors.thermalAmber
                ) {
                    Toggle("", isOn: Binding(
                        get: { vm.policy.heatProtection.enabled },
                        set: {
                            vm.setHeatProtection(
                                enabled: $0,
                                maxTempC: vm.policy.heatProtection.maxTempC,
                                resumeTempC: vm.policy.heatProtection.resumeTempC
                            )
                        }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
                }

                VStack(spacing: 7) {
                    HStack {
                        Text("PAUSE AT")
                            .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                            .foregroundStyle(BBColors.textTertiary)
                        Spacer()
                        Text("\(Int(vm.policy.heatProtection.maxTempC))°C")
                            .font(.system(size: 11.5, weight: .bold, design: .monospaced))
                            .foregroundStyle(BBColors.alertCrimson)
                    }
                    Slider(
                        value: Binding(
                            get: { vm.policy.heatProtection.maxTempC },
                            set: { newMax in
                                let resume = min(vm.policy.heatProtection.resumeTempC, newMax - 2)
                                vm.setHeatProtection(enabled: vm.policy.heatProtection.enabled, maxTempC: newMax, resumeTempC: resume)
                            }
                        ),
                        in: 32...44,
                        step: 1
                    )
                    .tint(BBColors.thermalAmber)
                    .controlSize(.small)

                    HStack {
                        Text("RESUME CURVE")
                            .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                            .foregroundStyle(BBColors.textTertiary)
                        Spacer()
                        Text("Cool below \(Int(vm.policy.heatProtection.resumeTempC))°C  ·  Now \(BBFormat.tempC(vm.snapshot.thermals.batteryTempC))")
                            .font(.system(size: 10, weight: .medium, design: .monospaced))
                            .foregroundStyle(BBColors.bypassEmerald)
                    }
                }
                .opacity(vm.policy.heatProtection.enabled ? 1.0 : 0.48)

                Divider().overlay(BBColors.hairline)

                // Active Discharge Section
                HStack {
                    MicroLabel("ACTIVE DISCHARGE", color: BBColors.textPrimary)
                    Spacer()
                    InstrumentPill("15% SAFETY FLOOR", color: BBColors.alertCrimson, showDot: false)
                }

                VStack(spacing: 6) {
                    HStack {
                        Text("TARGET LEVEL")
                            .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                            .foregroundStyle(BBColors.textTertiary)
                        Spacer()
                        Text("\(Int(dischargeTarget))%")
                            .font(.system(size: 13, weight: .bold, design: .monospaced))
                            .foregroundStyle(BBColors.alertCrimson)
                    }

                    Slider(value: $dischargeTarget, in: 15...90, step: 5) { editing in
                        if !editing {
                            vm.setDischargeTarget(Int(dischargeTarget))
                        }
                    }
                    .tint(BBColors.alertCrimson)
                    .controlSize(.small)

                    Button {
                        vm.toggleActiveDischarge(targetPercent: Int(dischargeTarget))
                    } label: {
                        HStack {
                            Image(systemName: vm.policy.activeDischargeEnabled ? "stop.fill" : "arrow.down.circle.fill")
                            Text(vm.policy.activeDischargeEnabled
                                 ? "Stop Discharge (Targeting \(vm.policy.dischargeTargetPercent ?? Int(dischargeTarget))%)"
                                 : "Isolate AC & Discharge to \(Int(dischargeTarget))%")
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(PrimarySignalButtonStyle(accent: vm.policy.activeDischargeEnabled ? BBColors.textSecondary : BBColors.alertCrimson))
                }
            }
        }
    }

    // MARK: - 3. Guided 6-Stage Calibration Wizard

    private var calibrationWizardCard: some View {
        let stages: [(CalibrationPhase, String, String)] = [
            (.chargingToFull, "100% Fill", "Saturate"),
            (.holdingAtFull, "Hold 45m", "Balance"),
            (.dischargingToLow, "15% Drain", "Full Swing"),
            (.restingAtLow, "Rest 30m", "OCV Settle"),
            (.rechargingToFull, "Re-Fill", "Measure"),
            (.returningToLimit, "Return", "\(vm.policy.chargeLimit)% Cap")
        ]
        let currentIndex = calibrationStageIndex(vm.calibration.phase)

        return InstrumentCard(padding: 15) {
            VStack(alignment: .leading, spacing: 12) {
                CardHeaderRow(
                    title: "GUIDED BATTERY CALIBRATION WIZARD",
                    subtitle: vm.calibration.statusMessage,
                    icon: "gauge.with.dots.needle.67percent",
                    iconColor: BBColors.voltageCyan
                ) {
                    if vm.calibration.isRunning {
                        Button("Cancel") {
                            vm.cancelCalibration()
                        }
                        .buttonStyle(TactileInstrumentButtonStyle(isActive: true, accent: BBColors.alertCrimson, compact: true))
                        .foregroundStyle(BBColors.alertCrimson)
                    } else {
                        Button {
                            vm.startCalibration()
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: "play.fill")
                                    .font(.system(size: 9.5))
                                Text("Start 6-Stage Calibration")
                            }
                        }
                        .buttonStyle(PrimarySignalButtonStyle(accent: BBColors.voltageCyan))
                    }
                }

                // 6-Stage Visual Stepper Track
                HStack(spacing: 6) {
                    ForEach(Array(stages.enumerated()), id: \.offset) { idx, stage in
                        let isDone = currentIndex > idx
                        let isCurrent = vm.calibration.isRunning && currentIndex == idx
                        let accent: Color = isCurrent ? BBColors.signalOrange : (isDone ? BBColors.bypassEmerald : BBColors.textTertiary)

                        VStack(spacing: 4) {
                            ZStack {
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .fill(isCurrent ? accent.opacity(0.18) : (isDone ? accent.opacity(0.12) : BBColors.recessedWell))
                                    .frame(height: 26)
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                                            .strokeBorder(isCurrent ? accent : BBColors.hairline, lineWidth: isCurrent ? 1.1 : 0.75)
                                    )
                                HStack(spacing: 3) {
                                    Text("\(idx + 1)")
                                        .font(.system(size: 9, weight: .bold, design: .monospaced))
                                        .foregroundStyle(accent)
                                    Text(stage.1)
                                        .font(.system(size: 9.5, weight: .semibold))
                                        .foregroundStyle(isCurrent || isDone ? BBColors.textPrimary : BBColors.textSecondary)
                                        .lineLimit(1)
                                }
                                .padding(.horizontal, 4)
                            }
                            Text(stage.2)
                                .font(.system(size: 8.5, weight: .medium, design: .monospaced))
                                .foregroundStyle(BBColors.textTertiary)
                                .lineLimit(1)
                        }
                        .frame(maxWidth: .infinity)
                    }
                }

                if vm.calibration.isRunning {
                    ProgressView(value: vm.calibration.progressPercent, total: 100)
                        .tint(BBColors.signalOrange)
                }
            }
        }
    }

    private func calibrationStageIndex(_ phase: CalibrationPhase) -> Int {
        switch phase {
        case .chargingToFull: return 0
        case .holdingAtFull: return 1
        case .dischargingToLow: return 2
        case .restingAtLow: return 3
        case .rechargingToFull: return 4
        case .returningToLimit: return 5
        case .completed: return 6
        default: return -1
        }
    }

    // MARK: - 4. MagSafe LED 5-Mode Hardware Switch

    private var magSafeLEDCard: some View {
        InstrumentCard(padding: 15) {
            VStack(alignment: .leading, spacing: 11) {
                CardHeaderRow(
                    title: "MAGSAFE LED · ACLC",
                    subtitle: "Direct hardware LED controller",
                    icon: "lightbulb.led.fill",
                    iconColor: ledPreviewColor(vm.policy.magSafeLED)
                ) {
                    Circle()
                        .fill(ledPreviewColor(vm.policy.magSafeLED))
                        .frame(width: 10, height: 10)
                        .shadow(color: ledPreviewColor(vm.policy.magSafeLED).opacity(0.65), radius: 4)
                }

                LazyVGrid(columns: [GridItem(.flexible(), spacing: 6), GridItem(.flexible(), spacing: 6)], spacing: 6) {
                    ForEach(MagSafeLEDMode.allCases, id: \.self) { mode in
                        let selected = vm.policy.magSafeLED == mode
                        let tint = ledPreviewColor(mode)
                        Button {
                            vm.setMagSafeLED(mode)
                        } label: {
                            HStack(spacing: 6) {
                                Circle()
                                    .fill(mode == .off ? BBColors.textTertiary.opacity(0.35) : tint)
                                    .frame(width: 7, height: 7)
                                Text(mode.displayName)
                                    .font(.system(size: 10.5, weight: .semibold))
                                    .foregroundStyle(selected ? BBColors.textPrimary : BBColors.textSecondary)
                                    .lineLimit(1)
                                Spacer(minLength: 0)
                            }
                        }
                        .buttonStyle(TactileInstrumentButtonStyle(isActive: selected, accent: tint, compact: true))
                    }
                }
            }
        }
    }

    private func ledPreviewColor(_ mode: MagSafeLEDMode) -> Color {
        switch mode {
        case .auto: return BBColors.textSecondary
        case .off: return BBColors.textTertiary
        case .green: return BBColors.bypassEmerald
        case .amber: return BBColors.thermalAmber
        case .syncState: return BBColors.voltageCyan
        }
    }

    // MARK: - 5. USB-PD Voltage/Current Rail Matrix

    private var usbPDMatrixCard: some View {
        let profiles = vm.snapshot.adapter.pdoProfiles

        return InstrumentCard(padding: 15) {
            VStack(alignment: .leading, spacing: 11) {
                CardHeaderRow(
                    title: "USB-PD VOLTAGE & CURRENT RAIL MATRIX",
                    subtitle: vm.snapshot.adapter.isConnected
                        ? "\(vm.snapshot.adapter.description) · Rated \(vm.snapshot.adapter.ratedWatts)W"
                        : "Connect a USB-C Power Delivery adapter to inspect PDO rails",
                    icon: "cable.connector",
                    iconColor: BBColors.voltageCyan
                ) {
                    if vm.snapshot.adapter.isConnected {
                        InstrumentPill(
                            String(format: "%.0fV · %.1fA", vm.snapshot.adapter.negotiatedVoltageVolts, vm.snapshot.adapter.negotiatedCurrentAmps),
                            color: BBColors.voltageCyan
                        )
                    }
                }

                if profiles.isEmpty {
                    Text("No USB-C PDO profile table exposed by current adapter.")
                        .font(BBTypography.body)
                        .foregroundStyle(BBColors.textSecondary)
                        .padding(.vertical, 12)
                } else {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 7), count: min(5, max(2, profiles.count))), spacing: 7) {
                        ForEach(profiles) { pdo in
                            let active = pdo.isActive || pdo.index == vm.snapshot.adapter.activePDOIndex
                            VStack(alignment: .leading, spacing: 4) {
                                HStack(spacing: 4) {
                                    Text("PDO \(pdo.index + 1)")
                                        .font(.system(size: 8.5, weight: .bold, design: .monospaced))
                                        .foregroundStyle(active ? BBColors.voltageCyan : BBColors.textTertiary)
                                        .lineLimit(1)
                                    Spacer(minLength: 0)
                                    if active {
                                        Text("ACTIVE")
                                            .font(.system(size: 7.5, weight: .heavy, design: .monospaced))
                                            .foregroundStyle(Color.white)
                                            .padding(.horizontal, 4.5)
                                            .padding(.vertical, 1.5)
                                            .background(Capsule().fill(BBColors.voltageCyan))
                                    }
                                }

                                Text(String(format: "%.0fV", pdo.maxVoltageVolts))
                                    .font(.system(size: 17, weight: .bold, design: .monospaced))
                                    .foregroundStyle(active ? BBColors.textPrimary : BBColors.textSecondary)

                                HStack(spacing: 2) {
                                    Text(String(format: "%.1fA", pdo.maxCurrentAmps))
                                    Spacer(minLength: 0)
                                    Text(String(format: "%.0fW", pdo.maxWatts))
                                        .foregroundStyle(active ? BBColors.signalOrange : BBColors.textTertiary)
                                }
                                .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                                .foregroundStyle(BBColors.textSecondary)
                            }
                            .padding(9)
                            .background(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .fill(active ? BBColors.voltageCyan.opacity(0.12) : BBColors.recessedWell)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .strokeBorder(active ? BBColors.voltageCyan : BBColors.hairline, lineWidth: active ? 1.2 : 0.75)
                            )
                        }
                    }
                }
            }
        }
    }

    // MARK: - 6. 3-Cell Voltage Balance Meter

    private var cellBalanceCard: some View {
        let cells = vm.snapshot.cells.cellMillivolts
        let delta = vm.snapshot.cells.imbalanceMillivolts
        let balanceGrade: (String, Color) = {
            if delta <= 8 { return ("EXCELLENT", BBColors.bypassEmerald) }
            if delta <= 18 { return ("GOOD", BBColors.voltageCyan) }
            if delta <= 35 { return ("FAIR", BBColors.thermalAmber) }
            return ("CHECK", BBColors.alertCrimson)
        }()

        return InstrumentCard(padding: 15) {
            VStack(alignment: .leading, spacing: 11) {
                CardHeaderRow(
                    title: "CELL BALANCE",
                    subtitle: "BC1V / BC2V / BC3V",
                    icon: "batteryblock.stack",
                    iconColor: balanceGrade.1
                ) {
                    InstrumentPill("Δ\(delta)mV · \(balanceGrade.0)", color: balanceGrade.1, showDot: false)
                }

                if cells.isEmpty {
                    Text("Cell voltage sensors unavailable on this hardware.")
                        .font(BBTypography.body)
                        .foregroundStyle(BBColors.textSecondary)
                        .padding(.vertical, 12)
                } else {
                    VStack(spacing: 8) {
                        ForEach(Array(cells.enumerated()), id: \.offset) { idx, mv in
                            // Lithium-ion per-cell operating window 3000mV – 4350mV
                            let frac = min(1.0, max(0.05, Double(mv - 3000) / 1350.0))
                            HStack(spacing: 8) {
                                Text("CELL \(idx + 1)")
                                    .font(.system(size: 10, weight: .bold, design: .monospaced))
                                    .foregroundStyle(BBColors.textSecondary)
                                    .frame(width: 48, alignment: .leading)

                                GeometryReader { geo in
                                    ZStack(alignment: .leading) {
                                        RoundedRectangle(cornerRadius: 3).fill(BBColors.recessedWell)
                                        RoundedRectangle(cornerRadius: 3)
                                            .fill(
                                                LinearGradient(
                                                    colors: [balanceGrade.1.opacity(0.75), balanceGrade.1],
                                                    startPoint: .leading,
                                                    endPoint: .trailing
                                                )
                                            )
                                            .frame(width: geo.size.width * frac)
                                    }
                                }
                                .frame(height: 8)

                                Text("\(mv) mV")
                                    .font(.system(size: 11, weight: .bold, design: .monospaced))
                                    .monospacedDigit()
                                    .foregroundStyle(BBColors.textPrimary)
                                    .frame(width: 58, alignment: .trailing)
                            }
                        }
                    }

                    HStack {
                        Text("PACK TOTAL")
                            .font(.system(size: 9, weight: .bold, design: .monospaced))
                            .foregroundStyle(BBColors.textTertiary)
                        Spacer()
                        Text("\(vm.snapshot.cells.packVoltageMillivolts) mV (\(BBFormat.volts(Double(vm.snapshot.cells.packVoltageMillivolts) / 1000.0)))")
                            .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                            .foregroundStyle(BBColors.textSecondary)
                    }
                    .padding(.top, 2)
                }
            }
        }
    }
}
