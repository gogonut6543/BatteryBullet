import Foundation
import BatteryBulletCore

/// Scientific lithium-ion battery longevity analyzer computing composite score, grade,
/// 3-cell voltage balance audit, cycle-to-80% projection, and calibration advisories.
public final class LongevityAnalyzer: @unchecked Sendable {
    public init() {}

    public func analyze(
        snapshot: BatteryTelemetrySnapshot,
        samples: [HistorySample],
        dailies: [DailyHealthSummary],
        calibrations: [CalibrationRecord]
    ) -> LongevityReport {
        let now = snapshot.timestamp
        let stress = computeStressBreakdown(snapshot: snapshot, samples: samples, dailies: dailies, now: now)
        let projection = computeProjection(snapshot: snapshot, dailies: dailies, stress: stress)
        let lastCal = calibrations.max { $0.completedAt < $1.completedAt }
        let calDueDays = computeCalibrationDueDays(snapshot: snapshot, lastCalibration: lastCal, now: now)
        let (score, grade, headline) = computeScoreAndGrade(snapshot: snapshot, stress: stress, projection: projection)
        let recommendations = buildRecommendations(
            snapshot: snapshot,
            stress: stress,
            projection: projection,
            calibrationDueDays: calDueDays,
            lastCalibration: lastCal
        )

        return LongevityReport(
            longevityScore: score,
            grade: grade,
            headline: headline,
            recommendations: recommendations,
            projection: projection,
            stress: stress,
            calibrationDueInDays: calDueDays,
            lastCalibration: lastCal
        )
    }

    // MARK: - Stress Breakdown & 3-Cell Balance

    private func computeStressBreakdown(
        snapshot: BatteryTelemetrySnapshot,
        samples: [HistorySample],
        dailies: [DailyHealthSummary],
        now: Date
    ) -> StressBreakdown {
        let sevenDaysAgo = now.addingTimeInterval(-7.0 * 86400.0)
        let recentDailies = dailies.filter { $0.date >= Calendar.current.startOfDay(for: sevenDaysAgo) }
        let recentSamples = samples.filter { $0.timestamp >= sevenDaysAgo }.sorted { $0.timestamp < $1.timestamp }

        let highVoltageMins: Double
        let thermalMins: Double
        let avgImbalanceMv: Double

        if !recentDailies.isEmpty {
            highVoltageMins = recentDailies.reduce(0.0) { $0 + $1.minutesAbove85Percent }
            thermalMins = recentDailies.reduce(0.0) { $0 + $1.minutesAbove36C }
            let totalSamples = recentDailies.reduce(0) { $0 + max(1, $1.sampleCount) }
            let weightedSum = recentDailies.reduce(0.0) { $0 + $1.avgCellImbalanceMv * Double(max(1, $1.sampleCount)) }
            let historicalImbalance = totalSamples > 0 ? weightedSum / Double(totalSamples) : 0.0
            if historicalImbalance == 0 && !snapshot.cells.cellMillivolts.isEmpty {
                avgImbalanceMv = Double(snapshot.cells.imbalanceMillivolts)
            } else {
                avgImbalanceMv = historicalImbalance
            }
        } else if !recentSamples.isEmpty {
            let integrated = LongevityStore.integrateStressMinutes(sortedSamples: recentSamples)
            highVoltageMins = integrated.above85
            thermalMins = integrated.above36
            let histAvg = recentSamples.reduce(0.0) { $0 + Double($1.cellImbalanceMv) } / Double(recentSamples.count)
            if histAvg == 0 && !snapshot.cells.cellMillivolts.isEmpty {
                avgImbalanceMv = Double(snapshot.cells.imbalanceMillivolts)
            } else {
                avgImbalanceMv = histAvg
            }
        } else {
            highVoltageMins = 0.0
            thermalMins = 0.0
            avgImbalanceMv = Double(snapshot.cells.imbalanceMillivolts)
        }

        // Evaluate cell balance grade using the worst of historical average and live pack reading
        // so an acute live cell drift is never hidden by historical averages.
        let effectiveImbalance = snapshot.cells.cellMillivolts.isEmpty
            ? avgImbalanceMv
            : max(avgImbalanceMv, Double(snapshot.cells.imbalanceMillivolts))

        let grade = Self.cellBalanceGrade(forMillivolts: effectiveImbalance)

        return StressBreakdown(
            highVoltageMinutesLast7Days: (highVoltageMins * 10).rounded() / 10,
            thermalStressMinutesLast7Days: (thermalMins * 10).rounded() / 10,
            averageCellImbalanceMv: (avgImbalanceMv * 10).rounded() / 10,
            cellBalanceGrade: grade
        )
    }

