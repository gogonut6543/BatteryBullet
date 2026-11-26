import Foundation
import BatteryBulletCore

/// Adaptive Routine Learner + Pack DC Internal Resistance (mΩ) Tracker.
/// Learns weekday plug/unplug patterns to suggest optimal desk caps and Just-in-Time pre-charge
/// windows, while passively estimating pack impedance (R = |ΔV / ΔI|) during clean current steps.
public final class RoutineTrainer: @unchecked Sendable {
    private let directory: URL
    private let routineURL: URL
    private let resistanceURL: URL
    private let lock = NSLock()

    private let maxStoredSessions = 180
    private let maxInMemoryResistanceSamples = 120
    private let maxDiskResistanceSamples = 2000
    private let compactResistanceEveryNWrites = 100

    private let compactEncoder: JSONEncoder = {
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        enc.outputFormatting = [.sortedKeys]
        return enc
    }()

    private let prettyEncoder: JSONEncoder = {
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        return enc
    }()

    private let decoder: JSONDecoder = {
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        return dec
    }()

    private var resistanceWritesSinceCompact: Int = 0

    private struct UnplugSession: Codable, Equatable {
        let id: String
        let weekday: Int // 1 = Sun ... 7 = Sat
        let startDate: Date
        let endDate: Date
        let startSoC: Int
        let endSoC: Int
        let unplugHour: Double
        let plugInHour: Double
        let drainPercent: Double
    }

    private struct RoutineStorageState: Codable {
        var sessions: [UnplugSession] = []
        var slots: [RoutineSlot] = []
        var activeUnplugStart: Date? = nil
        var activeUnplugSoC: Int? = nil
        var lastExternalConnected: Bool? = nil
        var lastSoC: Int? = nil
        var lastObservedTimestamp: Date? = nil
    }

    private struct LastElectricalPoint {
        let timestamp: Date
        let packVoltageMv: Double
        let currentMa: Double
        let tempC: Double
    }

    private var state: RoutineStorageState?
    private var cachedResistance: [InternalResistanceSample]?
    private var lastElectricalPoint: LastElectricalPoint?

    public init(directory: URL = BatteryBulletPaths.appSupportDirectory) {
        self.directory = directory
        self.routineURL = directory.appendingPathComponent("routine.json")
        self.resistanceURL = directory.appendingPathComponent("resistance.jsonl")
    }

    // MARK: - Live & Historical Observation

    /// Observes a live telemetry snapshot for both plug/unplug routine transitions
    /// and clean current-step DC internal resistance measurements.
    public func observe(snapshot: BatteryTelemetrySnapshot) {
        lock.lock()
        defer { lock.unlock() }

        ensureDirectoryExists()
        loadStateIfNeededLocked()
        loadResistanceIfNeededLocked()

        observePlugTransitionLocked(
            timestamp: snapshot.timestamp,
            isExternalConnected: snapshot.isExternalConnected,
            stateOfCharge: snapshot.stateOfCharge
        )

        observeElectricalResistanceLocked(snapshot: snapshot)
    }

    /// Replays historical samples (e.g. from LongevityStore) to bootstrap weekday routine slots.
    public func observe(samples: [HistorySample]) {
        guard !samples.isEmpty else { return }
        lock.lock()
        defer { lock.unlock() }

        ensureDirectoryExists()
        loadStateIfNeededLocked()

        let sorted = samples.sorted { $0.timestamp < $1.timestamp }
        var changed = false
        for sample in sorted {
            if let lastTs = state?.lastObservedTimestamp, sample.timestamp <= lastTs {
                continue
            }
            if observePlugTransitionLocked(
                timestamp: sample.timestamp,
                isExternalConnected: sample.isExternalConnected,
                stateOfCharge: sample.stateOfCharge,
                persistImmediately: false
            ) {
                changed = true
            }
        }
        if changed || state != nil {
            persistStateLocked()
        }
    }

    // MARK: - Queries & Predictions

    public func routineSlots() -> [RoutineSlot] {
        lock.lock()
        defer { lock.unlock() }

        loadStateIfNeededLocked()
        return (state?.slots ?? []).sorted { $0.weekday < $1.weekday }
    }

    public func totalLearnedSessions() -> Int {
        lock.lock()
        defer { lock.unlock() }

        loadStateIfNeededLocked()
        return state?.sessions.count ?? 0
    }

