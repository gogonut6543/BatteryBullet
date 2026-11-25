import Foundation

public enum HardwareError: Error, LocalizedError, Sendable {
    case smcUnavailable
    case notPrivileged(String)
    case unsupportedOnThisHardware(String)
    case writeFailed(String)

    public var errorDescription: String? {
        switch self {
        case .smcUnavailable: return "AppleSMC service unavailable"
        case .notPrivileged(let detail): return "Root privilege required: \(detail)"
        case .unsupportedOnThisHardware(let detail): return "Unsupported on this hardware: \(detail)"
        case .writeFailed(let detail): return "SMC write failed: \(detail)"
        }
    }

    public static let kIOReturnNotPrivilegedCode: Int32 = Int32(bitPattern: 0xe00002c1)

    public static func formatIOReturn(_ kr: Int32) -> String {
        String(format: "0x%08x", UInt32(bitPattern: kr))
    }
}
