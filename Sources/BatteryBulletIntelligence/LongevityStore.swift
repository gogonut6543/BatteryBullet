import Foundation
import BatteryBulletCore

/// Persistent telemetry history, daily health rollups, calibration log, and CSV/JSON exporter.
/// Thread-safe and ring-managed to keep disk usage compact (30-day rolling JSONL window).
public final class LongevityStore: @unchecked Sendable {
    private let directory: URL
    private let historyURL: URL
    private let dailiesURL: URL
    private let calibrationsURL: URL
    private let minSampleInterval: TimeInterval
    private let retentionDays: Int = 30
    private let maxRetainedSamples: Int = 50_000
    private let compactEveryNWrites: Int = 120

    private let lock = NSLock()
    private var cachedSamples: [HistorySample]?
    private var cachedDailies: [String: DailyHealthSummary]?
    private var cachedCalibrations: [CalibrationRecord]?
    private var writesSinceCompact: Int = 0

    private static let dateKeyFormatter: DateFormatter = {
        let df = DateFormatter()
        df.calendar = Calendar(identifier: .gregorian)
        df.locale = Locale(identifier: "en_US_POSIX")
        df.timeZone = .current
        df.dateFormat = "yyyy-MM-dd"
        return df
    }()

    private static let isoFormatter: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    public init(directory: URL = BatteryBulletPaths.appSupportDirectory) {
        self.directory = directory
        self.historyURL = directory.appendingPathComponent("history.jsonl")
        self.dailiesURL = directory.appendingPathComponent("daily_summaries.json")
        self.calibrationsURL = directory.appendingPathComponent("calibrations.json")
        self.minSampleInterval = 30.0
    }

    /// Custom initializer allowing tests or specialized callers to tune sample throttling interval.
    public init(directory: URL, minSampleInterval: TimeInterval) {
        self.directory = directory
        self.historyURL = directory.appendingPathComponent("history.jsonl")
        self.dailiesURL = directory.appendingPathComponent("daily_summaries.json")
        self.calibrationsURL = directory.appendingPathComponent("calibrations.json")
        self.minSampleInterval = max(0, minSampleInterval)
    }

    public func record(snapshot: BatteryTelemetrySnapshot) {
        let sample = HistorySample(
            timestamp: snapshot.timestamp,
            stateOfCharge: snapshot.stateOfCharge,
            wallWatts: snapshot.powerFlow.wallInputWatts,
            systemWatts: snapshot.powerFlow.systemLoadWatts,
            batteryWatts: snapshot.powerFlow.batteryPowerWatts,
            batteryTempC: snapshot.thermals.batteryTempC,
            fullChargeCapacityMah: snapshot.capacity.fullChargeCapacityMah,
            designCapacityMah: snapshot.capacity.designCapacityMah,
            cycleCount: snapshot.capacity.cycleCount,
            cellImbalanceMv: snapshot.cells.imbalanceMillivolts,
            isExternalConnected: snapshot.isExternalConnected,
            isCharging: snapshot.isCharging
        )
        recordSample(sample, force: false)
    }

    /// Records a pre-built HistorySample directly (useful for backfilling or deterministic tests).
    public func recordSample(_ sample: HistorySample, force: Bool = false) {
        lock.lock()
        defer { lock.unlock() }

        ensureDirectoryExists()
        loadCachesIfNeededLocked()

        var samples = cachedSamples ?? []

        // Throttle high-frequency unchanged readings to prevent disk bloat,
        // while immediately recording meaningful state transitions.
        if !force, let last = samples.last {
            let elapsed = abs(sample.timestamp.timeIntervalSince(last.timestamp))
            let unchangedState =
                sample.stateOfCharge == last.stateOfCharge &&
                sample.isExternalConnected == last.isExternalConnected &&
                sample.isCharging == last.isCharging &&
                abs(sample.batteryTempC - last.batteryTempC) < 0.5 &&
                abs(sample.wallWatts - last.wallWatts) < 2.5 &&
                abs(sample.systemWatts - last.systemWatts) < 2.5 &&
                sample.cycleCount == last.cycleCount &&
                sample.fullChargeCapacityMah == last.fullChargeCapacityMah

            if elapsed < minSampleInterval && unchangedState {
                return
            }
        }

        // Maintain chronological order
        if let last = samples.last, sample.timestamp < last.timestamp {
            samples.append(sample)
            samples.sort { $0.timestamp < $1.timestamp }
            cachedSamples = samples
            rewriteHistoryLocked(samples)
        } else {
            samples.append(sample)
            cachedSamples = samples
            appendSampleToJSONLLocked(sample)
        }

        writesSinceCompact += 1
        if writesSinceCompact >= compactEveryNWrites || samples.count > maxRetainedSamples {
            compactHistoryLocked(referenceDate: max(Date(), sample.timestamp))
            writesSinceCompact = 0
        }

        recomputeDailySummaryLocked(for: sample.timestamp)
        persistDailiesLocked()
    }

