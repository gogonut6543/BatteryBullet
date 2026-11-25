import SwiftUI
import Charts
import BatteryBulletCore

/// Dashboard Tab 1: Live Power Flow Schematic, Oscilloscope Charts, Energy Hogs & Thermal/Fan Rack
public struct PowerFlowTabView: View {
    @ObservedObject public var vm: BatteryBulletViewModel
    public var staticPhase: Double?

    @State private var chartMode: OscilloscopeMode = .watts

    private enum OscilloscopeMode: String, CaseIterable {
        case watts = "Watts"
        case thermal = "Temp °C"
    }

    public init(vm: BatteryBulletViewModel, staticPhase: Double? = nil) {
        self.vm = vm
        self.staticPhase = staticPhase
    }

    public var body: some View {
        ScrollView {
            VStack(spacing: 14) {
                // Hero Live Power Flow Schematic
                InstrumentCard(padding: 16, showDotGrid: true) {
                    VStack(spacing: 14) {
                        PowerFlowDiagramView(
                            snapshot: vm.snapshot,
                            policy: vm.policy,
                            compact: false,
                            staticPhase: staticPhase
                        )

                        Divider().overlay(BBColors.hairline)

                        // Instantaneous 5-Metric Strip
                        HStack(spacing: 0) {
                            MetricReadout(
                                label: "WALL INPUT",
                                value: String(format: "%.1f", vm.snapshot.powerFlow.wallInputWatts),
                                unit: "W",
                                accent: BBColors.bypassEmerald,
                                valueSize: 18
                            )
                            .frame(maxWidth: .infinity, alignment: .leading)

                            MetricReadout(
                                label: "SYSTEM LOAD",
                                value: String(format: "%.1f", vm.snapshot.powerFlow.systemLoadWatts),
                                unit: "W",
                                accent: BBColors.voltageCyan,
                                valueSize: 18
                            )
                            .frame(maxWidth: .infinity, alignment: .leading)

                            MetricReadout(
                                label: "BATTERY NET",
                                value: String(format: "%+.1f", vm.snapshot.powerFlow.batteryPowerWatts),
                                unit: "W",
                                accent: abs(vm.snapshot.powerFlow.batteryPowerWatts) < 0.3
                                    ? BBColors.bypassEmerald
                                    : (vm.snapshot.powerFlow.batteryPowerWatts > 0 ? BBColors.signalOrange : BBColors.thermalAmber),
                                valueSize: 18
                            )
                            .frame(maxWidth: .infinity, alignment: .leading)

                            MetricReadout(
                                label: "DC-IN RAIL",
                                value: String(format: "%.1f", max(vm.snapshot.powerFlow.inputVoltageVolts, vm.snapshot.adapter.negotiatedVoltageVolts)),
                                unit: "V",
                                accent: BBColors.textPrimary,
                                valueSize: 18
                            )
                            .frame(maxWidth: .infinity, alignment: .leading)

                            MetricReadout(
                                label: "PACK TEMP",
                                value: String(format: "%.1f", vm.snapshot.thermals.batteryTempC),
                                unit: "°C",
                                accent: BBColors.color(for: vm.snapshot.thermals.thermalState),
                                valueSize: 18
                            )
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }

                // Multi-Series Live Oscilloscope (Swift Charts)
                oscilloscopeCard

                // Bottom Two-Column Telemetry Rack: Energy Hogs + Thermal/Fan Sensors
                HStack(alignment: .top, spacing: 14) {
                    energyHogsCard
                        .frame(maxWidth: .infinity)

                    thermalAndFanCard
                        .frame(width: 298)
                }
            }
            .padding(16)
        }
    }

    // MARK: - Live Oscilloscope Chart

    private var oscilloscopeCard: some View {
        InstrumentCard(padding: 14) {
            VStack(alignment: .leading, spacing: 10) {
                CardHeaderRow(
                    title: "LIVE POWER & THERMAL OSCILLOSCOPE",
                    subtitle: "Rolling \(vm.liveSeries.count)-sample telemetry stream (2s active interval)",
                    icon: "waveform.path.ecg",
                    iconColor: BBColors.voltageCyan
                ) {
                    HStack(spacing: 12) {
                        if chartMode == .watts {
                            HStack(spacing: 10) {
                                chartLegendDot("WALL", color: BBColors.bypassEmerald)
                                chartLegendDot("SYSTEM", color: BBColors.voltageCyan)
                                chartLegendDot("BATTERY", color: BBColors.signalOrange)
                            }
                        } else {
                            HStack(spacing: 10) {
                                chartLegendDot("BATTERY °C", color: BBColors.thermalAmber)
                                chartLegendDot("HEAT LIMIT \(Int(vm.policy.heatProtection.maxTempC))°C", color: BBColors.alertCrimson)
                            }
                        }

                        Picker("", selection: $chartMode) {
                            ForEach(OscilloscopeMode.allCases, id: \.self) { mode in
                                Text(mode.rawValue).tag(mode)
                            }
                        }
                        .pickerStyle(.segmented)
                        .frame(width: 146)
                    }
                }

                if chartMode == .watts {
                    wattsChart
                        .frame(height: 146)
                } else {
                    thermalChart
                        .frame(height: 146)
                }
            }
        }
    }

    private var wattsChart: some View {
        let points = vm.liveSeries
        return Chart {
            ForEach(points) { pt in
                AreaMark(
                    x: .value("Sample", pt.index),
                    y: .value("Wall W", pt.wallWatts),
                    series: .value("Series", "Wall")
                )
                .foregroundStyle(
                    LinearGradient(
                        colors: [BBColors.bypassEmerald.opacity(0.22), BBColors.bypassEmerald.opacity(0.01)],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
                .interpolationMethod(.catmullRom)

                LineMark(
                    x: .value("Sample", pt.index),
                    y: .value("Wall W", pt.wallWatts),
                    series: .value("Series", "Wall")
                )
                .foregroundStyle(BBColors.bypassEmerald)
                .lineStyle(StrokeStyle(lineWidth: 1.8))
                .interpolationMethod(.catmullRom)

                LineMark(
                    x: .value("Sample", pt.index),
                    y: .value("System W", pt.systemWatts),
                    series: .value("Series", "System")
                )
                .foregroundStyle(BBColors.voltageCyan)
                .lineStyle(StrokeStyle(lineWidth: 2.0))
                .interpolationMethod(.catmullRom)

                LineMark(
                    x: .value("Sample", pt.index),
                    y: .value("Battery W", abs(pt.batteryWatts)),
                    series: .value("Series", "Battery")
                )
                .foregroundStyle(BBColors.signalOrange)
                .lineStyle(StrokeStyle(lineWidth: 1.7, dash: [4, 2]))
                .interpolationMethod(.catmullRom)
            }
        }
        .chartXAxis(.hidden)
        .chartYAxis {
            AxisMarks(position: .leading, values: .automatic(desiredCount: 4)) { value in
                AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5, dash: [2, 3]))
                    .foregroundStyle(BBColors.hairline)
                AxisValueLabel {
                    if let v = value.as(Double.self) {
                        Text(String(format: "%.0fW", v))
                            .font(.system(size: 9.5, weight: .medium, design: .monospaced))
                            .foregroundStyle(BBColors.textTertiary)
                    }
                }
            }
        }
    }

    private var thermalChart: some View {
        let points = vm.liveSeries
        let heatCap = vm.policy.heatProtection.maxTempC
        let minTemp = max(15.0, (points.map(\.tempC).min() ?? 24.0) - 3.0)
        let maxTemp = max(heatCap + 2.0, (points.map(\.tempC).max() ?? 34.0) + 2.0)

        return Chart {
            RuleMark(y: .value("Heat Guard", heatCap))
                .foregroundStyle(BBColors.alertCrimson.opacity(0.75))
                .lineStyle(StrokeStyle(lineWidth: 1.2, dash: [4, 3]))
                .annotation(position: .top, alignment: .trailing) {
                    Text("HEAT GUARD \(Int(heatCap))°C")
                        .font(.system(size: 8.5, weight: .bold, design: .monospaced))
                        .foregroundStyle(BBColors.alertCrimson)
                }

            ForEach(points) { pt in
                AreaMark(
                    x: .value("Sample", pt.index),
                    yStart: .value("Min", minTemp),
                    yEnd: .value("Temp", pt.tempC)
                )
                .foregroundStyle(
                    LinearGradient(
                        colors: [BBColors.thermalAmber.opacity(0.28), BBColors.thermalAmber.opacity(0.02)],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
                .interpolationMethod(.catmullRom)

                LineMark(
                    x: .value("Sample", pt.index),
                    y: .value("Temp", pt.tempC)
                )
                .foregroundStyle(BBColors.thermalAmber)
                .lineStyle(StrokeStyle(lineWidth: 2.0))
                .interpolationMethod(.catmullRom)
            }
        }
        .chartYScale(domain: minTemp...maxTemp)
        .chartXAxis(.hidden)
        .chartYAxis {
            AxisMarks(position: .leading, values: .automatic(desiredCount: 4)) { value in
                AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5, dash: [2, 3]))
                    .foregroundStyle(BBColors.hairline)
                AxisValueLabel {
                    if let v = value.as(Double.self) {
                        Text(String(format: "%.0f°", v))
                            .font(.system(size: 9.5, weight: .medium, design: .monospaced))
                            .foregroundStyle(BBColors.textTertiary)
                    }
                }
            }
        }
    }

    private func chartLegendDot(_ label: String, color: Color) -> some View {
        HStack(spacing: 4) {
            Circle().fill(color).frame(width: 6, height: 6)
            Text(label)
                .font(.system(size: 9, weight: .bold, design: .monospaced))
                .foregroundStyle(BBColors.textSecondary)
        }
    }

    // MARK: - Per-App Energy Hogs

    private var energyHogsCard: some View {
        let maxW = max(1.0, vm.topEnergyApps.map(\.estimatedWatts).max() ?? 6.0)

        return InstrumentCard(padding: 15) {
            VStack(alignment: .leading, spacing: 11) {
                CardHeaderRow(
                    title: "PER-APP ENERGY CONSUMERS",
                    subtitle: "Estimated live wattage share & battery runtime saved if quit",
                    icon: "flame.fill",
                    iconColor: BBColors.signalOrange
                ) {
                    Text("\(vm.topEnergyApps.count) ACTIVE")
                        .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                        .foregroundStyle(BBColors.textTertiary)
                }

                if vm.topEnergyApps.isEmpty {
                    Text("Sampling active process energy draw…")
                        .font(BBTypography.body)
                        .foregroundStyle(BBColors.textSecondary)
                        .padding(.vertical, 20)
                } else {
                    VStack(spacing: 8) {
                        ForEach(vm.topEnergyApps.prefix(6)) { app in
                            VStack(spacing: 4) {
                                HStack(spacing: 8) {
                                    Text(app.name)
                                        .font(.system(size: 12, weight: .semibold))
                                        .foregroundStyle(BBColors.textPrimary)
                                        .lineLimit(1)

                                    Text(String(format: "%.0f%% CPU", app.cpuPercent))
                                        .font(.system(size: 9.5, weight: .medium, design: .monospaced))
                                        .foregroundStyle(BBColors.textTertiary)

                                    Spacer()

                                    if app.estimatedMinutesSavedIfQuit > 0 {
                                        Text("+\(app.estimatedMinutesSavedIfQuit)m if quit")
                                            .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                                            .foregroundStyle(BBColors.bypassEmerald)
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 2)
                                            .background(
                                                RoundedRectangle(cornerRadius: 4, style: .continuous)
                                                    .fill(BBColors.bypassEmerald.opacity(0.12))
                                            )
                                    }

                                    Text(BBFormat.watts(app.estimatedWatts))
                                        .font(.system(size: 11.5, weight: .bold, design: .monospaced))
                                        .monospacedDigit()
                                        .foregroundStyle(app.estimatedWatts >= 4.0 ? BBColors.signalOrange : BBColors.textPrimary)
                                        .frame(width: 48, alignment: .trailing)
                                }

                                GeometryReader { geo in
                                    let frac = min(1.0, max(0.04, app.estimatedWatts / maxW))
                                    ZStack(alignment: .leading) {
                                        Capsule().fill(BBColors.recessedWell)
                                        Capsule()
                                            .fill(
                                                LinearGradient(
                                                    colors: [
                                                        app.estimatedWatts >= 4.0 ? BBColors.signalOrange : BBColors.voltageCyan,
                                                        app.estimatedWatts >= 4.0 ? BBColors.thermalAmber : BBColors.voltageCyan.opacity(0.65)
                                                    ],
                                                    startPoint: .leading,
                                                    endPoint: .trailing
                                                )
                                            )
                                            .frame(width: geo.size.width * frac)
                                    }
                                }
                                .frame(height: 5)
                            }
                        }
                    }
                }
            }
        }
    }

    // MARK: - Thermal Sensors & Fan RPM Card

    private var thermalAndFanCard: some View {
        let sortedSensors = vm.snapshot.thermals.sensorTempsC.sorted { $0.key < $1.key }

        return InstrumentCard(padding: 14) {
            VStack(alignment: .leading, spacing: 10) {
                CardHeaderRow(
                    title: "THERMAL & FAN RACK",
                    subtitle: "Pack thermistors & fan",
                    icon: "thermometer.sun.fill",
                    iconColor: BBColors.color(for: vm.snapshot.thermals.thermalState)
                ) {
                    InstrumentPill(
                        vm.snapshot.thermals.thermalState.rawValue,
                        color: BBColors.color(for: vm.snapshot.thermals.thermalState),
                        showDot: false
                    )
                }

                // Individual Battery Sensors (TB0T / TB1T / TB2T)
                VStack(spacing: 7) {
                    if sortedSensors.isEmpty {
                        sensorRow(code: "B0AT", tempC: vm.snapshot.thermals.batteryTempC)
                    } else {
                        ForEach(sortedSensors, id: \.key) { key, value in
                            sensorRow(code: key, tempC: value)
                        }
                    }
                }

                Divider().overlay(BBColors.hairline)

                // Fan Telemetry
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        MicroLabel("COOLING FAN · F0Ac")
                        Spacer()
                        Text(String(format: "%.0f RPM", vm.snapshot.fan.rpmActual))
                            .font(.system(size: 12.5, weight: .bold, design: .monospaced))
                            .monospacedDigit()
                            .foregroundStyle(BBColors.textPrimary)
                    }

                    GeometryReader { geo in
                        let frac = min(1.0, max(0.02, vm.snapshot.fan.percentOfMax / 100.0))
                        ZStack(alignment: .leading) {
                            RoundedRectangle(cornerRadius: 3).fill(BBColors.recessedWell)
                            RoundedRectangle(cornerRadius: 3)
                                .fill(vm.snapshot.fan.percentOfMax > 65 ? BBColors.signalOrange : BBColors.voltageCyan)
                                .frame(width: geo.size.width * frac)
                        }
                    }
                    .frame(height: 7)

                    HStack {
                        Text(String(format: "MIN %.0f", vm.snapshot.fan.rpmMin))
                        Spacer()
                        Text(String(format: "%.0f%% DUTY", vm.snapshot.fan.percentOfMax))
                            .foregroundStyle(BBColors.textSecondary)
                        Spacer()
                        Text(String(format: "MAX %.0f", vm.snapshot.fan.rpmMax))
                    }
                    .font(.system(size: 9, weight: .medium, design: .monospaced))
                    .foregroundStyle(BBColors.textTertiary)
                }
            }
        }
    }

    private func sensorRow(code: String, tempC: Double) -> some View {
        let frac = min(1.0, max(0.08, (tempC - 15.0) / 35.0))
        let color: Color = tempC >= 38 ? BBColors.alertCrimson : (tempC >= 34 ? BBColors.thermalAmber : BBColors.bypassEmerald)

        return HStack(spacing: 8) {
            Text(code)
                .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                .foregroundStyle(BBColors.textSecondary)
                .frame(width: 40, alignment: .leading)

            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(BBColors.recessedWell)
                    Capsule()
                        .fill(color)
                        .frame(width: geo.size.width * frac)
                }
            }
            .frame(height: 5.5)

            Text(BBFormat.tempC(tempC))
                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                .monospacedDigit()
                .foregroundStyle(BBColors.textPrimary)
                .frame(width: 48, alignment: .trailing)
        }
    }
}
