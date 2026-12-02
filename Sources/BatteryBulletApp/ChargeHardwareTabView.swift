import SwiftUI
import BatteryBulletCore

/// Dashboard Tab 2: Charge Limit Dial, Sailing Band, Heat Protection, Active Discharge,
/// Cool-Charge Acoustic Fan Curve, MagSafe LED, USB-C Charger Fingerprint,
/// 5-PDO Rail Matrix, 3-Cell Voltage Balance & 6-Stage Calibration Wizard
public struct ChargeHardwareTabView: View {
    public var vm: BatteryBulletViewModel

    @State private var dischargeTarget: Double = 60
    @State private var chargerNameDraft: String = ""
    @State private var lastChargerSignature: String = ""

    public init(vm: BatteryBulletViewModel) {
        self.vm = vm
    }

    // Each card reads the model in a `PaneScope` of its own, so a change re-evaluates the cards that
    // show it and not the whole tab. Cards that show telemetry are paused while the tab is kept
    // off screen by the dashboard's `PaneDeck`.
    public var body: some View {
        ScrollView {
            VStack(spacing: 14) {
                // Row 1: Precision Charge Limit & Sailing + Heat Protection & Active Discharge
                HStack(alignment: .top, spacing: 14) {
                    PaneScope(updates: .whileOnScreen) { chargeLimitAndSailingCard }
                        .frame(maxWidth: .infinity)

                    PaneScope(updates: .whileOnScreen) { heatAndDischargeCard }
                        .frame(width: 328)
                }

                // Row 2: Cool-Charge Acoustic Fan Curve + MagSafe LED Hardware Switch
                HStack(alignment: .top, spacing: 14) {
                    PaneScope(updates: .whileOnScreen) { coolChargeFanCard }
                        .frame(maxWidth: .infinity)

                    PaneScope { magSafeLEDCard }
                        .frame(width: 328)
                }

                // Row 3: USB-C Charger & Cable Fingerprint + 3-Cell Voltage Balance Meter
                HStack(alignment: .top, spacing: 14) {
                    PaneScope { chargerFingerprintCard }
                        .frame(maxWidth: .infinity)

                    PaneScope(updates: .whileOnScreen) { cellBalanceCard }
                        .frame(width: 328)
                }

                // Row 4: USB-PD Voltage/Current Rail Matrix
                PaneScope(updates: .whileOnScreen) { usbPDMatrixCard }

                // Row 5: Guided 6-Stage Calibration Wizard
                PaneScope { calibrationWizardCard }
            }
            .padding(16)
        }
        .onAppear {
            dischargeTarget = Double(vm.policy.dischargeTargetPercent ?? 60)
            syncChargerDraft()
        }
        .onChange(of: vm.policy.dischargeTargetPercent) { _, newValue in
            let next = Double(newValue ?? 60)
            if Int(dischargeTarget) != Int(next) {
                dischargeTarget = next
            }
        }
        .onChange(of: vm.currentCharger?.signature) { _, _ in
            syncChargerDraft()
        }
    }

    private func syncChargerDraft() {
        if let charger = vm.currentCharger, charger.signature != lastChargerSignature {
            lastChargerSignature = charger.signature
            chargerNameDraft = charger.customName
        }
    }

    // MARK: - 1. Precision Charge Limit & Sailing Band Card