    public static func cellBalanceGrade(forMillivolts mv: Double) -> String {
        if mv <= 10.0 { return "EXCELLENT" }
        if mv <= 25.0 { return "GOOD" }
        if mv <= 50.0 { return "FAIR" }
        return "CHECK"
    }

    // MARK: - Composite Score & Grade

    private func computeScoreAndGrade(
        snapshot: BatteryTelemetrySnapshot,
        stress: StressBreakdown,
        projection: CycleProjection
    ) -> (Int, String, String) {
        var penalty: Double = 0.0

        // 1. Capacity Health (up to 35 pts penalty)
        let health = snapshot.capacity.healthPercentDesign
        if health < 98.0 {
            if health >= 80.0 {
                penalty += (98.0 - health) * 1.1
            } else {
                penalty += 19.8 + min(15.2, (80.0 - health) * 1.5)
            }
        }

        // 2. High-SoC (>85%) Cathode Oxidation Stress (up to 22 pts penalty)
        let highSoCHours = stress.highVoltageMinutesLast7Days / 60.0
        if highSoCHours > 4.0 {
            penalty += min(22.0, (highSoCHours - 4.0) * 0.45)
        } else if snapshot.stateOfCharge >= 95 && snapshot.isExternalConnected && stress.highVoltageMinutesLast7Days == 0 {
            // Live snapshot sitting near full charge without history yet
            penalty += 3.0
        }

        // 3. Thermal Stress (>36°C Arrhenius SEI acceleration, up to 22 pts penalty)
        let thermalHours = stress.thermalStressMinutesLast7Days / 60.0
        var thermalPenalty = min(18.0, thermalHours * 1.5)
        if snapshot.thermals.batteryTempC >= 40.0 {
            thermalPenalty += 6.0
        } else if snapshot.thermals.batteryTempC >= 36.0 {
            thermalPenalty += 2.5
        }
        penalty += min(22.0, thermalPenalty)

        // 4. Cycle Wear Efficiency vs Apple 1000-cycle 80% design curve (up to 12 pts penalty)
        let cycles = snapshot.capacity.cycleCount
        let designCycles = max(300, snapshot.capacity.designCycleCount)
        let expectedHealth = max(70.0, 100.0 - (Double(cycles) / Double(designCycles)) * 20.0)
        if expectedHealth - health > 2.0 {
            penalty += min(10.0, (expectedHealth - health - 2.0) * 0.85)
        }
        if cycles > Int(Double(designCycles) * 0.7) {
            let excess = Double(cycles - Int(Double(designCycles) * 0.7))
            penalty += min(4.0, excess / 75.0)
        }

        // 5. 3-Cell Voltage Imbalance (up to 12 pts penalty)
        let effectiveImbalance = snapshot.cells.cellMillivolts.isEmpty
            ? stress.averageCellImbalanceMv
            : max(stress.averageCellImbalanceMv, Double(snapshot.cells.imbalanceMillivolts))

        if effectiveImbalance > 50.0 {
            penalty += min(12.0, 9.0 + (effectiveImbalance - 50.0) * 0.1)
        } else if effectiveImbalance > 25.0 {
            penalty += 3.5 + (effectiveImbalance - 25.0) * 0.22
        } else if effectiveImbalance > 10.0 {
            penalty += (effectiveImbalance - 10.0) * 0.23
        }

        let score = Int(round(max(0.0, min(100.0, 100.0 - penalty))))
        let grade: String
        let headline: String

        switch score {
        case 95...100:
            grade = "S"
            headline = "Peak battery longevity — minimal chemical and thermal stress"
        case 88...94:
            grade = "A+"
            headline = "Excellent longevity profile — balanced cells and cool operation"
        case 78...87:
            grade = "A"
            headline = "Healthy longevity profile with minor optimization headroom"
        case 65...77:
            grade = "B"
            headline = "Moderate wear stress detected — tighten charge cap or thermals"
        default:
            grade = "C"
            headline = "Accelerated wear risk — immediate thermal & charge limit care advised"
        }

        _ = projection // retained for future cross-metric weighting
        return (score, grade, headline)
    }

    // MARK: - Cycle & 80% Threshold Projection