    public func predict(now: Date = Date()) -> RoutinePrediction {
        lock.lock()
        loadStateIfNeededLocked()
        let currentState = state ?? RoutineStorageState()
        lock.unlock()

        let slots = currentState.slots.filter { $0.sampleCount > 0 }
        let totalSessions = currentState.sessions.count

        guard totalSessions > 0, !slots.isEmpty else {
            return RoutinePrediction(
                nextExpectedUnplug: nil,
                recommendedPreChargeStart: nil,
                recommendedDeskCap: 80,
                targetDeparturePercent: 90,
                confidence: 0.0,
                explanation: "Collecting routine data — plug/unplug patterns will sharpen over 3–7 days."
            )
        }

        let calendar = Calendar.current
        let slotsByWeekday = Dictionary(uniqueKeysWithValues: slots.map { ($0.weekday, $0) })

        // Compute fallback aggregate slot from all observed sessions in case upcoming weekdays lack direct samples
        let aggregateUnplugHour = Self.circularMeanHours(currentState.sessions.map(\.unplugHour))
        let aggregateDrain = currentState.sessions.reduce(0.0) { $0 + $1.drainPercent } / Double(totalSessions)

        // Find earliest upcoming expected unplug within the next 7 days
        var nextUnplugDate: Date? = nil
        var matchedSlot: RoutineSlot? = nil

        for dayOffset in 0...7 {
            guard let targetDay = calendar.date(byAdding: .day, value: dayOffset, to: calendar.startOfDay(for: now)) else {
                continue
            }
            let weekday = calendar.component(.weekday, from: targetDay)
            if let slot = slotsByWeekday[weekday] {
                let candidate = Self.date(onDayStart: targetDay, fractionalHour: slot.unplugHour)
                if candidate > now {
                    nextUnplugDate = candidate
                    matchedSlot = slot
                    break
                }
            }
        }

        if nextUnplugDate == nil {
            // Fall back to next occurrence of aggregate unplug hour
            for dayOffset in 0...2 {
                guard let targetDay = calendar.date(byAdding: .day, value: dayOffset, to: calendar.startOfDay(for: now)) else {
                    continue
                }
                let candidate = Self.date(onDayStart: targetDay, fractionalHour: aggregateUnplugHour)
                if candidate > now {
                    nextUnplugDate = candidate
                    break
                }
            }
        }

        let typicalDrain = matchedSlot?.typicalDrainPercent ?? aggregateDrain

        // Recommend gentler desk cap on low-drain desk days to minimize time at high cathode voltage
        let recommendedDeskCap: Int
        if typicalDrain <= 20.0 {
            recommendedDeskCap = 70
        } else if typicalDrain <= 35.0 {
            recommendedDeskCap = 75
        } else if typicalDrain <= 55.0 {
            recommendedDeskCap = 80
        } else {
            recommendedDeskCap = 85
        }

        // Target departure SoC covers typical drain + 25% reserve, rounded cleanly to 5%
        let rawDeparture = max(
            Double(recommendedDeskCap + 10),
            ceil((typicalDrain + 25.0) / 5.0) * 5.0
        )
        let targetDeparture = min(100, max(80, Int(rawDeparture)))

        // Just-in-Time pre-charge window: 45-60 min before expected departure
        let deltaNeeded = max(0, targetDeparture - recommendedDeskCap)
        let leadMinutes = min(60.0, max(45.0, Double(deltaNeeded) * 2.0))
        let preChargeStart = nextUnplugDate?.addingTimeInterval(-leadMinutes * 60.0)

        let matchedCount = matchedSlot?.sampleCount ?? 0
        let confidence = min(
            0.98,
            max(0.15, 0.18 + Double(totalSessions) * 0.065 + Double(matchedCount) * 0.08)
        )

        let explanation: String
        if let unplug = nextUnplugDate, let preStart = preChargeStart {
            let tf = DateFormatter()
            tf.dateFormat = "EEE HH:mm"
            let preTF = DateFormatter()
            preTF.dateFormat = "HH:mm"
            if totalSessions < 3 {
                explanation = "Early pattern from \(totalSessions) session(s) (next unplug ~\(tf.string(from: unplug)), avg \(Int(round(typicalDrain)))% drain) — will sharpen over 3–7 days."
            } else {
                explanation = "Learned from \(totalSessions) sessions (next unplug ~\(tf.string(from: unplug)), avg \(Int(round(typicalDrain)))% drain) — hold \(recommendedDeskCap)% at desk and pre-charge to \(targetDeparture)% at \(preTF.string(from: preStart))."
            }
        } else {
            explanation = "Learned from \(totalSessions) sessions — recommended desk cap \(recommendedDeskCap)%."
        }

        return RoutinePrediction(
            nextExpectedUnplug: nextUnplugDate,
            recommendedPreChargeStart: preChargeStart,
            recommendedDeskCap: recommendedDeskCap,
            targetDeparturePercent: targetDeparture,
            confidence: (confidence * 100).rounded() / 100,
            explanation: explanation
        )
    }

