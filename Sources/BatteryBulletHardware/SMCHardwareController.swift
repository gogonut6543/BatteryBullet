import Foundation
import Darwin
import BatteryBulletCore

/// Multi-generation adaptive AppleSMC controller supporting M1–M5 and Intel Macs.
public final class SMCHardwareController: @unchecked Sendable {
    private let connection: SMCConnection
    private let lock = NSLock()
    private var cachedCapabilities: SMCCapabilities?
    private var probedKeySizes: [String: Int] = [:]

    /// macOS's own charge limiter, used when no SMC charge-inhibit key is usable (macOS 27).
    public let nativeLimit: NativeLimiting

    public init() {
        self.connection = .shared
        self.nativeLimit = NativeChargeLimit.shared
    }

    public init(connection: SMCConnection, nativeLimit: NativeLimiting = NativeChargeLimit.shared) {
        self.connection = connection
        self.nativeLimit = nativeLimit
    }

    public func capabilities() -> SMCCapabilities {
        lock.lock()
        if let cached = cachedCapabilities {
            lock.unlock()
            return cached
        }
        lock.unlock()

        let caps = probeCapabilities()
        lock.lock()
        cachedCapabilities = caps
        lock.unlock()
        return caps
    }

    /// Re-probes AppleSMC hardware keys (strictly read-only).
    public func refreshCapabilities() -> SMCCapabilities {
        let caps = probeCapabilities()
        lock.lock()
        cachedCapabilities = caps
        lock.unlock()
        return caps
    }

    public func setChargingInhibited(_ inhibited: Bool) -> Result<String, Error> {
        let caps = capabilities()
        switch caps.chargeInhibitBackend {
        case .chte:
            let bytes: [UInt8] = inhibited ? [0x01, 0x00, 0x00, 0x00] : [0x00, 0x00, 0x00, 0x00]
            return writeAndDescribe(key: "CHTE", bytes: bytes, label: "CHTE charging \(inhibited ? "inhibited" : "enabled")")

        case .ch0bCh0c:
            let val: UInt8 = inhibited ? 0x02 : 0x00
            switch connection.writeKey("CH0B", bytes: [val]) {
            case .failure(let err): return .failure(err)
            case .success: break
            }
            switch connection.writeKey("CH0C", bytes: [val]) {
            case .failure(let err): return .failure(err)
            case .success:
                return .success("CH0B+CH0C charging \(inhibited ? "inhibited (0x02)" : "enabled (0x00)")")
            }

        case .ch0j:
            let size = max(1, min(4, keySize(for: "CH0J", defaultSize: 1)))
            var bytes = [UInt8](repeating: 0, count: size)
            bytes[0] = inhibited ? 0x01 : 0x00
            let res = writeAndDescribe(key: "CH0J", bytes: bytes, label: "CH0J charging \(inhibited ? "inhibited" : "enabled")")
            if case .failure(let err) = res,
               case HardwareError.writeFailed = err,
               caps.detectedSMCKeys.contains("CHLS") {
                let lsSize = max(1, min(4, keySize(for: "CHLS", defaultSize: 1)))
                var lsBytes = [UInt8](repeating: 0, count: lsSize)
                lsBytes[0] = inhibited ? 0x01 : 0x00
                return writeAndDescribe(key: "CHLS", bytes: lsBytes, label: "CHLS fallback charging \(inhibited ? "inhibited" : "enabled")")
            }
            return res

        case .chls:
            let size = max(1, min(4, keySize(for: "CHLS", defaultSize: 1)))
            var bytes = [UInt8](repeating: 0, count: size)
            bytes[0] = inhibited ? 0x01 : 0x00
            return writeAndDescribe(key: "CHLS", bytes: bytes, label: "CHLS charging \(inhibited ? "inhibited" : "enabled")")

        case .chieFallback:
            let val: UInt8 = inhibited ? 0x08 : 0x00
            return writeAndDescribe(key: "CHIE", bytes: [val], label: "CHIE fallback adapter \(inhibited ? "isolated (0x08)" : "connected (0x00)")")

        case .nativeLimit:
            // There is no on/off switch here: macOS holds a target percentage instead.
            return .failure(HardwareError.unsupportedOnThisHardware(
                "Charging is held by the macOS charge limit on this Mac; set a target with nativeLimit.apply(target:)"))

        case .unavailable:
            return .failure(HardwareError.unsupportedOnThisHardware("No supported charge-inhibit SMC key detected on \(caps.chipModel)"))
        }
    }

