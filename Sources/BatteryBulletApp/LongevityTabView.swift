import SwiftUI
import BatteryBulletCore

/// Dashboard Tab 4: Longevity Score & Grade, Capacity Bars, Health/Thermal Trend charts,
/// Pack DC Internal Resistance (mΩ), Stress Audit, Cycle-to-80% Projection, Recommendations & Export
public struct LongevityTabView: View {
    public var vm: BatteryBulletViewModel

    public init(vm: BatteryBulletViewModel) {
        self.vm = vm
    }

    private var gradeColor: Color {
        switch vm.longevityReport.grade {
        case "S", "A+": return BBColors.bypassEmerald
        case "A": return BBColors.voltageCyan
        case "B": return BBColors.thermalAmber
        default: return BBColors.signalOrange
        }
    }

    // Each card reads the model in a `PaneScope` of its own, so a change re-evaluates the cards that
    // show it and not the whole tab. Cards that show telemetry are paused while the tab is kept
    // off screen by the dashboard's `PaneDeck`.
    public var body: some View {
        ScrollView {
            VStack(spacing: 14) {
                // 1. Hero Longevity Score & Grade + Capacity Breakdown
                HStack(alignment: .top, spacing: 14) {
                    PaneScope { longevityScoreHeroCard }
                        .frame(width: 310)

                    PaneScope(updates: .whileOnScreen) { capacityBreakdownCard }
                        .frame(maxWidth: .infinity)
                }

                // 2. Health & Thermal Trend Chart
                PaneScope { healthAndThermalTrendCard }

                // 3. Pack DC Internal Resistance (mΩ) + Cycle-to-80% Projection
                HStack(alignment: .top, spacing: 14) {
                    PaneScope { internalResistanceCard }
                        .frame(maxWidth: .infinity)

                    PaneScope { cycleProjectionCard }
                        .frame(width: 330)
                }

                // 4. Stress Audit + Calibration History & Export
                HStack(alignment: .top, spacing: 14) {
                    PaneScope { stressAuditCard }
                        .frame(maxWidth: .infinity)

                    PaneScope { calibrationHistoryAndExportCard }
                        .frame(width: 330)
                }

                // 5. Personalized Longevity Insights
                PaneScope { recommendationsCard }
            }
            .padding(16)
        }
    }

    // MARK: - 1. Hero Longevity Score & Grade

