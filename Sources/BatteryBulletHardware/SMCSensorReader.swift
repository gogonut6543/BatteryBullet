import Foundation
import BatteryBulletCore

/// Structured snapshot of all read-only AppleSMC sensors relevant to BatteryBullet.
public struct SMCSensorSnapshot: Sendable, Equatable {
    public var cellMillivolts: [Int]
    public var packVoltageMillivolts: Int?
    public var packCurrentMilliamps: Int?
    public var batteryTempC: Double?
    public var sensorTempsC: [String: Double]
    public var dcInWatts: Double?
    public var systemTotalWatts: Double?
    public var batteryRailWatts: Double?
    public var fan: FanMetrics
    public var hardwareChargeLimitPercent: Int?
    public var isAdapterDisabledCHIE: Bool?
    public var isAdapterDisabledCH0I: Bool?
    public var magSafeLEDState: MagSafeLEDMode?
    public var notChargingReasonCHNC: UInt64?

    public init(
        cellMillivolts: [Int] = [],
        packVoltageMillivolts: Int? = nil,
        packCurrentMilliamps: Int? = nil,
        batteryTempC: Double? = nil,
        sensorTempsC: [String: Double] = [:],
        dcInWatts: Double? = nil,
        systemTotalWatts: Double? = nil,
        batteryRailWatts: Double? = nil,
        fan: FanMetrics = FanMetrics(fanCount: 0, rpmActual: 0, rpmMin: 0, rpmMax: 0),
        hardwareChargeLimitPercent: Int? = nil,
        isAdapterDisabledCHIE: Bool? = nil,
        isAdapterDisabledCH0I: Bool? = nil,
        magSafeLEDState: MagSafeLEDMode? = nil,
        notChargingReasonCHNC: UInt64? = nil
    ) {
        self.cellMillivolts = cellMillivolts
        self.packVoltageMillivolts = packVoltageMillivolts
        self.packCurrentMilliamps = packCurrentMilliamps
        self.batteryTempC = batteryTempC
        self.sensorTempsC = sensorTempsC
        self.dcInWatts = dcInWatts
        self.systemTotalWatts = systemTotalWatts
        self.batteryRailWatts = batteryRailWatts
        self.fan = fan
        self.hardwareChargeLimitPercent = hardwareChargeLimitPercent
        self.isAdapterDisabledCHIE = isAdapterDisabledCHIE
        self.isAdapterDisabledCH0I = isAdapterDisabledCH0I
        self.magSafeLEDState = magSafeLEDState
        self.notChargingReasonCHNC = notChargingReasonCHNC
    }
}

/// Thread-safe AppleSMC sensor reader (strictly read-only).
public final class SMCSensorReader: @unchecked Sendable {
    private let connection: SMCConnection

    public init(connection: SMCConnection = .shared) {
        self.connection = connection
    }

    public func readAllSensors() -> SMCSensorSnapshot {
        var snap = SMCSensorSnapshot()
        guard connection.isAvailable() else { return snap }

        // 1. Individual battery cell voltages (BC1V .. BC4V, little-endian ui16 in mV on Apple Silicon)
        var cells: [Int] = []
        for key in ["BC1V", "BC2V", "BC3V", "BC4V"] {
            if case .success(let reading) = connection.readKey(key),
               let mv = decodeCellMillivolts(reading) {
                cells.append(mv)
            }
        }
        snap.cellMillivolts = cells

        // Pack voltage & current (B0AV / B0AC)
        if case .success(let r) = connection.readKey("B0AV"), let raw = r.uint16Value, raw > 1000 {
            snap.packVoltageMillivolts = Int(raw)
        }
        if case .success(let r) = connection.readKey("B0AC"), let raw = r.int16Value {
            snap.packCurrentMilliamps = Int(raw)
        }

        // 2. Battery thermal sensors (TB0T, TB1T, TB2T, TB3T in IEEE-754 flt °C; B0AT in 0.1K ui16)
        var temps: [String: Double] = [:]
        var primaryReadings: [Double] = []
        for key in ["TB0T", "TB1T", "TB2T", "TB3T"] {
            if case .success(let reading) = connection.readKey(key),
               let tempC = decodeTemperatureC(reading, isKelvinTenth: false) {
                let rounded = (tempC * 100.0).rounded() / 100.0
                temps[key] = rounded
                primaryReadings.append(rounded)
            }
        }
        if case .success(let reading) = connection.readKey("B0AT"),
           let tempC = decodeTemperatureC(reading, isKelvinTenth: true) {
            let rounded = (tempC * 100.0).rounded() / 100.0
            temps["B0AT"] = rounded
            if primaryReadings.isEmpty {
                primaryReadings.append(rounded)
            }
        }
        snap.sensorTempsC = temps
        if !primaryReadings.isEmpty {
            let avg = primaryReadings.reduce(0, +) / Double(primaryReadings.count)
            snap.batteryTempC = (avg * 100.0).rounded() / 100.0
        }

        // 3. Power rails (PDTR = DC-In, PSTR = System Total, PBAT = Battery; flt W)
        if case .success(let r) = connection.readKey("PDTR"), let w = r.numericValue, w.isFinite, w >= -5 && w <= 400 {
            snap.dcInWatts = max(0, w)
        }
        if case .success(let r) = connection.readKey("PSTR"), let w = r.numericValue, w.isFinite, w >= 0 && w <= 400 {
            snap.systemTotalWatts = w
        }
        if case .success(let r) = connection.readKey("PBAT"), let w = r.numericValue, w.isFinite, w >= -250 && w <= 250 {
            snap.batteryRailWatts = w
        }

        // 4. Fans (FNum, F0Ac, F0Mn, F0Mx; support multi-fan averaging if FNum > 1)
        snap.fan = readFanMetrics()

        // 5. Hardware charge status keys (CHLT, CHIE, CH0I, ACLC, CHNC)
        if case .success(let r) = connection.readKey("CHLT"), let first = r.uint8Value {
            let pct = Int(first)
            if (1...100).contains(pct) {
                snap.hardwareChargeLimitPercent = pct
            }
        }
        if case .success(let r) = connection.readKey("CHIE"), let v = r.uint8Value {
            snap.isAdapterDisabledCHIE = (v & 0x08) != 0
        }
        if case .success(let r) = connection.readKey("CH0I"), let v = r.uint8Value {
            snap.isAdapterDisabledCH0I = v != 0
        }
        if case .success(let r) = connection.readKey("ACLC"), let v = r.uint8Value {
            snap.magSafeLEDState = Self.decodeACLCByte(v)
        }
        if case .success(let r) = connection.readKey("CHNC") {
            if let v64 = r.uint64Value {
                snap.notChargingReasonCHNC = v64
            } else if let v32 = r.uint32Value {
                snap.notChargingReasonCHNC = UInt64(v32)
            }
        }

        return snap
    }