    public func setAdapterDisabled(_ disabled: Bool) -> Result<String, Error> {
        let caps = capabilities()
        switch caps.dischargeBackend {
        case .chie:
            let val: UInt8 = disabled ? 0x08 : 0x00
            return writeAndDescribe(key: "CHIE", bytes: [val], label: "CHIE adapter \(disabled ? "disabled/active-discharge (0x08)" : "enabled (0x00)")")

        case .ch0i:
            let val: UInt8 = disabled ? 0x01 : 0x00
            return writeAndDescribe(key: "CH0I", bytes: [val], label: "CH0I adapter \(disabled ? "disabled/active-discharge (0x01)" : "enabled (0x00)")")

        case .unavailable:
            return .failure(HardwareError.unsupportedOnThisHardware("No supported adapter-disable SMC key (CHIE/CH0I) detected on \(caps.chipModel)"))
        }
    }

    public func setMagSafeLED(_ mode: MagSafeLEDMode, isCharging: Bool, isHolding: Bool, isDischarging: Bool) -> Result<String, Error> {
        let caps = capabilities()
        guard caps.supportsMagSafeLED else {
            return .failure(HardwareError.unsupportedOnThisHardware("ACLC MagSafe LED key not available on \(caps.chipModel)"))
        }

        let targetByte: UInt8
        let modeDesc: String
        switch mode {
        case .auto:
            targetByte = 0x00
            modeDesc = "auto (0x00)"
        case .off:
            targetByte = 0x01
            modeDesc = "off (0x01)"
        case .green:
            targetByte = 0x03
            modeDesc = "green (0x03)"
        case .amber:
            targetByte = 0x04
            modeDesc = "amber (0x04)"
        case .syncState:
            if isDischarging {
                targetByte = 0x01
                modeDesc = "sync->off/discharging (0x01)"
            } else if isCharging {
                targetByte = 0x04
                modeDesc = "sync->amber/charging (0x04)"
            } else if isHolding {
                targetByte = 0x03
                modeDesc = "sync->green/holding (0x03)"
            } else {
                targetByte = 0x00
                modeDesc = "sync->auto (0x00)"
            }
        }

        return writeAndDescribe(key: "ACLC", bytes: [targetByte], label: "ACLC MagSafe LED set to \(modeDesc)")
    }

    public func readChargingInhibited() -> Bool? {
        let caps = capabilities()
        switch caps.chargeInhibitBackend {
        case .chte:
            if case .success(let r) = connection.readKey("CHTE"), let b = r.uint8Value {
                return b != 0
            }
        case .ch0bCh0c:
            if case .success(let r) = connection.readKey("CH0B"), let b = r.uint8Value {
                return b != 0
            }
            if case .success(let r) = connection.readKey("CH0C"), let b = r.uint8Value {
                return b != 0
            }
        case .ch0j:
            if case .success(let r) = connection.readKey("CH0J"), let b = r.uint8Value {
                return b != 0
            }
        case .chls:
            if case .success(let r) = connection.readKey("CHLS"), let b = r.uint8Value {
                return b != 0
            }
        case .chieFallback:
            if case .success(let r) = connection.readKey("CHIE"), let b = r.uint8Value {
                return (b & 0x08) != 0
            }
        case .nativeLimit, .unavailable:
            break
        }

        // Unprivileged fallback: CHNC bitmask exposes live software/policy charge inhibit state read-only!
        if case .success(let r) = connection.readKey("CHNC") {
            let mask = r.uint64Value ?? r.uint32Value.map(UInt64.init) ?? 0
            if mask != 0 {
                // 0x01000000 = Software Charge Limit, 0x00200000 = Charging Inhibited,
                // 0x00020000 = Charge Limit Reached, 0x00010000 = System Policy Inhibit
                let inhibitBits: UInt64 = 0x0123_0000
                return (mask & inhibitBits) != 0
            }
            return false
        }
        return nil
    }

    public func readAdapterDisabled() -> Bool? {
        let caps = capabilities()
        switch caps.dischargeBackend {
        case .chie:
            if case .success(let r) = connection.readKey("CHIE"), let b = r.uint8Value {
                return (b & 0x08) != 0
            }
        case .ch0i:
            if case .success(let r) = connection.readKey("CH0I"), let b = r.uint8Value {
                return b != 0
            }
        case .unavailable:
            break
        }
        return nil
    }

    public func readHardwareChargeLimit() -> Int? {
        guard case .success(let r) = connection.readKey("CHLT"), let first = r.uint8Value else {
            return nil
        }
        let pct = Int(first)
        return (1...100).contains(pct) ? pct : nil
    }

    // MARK: - Private Probing & Helpers

