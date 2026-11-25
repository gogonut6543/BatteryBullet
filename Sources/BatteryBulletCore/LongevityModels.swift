import Foundation

public struct HistorySample: Codable, Sendable, Equatable, Identifiable {
    public var id: Double { timestamp.timeIntervalSince1970 }
    public var timestamp: Date
    public var stateOfCharge: Int
    public var wallWatts: Double
    public var systemWatts: Double
    public var batteryWatts: Double
    public var batteryTempC: Double
    public var fullChargeCapacityMah: Int
    public var designCapacityMah: Int
    public var cycleCount: Int
    public var cellImbalanceMv: Int
    public var isExternalConnected: Bool
    public var isCharging: Bool

    public init(
        timestamp: Date = Date(),
        stateOfCharge: Int,
        wallWatts: Double,
        systemWatts: Double,
        batteryWatts: Double,
        batteryTempC: Double,
        fullChargeCapacityMah: Int,
        designCapacityMah: Int,
        cycleCount: Int,
        cellImbalanceMv: Int,
        isExternalConnected: Bool,
        isCharging: Bool
    ) {
        self.timestamp = timestamp
        self.stateOfCharge = stateOfCharge
        self.wallWatts = wallWatts
        self.systemWatts = systemWatts
        self.batteryWatts = batteryWatts
        self.batteryTempC = batteryTempC
        self.fullChargeCapacityMah = fullChargeCapacityMah
        self.designCapacityMah = designCapacityMah
        self.cycleCount = cycleCount
        self.cellImbalanceMv = cellImbalanceMv
        self.isExternalConnected = isExternalConnected
        self.isCharging = isCharging
    }
}

public struct DailyHealthSummary: Codable, Sendable, Equatable, Identifiable {
    public var id: String { dateKey }
    public var dateKey: String // yyyy-MM-dd
    public var date: Date
    public var avgFullChargeMah: Int
    public var designCapacityMah: Int
    public var maxCycleCount: Int
    public var avgTempC: Double
    public var peakTempC: Double
    public var minutesAbove85Percent: Double
    public var minutesAbove36C: Double
    public var avgCellImbalanceMv: Double
    public var sampleCount: Int

    public var healthPercent: Double {
        guard designCapacityMah > 0 else { return 100 }
        return (Double(avgFullChargeMah) / Double(designCapacityMah)) * 100.0
    }

    public init(
        dateKey: String,
        date: Date,
        avgFullChargeMah: Int,
        designCapacityMah: Int,
        maxCycleCount: Int,
        avgTempC: Double,
        peakTempC: Double,
        minutesAbove85Percent: Double,
        minutesAbove36C: Double,
        avgCellImbalanceMv: Double,
        sampleCount: Int
    ) {
        self.dateKey = dateKey
        self.date = date
        self.avgFullChargeMah = avgFullChargeMah
        self.designCapacityMah = designCapacityMah
        self.maxCycleCount = maxCycleCount
        self.avgTempC = avgTempC
        self.peakTempC = peakTempC
        self.minutesAbove85Percent = minutesAbove85Percent
        self.minutesAbove36C = minutesAbove36C
        self.avgCellImbalanceMv = avgCellImbalanceMv
        self.sampleCount = sampleCount
    }
}

public struct CycleProjection: Codable, Sendable, Equatable {
    public var currentCycles: Int
    public var designCycleLimit: Int
    public var estimatedCyclesPerMonth: Double
    public var estimatedMonthsTo80Percent: Int?
    public var estimatedWearPercentPer100Cycles: Double

    public init(
        currentCycles: Int = 0,
        designCycleLimit: Int = 1000,
        estimatedCyclesPerMonth: Double = 6.0,
        estimatedMonthsTo80Percent: Int? = 60,
        estimatedWearPercentPer100Cycles: Double = 2.0
    ) {
        self.currentCycles = currentCycles
        self.designCycleLimit = designCycleLimit
        self.estimatedCyclesPerMonth = estimatedCyclesPerMonth
        self.estimatedMonthsTo80Percent = estimatedMonthsTo80Percent
        self.estimatedWearPercentPer100Cycles = estimatedWearPercentPer100Cycles
    }
}

public struct StressBreakdown: Codable, Sendable, Equatable {
    public var highVoltageMinutesLast7Days: Double
    public var thermalStressMinutesLast7Days: Double
    public var averageCellImbalanceMv: Double
    public var cellBalanceGrade: String // "EXCELLENT", "GOOD", "FAIR", "CHECK"

    public init(
        highVoltageMinutesLast7Days: Double = 0,
        thermalStressMinutesLast7Days: Double = 0,
        averageCellImbalanceMv: Double = 4.0,
        cellBalanceGrade: String = "EXCELLENT"
    ) {
        self.highVoltageMinutesLast7Days = highVoltageMinutesLast7Days
        self.thermalStressMinutesLast7Days = thermalStressMinutesLast7Days
        self.averageCellImbalanceMv = averageCellImbalanceMv
        self.cellBalanceGrade = cellBalanceGrade
    }
}

public struct CalibrationRecord: Codable, Sendable, Equatable, Identifiable {
    public var id: UUID
    public var completedAt: Date
    public var capacityBeforeMah: Int
    public var capacityAfterMah: Int
    public var cycleCountAtRun: Int

    public init(
        id: UUID = UUID(),
        completedAt: Date = Date(),
        capacityBeforeMah: Int,
        capacityAfterMah: Int,
        cycleCountAtRun: Int
    ) {
        self.id = id
        self.completedAt = completedAt
        self.capacityBeforeMah = capacityBeforeMah
        self.capacityAfterMah = capacityAfterMah
        self.cycleCountAtRun = cycleCountAtRun
    }
}

public struct LongevityReport: Codable, Sendable, Equatable {
    public var longevityScore: Int // 0...100
    public var grade: String       // "S", "A+", "A", "B", "C"
    public var headline: String
    public var recommendations: [String]
    public var projection: CycleProjection
    public var stress: StressBreakdown
    public var calibrationDueInDays: Int
    public var lastCalibration: CalibrationRecord?

    public init(
        longevityScore: Int = 96,
        grade: String = "A+",
        headline: String = "Optimal longevity profile",
        recommendations: [String] = [],
        projection: CycleProjection = .init(),
        stress: StressBreakdown = .init(),
        calibrationDueInDays: Int = 21,
        lastCalibration: CalibrationRecord? = nil
    ) {
        self.longevityScore = longevityScore
        self.grade = grade
        self.headline = headline
        self.recommendations = recommendations
        self.projection = projection
        self.stress = stress
        self.calibrationDueInDays = calibrationDueInDays
        self.lastCalibration = lastCalibration
    }
}
