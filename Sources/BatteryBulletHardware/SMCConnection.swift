import Foundation
import IOKit
import CSMCKit

/// Raw decoded AppleSMC key value.
public struct SMCKeyReading: Sendable, Equatable {
    public let key: String
    public let dataType: String
    public let dataSize: Int
    public let dataAttributes: UInt8
    public let bytes: [UInt8]

    public init(key: String, dataType: String, dataSize: Int, dataAttributes: UInt8, bytes: [UInt8]) {
        self.key = key
        self.dataType = dataType
        self.dataSize = dataSize
        self.dataAttributes = dataAttributes
        self.bytes = bytes
    }

    /// Decode unsigned 8-bit integer.
    public var uint8Value: UInt8? {
        guard !bytes.isEmpty else { return nil }
        return bytes[0]
    }

    /// Decode unsigned 16-bit integer (little-endian on Apple Silicon, big-endian on Intel).
    public var uint16Value: UInt16? {
        guard bytes.count >= 2 else { return nil }
        #if arch(arm64)
        return UInt16(bytes[0]) | (UInt16(bytes[1]) << 8)
        #else
        return (UInt16(bytes[0]) << 8) | UInt16(bytes[1])
        #endif
    }

    /// Decode signed 16-bit integer (little-endian on Apple Silicon, big-endian on Intel).
    public var int16Value: Int16? {
        guard let raw = uint16Value else { return nil }
        return Int16(bitPattern: raw)
    }

    /// Decode unsigned 32-bit integer (little-endian on Apple Silicon, big-endian on Intel).
    public var uint32Value: UInt32? {
        guard bytes.count >= 4 else { return nil }
        #if arch(arm64)
        return UInt32(bytes[0])
            | (UInt32(bytes[1]) << 8)
            | (UInt32(bytes[2]) << 16)
            | (UInt32(bytes[3]) << 24)
        #else
        return (UInt32(bytes[0]) << 24)
            | (UInt32(bytes[1]) << 16)
            | (UInt32(bytes[2]) << 8)
            | UInt32(bytes[3])
        #endif
    }

    /// Decode unsigned 64-bit integer (little-endian on Apple Silicon, big-endian on Intel).
    public var uint64Value: UInt64? {
        guard bytes.count >= 8 else { return nil }
        #if arch(arm64)
        var v: UInt64 = 0
        for i in 0..<8 {
            v |= UInt64(bytes[i]) << (UInt64(i) * 8)
        }
        return v
        #else
        var v: UInt64 = 0
        for i in 0..<8 {
            v = (v << 8) | UInt64(bytes[i])
        }
        return v
        #endif
    }

    /// Decode IEEE-754 little-endian 32-bit float (`flt `).
    public var floatValue: Double? {
        guard bytes.count >= 4 else { return nil }
        let bits = UInt32(bytes[0])
            | (UInt32(bytes[1]) << 8)
            | (UInt32(bytes[2]) << 16)
            | (UInt32(bytes[3]) << 24)
        let f = Float(bitPattern: bits)
        guard f.isFinite else { return nil }
        return Double(f)
    }

    /// Decode numeric value automatically based on SMC dataType (`flt `, `sp78`, `fpe2`, `ui8 `, `si8 `, `ui16`, `si16`, `ui32`).
    public var numericValue: Double? {
        switch dataType {
        case "flt ":
            return floatValue
        case "sp78":
            guard bytes.count >= 2 else { return nil }
            let raw = Int16(bitPattern: (UInt16(bytes[0]) << 8) | UInt16(bytes[1]))
            return Double(raw) / 256.0
        case "fpe2":
            guard bytes.count >= 2 else { return nil }
            let raw = (UInt16(bytes[0]) << 8) | UInt16(bytes[1])
            return Double(raw) / 4.0
        case "ui8 ", "flag":
            return uint8Value.map(Double.init)
        case "si8 ":
            return uint8Value.map { Double(Int8(bitPattern: $0)) }
        case "ui16":
            return uint16Value.map(Double.init)
        case "si16":
            return int16Value.map(Double.init)
        case "ui32":
            return uint32Value.map(Double.init)
        case "si32":
            return uint32Value.map { Double(Int32(bitPattern: $0)) }
        default:
            if bytes.count == 4 { return floatValue }
            if bytes.count == 2 { return uint16Value.map(Double.init) }
            if bytes.count == 1 { return uint8Value.map(Double.init) }
            return nil
        }
    }
}

public struct SMCKeyProbeResult: Sendable, Equatable {
    public let key: String
    public let exists: Bool
    public let privilegeDenied: Bool
    public let dataSize: Int
    public let dataType: String
    public let dataAttributes: UInt8
    public let infoKernReturn: Int32
    public let infoSmcResult: Int8
    public let readKernReturn: Int32
    public let readSmcResult: Int8

    public var isReadableNow: Bool {
        exists && !privilegeDenied && readKernReturn == 0 && readSmcResult == 0
    }
}