    private func probeCapabilities() -> SMCCapabilities {
        let chip = Self.readChipModel()
        let macOS = Self.readMacOSVersion()

        guard connection.isAvailable() else {
            return SMCCapabilities(
                chipModel: chip,
                macOSVersion: macOS,
                chargeInhibitBackend: .unavailable,
                dischargeBackend: .unavailable,
                supportsMagSafeLED: false,
                supportsCellVoltages: false,
                detectedSMCKeys: [],
                notes: "AppleSMC IOKit service unavailable"
            )
        }

        let probeKeys = [
            "CHTE", "CH0B", "CH0C", "CH0J", "CHLS",
            "CHIE", "CH0I", "ACLC", "CHLT", "CHNC",
            "BC1V", "BC2V", "BC3V", "BC4V", "B0AV", "B0AC",
            "TB0T", "TB1T", "TB2T", "B0AT",
            "PDTR", "PSTR", "PBAT",
            "FNum", "F0Ac"
        ]

        var probes: [String: SMCKeyProbeResult] = [:]
        var detected: [String] = []
        var privilegedKeys: [String] = []
        var sizes: [String: Int] = [:]

        for key in probeKeys {
            let p = connection.probeKey(key)
            probes[key] = p
            if p.exists {
                detected.append(key)
                if p.dataSize > 0 { sizes[key] = p.dataSize }
                if p.privilegeDenied { privilegedKeys.append(key) }
            }
        }

        lock.lock()
        probedKeySizes = sizes
        lock.unlock()

        // A key only counts when it is real: macOS 27 leaves some as zero-size placeholders and
        // locks others even for root, and writing to those does nothing.
        let isRoot = geteuid() == 0
        func hasData(_ key: String) -> Bool {
            guard let p = probes[key], p.exists else { return false }
            return p.dataSize > 0 && !p.privilegeDenied
        }
        func notLockedForRoot(_ key: String) -> Bool {
            guard let p = probes[key], p.exists else { return false }
            return !(isRoot && p.privilegeDenied)
        }

        // Priority order: CHTE -> CH0B+CH0C -> macOS limit -> CH0J -> CHLS -> CHIE fallback
        let chargeInhibitBackend: SMCChargeInhibitBackend
        if hasData("CHTE") {
            chargeInhibitBackend = .chte
        } else if hasData("CH0B") && hasData("CH0C") {
            chargeInhibitBackend = .ch0bCh0c
        } else if nativeLimit.isSupported {
            chargeInhibitBackend = .nativeLimit
        } else if notLockedForRoot("CH0J") {
            chargeInhibitBackend = .ch0j
        } else if notLockedForRoot("CHLS") {
            chargeInhibitBackend = .chls
        } else if probes["CHIE"]?.exists == true {
            chargeInhibitBackend = .chieFallback
        } else {
            chargeInhibitBackend = .unavailable
        }

        // Priority order: CHIE -> CH0I
        let dischargeBackend: SMCDischargeBackend
        if probes["CHIE"]?.exists == true {
            dischargeBackend = .chie
        } else if probes["CH0I"]?.exists == true {
            dischargeBackend = .ch0i
        } else {
            dischargeBackend = .unavailable
        }

        let supportsLED = probes["ACLC"]?.exists == true
        let supportsCells = probes["BC1V"]?.exists == true && probes["BC2V"]?.exists == true

        var noteParts: [String] = []
        noteParts.append("Inhibit=\(chargeInhibitBackend.rawValue), Discharge=\(dischargeBackend.rawValue)")
        if !privilegedKeys.isEmpty && geteuid() != 0 {
            noteParts.append("Privileged SMC keys (\(privilegedKeys.joined(separator: ","))) require root daemon")
        } else if geteuid() != 0 {
            noteParts.append("Running unprivileged (euid=\(geteuid()))")
        } else {
            noteParts.append("Running privileged (root)")
        }

        return SMCCapabilities(
            chipModel: chip,
            macOSVersion: macOS,
            chargeInhibitBackend: chargeInhibitBackend,
            dischargeBackend: dischargeBackend,
            supportsMagSafeLED: supportsLED,
            supportsCellVoltages: supportsCells,
            detectedSMCKeys: detected.sorted(),
            notes: noteParts.joined(separator: "; ")
        )
    }

    private func writeAndDescribe(key: String, bytes: [UInt8], label: String) -> Result<String, Error> {
        switch connection.writeKey(key, bytes: bytes) {
        case .success:
            return .success(label)
        case .failure(let err):
            return .failure(err)
        }
    }

    private func keySize(for key: String, defaultSize: Int) -> Int {
        lock.lock()
        defer { lock.unlock() }
        return probedKeySizes[key] ?? defaultSize
    }

    public static func readChipModel() -> String {
        var size: size_t = 0
        guard sysctlbyname("machdep.cpu.brand_string", nil, &size, nil, 0) == 0, size > 1 else {
            #if arch(arm64)
            return "Apple Silicon"
            #else
            return "Intel Mac"
            #endif
        }
        var buf = [CChar](repeating: 0, count: size)
        guard sysctlbyname("machdep.cpu.brand_string", &buf, &size, nil, 0) == 0 else {
            return "Apple Silicon"
        }
        let str = String(cString: buf).trimmingCharacters(in: .whitespacesAndNewlines)
        return str.isEmpty ? "Apple Silicon" : str
    }

    public static func readMacOSVersion() -> String {
        let v = ProcessInfo.processInfo.operatingSystemVersion
        return "\(v.majorVersion).\(v.minorVersion).\(v.patchVersion)"
    }
}
