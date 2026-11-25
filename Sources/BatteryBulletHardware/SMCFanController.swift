import Foundation
import BatteryBulletCore

/// Safe AppleSMC Cool-Charge fan telemetry & manual RPM override controller (`F0Ac`/`F0Mn`/`F0Mx`/`F0md`/`F0Tg`).
public final class SMCFanController: @unchecked Sendable {
    public struct FanControlState: Sendable, Equatable {
        public let fanCount: Int
        public let rpmActual: Double
        public let rpmMin: Double
        public let rpmMax: Double
        public let targetRPM: Double
        public let isManualMode: Bool
        public let supportsManualControl: Bool

        public init(
            fanCount: Int = 0,
            rpmActual: Double = 0,
            rpmMin: Double = 0,
            rpmMax: Double = 0,
            targetRPM: Double = 0,
            isManualMode: Bool = false,
            supportsManualControl: Bool = false
        ) {
            self.fanCount = fanCount
            self.rpmActual = rpmActual
            self.rpmMin = rpmMin
            self.rpmMax = rpmMax
            self.targetRPM = targetRPM
            self.isManualMode = isManualMode
            self.supportsManualControl = supportsManualControl
        }
    }

    private let connection: SMCConnection

    public init(connection: SMCConnection = .shared) {
        self.connection = connection
    }

    /// Reads current fan telemetry and manual-override state (strictly read-only).
    public func readFanState() -> FanControlState {
        guard connection.isAvailable() else { return FanControlState() }

        let count: Int
        if case .success(let r) = connection.readKey("FNum"), let v = r.uint8Value {
            count = Int(v)
        } else {
            count = 0
        }
        guard count > 0 else { return FanControlState(fanCount: 0) }

        let actual = readRPMKey("F0Ac") ?? 0
        let minRPM = readRPMKey("F0Mn") ?? 0
        let maxRPM = readRPMKey("F0Mx") ?? 0
        let target = readRPMKey("F0Tg") ?? 0

        let mdProbe = connection.probeKey("F0md")
        let tgProbe = connection.probeKey("F0Tg")
        let supportsManual = mdProbe.exists && tgProbe.exists

        var isManual = false
        if case .success(let r) = connection.readKey("F0md"), let b = r.uint8Value {
            isManual = b != 0
        } else if case .success(let r) = connection.readKey("FS! "), let bits = r.uint16Value {
            isManual = bits != 0
        }

        return FanControlState(
            fanCount: count,
            rpmActual: actual.rounded(),
            rpmMin: minRPM.rounded(),
            rpmMax: maxRPM.rounded(),
            targetRPM: target.rounded(),
            isManualMode: isManual,
            supportsManualControl: supportsManual
        )
    }

    /// Enables manual fan mode (`F0md = 0x01`) and sets `F0Tg` strictly clamped to hardware `[rpmMin, rpmMax]`.
    public func setManualTargetRPM(_ rpm: Int) -> Result<String, Error> {
        let state = readFanState()
        guard state.fanCount > 0 else {
            return .failure(HardwareError.unsupportedOnThisHardware("This Mac has no controllable system fans (FNum=0)"))
        }
        guard state.supportsManualControl else {
            return .failure(HardwareError.unsupportedOnThisHardware("Manual fan control keys (F0md/F0Tg) unavailable"))
        }

        let clamped = Self.clampTargetRPM(rpm, minRPM: state.rpmMin, maxRPM: state.rpmMax)
        let fansToSet = min(state.fanCount, 4)

        for idx in 0..<fansToSet {
            let mdKey = "F\(idx)md"
            let tgKey = "F\(idx)Tg"

            if case .failure(let err) = connection.writeKey(mdKey, bytes: [0x01]) {
                return .failure(err)
            }

            let tgProbe = connection.probeKey(tgKey)
            let targetBytes: [UInt8]
            if tgProbe.dataType == "fpe2" || tgProbe.dataSize == 2 {
                targetBytes = Self.encodeFPE2(Double(clamped))
            } else {
                targetBytes = Self.encodeFloat32LE(Float(clamped))
            }

            if case .failure(let err) = connection.writeKey(tgKey, bytes: targetBytes) {
                // Best-effort restore auto mode if target write fails
                _ = connection.writeKey(mdKey, bytes: [0x00])
                return .failure(err)
            }
        }

        return .success("Cool-Charge fan override set to \(clamped) RPM across \(fansToSet) fan(s)")
    }

    /// Restores macOS automatic fan curve (`F<i>md = 0x00`) across all detected fans.
    public func restoreAutoFan() -> Result<String, Error> {
        let state = readFanState()
        guard state.fanCount > 0 else {
            return .success("No fans present (FNum=0)")
        }

        let fansToReset = min(state.fanCount, 4)
        var lastError: HardwareError?

        for idx in 0..<fansToReset {
            let mdKey = "F\(idx)md"
            if connection.probeKey(mdKey).exists {
                if case .failure(let err) = connection.writeKey(mdKey, bytes: [0x00]) {
                    lastError = err
                }
            }
        }

        if let err = lastError {
            return .failure(err)
        }
        if !state.supportsManualControl && connection.probeKey("FS! ").exists {
            if case .failure(let err) = connection.writeKey("FS! ", bytes: [0x00, 0x00]) {
                return .failure(err)
            }
        }

        return .success("Restored macOS automatic fan control (F0md=0x00)")
    }

    // MARK: - Pure Safety Helpers (Unit-Testable)

    public static func clampTargetRPM(_ requested: Int, minRPM: Double, maxRPM: Double) -> Int {
        let safeMin = max(1000, Int(minRPM.rounded()))
        let safeMax = maxRPM >= Double(safeMin) ? Int(maxRPM.rounded()) : max(safeMin, 6000)
        return min(safeMax, max(safeMin, requested))
    }

    public static func encodeFloat32LE(_ value: Float) -> [UInt8] {
        let bits = value.bitPattern
        return [
            UInt8(bits & 0xff),
            UInt8((bits >> 8) & 0xff),
            UInt8((bits >> 16) & 0xff),
            UInt8((bits >> 24) & 0xff)
        ]
    }

    public static func encodeFPE2(_ rpm: Double) -> [UInt8] {
        let scaled = UInt16(min(Double(UInt16.max), max(0, (rpm * 4.0).rounded())))
        return [UInt8((scaled >> 8) & 0xff), UInt8(scaled & 0xff)]
    }

    private func readRPMKey(_ key: String) -> Double? {
        guard case .success(let r) = connection.readKey(key),
              let v = r.numericValue,
              v.isFinite, v >= 0, v < 25_000 else {
            return nil
        }
        return v
    }
}