    public func readFanMetrics() -> FanMetrics {
        let count: Int
        if case .success(let r) = connection.readKey("FNum"), let v = r.uint8Value {
            count = Int(v)
        } else {
            count = 0
        }
        guard count > 0 else {
            return FanMetrics(fanCount: 0, rpmActual: 0, rpmMin: 0, rpmMax: 0)
        }

        var actuals: [Double] = []
        var mins: [Double] = []
        var maxs: [Double] = []
        for idx in 0..<min(count, 4) {
            if case .success(let r) = connection.readKey("F\(idx)Ac"), let v = r.numericValue, v >= 0, v < 25_000 {
                actuals.append(v)
            }
            if case .success(let r) = connection.readKey("F\(idx)Mn"), let v = r.numericValue, v >= 0, v < 25_000 {
                mins.append(v)
            }
            if case .success(let r) = connection.readKey("F\(idx)Mx"), let v = r.numericValue, v >= 0, v < 25_000 {
                maxs.append(v)
            }
        }

        let rpmActual = actuals.isEmpty ? 0 : (actuals.reduce(0, +) / Double(actuals.count))
        let rpmMin = mins.isEmpty ? 0 : (mins.reduce(0, +) / Double(mins.count))
        let rpmMax = maxs.isEmpty ? 0 : (maxs.reduce(0, +) / Double(maxs.count))
        return FanMetrics(
            fanCount: count,
            rpmActual: rpmActual.rounded(),
            rpmMin: rpmMin.rounded(),
            rpmMax: rpmMax.rounded()
        )
    }

    public static func decodeACLCByte(_ byte: UInt8) -> MagSafeLEDMode {
        switch byte {
        case 0x00: return .auto
        case 0x01: return .off
        case 0x03: return .green
        case 0x04: return .amber
        default: return .auto
        }
    }

    private func decodeCellMillivolts(_ reading: SMCKeyReading) -> Int? {
        if reading.dataType == "flt ", let f = reading.floatValue {
            // Some SMC variants report Volts as float, others mV as float
            let mv = f < 20.0 ? Int((f * 1000.0).rounded()) : Int(f.rounded())
            return (2000...5000).contains(mv) ? mv : nil
        }
        guard let raw = reading.uint16Value else { return nil }
        let mv = Int(raw)
        return (2000...5000).contains(mv) ? mv : nil
    }

    private func decodeTemperatureC(_ reading: SMCKeyReading, isKelvinTenth: Bool) -> Double? {
        let tempC: Double?
        if isKelvinTenth && (reading.dataType == "ui16" || reading.bytes.count == 2) {
            if let raw = reading.uint16Value, raw > 2000, raw < 4000 {
                tempC = Double(raw) * 0.1 - 273.15
            } else {
                tempC = nil
            }
        } else if reading.dataType == "flt " {
            tempC = reading.floatValue
        } else if reading.dataType == "sp78" {
            tempC = reading.numericValue
        } else if let raw = reading.uint16Value, raw > 2000, raw < 4000 {
            tempC = Double(raw) * 0.1 - 273.15
        } else {
            tempC = reading.numericValue
        }

        guard let c = tempC, c.isFinite, c > -20.0, c < 110.0 else {
            return nil
        }
        return c
    }
}
