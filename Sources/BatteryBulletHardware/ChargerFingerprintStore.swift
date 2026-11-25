import Foundation
import BatteryBulletCore

/// Deterministic USB-C / MagSafe charger fingerprinter, cable-throttle detector, and persistent store.
public final class ChargerFingerprintStore: @unchecked Sendable {
    private let lock = NSLock()
    private let storageURL: URL
    private var chargersBySignature: [String: ChargerFingerprint] = [:]
    private var loaded = false

    public init(storageURL: URL? = nil) {
        self.storageURL = storageURL ?? BatteryBulletPaths.appSupportDirectory.appendingPathComponent("chargers.json")
    }

    /// Observes a live telemetry snapshot, upserts the connected charger fingerprint, and persists updates.
    public func observe(snapshot: BatteryTelemetrySnapshot) -> ChargerFingerprint? {
        guard snapshot.isExternalConnected || snapshot.adapter.isConnected else { return nil }
        let adapter = snapshot.adapter
        let sig = Self.computeSignature(adapter: adapter)
        let negotiatedW = Self.computeNegotiatedWatts(adapter: adapter)
        let throttle = Self.evaluateCableThrottle(adapter: adapter)
        let lossPct = Self.computeEfficiencyLossPercent(powerFlow: snapshot.powerFlow)
        let now = snapshot.timestamp

        lock.lock()
        ensureLoadedLocked()

        var record: ChargerFingerprint
        var needsSave = false

        if var existing = chargersBySignature[sig] {
            let significantChange = existing.ratedWatts != adapter.ratedWatts
                || abs(existing.negotiatedVoltageV - adapter.negotiatedVoltageVolts) > 0.25
                || abs(existing.negotiatedCurrentA - adapter.negotiatedCurrentAmps) > 0.1
                || existing.isCableThrottled != throttle.isThrottled
                || abs(existing.efficiencyLossPercent - lossPct) >= 0.5
                || now.timeIntervalSince(existing.lastSeen) >= 60.0

            existing.ratedWatts = adapter.ratedWatts
            existing.negotiatedVoltageV = round2(adapter.negotiatedVoltageVolts)
            existing.negotiatedCurrentA = round2(adapter.negotiatedCurrentAmps)
            existing.negotiatedWatts = round2(negotiatedW)
            existing.isCableThrottled = throttle.isThrottled
            existing.throttleReason = throttle.reason
            existing.efficiencyLossPercent = lossPct
            existing.lastSeen = now
            record = existing
            chargersBySignature[sig] = record
            needsSave = significantChange
        } else {
            record = ChargerFingerprint(
                id: sig,
                signature: sig,
                customName: Self.defaultDisplayName(for: adapter),
                ratedWatts: adapter.ratedWatts,
                negotiatedVoltageV: round2(adapter.negotiatedVoltageVolts),
                negotiatedCurrentA: round2(adapter.negotiatedCurrentAmps),
                negotiatedWatts: round2(negotiatedW),
                isCableThrottled: throttle.isThrottled,
                throttleReason: throttle.reason,
                efficiencyLossPercent: lossPct,
                firstSeen: now,
                lastSeen: now,
                boundProfileID: nil
            )
            chargersBySignature[sig] = record
            needsSave = true
        }

        if needsSave {
            saveLocked()
        }
        lock.unlock()
        return record
    }

    public func allChargers() -> [ChargerFingerprint] {
        lock.lock()
        ensureLoadedLocked()
        let list = Array(chargersBySignature.values)
        lock.unlock()
        return list.sorted { $0.lastSeen > $1.lastSeen }
    }

