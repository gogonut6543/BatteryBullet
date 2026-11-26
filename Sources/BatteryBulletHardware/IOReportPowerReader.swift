import Foundation
import CSMCKit
import BatteryBulletCore

/// Reads live Apple Silicon power rail breakdown (CPU / GPU / ANE / DRAM / Other Watts)
/// via `/usr/lib/libIOReport.dylib` (`Energy Model`) with automatic AppleSMC (`PHPC`/`PMVR`/`PSTR`) fusion & fallback.
public final class IOReportPowerReader: @unchecked Sendable {
    private let connection: SMCConnection
    private let lock = NSLock()
    private var session: BBIOReportSessionRef?
    private var attemptedCreate = false

    public init(connection: SMCConnection = .shared) {
        self.connection = connection
    }

    deinit {
        if let s = session {
            bb_ioreport_destroy(s)
        }
    }

    /// Samples real-time power rails using the persistent IOReport subscription with zero blocking on steady-state polls.
    /// When `allowColdSeed` is true and no prior sample exists yet (e.g., first CLI call), uses a short 60ms seed window;
    /// all subsequent calls compute `prevSample -> currSample` with zero sleep.
    public func readPowerRails(systemTotalWatts: Double? = nil, allowColdSeed: Bool = true) -> PowerRailBreakdown {
        autoreleasepool {
            let iorSample = sampleIOReport(coldWaitMs: allowColdSeed ? 60 : 0)
            let smcPHPC = readSMCWatts("PHPC")
            let smcPMVR = readSMCWatts("PMVR")
            let smcPSTR = readSMCWatts("PSTR")

            return Self.fusePowerRails(
                iorValid: iorSample?.valid ?? false,
                iorCPU: iorSample?.cpuWatts ?? 0,
                iorGPU: iorSample?.gpuWatts ?? 0,
                iorANE: iorSample?.aneWatts ?? 0,
                iorDRAM: iorSample?.dramWatts ?? 0,
                hasLiveCPU: iorSample?.hasLiveCPU ?? false,
                hasLiveGPU: iorSample?.hasLiveGPU ?? false,
                hasLiveANE: iorSample?.hasLiveANE ?? false,
                hasLiveDRAM: iorSample?.hasLiveDRAM ?? false,
                cumDramRatio: iorSample?.cumulativeDramRatio ?? 0.11,
                cumAneRatio: iorSample?.cumulativeAneRatio ?? 0.01,
                smcPHPC: smcPHPC,
                smcPMVR: smcPMVR,
                smcPSTR: smcPSTR,
                systemTotalWatts: systemTotalWatts
            )
        }
    }

    /// Pure unit-conversion helper for IOReport energy counters (`nJ`, `uJ`, `mJ`, `J`).
    public static func convertEnergyToWatts(value: Int64, unit: String, elapsedSeconds: Double) -> Double {
        guard value > 0, elapsedSeconds > 0.001 else { return 0 }
        let scale: Double
        switch unit {
        case "nJ": scale = 1e-9
        case "uJ": scale = 1e-6
        case "mJ": scale = 1e-3
        case "J": scale = 1.0
        default: scale = 1e-3
        }
        let w = (Double(value) * scale) / elapsedSeconds
        return w.isFinite ? max(0, w) : 0
    }