    private var chargeLimitAndSailingCard: some View {
        let chargeLimit = vm.policy.chargeLimit
        return InstrumentCard(padding: 15, showDotGrid: true) {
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
                                vm.setChargeLimit(preset, isManualUserAction: true)
                            }
                            .font(.system(size: 10, weight: .bold, design: .monospaced))
                            .foregroundStyle(chargeLimit == preset ? BBColors.signalOrange : BBColors.textSecondary)
                            .buttonStyle(TactileInstrumentButtonStyle(
                                isActive: chargeLimit == preset,
                                accent: BBColors.signalOrange,
                                compact: true
                            ))
                        }
                    }
                }

                HStack(spacing: 18) {
                    BatteryGaugeRingView(
                        stateOfCharge: vm.snapshot.stateOfCharge,
                        chargeLimit: chargeLimit,
                        sailingFloor: vm.policy.sailingFloorPercent,
                        sailingEnabled: vm.policy.sailing.enabled,
                        accentColor: vm.statusBadgeColor,
                        size: 100,
                        lineWidth: 9,
                        subtitle: "CAP \(chargeLimit)%"
                    )

                    VStack(alignment: .leading, spacing: 10) {
                        HStack(alignment: .firstTextBaseline) {
                            MetricReadout(
                                label: "ACTIVE LIMIT",
                                value: "\(chargeLimit)",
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
                                get: { chargeLimit },
                                set: { vm.policy.chargeLimit = $0 }
                            ),
                            currentSoc: vm.snapshot.stateOfCharge,
                            sailingEnabled: vm.policy.sailing.enabled,
                            sailingDrop: vm.policy.sailing.dropPercent,
                            onCommit: { vm.setChargeLimit($0, isManualUserAction: true) }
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

    // MARK: - 3. Cool-Charge Acoustic Fan Curve (F0md / F0Tg)

    private var coolChargeFanCard: some View {
        let minRPM = max(1200.0, vm.snapshot.fan.rpmMin)
        let maxRPM = max(minRPM + 500, vm.snapshot.fan.rpmMax)
        let clampedTarget = min(maxRPM, max(minRPM, Double(vm.fanControl.targetRPM)))
        let liveRPM = vm.snapshot.fan.rpmActual
        let fanOverrideActive = vm.fanOverrideActive

        return InstrumentCard(
            padding: 15,
            accentBorder: fanOverrideActive ? BBColors.voltageCyan : nil
        ) {
            VStack(alignment: .leading, spacing: 11) {
                CardHeaderRow(
                    title: "COOL-CHARGE ACOUSTIC FAN CURVE",
                    subtitle: "SMC F0md/F0Tg pre-cooling during fast charge",
                    icon: "fan.fill",
                    iconColor: BBColors.voltageCyan
                ) {
                    HStack(spacing: 8) {
                        if fanOverrideActive {
                            InstrumentPill("COOLING ACTIVE", color: BBColors.voltageCyan)
                        } else {
                            InstrumentPill(String(format: "%.0f RPM", vm.snapshot.fan.rpmActual), color: BBColors.textSecondary, showDot: false)
                        }
                        Toggle("", isOn: Binding(
                            get: { vm.fanControl.enabled },
                            set: { enabled in
                                var cfg = vm.fanControl
                                cfg.enabled = enabled
                                vm.setFanControl(cfg)
                            }
                        ))
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .controlSize(.small)
                    }
                }

                // Live RPM Bar with Target Marker
                VStack(spacing: 5) {
                    GeometryReader { geo in
                        let liveFrac = min(1.0, max(0.02, liveRPM / maxRPM))
                        let targetFrac = min(1.0, max(0.02, clampedTarget / maxRPM))
                        ZStack(alignment: .leading) {
                            RoundedRectangle(cornerRadius: 4).fill(BBColors.recessedWell)
                            RoundedRectangle(cornerRadius: 4)
                                .fill(fanOverrideActive ? BBColors.voltageCyan : BBColors.bypassEmerald)
                                .frame(width: CGFloat(SegmentedBarLayout.clampedBarWidth(fraction: liveFrac, totalWidth: Double(geo.size.width), minWidth: 4)))
                            Rectangle()
                                .fill(BBColors.signalOrange)
                                .frame(width: 2, height: 12)
                                .offset(x: CGFloat(SegmentedBarLayout.clampedMarkerOffset(fraction: targetFrac, totalWidth: Double(geo.size.width), markerWidth: 2)))
                        }
                    }
                    .frame(height: 10)

                    HStack {
                        Text("TARGET RPM: \(vm.fanControl.targetRPM)")
                            .font(.system(size: 10, weight: .bold, design: .monospaced))
                            .foregroundStyle(BBColors.signalOrange)
                        Spacer()
                        Text(String(format: "LIVE %.0f / %.0f RPM", vm.snapshot.fan.rpmActual, maxRPM))
                            .font(.system(size: 9.5, weight: .medium, design: .monospaced))
                            .foregroundStyle(BBColors.textSecondary)
                    }
                }

                // Target RPM Slider + Trigger/Release Temp + Fast-Charge Toggle
                VStack(spacing: 8) {
                    Slider(
                        value: Binding(
                            get: { clampedTarget },
                            set: { vm.fanControl.targetRPM = Int($0) }
                        ),
                        in: minRPM...maxRPM,
                        step: 100
                    ) { editing in
                        if !editing {
                            vm.setFanControl(vm.fanControl)
                        }
                    }
                    .tint(BBColors.voltageCyan)
                    .controlSize(.small)

                    HStack(spacing: 12) {
                        HStack(spacing: 4) {
                            Text("TRIGGER")
                                .font(.system(size: 9, weight: .bold, design: .monospaced))
                                .foregroundStyle(BBColors.textTertiary)
                            Stepper(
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
                            ) {
                                Text("\(Int(vm.fanControl.triggerTempC))°C")
                                    .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                                    .foregroundStyle(BBColors.thermalAmber)
                            }
                        }

                        HStack(spacing: 4) {
                            Text("RELEASE")
                                .font(.system(size: 9, weight: .bold, design: .monospaced))
                                .foregroundStyle(BBColors.textTertiary)
                            Stepper(
                                value: Binding(
                                    get: { Int(vm.fanControl.releaseTempC) },
                                    set: { val in
                                        var cfg = vm.fanControl
                                        cfg.releaseTempC = Double(val)
                                        vm.setFanControl(cfg)
                                    }
                                ),
                                in: 25...max(26, Int(vm.fanControl.triggerTempC) - 1)
                            ) {
                                Text("\(Int(vm.fanControl.releaseTempC))°C")
                                    .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                                    .foregroundStyle(BBColors.bypassEmerald)
                            }
                        }

                        Spacer()

                        Toggle("Fast-Charge Cool", isOn: Binding(
                            get: { vm.fanControl.coolWhileFastCharging },
                            set: { on in
                                var cfg = vm.fanControl
                                cfg.coolWhileFastCharging = on
                                vm.setFanControl(cfg)
                            }
                        ))
                        .font(.system(size: 10.5, weight: .semibold))
                        .toggleStyle(.switch)
                        .controlSize(.small)
                    }
                }
                .opacity(vm.fanControl.enabled ? 1.0 : 0.5)
            }
        }
    }

    // MARK: - 4. USB-C Charger & Cable Fingerprint Card

    private var chargerFingerprintCard: some View {
        let charger = vm.currentCharger
        let throttled = charger?.isCableThrottled ?? false

        return InstrumentCard(
            padding: 15,
            accentBorder: throttled ? BBColors.alertCrimson : nil
        ) {
            VStack(alignment: .leading, spacing: 11) {
                CardHeaderRow(
                    title: "USB-C CHARGER & CABLE FINGERPRINT",
                    subtitle: charger != nil
                        ? "Signature \(charger!.signature.prefix(16)) · \(vm.savedChargers.count) saved"
                        : "Connect a USB-C charger to fingerprint & bind a profile",
                    icon: "powerplug.portrait.fill",
                    iconColor: throttled ? BBColors.alertCrimson : BBColors.bypassEmerald
                ) {
                    if let charger {
                        InstrumentPill(
                            throttled ? "CABLE THROTTLED" : "\(charger.ratedWatts)W VERIFIED",
                            color: throttled ? BBColors.alertCrimson : BBColors.bypassEmerald
                        )
                    }
                }

                if let charger {
                    if throttled {
                        HStack(spacing: 8) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .foregroundStyle(BBColors.alertCrimson)
                            Text(charger.throttleReason ?? "Negotiated wattage is well below adapter rating — try a 100W E-Marked USB-C cable.")
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(BBColors.textPrimary)
                        }
                        .padding(9)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(RoundedRectangle(cornerRadius: 8).fill(BBColors.alertCrimson.opacity(0.13)))
                        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(BBColors.alertCrimson.opacity(0.45), lineWidth: 0.8))
                    }

                    // Inline Name Editor + Profile Binding Picker
                    HStack(spacing: 8) {
                        TextField("Custom charger name", text: $chargerNameDraft)
                            .textFieldStyle(.roundedBorder)
                            .font(.system(size: 11.5, weight: .medium))

                        Button("Save Name") {
                            vm.renameCharger(signature: charger.signature, name: chargerNameDraft)
                        }
                        .buttonStyle(TactileInstrumentButtonStyle(compact: true))
                        .foregroundStyle(BBColors.textPrimary)

                        Picker(
                            "Bind",
                            selection: Binding<UUID?>(
                                get: { charger.boundProfileID },
                                set: { vm.bindCharger(signature: charger.signature, profileID: $0) }
                            )
                        ) {
                            Text("No Profile Lock").tag(UUID?.none)
                            ForEach(vm.profiles) { prof in
                                Text(prof.name).tag(Optional(prof.id))
                            }
                        }
                        .labelsHidden()
                        .frame(width: 146)
                    }

                    // 3 Metric Tiles
                    HStack(spacing: 8) {
                        chargerMetricTile("RATED", "\(charger.ratedWatts)W", accent: BBColors.textPrimary)
                        chargerMetricTile(
                            "NEGOTIATED",
                            String(format: "%.0fW (%.0fV)", charger.negotiatedWatts, charger.negotiatedVoltageV),
                            accent: throttled ? BBColors.alertCrimson : BBColors.voltageCyan
                        )
                        chargerMetricTile(
                            "LOSS EST.",
                            String(format: "%.1f%%", charger.efficiencyLossPercent),
                            accent: charger.efficiencyLossPercent > 12 ? BBColors.thermalAmber : BBColors.bypassEmerald
                        )
                    }
                } else {
                    Text("On battery — plug in any USB-C PD adapter to inspect cable negotiation, track efficiency loss, and lock a custom profile.")
                        .font(.system(size: 11))
                        .foregroundStyle(BBColors.textSecondary)
                        .padding(.vertical, 8)
                }
            }
        }
    }

    private func chargerMetricTile(_ label: String, _ value: String, accent: Color) -> some View {
        VStack(alignment: .leading, spacing: 2.5) {
            Text(label)
                .font(.system(size: 8.5, weight: .bold, design: .monospaced))
                .foregroundStyle(BBColors.textTertiary)
            Text(value)
                .font(.system(size: 11.5, weight: .bold, design: .monospaced))
                .foregroundStyle(accent)
                .lineLimit(1)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 7)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 7.5).fill(BBColors.recessedWell))
    }

    // MARK: - 5. Guided 6-Stage Calibration Wizard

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

    // MARK: - 6. MagSafe LED 5-Mode Hardware Switch

    private var magSafeLEDCard: some View {
        InstrumentCard(padding: 15) {
            VStack(alignment: .leading, spacing: 11) {
                CardHeaderRow(
                    title: "MAGSAFE LED · ACLC",
                    subtitle: "Direct hardware LED controller",
                    icon: "lightbulb.led.fill",
                    iconColor: ledPreviewColor(vm.policy.magSafeLED)
                ) {
                    ZStack {
                        Circle()
                            .fill(ledPreviewColor(vm.policy.magSafeLED).opacity(0.22))
                            .frame(width: 16, height: 16)
                        Circle()
                            .fill(ledPreviewColor(vm.policy.magSafeLED))
                            .frame(width: 9, height: 9)
                    }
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

    // MARK: - 7. USB-PD Voltage/Current Rail Matrix

    private var usbPDMatrixCard: some View {
        let profiles = vm.snapshot.adapter.pdoProfiles
        let activePDOIndex = vm.snapshot.adapter.activePDOIndex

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
                            let active = pdo.isActive || pdo.index == activePDOIndex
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

    // MARK: - 8. 3-Cell Voltage Balance Meter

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