    private var longevityScoreHeroCard: some View {
        let score = vm.longevityReport.longevityScore
        return InstrumentCard(padding: 16, showDotGrid: true, accentBorder: gradeColor) {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    MicroLabel("LONGEVITY INDEX", color: BBColors.textPrimary)
                    Spacer()
                    InstrumentPill("GRADE \(vm.longevityReport.grade)", color: gradeColor, showDot: false, filled: true)
                }

                HStack(spacing: 16) {
                    ZStack {
                        Circle()
                            .stroke(BBColors.recessedWell, lineWidth: 8)
                            .frame(width: 82, height: 82)
                        Circle()
                            .trim(from: 0, to: min(1.0, max(0.05, Double(score) / 100.0)))
                            .stroke(gradeColor, style: StrokeStyle(lineWidth: 8, lineCap: .round))
                            .rotationEffect(.degrees(-90))
                            .frame(width: 82, height: 82)
                        VStack(spacing: 0) {
                            Text("\(score)")
                                .font(.system(size: 26, weight: .bold, design: .monospaced))
                                .monospacedDigit()
                                .foregroundStyle(BBColors.textPrimary)
                            Text("/100")
                                .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                                .foregroundStyle(BBColors.textTertiary)
                        }
                    }

                    VStack(alignment: .leading, spacing: 5) {
                        Text(vm.longevityReport.headline)
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(BBColors.textPrimary)
                            .fixedSize(horizontal: false, vertical: true)

                        HStack(spacing: 5) {
                            Image(systemName: "calendar.badge.clock")
                                .font(.system(size: 10))
                                .foregroundStyle(BBColors.voltageCyan)
                            Text(vm.longevityReport.calibrationDueInDays <= 0
                                 ? "Calibration recommended"
                                 : "Calibration due in \(vm.longevityReport.calibrationDueInDays)d")
                                .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                                .foregroundStyle(BBColors.textSecondary)
                        }
                    }
                }
            }
        }
    }

    // MARK: - 2. Capacity Breakdown (Design vs Nominal vs Actual)

    private var capacityBreakdownCard: some View {
        let cap = vm.snapshot.capacity
        let maxCap = Double(max(cap.designCapacityMah, cap.nominalCapacityMah, cap.fullChargeCapacityMah, 1))

        return InstrumentCard(padding: 15) {
            VStack(alignment: .leading, spacing: 11) {
                CardHeaderRow(
                    title: "PACK CAPACITY BREAKDOWN",
                    subtitle: "\(cap.deviceName) · Serial \(cap.serialNumber.isEmpty ? "Detected via IOKit" : cap.serialNumber)",
                    icon: "battery.100percent",
                    iconColor: BBColors.bypassEmerald
                ) {
                    HStack(spacing: 6) {
                        InstrumentPill(String(format: "%.1f%% DESIGN", cap.healthPercentDesign), color: BBColors.bypassEmerald, showDot: false)
                        InstrumentPill(String(format: "%.1f%% NOMINAL", cap.healthPercentNominal), color: BBColors.voltageCyan, showDot: false)
                    }
                }

                VStack(spacing: 8) {
                    capacityBar(
                        label: "NOMINAL SPEC",
                        mah: cap.nominalCapacityMah,
                        fraction: Double(cap.nominalCapacityMah) / maxCap,
                        color: BBColors.textTertiary
                    )
                    capacityBar(
                        label: "DESIGN RATING",
                        mah: cap.designCapacityMah,
                        fraction: Double(cap.designCapacityMah) / maxCap,
                        color: BBColors.voltageCyan
                    )
                    capacityBar(
                        label: "ACTUAL FULL",
                        mah: cap.fullChargeCapacityMah,
                        fraction: Double(cap.fullChargeCapacityMah) / maxCap,
                        color: BBColors.bypassEmerald
                    )
                    capacityBar(
                        label: "CURRENT CHARGE",
                        mah: cap.currentCapacityMah,
                        fraction: Double(cap.currentCapacityMah) / maxCap,
                        color: BBColors.signalOrange
                    )
                }
            }
        }
    }

    private func capacityBar(label: String, mah: Int, fraction: Double, color: Color) -> some View {
        HStack(spacing: 10) {
            Text(label)
                .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                .foregroundStyle(BBColors.textSecondary)
                .frame(width: 102, alignment: .leading)

            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 3.5).fill(BBColors.recessedWell)
                    RoundedRectangle(cornerRadius: 3.5)
                        .fill(color)
                        .frame(width: CGFloat(SegmentedBarLayout.clampedBarWidth(fraction: max(0.02, fraction), totalWidth: Double(geo.size.width), minWidth: 6)))
                }
            }
            .frame(height: 8)

            Text("\(mah) mAh")
                .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                .monospacedDigit()
                .foregroundStyle(BBColors.textPrimary)
                .frame(width: 72, alignment: .trailing)
        }
    }

    // MARK: - 3. Health & Thermal Trend

    private var healthAndThermalTrendCard: some View {
        let dailies = vm.dailySummaries
        let healthValues = dailies.map(\.healthPercent).filter(\.isFinite)
        let minHealth = max(0.0, (healthValues.min() ?? 95.0) - 2.5)
        let maxHealth = max(minHealth + 4.0, min(115.0, (healthValues.max() ?? 101.0) + 2.0))

        return InstrumentCard(padding: 15) {
            VStack(alignment: .leading, spacing: 11) {
                CardHeaderRow(
                    title: "HEALTH & THERMAL TREND (\(dailies.count)-DAY LOG)",
                    subtitle: "Daily full-charge capacity % alongside average & peak pack temperatures",
                    icon: "chart.xyaxis.line",
                    iconColor: BBColors.bypassEmerald
                ) {
                    HStack(spacing: 10) {
                        legendTag("HEALTH %", color: BBColors.bypassEmerald)
                        legendTag("AVG °C", color: BBColors.thermalAmber)
                        legendTag("PEAK °C", color: BBColors.signalOrange)
                    }
                }

                HStack(spacing: 16) {
                    BBLineChart(
                        series: [
                            BBChartSeries(
                                id: "health",
                                values: dailies.map(\.healthPercent),
                                color: BBColors.bypassEmerald,
                                lineWidth: 2,
                                areaOpacity: 0.25,
                                areaBottomOpacity: 0.02
                            )
                        ],
                        rules: dailies.count == 1
                            ? [
                                BBChartRule(
                                    id: "baseline",
                                    value: dailies[0].healthPercent,
                                    color: BBColors.bypassEmerald.opacity(0.65),
                                    lineWidth: 1.5,
                                    label: String(format: "TODAY BASELINE %.1f%%", dailies[0].healthPercent)
                                )
                            ]
                            : [],
                        yDomain: minHealth...maxHealth,
                        xLabels: BBChartMath.dateLabels(dailies.map(\.date), count: 4),
                        style: .studio,
                        yLabel: { String(format: "%.0f%%", $0) }
                    )
                    .frame(height: 138)
                    .clipped()

                    if dailies.count == 1, let only = dailies.first {
                        BBBarChart(
                            bars: [
                                BBChartBar(
                                    id: "average",
                                    label: "Avg Temp",
                                    value: max(18.5, only.avgTempC),
                                    valueLabel: BBFormat.tempC(only.avgTempC),
                                    color: BBColors.thermalAmber
                                ),
                                BBChartBar(
                                    id: "peak",
                                    label: "Peak Temp",
                                    value: max(18.5, only.peakTempC),
                                    valueLabel: BBFormat.tempC(only.peakTempC),
                                    color: BBColors.signalOrange
                                )
                            ],
                            floor: 18.0,
                            yDomain: 18...45,
                            rules: [
                                BBChartRule(
                                    id: "heatGuard",
                                    value: vm.policy.heatProtection.maxTempC,
                                    color: BBColors.alertCrimson.opacity(0.55),
                                    lineWidth: 1.1,
                                    label: "HEAT GUARD \(Int(vm.policy.heatProtection.maxTempC))°C"
                                )
                            ],
                            style: .studio,
                            yLabel: { String(format: "%.0f°", $0) }
                        )
                        .frame(height: 138)
                        .clipped()
                    } else {
                        BBLineChart(
                            series: [
                                BBChartSeries(
                                    id: "averageTemperature",
                                    values: dailies.map(\.avgTempC),
                                    color: BBColors.thermalAmber,
                                    lineWidth: 2
                                )
                            ],
                            rangeBars: dailies.map { BBChartRangeBar(low: $0.avgTempC, high: $0.peakTempC) },
                            rangeBarColor: BBColors.signalOrange.opacity(0.32),
                            yDomain: 18...45,
                            xLabels: BBChartMath.dateLabels(dailies.map(\.date), count: 4),
                            style: .studio,
                            yLabel: { String(format: "%.0f°", $0) }
                        )
                        .frame(height: 138)
                        .clipped()
                    }
                }
            }
        }
    }

    private func legendTag(_ label: String, color: Color) -> some View {
        HStack(spacing: 4) {
            Circle().fill(color).frame(width: 6, height: 6)
            Text(label)
                .font(.system(size: 9, weight: .bold, design: .monospaced))
                .foregroundStyle(BBColors.textSecondary)
        }
    }

    // MARK: - 4. Pack DC Internal Resistance (mΩ) Telemetry Card

    private var internalResistanceCard: some View {
        let samples = vm.resistanceSamples
        let latest = samples.last?.milliohms
        let finiteOhms = samples.map(\.milliohms).filter(\.isFinite)
        let minVal = max(0.0, (finiteOhms.min() ?? 30.0) - 8.0)
        let maxVal = max(minVal + 20.0, (finiteOhms.max() ?? 60.0) + 8.0)
        let status: (String, Color) = {
            guard let r = latest else { return ("SAMPLING", BBColors.textSecondary) }
            if r <= 75 { return ("LOW IMPEDANCE", BBColors.bypassEmerald) }
            if r <= 140 { return ("MODERATE", BBColors.thermalAmber) }
            return ("ELEVATED", BBColors.alertCrimson)
        }()

        return InstrumentCard(padding: 15) {
            VStack(alignment: .leading, spacing: 10) {
                CardHeaderRow(
                    title: "PACK DC INTERNAL RESISTANCE",
                    subtitle: "Derived from |ΔV / ΔI| load steps · tracks true cell aging",
                    icon: "bolt.ring.closed",
                    iconColor: BBColors.voltageCyan
                ) {
                    InstrumentPill(status.0, color: status.1, showDot: false)
                }

                HStack(alignment: .center, spacing: 14) {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(alignment: .firstTextBaseline, spacing: 3) {
                            Text(latest.map { String(format: "%.1f", $0) } ?? "—")
                                .font(.system(size: 24, weight: .bold, design: .monospaced))
                                .monospacedDigit()
                                .foregroundStyle(status.1)
                            Text("mΩ")
                                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                                .foregroundStyle(BBColors.textSecondary)
                        }
                        Text(vm.resistanceInterpretation)
                            .font(.system(size: 10.5))
                            .foregroundStyle(BBColors.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(width: 175, alignment: .leading)

                    if samples.count >= 2 {
                        BBLineChart(
                            series: [
                                BBChartSeries(
                                    id: "resistance",
                                    values: samples.map(\.milliohms),
                                    color: BBColors.voltageCyan,
                                    lineWidth: 2,
                                    areaOpacity: 0.26,
                                    areaBottomOpacity: 0.02
                                )
                            ],
                            yDomain: minVal...maxVal,
                            desiredTicks: 3,
                            style: BBChartStyle(
                                labelFont: .system(size: 8.5, design: .monospaced),
                                labelColor: BBColors.textTertiary,
                                gridColor: BBColors.hairline,
                                gridDash: [2, 3],
                                yAxisTrailing: true
                            ),
                            yLabel: { String(format: "%.0f", $0) }
                        )
                        .frame(height: 76)
                        .clipped()
                    } else {
                        Text("Waiting for ≥600 mA charge/discharge step to measure live DC pack impedance.")
                            .font(.system(size: 10.5))
                            .foregroundStyle(BBColors.textSecondary)
                            .padding(10)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(RoundedRectangle(cornerRadius: 8).fill(BBColors.recessedWell))
                    }
                }
            }
        }
    }

    // MARK: - 5. Stress Audit Cards

    private var stressAuditCard: some View {
        let stress = vm.longevityReport.stress
        return InstrumentCard(padding: 15) {
            VStack(alignment: .leading, spacing: 12) {
                CardHeaderRow(
                    title: "7-DAY CHEMISTRY STRESS AUDIT",
                    subtitle: "Time spent in elevated cathode voltage (>85%) and thermal (>36°C) zones",
                    icon: "shield.lefthalf.filled.badge.checkmark",
                    iconColor: BBColors.voltageCyan
                )

                HStack(spacing: 10) {
                    stressTile(
                        title: "HIGH VOLTAGE (>85%)",
                        value: String(format: "%.0f", stress.highVoltageMinutesLast7Days),
                        unit: "min",
                        accent: stress.highVoltageMinutesLast7Days > 180 ? BBColors.thermalAmber : BBColors.bypassEmerald,
                        note: stress.highVoltageMinutesLast7Days <= 60 ? "Minimal cathode wear" : "Consider lower desk cap"
                    )

                    stressTile(
                        title: "THERMAL (>36°C)",
                        value: String(format: "%.0f", stress.thermalStressMinutesLast7Days),
                        unit: "min",
                        accent: stress.thermalStressMinutesLast7Days > 90 ? BBColors.alertCrimson : BBColors.bypassEmerald,
                        note: stress.thermalStressMinutesLast7Days <= 30 ? "Cool operating envelope" : "Keep Heat Guard enabled"
                    )

                    stressTile(
                        title: "AVG CELL ΔmV",
                        value: String(format: "%.1f", stress.averageCellImbalanceMv),
                        unit: "mV",
                        accent: stress.averageCellImbalanceMv <= 10 ? BBColors.bypassEmerald : BBColors.thermalAmber,
                        note: "Grade: \(stress.cellBalanceGrade)"
                    )
                }
            }
        }
    }

    private func stressTile(title: String, value: String, unit: String, accent: Color, note: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title)
                .font(.system(size: 8.5, weight: .bold, design: .monospaced))
                .foregroundStyle(BBColors.textTertiary)
                .lineLimit(1)
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(value)
                    .font(.system(size: 20, weight: .bold, design: .monospaced))
                    .monospacedDigit()
                    .foregroundStyle(accent)
                Text(unit)
                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                    .foregroundStyle(BBColors.textSecondary)
            }
            Text(note)
                .font(.system(size: 10))
                .foregroundStyle(BBColors.textSecondary)
                .lineLimit(1)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(BBColors.recessedWell))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(BBColors.hairline, lineWidth: 0.75))
    }

    // MARK: - 6. Cycle-to-80% Projection Card

    private var cycleProjectionCard: some View {
        let proj = vm.longevityReport.projection
        let cycleFrac = min(1.0, Double(proj.currentCycles) / Double(max(1, proj.designCycleLimit)))

        return InstrumentCard(padding: 15) {
            VStack(alignment: .leading, spacing: 11) {
                CardHeaderRow(
                    title: "CYCLE-TO-80% PROJECTION",
                    subtitle: "Pack wear pace vs Apple 1000-cycle spec",
                    icon: "arrow.triangle.2.circlepath",
                    iconColor: BBColors.signalOrange
                )

                HStack {
                    MetricReadout(
                        label: "CYCLES USED",
                        value: "\(proj.currentCycles)",
                        unit: "/ \(proj.designCycleLimit)",
                        accent: BBColors.textPrimary,
                        valueSize: 18
                    )
                    Spacer()
                    MetricReadout(
                        label: "EST. TO 80%",
                        value: proj.estimatedMonthsTo80Percent.map { $0 >= 24 ? String(format: "%.1f", Double($0) / 12.0) : "\($0)" } ?? "—",
                        unit: (proj.estimatedMonthsTo80Percent ?? 0) >= 24 ? "yrs" : "mo",
                        accent: BBColors.bypassEmerald,
                        valueSize: 18,
                        alignment: .trailing
                    )
                }

                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule().fill(BBColors.recessedWell)
                        Capsule()
                            .fill(BBColors.signalOrange)
                            .frame(width: CGFloat(SegmentedBarLayout.clampedBarWidth(fraction: cycleFrac, totalWidth: Double(geo.size.width), minWidth: 8)))
                    }
                }
                .frame(height: 6)

                HStack {
                    Text(String(format: "%.1f cycles/mo", proj.estimatedCyclesPerMonth))
                    Spacer()
                    Text(String(format: "~%.1f%% wear / 100 cyc", proj.estimatedWearPercentPer100Cycles))
                }
                .font(.system(size: 10, weight: .medium, design: .monospaced))
                .foregroundStyle(BBColors.textSecondary)
            }
        }
    }

    // MARK: - 7. Recommendations + Calibration History & Export

    private var recommendationsCard: some View {
        InstrumentCard(padding: 15) {
            VStack(alignment: .leading, spacing: 10) {
                CardHeaderRow(
                    title: "PERSONALIZED LONGEVITY INSIGHTS",
                    subtitle: "Computed from live voltage, impedance, temperature & cycle velocity",
                    icon: "lightbulb.max.fill",
                    iconColor: BBColors.thermalAmber
                )

                VStack(alignment: .leading, spacing: 7) {
                    ForEach(Array(vm.longevityReport.recommendations.enumerated()), id: \.offset) { idx, rec in
                        HStack(alignment: .top, spacing: 8) {
                            Text(String(format: "0%d", idx + 1))
                                .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                                .foregroundStyle(BBColors.signalOrange)
                                .padding(.top, 1.5)
                            Text(rec)
                                .font(.system(size: 11.5))
                                .foregroundStyle(BBColors.textPrimary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }
        }
    }

    private var calibrationHistoryAndExportCard: some View {
        InstrumentCard(padding: 15) {
            VStack(alignment: .leading, spacing: 11) {
                CardHeaderRow(
                    title: "CALIBRATION LOG & EXPORT",
                    subtitle: "Audit history & raw dataset export",
                    icon: "square.and.arrow.up",
                    iconColor: BBColors.voltageCyan
                )

                if vm.calibrationRecords.isEmpty {
                    Text("No calibration runs recorded yet.")
                        .font(.system(size: 11))
                        .foregroundStyle(BBColors.textSecondary)
                } else {
                    VStack(spacing: 6) {
                        ForEach(vm.calibrationRecords.prefix(2)) { rec in
                            let delta = rec.capacityAfterMah - rec.capacityBeforeMah
                            HStack {
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(rec.completedAt, format: .dateTime.month(.abbreviated).day().year())
                                        .font(.system(size: 11, weight: .semibold, design: .monospaced))
                                        .foregroundStyle(BBColors.textPrimary)
                                    Text("Cycle \(rec.cycleCountAtRun)")
                                        .font(.system(size: 9.5, design: .monospaced))
                                        .foregroundStyle(BBColors.textTertiary)
                                }
                                Spacer()
                                Text("\(rec.capacityAfterMah) mAh")
                                    .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                                    .foregroundStyle(BBColors.textSecondary)
                                Text(delta >= 0 ? "+\(delta)" : "\(delta)")
                                    .font(.system(size: 10, weight: .bold, design: .monospaced))
                                    .foregroundStyle(delta >= 0 ? BBColors.bypassEmerald : BBColors.thermalAmber)
                            }
                            .padding(.horizontal, 9)
                            .padding(.vertical, 6)
                            .background(RoundedRectangle(cornerRadius: 7).fill(BBColors.recessedWell))
                        }
                    }
                }

                Divider().overlay(BBColors.hairline)

                HStack(spacing: 8) {
                    Button {
                        vm.exportTelemetry(format: .csv)
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "tablecells")
                            Text("Export CSV")
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(TactileInstrumentButtonStyle(compact: true))
                    .foregroundStyle(BBColors.textPrimary)

                    Button {
                        vm.exportTelemetry(format: .json)
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "curlybraces")
                            Text("Export JSON")
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(TactileInstrumentButtonStyle(compact: true))
                    .foregroundStyle(BBColors.textPrimary)
                }
            }
        }
    }
}