    public func recentSamples(hours: Int = 24) -> [HistorySample] {
        lock.lock()
        defer { lock.unlock() }

        loadCachesIfNeededLocked()
        let samples = cachedSamples ?? []
        let clampedHours = max(1, hours)
        let cutoff = Date().addingTimeInterval(-Double(clampedHours) * 3600.0)
        return samples.filter { $0.timestamp >= cutoff }
    }

    public func dailySummaries(days: Int = 30) -> [DailyHealthSummary] {
        lock.lock()
        defer { lock.unlock() }

        loadCachesIfNeededLocked()
        let all = (cachedDailies ?? [:]).values.sorted { $0.dateKey < $1.dateKey }
        let clampedDays = max(1, days)
        let startOfToday = Calendar.current.startOfDay(for: Date())
        let cutoff = Calendar.current.date(byAdding: .day, value: -(clampedDays - 1), to: startOfToday) ?? startOfToday
        let filtered = all.filter { $0.date >= cutoff }
        if filtered.count > clampedDays {
            return Array(filtered.suffix(clampedDays))
        }
        return filtered
    }

    public func calibrationRecords() -> [CalibrationRecord] {
        lock.lock()
        defer { lock.unlock() }

        loadCachesIfNeededLocked()
        return (cachedCalibrations ?? []).sorted { $0.completedAt > $1.completedAt }
    }

    public func addCalibrationRecord(_ record: CalibrationRecord) {
        lock.lock()
        defer { lock.unlock() }

        ensureDirectoryExists()
        loadCachesIfNeededLocked()

        var records = cachedCalibrations ?? []
        records.removeAll { $0.id == record.id }
        records.append(record)
        records.sort { $0.completedAt > $1.completedAt }
        cachedCalibrations = records

        persistCalibrationsLocked()
    }

    public func exportCSV(to url: URL) throws {
        lock.lock()
        loadCachesIfNeededLocked()
        let samples = cachedSamples ?? []
        lock.unlock()

        var lines: [String] = []
        lines.reserveCapacity(samples.count + 1)
        lines.append(
            "timestamp,state_of_charge,wall_watts,system_watts,battery_watts,battery_temp_c,full_charge_mah,design_capacity_mah,health_percent,cycle_count,cell_imbalance_mv,external_connected,charging"
        )

        for s in samples {
            let ts = Self.isoFormatter.string(from: s.timestamp)
            let healthPct = s.designCapacityMah > 0
                ? (Double(s.fullChargeCapacityMah) / Double(s.designCapacityMah)) * 100.0
                : 100.0
            let row = String(
                format: "%@,%d,%.2f,%.2f,%.2f,%.2f,%d,%d,%.2f,%d,%d,%@,%@",
                ts,
                s.stateOfCharge,
                s.wallWatts,
                s.systemWatts,
                s.batteryWatts,
                s.batteryTempC,
                s.fullChargeCapacityMah,
                s.designCapacityMah,
                healthPct,
                s.cycleCount,
                s.cellImbalanceMv,
                s.isExternalConnected ? "true" : "false",
                s.isCharging ? "true" : "false"
            )
            lines.append(row)
        }

        let csvText = lines.joined(separator: "\n") + "\n"
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try csvText.write(to: url, atomically: true, encoding: .utf8)
    }