    // MARK: - Internal Resistance Queries

    public func resistanceSamples(limit: Int = 60) -> [InternalResistanceSample] {
        lock.lock()
        defer { lock.unlock() }

        loadResistanceIfNeededLocked()
        let list = cachedResistance ?? []
        if limit <= 0 || list.count <= limit {
            return list
        }
        return Array(list.suffix(limit))
    }

    public func latestResistance() -> InternalResistanceSample? {
        lock.lock()
        defer { lock.unlock() }

        loadResistanceIfNeededLocked()
        return cachedResistance?.last
    }

    /// Computes median internal resistance across recent samples to smooth single-step noise.
    public func medianResistanceMilliohms(window: Int = 15) -> Double? {
        let samples = resistanceSamples(limit: max(1, window))
        guard !samples.isEmpty else { return nil }
        let sorted = samples.map(\.milliohms).sorted()
        let mid = sorted.count / 2
        if sorted.count % 2 == 0 {
            return ((sorted[mid - 1] + sorted[mid]) / 2.0 * 10.0).rounded() / 10.0
        }
        return (sorted[mid] * 10.0).rounded() / 10.0
    }

    public func resistanceHealthInterpretation(milliohms: Double? = nil) -> String {
        guard let value = milliohms ?? latestResistance()?.milliohms else {
            return "Awaiting load step (≥600 mA) to measure pack DC impedance."
        }
        if value <= 80.0 {
            return "EXCELLENT — Low pack impedance (\(String(format: "%.0f", value)) mΩ), crisp voltage stability."
        }
        if value <= 140.0 {
            return "GOOD — Healthy lithium-ion DC resistance (\(String(format: "%.0f", value)) mΩ)."
        }
        if value <= 220.0 {
            return "FAIR — Moderate aging impedance (\(String(format: "%.0f", value)) mΩ); keep pack cool during fast charge."
        }
        return "ELEVATED — High impedance (\(String(format: "%.0f", value)) mΩ); expect noticeable voltage sag under heavy load."
    }

    /// Pure DC resistance calculation helper: R (mΩ) = |ΔV_mV / ΔI_mA| * 1000.
    /// Returns nil unless |ΔI| >= 600 mA, |ΔT| <= 2.0°C, and 10 <= R <= 500 mΩ.
    public static func calculateResistanceMilliohms(
        voltage1Mv: Double,
        current1Ma: Double,
        temp1C: Double,
        voltage2Mv: Double,
        current2Ma: Double,
        temp2C: Double
    ) -> (milliohms: Double, deltaVoltageMv: Double, deltaCurrentMa: Double)? {
        let deltaI = abs(current2Ma - current1Ma)
        let deltaV = abs(voltage2Mv - voltage1Mv)
        let deltaTemp = abs(temp2C - temp1C)

        guard deltaI >= 600.0, deltaTemp <= 2.0, deltaV > 0 else {
            return nil
        }

        let rMilliohms = (deltaV / deltaI) * 1000.0
        guard rMilliohms >= 10.0, rMilliohms <= 500.0 else {
            return nil
        }

        return (
            milliohms: (rMilliohms * 10.0).rounded() / 10.0,
            deltaVoltageMv: (deltaV * 10.0).rounded() / 10.0,
            deltaCurrentMa: (deltaI * 10.0).rounded() / 10.0
        )
    }

    // MARK: - Internal Implementation