    private func computeProjection(
        snapshot: BatteryTelemetrySnapshot,
        dailies: [DailyHealthSummary],
        stress: StressBreakdown
    ) -> CycleProjection {
        let currentCycles = max(0, snapshot.capacity.cycleCount)
        let designLimit = max(300, snapshot.capacity.designCycleCount)
        let health = snapshot.capacity.healthPercentDesign

        // Estimate monthly cycle cadence from daily history when spanning >= 3 days,
        // otherwise infer a realistic baseline from current cycle count.
        var cyclesPerMonth: Double = 6.0
        let sortedDailies = dailies.sorted { $0.date < $1.date }
        if let first = sortedDailies.first, let last = sortedDailies.last {
            let spanDays = last.date.timeIntervalSince(first.date) / 86400.0
            let deltaCycles = max(0, last.maxCycleCount - first.maxCycleCount)
            if spanDays >= 3.0 && deltaCycles > 0 {
                cyclesPerMonth = min(45.0, max(0.5, (Double(deltaCycles) / spanDays) * 30.4375))
            } else if spanDays >= 7.0 && deltaCycles == 0 {
                // Mostly desktop wall-bypass usage
                cyclesPerMonth = 2.0
            } else {
                cyclesPerMonth = Self.fallbackCyclesPerMonth(currentCycles: currentCycles)
            }
        } else {
            cyclesPerMonth = Self.fallbackCyclesPerMonth(currentCycles: currentCycles)
        }

        // Stress multiplier reflecting Arrhenius thermal + high-voltage aging acceleration
        let highSoCHours = stress.highVoltageMinutesLast7Days / 60.0
        let thermalHours = stress.thermalStressMinutesLast7Days / 60.0
        let stressMultiplier = 1.0
            + min(0.55, max(0.0, (highSoCHours - 4.0) * 0.012))
            + min(0.65, thermalHours * 0.05)

        // Baseline wear: 20% over designLimit cycles (2.0% per 100 cycles for 1000-cycle pack)
        let specWearPer100 = (20.0 / Double(designLimit)) * 100.0
        let estimatedWearPer100: Double
        if currentCycles >= 25 && health < 99.5 {
            let empiricalWearPer100 = ((100.0 - health) / Double(currentCycles)) * 100.0
            let blended = (empiricalWearPer100 * 0.65) + (specWearPer100 * stressMultiplier * 0.35)
            estimatedWearPer100 = min(8.0, max(0.8, blended))
        } else {
            estimatedWearPer100 = min(6.0, max(1.0, specWearPer100 * stressMultiplier))
        }

        let monthsTo80: Int?
        if health <= 80.0 {
            monthsTo80 = 0
        } else {
            let remainingHealth = min(105.0, health) - 80.0
            let monthlyWear = (cyclesPerMonth / 100.0) * estimatedWearPer100
            if monthlyWear > 0.01 {
                let rawMonths = Int(round(remainingHealth / monthlyWear))
                monthsTo80 = min(120, max(1, rawMonths))
            } else {
                monthsTo80 = 120
            }
        }

        return CycleProjection(
            currentCycles: currentCycles,
            designCycleLimit: designLimit,
            estimatedCyclesPerMonth: (cyclesPerMonth * 10).rounded() / 10,
            estimatedMonthsTo80Percent: monthsTo80,
            estimatedWearPercentPer100Cycles: (estimatedWearPer100 * 100).rounded() / 100
        )
    }

    private static func fallbackCyclesPerMonth(currentCycles: Int) -> Double {
        if currentCycles <= 5 { return 4.0 }
        if currentCycles <= 60 { return 6.0 }
        return min(25.0, max(5.0, Double(currentCycles) / 14.0))
    }

    // MARK: - Smart Calibration Advisor

    private func computeCalibrationDueDays(
        snapshot: BatteryTelemetrySnapshot,
        lastCalibration: CalibrationRecord?,
        now: Date
    ) -> Int {
        let cadenceDays = 30
        let nominal = snapshot.capacity.nominalCapacityMah
        let full = snapshot.capacity.fullChargeCapacityMah
        let capacityDivergence = nominal > 0 ? abs(Double(full - nominal)) / Double(nominal) : 0.0
        let socDrift = abs(snapshot.exactStateOfCharge - Double(snapshot.stateOfCharge))

        // Strong gauge drift warrants immediate calibration
        if capacityDivergence >= 0.10 || socDrift >= 6.0 {
            return 0
        }

        guard let last = lastCalibration else {
            // Never calibrated: due now if pack has seen use or moderate drift; else remind soon
            if capacityDivergence >= 0.06 || socDrift >= 4.0 || snapshot.capacity.cycleCount >= 10 {
                return 0
            }
            return 7
        }

        let daysElapsed = max(0, Int(floor(now.timeIntervalSince(last.completedAt) / 86400.0)))
        let remaining = max(0, cadenceDays - daysElapsed)

        if capacityDivergence >= 0.07 || socDrift >= 4.0 {
            return min(remaining, 3)
        }
        return remaining
    }