    /// Pure deterministic rail fusion combining live IOReport channels with SMC `PHPC`/`PMVR`/`PSTR` rails.
    public static func fusePowerRails(
        iorValid: Bool,
        iorCPU: Double,
        iorGPU: Double,
        iorANE: Double,
        iorDRAM: Double,
        hasLiveCPU: Bool,
        hasLiveGPU: Bool,
        hasLiveANE: Bool,
        hasLiveDRAM: Bool,
        cumDramRatio: Double = 0.11,
        cumAneRatio: Double = 0.01,
        smcPHPC: Double? = nil,
        smcPMVR: Double? = nil,
        smcPSTR: Double? = nil,
        systemTotalWatts: Double? = nil,
        timestamp: Date = Date()
    ) -> PowerRailBreakdown {
        let validPstr = smcPSTR.flatMap { ($0.isFinite && $0 > 0 && $0 < 400) ? $0 : nil }
        let validPhpc = smcPHPC.flatMap { ($0.isFinite && $0 > 0 && $0 < 300) ? $0 : nil }
        let validPmvr = smcPMVR.flatMap { ($0.isFinite && $0 > 0 && $0 < 350) ? $0 : nil }
        let validSys = systemTotalWatts.flatMap { ($0.isFinite && $0 > 0 && $0 < 400) ? $0 : nil }

        // Case 1: Full live IOReport Energy Model (CPU + GPU + ANE + DRAM all reporting fresh deltas)
        if iorValid && hasLiveCPU {
            let cpu = max(0, iorCPU)
            let gpu = max(0, iorGPU)
            let ane = max(0, iorANE)
            let dram = max(0, iorDRAM)
            let siliconSum = cpu + gpu + ane + dram
            let total = max(validPstr ?? validSys ?? validPmvr ?? siliconSum, siliconSum)
            let other = max(0, total - siliconSum)
            return PowerRailBreakdown(
                cpuWatts: round2(cpu),
                gpuWatts: round2(gpu),
                aneWatts: round2(ane),
                dramWatts: round2(dram),
                otherWatts: round2(other),
                totalWatts: round2(total),
                source: "IOReport Energy Model",
                timestamp: timestamp
            )
        }

        // Case 2: Hybrid IOReport (e.g. live nanosecond GPU Energy on M5) + AppleSMC PHPC/PMVR/PSTR rails
        let gpu = (iorValid && hasLiveGPU) ? max(0, iorGPU) : 0.0
        let total = max(validPstr ?? 0, validSys ?? 0, validPmvr ?? 0, validPhpc ?? 0, gpu)
        if total > 0.05 {
            let packageWatts: Double = {
                if let phpc = validPhpc {
                    return min(total, max(phpc, gpu))
                }
                if let pmvr = validPmvr {
                    return min(total, max(pmvr * 0.70, gpu))
                }
                return min(total, max(total * 0.58, gpu))
            }()

            let nonGpuPackage = max(0, packageWatts - gpu)
            let clampedDramRatio = min(0.22, max(0.06, cumDramRatio))
            let clampedAneRatio = min(0.05, max(0.0, cumAneRatio))

            let dram = (iorValid && hasLiveDRAM)
                ? max(0, iorDRAM)
                : min(3.8, nonGpuPackage * clampedDramRatio)
            let ane = (iorValid && hasLiveANE)
                ? max(0, iorANE)
                : min(1.5, nonGpuPackage * clampedAneRatio)
            let cpu = max(0, nonGpuPackage - dram - ane)
            let siliconSum = cpu + gpu + ane + dram
            let finalTotal = max(total, siliconSum)
            let other = max(0, finalTotal - siliconSum)

            let source: String
            if iorValid && hasLiveGPU && (validPhpc != nil || validPstr != nil) {
                source = "IOReport + SMC (PHPC/PSTR)"
            } else if iorValid && hasLiveGPU {
                source = "IOReport GPU + Telemetry"
            } else {
                source = "SMC Power Rails"
            }

            return PowerRailBreakdown(
                cpuWatts: round2(cpu),
                gpuWatts: round2(gpu),
                aneWatts: round2(ane),
                dramWatts: round2(dram),
                otherWatts: round2(other),
                totalWatts: round2(finalTotal),
                source: source,
                timestamp: timestamp
            )
        }

        return PowerRailBreakdown(source: "Unavailable", timestamp: timestamp)
    }

    // MARK: - Private

    private func sampleIOReport(coldWaitMs: UInt32) -> BBIOReportEnergySample? {
        lock.lock()
        if !attemptedCreate {
            attemptedCreate = true
            session = bb_ioreport_create()
        }
        let s = session
        lock.unlock()

        guard let s else { return nil }
        var sample = BBIOReportEnergySample()
        guard bb_ioreport_sample_delta(s, coldWaitMs, &sample), sample.valid else {
            return nil
        }
        return sample
    }

    private func readSMCWatts(_ key: String) -> Double? {
        guard case .success(let reading) = connection.readKey(key),
              let w = reading.numericValue,
              w.isFinite, w > 0.0, w < 400.0 else {
            return nil
        }
        return w
    }

    private static func round2(_ v: Double) -> Double {
        (v * 100.0).rounded() / 100.0
    }
}