    public func exportJSON(to url: URL) throws {
        lock.lock()
        loadCachesIfNeededLocked()
        let samples = cachedSamples ?? []
        let dailies = (cachedDailies ?? [:]).values.sorted { $0.dateKey < $1.dateKey }
        let calibrations = (cachedCalibrations ?? []).sorted { $0.completedAt > $1.completedAt }
        lock.unlock()

        struct ExportBundle: Codable {
            let schemaVersion: Int
            let exportedAt: Date
            let sampleCount: Int
            let dailySummaryCount: Int
            let samples: [HistorySample]
            let dailySummaries: [DailyHealthSummary]
            let calibrations: [CalibrationRecord]
        }

        let bundle = ExportBundle(
            schemaVersion: 1,
            exportedAt: Date(),
            sampleCount: samples.count,
            dailySummaryCount: dailies.count,
            samples: samples,
            dailySummaries: dailies,
            calibrations: calibrations
        )

        let encoder = Self.makeEncoder(pretty: true)
        let data = try encoder.encode(bundle)
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try data.write(to: url, options: .atomic)
    }

    // MARK: - Internal Helpers

    private static func makeEncoder(pretty: Bool = false) -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        if pretty {
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        } else {
            encoder.outputFormatting = [.sortedKeys]
        }
        return encoder
    }

    private static func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }

    private func ensureDirectoryExists() {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    private func loadCachesIfNeededLocked() {
        let decoder = Self.makeDecoder()

        if cachedSamples == nil {
            var loaded: [HistorySample] = []
            if let data = try? Data(contentsOf: historyURL),
               let content = String(data: data, encoding: .utf8) {
                for line in content.split(whereSeparator: \.isNewline) where !line.isEmpty {
                    if let lineData = line.data(using: .utf8),
                       let sample = try? decoder.decode(HistorySample.self, from: lineData) {
                        loaded.append(sample)
                    }
                }
            }
            loaded.sort { $0.timestamp < $1.timestamp }
            cachedSamples = loaded
        }

        if cachedDailies == nil {
            var map: [String: DailyHealthSummary] = [:]
            if let data = try? Data(contentsOf: dailiesURL),
               let list = try? decoder.decode([DailyHealthSummary].self, from: data) {
                for item in list {
                    map[item.dateKey] = item
                }
            }
            cachedDailies = map
        }

        if cachedCalibrations == nil {
            if let data = try? Data(contentsOf: calibrationsURL),
               let list = try? decoder.decode([CalibrationRecord].self, from: data) {
                cachedCalibrations = list.sorted { $0.completedAt > $1.completedAt }
            } else {
                cachedCalibrations = []
            }
        }
    }

    private func appendSampleToJSONLLocked(_ sample: HistorySample) {
        let encoder = Self.makeEncoder(pretty: false)
        guard var data = try? encoder.encode(sample) else { return }
        data.append(0x0A) // '\n'

        if FileManager.default.fileExists(atPath: historyURL.path),
           let handle = try? FileHandle(forWritingTo: historyURL) {
            defer { try? handle.close() }
            do {
                try handle.seekToEnd()
                try handle.write(contentsOf: data)
            } catch {
                rewriteHistoryLocked(cachedSamples ?? [])
            }
        } else {
            try? data.write(to: historyURL, options: .atomic)
        }
    }

    private func rewriteHistoryLocked(_ samples: [HistorySample]) {
        let encoder = Self.makeEncoder(pretty: false)
        var out = Data()
        out.reserveCapacity(samples.count * 220)
        for s in samples {
            if let encoded = try? encoder.encode(s) {
                out.append(encoded)
                out.append(0x0A)
            }
        }
        try? out.write(to: historyURL, options: .atomic)
    }

    private func compactHistoryLocked(referenceDate: Date) {
        guard var samples = cachedSamples else { return }
        let cutoff = referenceDate.addingTimeInterval(-Double(retentionDays) * 86400.0)
        samples = samples.filter { $0.timestamp >= cutoff }
        if samples.count > maxRetainedSamples {
            samples = Array(samples.suffix(maxRetainedSamples))
        }
        cachedSamples = samples
        rewriteHistoryLocked(samples)
    }

    private func recomputeDailySummaryLocked(for timestamp: Date) {
        let key = Self.dateKeyFormatter.string(from: timestamp)
        let samples = (cachedSamples ?? []).filter {
            Self.dateKeyFormatter.string(from: $0.timestamp) == key
        }
        guard !samples.isEmpty else { return }

        let sorted = samples.sorted { $0.timestamp < $1.timestamp }
        let count = sorted.count
        let sumFullMah = sorted.reduce(0) { $0 + $1.fullChargeCapacityMah }
        let designMah = sorted.last?.designCapacityMah ?? sorted[0].designCapacityMah
        let maxCycles = sorted.map(\.cycleCount).max() ?? 0
        let avgTemp = sorted.reduce(0.0) { $0 + $1.batteryTempC } / Double(count)
        let peakTemp = sorted.map(\.batteryTempC).max() ?? avgTemp
        let avgImbalance = sorted.reduce(0.0) { $0 + Double($1.cellImbalanceMv) } / Double(count)

        let (minsAbove85, minsAbove36) = Self.integrateStressMinutes(sortedSamples: sorted)

        let dayStart = Calendar.current.startOfDay(for: timestamp)
        let summary = DailyHealthSummary(
            dateKey: key,
            date: dayStart,
            avgFullChargeMah: Int(round(Double(sumFullMah) / Double(count))),
            designCapacityMah: designMah,
            maxCycleCount: maxCycles,
            avgTempC: (avgTemp * 100).rounded() / 100,
            peakTempC: (peakTemp * 100).rounded() / 100,
            minutesAbove85Percent: (minsAbove85 * 100).rounded() / 100,
            minutesAbove36C: (minsAbove36 * 100).rounded() / 100,
            avgCellImbalanceMv: (avgImbalance * 100).rounded() / 100,
            sampleCount: count
        )

        var map = cachedDailies ?? [:]
        map[key] = summary
        cachedDailies = map
    }

    /// Integrates time spent above 85% SoC and above 36°C across sorted samples using midpoint rules,
    /// capping long sleep gaps (> 60 min) so overnight sleep never inflates active stress totals.
    internal static func integrateStressMinutes(sortedSamples: [HistorySample]) -> (above85: Double, above36: Double) {
        guard !sortedSamples.isEmpty else { return (0, 0) }
        if sortedSamples.count == 1 {
            let s = sortedSamples[0]
            return (
                above85: s.stateOfCharge > 85 ? 0.5 : 0.0,
                above36: s.batteryTempC > 36.0 ? 0.5 : 0.0
            )
        }

        var above85: Double = 0
        var above36: Double = 0

        for idx in 0..<(sortedSamples.count - 1) {
            let a = sortedSamples[idx]
            let b = sortedSamples[idx + 1]
            let rawMinutes = b.timestamp.timeIntervalSince(a.timestamp) / 60.0
            guard rawMinutes > 0 else { continue }
            // Cap sleep gaps (> 60 min) to 5 min max credit to prevent sleeping Mac distortion.
            let dt = rawMinutes > 60.0 ? 5.0 : rawMinutes

            let aHigh = a.stateOfCharge > 85
            let bHigh = b.stateOfCharge > 85
            if aHigh && bHigh {
                above85 += dt
            } else if aHigh || bHigh {
                above85 += dt * 0.5
            }

            let aHot = a.batteryTempC > 36.0
            let bHot = b.batteryTempC > 36.0
            if aHot && bHot {
                above36 += dt
            } else if aHot || bHot {
                above36 += dt * 0.5
            }
        }

        return (above85, above36)
    }

    private func persistDailiesLocked() {
        let list = (cachedDailies ?? [:]).values.sorted { $0.dateKey < $1.dateKey }
        let encoder = Self.makeEncoder(pretty: true)
        if let data = try? encoder.encode(list) {
            try? data.write(to: dailiesURL, options: .atomic)
        }
    }

    private func persistCalibrationsLocked() {
        let list = (cachedCalibrations ?? []).sorted { $0.completedAt > $1.completedAt }
        let encoder = Self.makeEncoder(pretty: true)
        if let data = try? encoder.encode(list) {
            try? data.write(to: calibrationsURL, options: .atomic)
        }
    }
}