    // MARK: - Actionable Recommendations

    private func buildRecommendations(
        snapshot: BatteryTelemetrySnapshot,
        stress: StressBreakdown,
        projection: CycleProjection,
        calibrationDueDays: Int,
        lastCalibration: CalibrationRecord?
    ) -> [String] {
        var recs: [String] = []

        // Thermal recommendations
        if snapshot.thermals.batteryTempC >= 38.0 {
            recs.append(
                String(
                    format: "Battery is hot (%.1f°C). Pause charging immediately and enable Heat Protection at 35°C.",
                    snapshot.thermals.batteryTempC
                )
            )
        } else if snapshot.thermals.batteryTempC >= 36.0 || stress.thermalStressMinutesLast7Days >= 90.0 {
            recs.append(
                String(
                    format: "Detected %.0f min above 36°C over 7 days (live %.1f°C). Enable Studio Heavy Load or set Heat Guard to 35°C.",
                    stress.thermalStressMinutesLast7Days,
                    snapshot.thermals.batteryTempC
                )
            )
        }

        // High-voltage / SoC recommendations
        let highSoCHours = stress.highVoltageMinutesLast7Days / 60.0
        if highSoCHours >= 8.0 {
            recs.append(
                String(
                    format: "Spent %.1f hrs above 85%% charge in the last 7 days. Set a 75–80%% limit with 5%% Sailing to cut cathode wear.",
                    highSoCHours
                )
            )
        } else if snapshot.stateOfCharge >= 90 && snapshot.isExternalConnected {
            recs.append(
                "Plugged in at \(snapshot.stateOfCharge)% SoC. Cap daily charging at 75–80% via Precision Desk and use one-shot Top-Up only before travel."
            )
        }

        // 3-Cell balance recommendations
        let effectiveImbalance = snapshot.cells.cellMillivolts.isEmpty
            ? stress.averageCellImbalanceMv
            : max(stress.averageCellImbalanceMv, Double(snapshot.cells.imbalanceMillivolts))

        if stress.cellBalanceGrade == "CHECK" {
            recs.append(
                String(
                    format: "Cell voltage spread is %.0f mV (CHECK). Run a Guided Calibration to let the BMS passively rebalance all cells.",
                    effectiveImbalance
                )
            )
        } else if stress.cellBalanceGrade == "FAIR" {
            recs.append(
                String(
                    format: "Cell spread is %.0f mV (FAIR). Schedule a full calibration cycle soon to tighten pack voltage balance.",
                    effectiveImbalance
                )
            )
        }

        // Calibration advisor
        if calibrationDueDays == 0 {
            if lastCalibration == nil {
                recs.append(
                    "No calibration cycle recorded yet. Run a Guided Calibration every 30 days so macOS keeps accurate capacity & SoC readings."
                )
            } else {
                recs.append(
                    "Monthly calibration is due now to resync the coulomb counter and prevent sudden percentage jumps."
                )
            }
        }

        // Hybrid boost / undersized charger advisory
        if snapshot.powerFlow.flowMode == .hybridBoost && snapshot.adapter.isConnected {
            recs.append(
                String(
                    format: "System load (%.1fW) exceeds your %dW adapter — battery is assisting (Hybrid Boost). Use a higher-wattage USB-C PD charger to stay in Wall Bypass.",
                    snapshot.powerFlow.systemLoadWatts,
                    snapshot.adapter.ratedWatts
                )
            )
        }

        // Capacity / service threshold advisory
        let health = snapshot.capacity.healthPercentDesign
        if health < 82.0 {
            recs.append(
                String(
                    format: "Battery capacity is %.1f%% of design (%d cycles). Keep limit at 70–75%% and avoid deep discharges below 20%% to extend remaining lifespan.",
                    health,
                    projection.currentCycles
                )
            )
        }

        // Positive reinforcement when pack is in peak condition
        if recs.isEmpty {
            recs.append(
                String(
                    format: "Pack is cool (%.1f°C), well-balanced (%.0f mV Δ, %@), and on track for %@ months before 80%% capacity.",
                    snapshot.thermals.batteryTempC,
                    effectiveImbalance,
                    stress.cellBalanceGrade,
                    projection.estimatedMonthsTo80Percent.map(String.init) ?? "60+"
                )
            )
            if calibrationDueDays > 0 {
                recs.append("Next recommended Guided Calibration in \(calibrationDueDays) days.")
            }
        }

        return recs
    }
}