    @discardableResult
    private func observePlugTransitionLocked(
        timestamp: Date,
        isExternalConnected: Bool,
        stateOfCharge: Int,
        persistImmediately: Bool = true
    ) -> Bool {
        var s = state ?? RoutineStorageState()
        var mutated = false

        if let prevExternal = s.lastExternalConnected {
            if prevExternal && !isExternalConnected {
                // Unplugged from AC -> begin battery session
                s.activeUnplugStart = timestamp
                s.activeUnplugSoC = stateOfCharge
                mutated = true
            } else if !prevExternal && isExternalConnected {
                // Plugged back into AC -> close battery session if valid
                if let start = s.activeUnplugStart, let startSoC = s.activeUnplugSoC {
                    let duration = timestamp.timeIntervalSince(start)
                    if duration >= 300.0 && duration <= 48.0 * 3600.0 {
                        let sessionID = "\(Int(start.timeIntervalSince1970))-\(Int(timestamp.timeIntervalSince1970))"
                        if !s.sessions.contains(where: { $0.id == sessionID }) {
                            let cal = Calendar.current
                            let weekday = cal.component(.weekday, from: start)
                            let unplugH = Self.fractionalHour(of: start)
                            let plugInH = Self.fractionalHour(of: timestamp)
                            let drain = max(0.0, Double(startSoC - stateOfCharge))
                            s.sessions.append(
                                UnplugSession(
                                    id: sessionID,
                                    weekday: weekday,
                                    startDate: start,
                                    endDate: timestamp,
                                    startSoC: startSoC,
                                    endSoC: stateOfCharge,
                                    unplugHour: unplugH,
                                    plugInHour: plugInH,
                                    drainPercent: drain
                                )
                            )
                            if s.sessions.count > maxStoredSessions {
                                s.sessions = Array(s.sessions.suffix(maxStoredSessions))
                            }
                            s.slots = Self.buildRoutineSlots(from: s.sessions)
                            mutated = true
                        }
                    }
                    s.activeUnplugStart = nil
                    s.activeUnplugSoC = nil
                }
            }
        } else if !isExternalConnected {
            // Initial observation already on battery — track start point
            s.activeUnplugStart = timestamp
            s.activeUnplugSoC = stateOfCharge
            mutated = true
        }

        s.lastExternalConnected = isExternalConnected
        s.lastSoC = stateOfCharge
        s.lastObservedTimestamp = timestamp
        state = s

        if mutated && persistImmediately {
            persistStateLocked()
        }
        return mutated
    }

    private func observeElectricalResistanceLocked(snapshot: BatteryTelemetrySnapshot) {
        let packMv: Double
        if snapshot.cells.packVoltageMillivolts > 0 {
            packMv = Double(snapshot.cells.packVoltageMillivolts)
        } else if snapshot.powerFlow.batteryVoltageVolts > 0 {
            packMv = snapshot.powerFlow.batteryVoltageVolts * 1000.0
        } else {
            return
        }

        let currentMa = snapshot.powerFlow.batteryCurrentAmps * 1000.0
        let tempC = snapshot.thermals.batteryTempC
        let currentPoint = LastElectricalPoint(
            timestamp: snapshot.timestamp,
            packVoltageMv: packMv,
            currentMa: currentMa,
            tempC: tempC
        )

        defer { lastElectricalPoint = currentPoint }

        guard let prev = lastElectricalPoint else { return }
        let dt = snapshot.timestamp.timeIntervalSince(prev.timestamp)
        // Require a crisp consecutive measurement window (0 < dt <= 60s) so SoC OCV drift doesn't skew ΔV
        guard dt > 0 && dt <= 60.0 else { return }

        guard let calc = Self.calculateResistanceMilliohms(
            voltage1Mv: prev.packVoltageMv,
            current1Ma: prev.currentMa,
            temp1C: prev.tempC,
            voltage2Mv: packMv,
            current2Ma: currentMa,
            temp2C: tempC
        ) else {
            return
        }

        let sample = InternalResistanceSample(
            timestamp: snapshot.timestamp,
            milliohms: calc.milliohms,
            deltaVoltageMv: calc.deltaVoltageMv,
            deltaCurrentMa: calc.deltaCurrentMa,
            tempC: (tempC * 10.0).rounded() / 10.0
        )

        var list = cachedResistance ?? []
        list.append(sample)
        if list.count > maxInMemoryResistanceSamples {
            list = Array(list.suffix(maxInMemoryResistanceSamples))
        }
        cachedResistance = list
        appendResistanceSampleLocked(sample)

        resistanceWritesSinceCompact += 1
        if resistanceWritesSinceCompact >= compactResistanceEveryNWrites {
            compactResistanceDiskLocked()
            resistanceWritesSinceCompact = 0
        }
    }