    @discardableResult
    public func rename(signature: String, name: String) -> ChargerFingerprint? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        lock.lock()
        ensureLoadedLocked()
        guard var existing = chargersBySignature[signature] else {
            lock.unlock()
            return nil
        }
        existing.customName = trimmed
        chargersBySignature[signature] = existing
        saveLocked()
        lock.unlock()
        return existing
    }

    @discardableResult
    public func bindProfile(signature: String, profileID: UUID?) -> ChargerFingerprint? {
        lock.lock()
        ensureLoadedLocked()
        guard var existing = chargersBySignature[signature] else {
            lock.unlock()
            return nil
        }
        existing.boundProfileID = profileID
        chargersBySignature[signature] = existing
        saveLocked()
        lock.unlock()
        return existing
    }

    // MARK: - Pure Deterministic Logic (Unit-Testable)

    public static func computeSignature(adapter: AdapterPDMetrics) -> String {
        let desc = adapter.description.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        let pdos = adapter.pdoProfiles
            .sorted { $0.index < $1.index }
            .map { "\(Int(($0.maxVoltageVolts * 10).rounded()))dV:\(Int(($0.maxCurrentAmps * 100).rounded()))cA" }
            .joined(separator: ",")
        let canonical = "id=\(adapter.adapterID)|w=\(adapter.ratedWatts)|wl=\(adapter.isWireless ? 1 : 0)|desc=\(desc)|pdo=\(pdos)"
        let hash = fnv1a64Hex(canonical)
        let prefix = adapter.ratedWatts > 0 ? "pd-\(adapter.ratedWatts)w" : "ac"
        return "\(prefix)-\(hash)"
    }

    public static func computeNegotiatedWatts(adapter: AdapterPDMetrics) -> Double {
        if adapter.negotiatedVoltageVolts > 0 && adapter.negotiatedCurrentAmps > 0 {
            return adapter.negotiatedVoltageVolts * adapter.negotiatedCurrentAmps
        }
        if let active = adapter.pdoProfiles.first(where: { $0.isActive }) {
            return active.maxWatts
        }
        return Double(adapter.ratedWatts)
    }

    /// Flags throttled USB-C cables/ports:
    /// - Rated >= 60W yet negotiated voltage < 15V (typical non-e-marked or damaged USB-C cable)
    /// - Rated >= 45W yet negotiated wattage < 50% of rated watts
    public static func evaluateCableThrottle(adapter: AdapterPDMetrics) -> (isThrottled: Bool, reason: String?) {
        guard adapter.isConnected, !adapter.isWireless else { return (false, nil) }
        let rated = adapter.ratedWatts
        let negV = adapter.negotiatedVoltageVolts
        let negW = computeNegotiatedWatts(adapter: adapter)

        if rated >= 60 && negV > 0.1 && negV < 15.0 {
            return (
                true,
                "Negotiated \(Int(negV.rounded()))V on a \(rated)W PD adapter — cable may be damaged or unrated (expected 20V)."
            )
        }
        if rated >= 45 && negW > 0.1 && negW < Double(rated) * 0.50 {
            return (
                true,
                "Negotiated \(Int(negW.rounded()))W (<50% of \(rated)W rated) — USB-C cable or hub may be throttling power."
            )
        }
        return (false, nil)
    }

    public static func computeEfficiencyLossPercent(powerFlow: PowerFlowMetrics) -> Double {
        let wall = max(0, powerFlow.wallInputWatts)
        let loss = max(0, powerFlow.adapterEfficiencyLossWatts)
        guard wall > 0.5, loss > 0 else { return 0 }
        let pct = (loss / (wall + loss)) * 100.0
        return min(40.0, max(0.0, (pct * 10.0).rounded() / 10.0))
    }

    public static func defaultDisplayName(for adapter: AdapterPDMetrics) -> String {
        let desc = adapter.description.trimmingCharacters(in: .whitespacesAndNewlines)
        if desc.lowercased() == "pd charger" || desc.isEmpty {
            return adapter.ratedWatts > 0 ? "\(adapter.ratedWatts)W USB-C PD Charger" : "USB-C Power Adapter"
        }
        if adapter.ratedWatts > 0 && !desc.contains("\(adapter.ratedWatts)W") {
            return "\(adapter.ratedWatts)W \(desc)"
        }
        return desc
    }

    // MARK: - Persistence

    private func ensureLoadedLocked() {
        guard !loaded else { return }
        loaded = true
        guard let data = try? Data(contentsOf: storageURL) else { return }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        if let list = try? decoder.decode([ChargerFingerprint].self, from: data) {
            for item in list {
                chargersBySignature[item.signature] = item
            }
        }
    }

    private func saveLocked() {
        let dir = storageURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let list = Array(chargersBySignature.values).sorted { $0.lastSeen > $1.lastSeen }
        guard let data = try? encoder.encode(list) else { return }
        try? data.write(to: storageURL, options: .atomic)
    }

    private static func fnv1a64Hex(_ s: String) -> String {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for b in s.utf8 {
            hash ^= UInt64(b)
            hash = hash &* 0x0000_0100_0000_01b3
        }
        return String(format: "%016llx", hash)
    }

    private func round2(_ v: Double) -> Double {
        (v * 100.0).rounded() / 100.0
    }
}
