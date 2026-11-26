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

/// Thread-safe AppleSMC IOKit connection wrapper with in-memory KeyInfo cache.
public final class SMCConnection: @unchecked Sendable {
    public static let shared = SMCConnection()

    private struct CachedKeyInfo {
        let exists: Bool
        let dataSize: UInt32
        let dataTypeBytes: (CChar, CChar, CChar, CChar, CChar)
        let dataType: String
        let dataAttributes: UInt8
    }

    private let lock = NSLock()
    private var conn: io_connect_t = 0
    private var keyInfoCache: [String: CachedKeyInfo] = [:]

    public init() {}

    deinit {
        close()
    }

    /// Number of SMC keys currently cached in the KeyInfo table (skips kSMCGetKeyInfo round-trips).
    public var cachedKeyInfoCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return keyInfoCache.count
    }

    public func clearKeyInfoCache() {
        lock.lock()
        keyInfoCache.removeAll()
        lock.unlock()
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
        keyInfoCache.removeAll()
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
        // Populate KeyInfo cache on definitive probe result
        if raw.exists && !raw.privilegeDenied && raw.dataSize > 0 && raw.dataSize <= 32 {
            keyInfoCache[key] = CachedKeyInfo(
                exists: true,
                dataSize: raw.dataSize,
                dataTypeBytes: raw.dataType,
                dataType: typeStr,
                dataAttributes: raw.dataAttributes
            )
        } else if !raw.exists && raw.infoKernReturn == kIOReturnSuccess {
            keyInfoCache[key] = CachedKeyInfo(
                exists: false,
                dataSize: 0,
                dataTypeBytes: (0, 0, 0, 0, 0),
                dataType: "",
                dataAttributes: 0
            )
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

        // Fast path: resolve cached KeyInfo so readKey executes ONE kernel call instead of TWO
        let info: CachedKeyInfo
        if let cached = keyInfoCache[key] {
            if !cached.exists {
                return .failure(.unsupportedOnThisHardware("SMC key '\(key)' absent (cached)"))
            }
            info = cached
        } else {
            var sz: UInt32 = 0
            var rawType: (CChar, CChar, CChar, CChar, CChar) = (0, 0, 0, 0, 0)
            var attr: UInt8 = 0
            var krInfo: Int32 = 0
            let exists: Bool = key.withCString { ptr in
                withUnsafeMutableBytes(of: &rawType) { typeBuf in
                    let charPtr = typeBuf.bindMemory(to: CChar.self).baseAddress
                    return bb_smc_key_exists(c, ptr, &sz, charPtr, &attr, &krInfo)
                }
            }
            if !exists {
                if krInfo == HardwareError.kIOReturnNotPrivilegedCode {
                    return .failure(.notPrivileged("SMC key '\(key)' info denied (\(HardwareError.formatIOReturn(krInfo)))"))
                }
                if krInfo == kIOReturnSuccess {
                    keyInfoCache[key] = CachedKeyInfo(
                        exists: false,
                        dataSize: 0,
                        dataTypeBytes: (0, 0, 0, 0, 0),
                        dataType: "",
                        dataAttributes: 0
                    )
                }
                return .failure(.unsupportedOnThisHardware("SMC key '\(key)' absent (kr=\(HardwareError.formatIOReturn(krInfo)))"))
            }
            guard sz > 0 && sz <= 32 else {
                return .failure(.unsupportedOnThisHardware("SMC key '\(key)' invalid size \(sz)"))
            }
            let typeStr = withUnsafeBytes(of: rawType) { buf -> String in
                let chars = buf.prefix(4).map { UInt8($0) }
                return String(bytes: chars, encoding: .ascii) ?? ""
            }
            let newInfo = CachedKeyInfo(
                exists: true,
                dataSize: sz,
                dataTypeBytes: rawType,
                dataType: typeStr,
                dataAttributes: attr
            )
            keyInfoCache[key] = newInfo
            info = newInfo
        }

        var res = BBSMCReadResult()
        var dtype = info.dataTypeBytes
        let ok: Bool = key.withCString { ptr in
            withUnsafeBytes(of: &dtype) { typeBuf in
                let charPtr = typeBuf.bindMemory(to: CChar.self).baseAddress
                return bb_smc_read_key_with_info(c, ptr, info.dataSize, charPtr, info.dataAttributes, &res)
            }
        }
        if !ok {
            if res.kernReturn == HardwareError.kIOReturnNotPrivilegedCode {
                return .failure(.notPrivileged("SMC key '\(key)' read denied (\(HardwareError.formatIOReturn(res.kernReturn)))"))
            }
            return .failure(.unsupportedOnThisHardware("SMC key '\(key)' unreadable (kr=\(HardwareError.formatIOReturn(res.kernReturn)), smc=\(res.smcResult))"))
        }
        let size = min(Int(res.dataSize), 32)
        let bytes = withUnsafeBytes(of: res.bytes) { buf in
            Array(buf.prefix(size))
        }
        return .success(SMCKeyReading(
            key: key,
            dataType: info.dataType,
            dataSize: size,
            dataAttributes: info.dataAttributes,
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