    private static func buildRoutineSlots(from sessions: [UnplugSession]) -> [RoutineSlot] {
        var grouped: [Int: [UnplugSession]] = [:]
        for session in sessions {
            grouped[session.weekday, default: []].append(session)
        }

        var slots: [RoutineSlot] = []
        for weekday in 1...7 {
            guard let items = grouped[weekday], !items.isEmpty else { continue }
            let meanUnplug = circularMeanHours(items.map(\.unplugHour))
            let meanPlugIn = circularMeanHours(items.map(\.plugInHour))
            let meanDrain = items.reduce(0.0) { $0 + $1.drainPercent } / Double(items.count)
            slots.append(
                RoutineSlot(
                    weekday: weekday,
                    unplugHour: (meanUnplug * 100.0).rounded() / 100.0,
                    plugInHour: (meanPlugIn * 100.0).rounded() / 100.0,
                    typicalDrainPercent: (meanDrain * 10.0).rounded() / 10.0,
                    sampleCount: items.count
                )
            )
        }
        return slots
    }

    private static func fractionalHour(of date: Date) -> Double {
        let comps = Calendar.current.dateComponents([.hour, .minute], from: date)
        return Double(comps.hour ?? 0) + Double(comps.minute ?? 0) / 60.0
    }

    private static func circularMeanHours(_ hours: [Double]) -> Double {
        guard !hours.isEmpty else { return 9.0 }
        var sinSum = 0.0
        var cosSum = 0.0
        for h in hours {
            let rad = (h / 24.0) * 2.0 * Double.pi
            sinSum += sin(rad)
            cosSum += cos(rad)
        }
        var angle = atan2(sinSum, cosSum)
        if angle < 0 { angle += 2.0 * Double.pi }
        return (angle / (2.0 * Double.pi)) * 24.0
    }

    private static func date(onDayStart dayStart: Date, fractionalHour: Double) -> Date {
        let clamped = max(0.0, min(23.99, fractionalHour))
        return dayStart.addingTimeInterval(clamped * 3600.0)
    }

    // MARK: - Disk Persistence

    private func ensureDirectoryExists() {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    private func loadStateIfNeededLocked() {
        guard state == nil else { return }
        autoreleasepool {
            if let data = try? Data(contentsOf: routineURL),
               let decoded = try? decoder.decode(RoutineStorageState.self, from: data) {
                state = decoded
            } else {
                state = RoutineStorageState()
            }
        }
    }

    private func persistStateLocked() {
        guard let current = state,
              let data = try? prettyEncoder.encode(current) else {
            return
        }
        try? data.write(to: routineURL, options: .atomic)
    }

    private func loadResistanceIfNeededLocked() {
        guard cachedResistance == nil else { return }
        autoreleasepool {
            var loaded = readAllDiskResistanceLocked()
            if loaded.count > maxInMemoryResistanceSamples {
                loaded = Array(loaded.suffix(maxInMemoryResistanceSamples))
            }
            cachedResistance = loaded
        }
    }

    private func readAllDiskResistanceLocked() -> [InternalResistanceSample] {
        var loaded: [InternalResistanceSample] = []
        if let data = try? Data(contentsOf: resistanceURL),
           let text = String(data: data, encoding: .utf8) {
            for line in text.split(whereSeparator: \.isNewline) where !line.isEmpty {
                if let lineData = line.data(using: .utf8),
                   let sample = try? decoder.decode(InternalResistanceSample.self, from: lineData) {
                    loaded.append(sample)
                }
            }
        }
        loaded.sort { $0.timestamp < $1.timestamp }
        return loaded
    }

    private func appendResistanceSampleLocked(_ sample: InternalResistanceSample) {
        guard var data = try? compactEncoder.encode(sample) else { return }
        data.append(0x0A)
        if FileManager.default.fileExists(atPath: resistanceURL.path),
           let handle = try? FileHandle(forWritingTo: resistanceURL) {
            defer { try? handle.close() }
            do {
                try handle.seekToEnd()
                try handle.write(contentsOf: data)
            } catch {
                rewriteResistanceLocked(cachedResistance ?? [])
            }
        } else {
            try? data.write(to: resistanceURL, options: .atomic)
        }
    }

    private func compactResistanceDiskLocked() {
        autoreleasepool {
            var all = readAllDiskResistanceLocked()
            if all.count > maxDiskResistanceSamples {
                all = Array(all.suffix(maxDiskResistanceSamples))
                rewriteResistanceLocked(all)
            }
        }
    }

    private func rewriteResistanceLocked(_ samples: [InternalResistanceSample]) {
        var out = Data()
        for sample in samples {
            if let encoded = try? compactEncoder.encode(sample) {
                out.append(encoded)
                out.append(0x0A)
            }
        }
        try? out.write(to: resistanceURL, options: .atomic)
    }
}