/// Thread-safe AppleSMC IOKit connection wrapper.
public final class SMCConnection: @unchecked Sendable {
    public static let shared = SMCConnection()

    private let lock = NSLock()
    private var conn: io_connect_t = 0

    public init() {}

    deinit {
        close()
    }

    private func ensureOpenLocked() -> io_connect_t? {
        if conn != 0 { return conn }
        var newConn: io_connect_t = 0
        let kr = bb_smc_open(&newConn)
        guard kr == kIOReturnSuccess, newConn != 0 else { return nil }
        conn = newConn
        return conn
    }

    public func isAvailable() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return ensureOpenLocked() != nil
    }

    public func close() {
        lock.lock()
        defer { lock.unlock() }
        if conn != 0 {
            bb_smc_close(conn)
            conn = 0
        }
    }

    public func probeKey(_ key: String) -> SMCKeyProbeResult {
        lock.lock()
        defer { lock.unlock() }
        guard key.utf8.count == 4, let c = ensureOpenLocked() else {
            return SMCKeyProbeResult(
                key: key, exists: false, privilegeDenied: false, dataSize: 0,
                dataType: "", dataAttributes: 0, infoKernReturn: kIOReturnNotOpen,
                infoSmcResult: -1, readKernReturn: kIOReturnNotOpen, readSmcResult: -1
            )
        }
        var raw = BBSMCKeyProbe()
        key.withCString { ptr in
            bb_smc_probe_key(c, ptr, &raw)
        }
        let typeStr = withUnsafeBytes(of: raw.dataType) { buf -> String in
            let chars = buf.prefix(4).map { UInt8($0) }
            return String(bytes: chars, encoding: .ascii) ?? ""
        }
        return SMCKeyProbeResult(
            key: key,
            exists: raw.exists,
            privilegeDenied: raw.privilegeDenied,
            dataSize: Int(raw.dataSize),
            dataType: typeStr,
            dataAttributes: raw.dataAttributes,
            infoKernReturn: raw.infoKernReturn,
            infoSmcResult: raw.infoSmcResult,
            readKernReturn: raw.readKernReturn,
            readSmcResult: raw.readSmcResult
        )
    }

    public func readKey(_ key: String) -> Result<SMCKeyReading, HardwareError> {
        lock.lock()
        defer { lock.unlock() }
        guard key.utf8.count == 4 else {
            return .failure(.unsupportedOnThisHardware("Invalid SMC key '\(key)'"))
        }
        guard let c = ensureOpenLocked() else {
            return .failure(.smcUnavailable)
        }
        var res = BBSMCReadResult()
        let ok = key.withCString { ptr in
            bb_smc_read_key(c, ptr, &res)
        }
        if !ok {
            if res.kernReturn == HardwareError.kIOReturnNotPrivilegedCode {
                return .failure(.notPrivileged("SMC key '\(key)' read denied (\(HardwareError.formatIOReturn(res.kernReturn)))"))
            }
            return .failure(.unsupportedOnThisHardware("SMC key '\(key)' unreadable (kr=\(HardwareError.formatIOReturn(res.kernReturn)), smc=\(res.smcResult))"))
        }
        let typeStr = withUnsafeBytes(of: res.dataType) { buf -> String in
            let chars = buf.prefix(4).map { UInt8($0) }
            return String(bytes: chars, encoding: .ascii) ?? ""
        }
        let size = min(Int(res.dataSize), 32)
        let bytes = withUnsafeBytes(of: res.bytes) { buf in
            Array(buf.prefix(size))
        }
        return .success(SMCKeyReading(
            key: key,
            dataType: typeStr,
            dataSize: size,
            dataAttributes: res.dataAttributes,
            bytes: bytes
        ))
    }

    public func writeKey(_ key: String, bytes: [UInt8]) -> Result<Void, HardwareError> {
        lock.lock()
        defer { lock.unlock() }
        guard key.utf8.count == 4, !bytes.isEmpty, bytes.count <= 32 else {
            return .failure(.writeFailed("Invalid SMC write arguments for '\(key)'"))
        }
        guard let c = ensureOpenLocked() else {
            return .failure(.smcUnavailable)
        }
        var smcResult: Int8 = 0
        let kr: kern_return_t = key.withCString { keyPtr in
            bytes.withUnsafeBufferPointer { buf in
                bb_smc_write_key(c, keyPtr, buf.baseAddress, UInt32(bytes.count), &smcResult)
            }
        }
        if kr == HardwareError.kIOReturnNotPrivilegedCode {
            return .failure(.notPrivileged("SMC write to '\(key)' requires root (\(HardwareError.formatIOReturn(kr)))"))
        }
        if kr != kIOReturnSuccess {
            return .failure(.writeFailed("SMC write to '\(key)' returned kr=\(HardwareError.formatIOReturn(kr))"))
        }
        if smcResult != 0 {
            return .failure(.writeFailed("SMC write to '\(key)' rejected by SMC (result=0x\(String(format: "%02x", UInt8(bitPattern: smcResult))))"))
        }
        return .success(())
    }
}
