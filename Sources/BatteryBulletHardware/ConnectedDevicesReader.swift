import Foundation
import IOKit
import BatteryBulletCore

/// Reads live battery levels of connected Bluetooth & HID peripherals
/// (AirPods L/R/Case, Magic Keyboard/Trackpad/Mouse, game controllers).
///
/// Performance design:
/// - Primary path: zero-fork, in-process IOKit `AppleDeviceManagementHIDEventService` (<0.5 ms, 15s TTL).
/// - Fallback path: `system_profiler SPBluetoothDataType -json` (for AirPods L/R/Case) is cached for **180s**
///   and refreshed strictly off the main thread on `.utility` QoS so UI polls NEVER fork or block.
public final class ConnectedDevicesReader: @unchecked Sendable {
    private let lock = NSLock()
    private let hidCacheTTL: TimeInterval
    private let bluetoothCacheTTL: TimeInterval
    private var cachedHIDDevices: [ConnectedDeviceBattery] = []
    private var lastHIDFetch: Date?
    private var cachedBluetoothDevices: [ConnectedDeviceBattery] = []
    private var lastBluetoothFetch: Date?
    private var isRefreshingBluetooth = false

    public init(cacheTTL: TimeInterval = 180.0, hidCacheTTL: TimeInterval = 15.0) {
        self.bluetoothCacheTTL = cacheTTL
        self.hidCacheTTL = hidCacheTTL
    }

    public func readConnectedDevices(forceRefresh: Bool = false) -> [ConnectedDeviceBattery] {
        let now = Date()

        lock.lock()
        let needHID = forceRefresh || lastHIDFetch == nil || now.timeIntervalSince(lastHIDFetch!) >= hidCacheTTL
        let cachedHID = cachedHIDDevices
        let needBT = forceRefresh || lastBluetoothFetch == nil || now.timeIntervalSince(lastBluetoothFetch!) >= bluetoothCacheTTL
        let cachedBT = cachedBluetoothDevices
        let alreadyRefreshingBT = isRefreshingBluetooth
        lock.unlock()

        let hidDevices: [ConnectedDeviceBattery]
        if needHID {
            hidDevices = autoreleasepool { readIOKitHIDBatteries() }
            lock.lock()
            cachedHIDDevices = hidDevices
            lastHIDFetch = now
            lock.unlock()
        } else {
            hidDevices = cachedHID
        }

        var btDevices = cachedBT
        if needBT {
            if forceRefresh && !Thread.isMainThread {
                // Explicit background/CLI force refresh: fetch synchronously once
                let fresh = autoreleasepool { readBluetoothProfilerBatteries() }
                lock.lock()
                cachedBluetoothDevices = fresh
                lastBluetoothFetch = Date()
                lock.unlock()
                btDevices = fresh
            } else if !alreadyRefreshingBT {
                // Non-blocking background refresh on utility queue (0ms UI block, 180s TTL)
                lock.lock()
                if !isRefreshingBluetooth {
                    isRefreshingBluetooth = true
                    lock.unlock()
                    DispatchQueue.global(qos: .utility).async { [weak self] in
                        guard let self else { return }
                        let fresh = autoreleasepool { self.readBluetoothProfilerBatteries() }
                        self.lock.lock()
                        self.cachedBluetoothDevices = fresh
                        self.lastBluetoothFetch = Date()
                        self.isRefreshingBluetooth = false
                        self.lock.unlock()
                    }
                } else {
                    lock.unlock()
                }
            }
        }

        return Self.mergeDevices(hid: hidDevices, bluetooth: btDevices)
    }

    // MARK: - Pure Parsers & Helpers (Unit-Testable)

    public static func classifyCategory(name: String, minorType: String? = nil) -> DeviceBatteryCategory {
        let combined = "\(name) \(minorType ?? "")".lowercased()
        if combined.contains("airpod") || combined.contains("beats") || combined.contains("headphone") || combined.contains("earbud") {
            return .airPods
        }
        if combined.contains("trackpad") {
            return .trackpad
        }
        if combined.contains("keyboard") {
            return .keyboard
        }
        if combined.contains("mouse") {
            return .mouse
        }
        if combined.contains("controller") || combined.contains("gamepad") || combined.contains("dualsense") || combined.contains("dualshock") || combined.contains("xbox") || combined.contains("joy-con") {
            return .controller
        }
        return .other
    }

    public static func parsePercentValue(_ raw: Any?) -> Int? {
        if let n = raw as? NSNumber {
            let v = n.intValue
            return (0...100).contains(v) ? v : nil
        }
        if let s = raw as? String {
            let trimmed = s.replacingOccurrences(of: "%", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
            if let v = Int(trimmed), (0...100).contains(v) {
                return v
            }
        }
        return nil
    }

    /// Parses `system_profiler SPBluetoothDataType -json` output into `ConnectedDeviceBattery` records.
    public static func parseBluetoothProfilerJSON(_ data: Data) -> [ConnectedDeviceBattery] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let entries = root["SPBluetoothDataType"] as? [[String: Any]] else {
            return []
        }

        var devices: [ConnectedDeviceBattery] = []
        for entry in entries {
            guard let connectedList = entry["device_connected"] as? [[String: Any]] else { continue }
            for wrapper in connectedList {
                for (deviceName, rawInfo) in wrapper {
                    guard let info = rawInfo as? [String: Any] else { continue }
                    let mainPct = parsePercentValue(info["device_batteryLevelMain"])
                    let leftPct = parsePercentValue(info["device_batteryLevelLeft"])
                    let rightPct = parsePercentValue(info["device_batteryLevelRight"])
                    let casePct = parsePercentValue(info["device_batteryLevelCase"])

                    let validPcts = [leftPct, rightPct].compactMap { $0 }
                    let primaryPct: Int?
                    if let m = mainPct {
                        primaryPct = m
                    } else if !validPcts.isEmpty {
                        primaryPct = validPcts.min()
                    } else {
                        primaryPct = casePct
                    }
                    guard let pct = primaryPct else { continue }

                    let address = (info["device_address"] as? String)?
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                        .lowercased() ?? ""
                    let minorType = info["device_minorType"] as? String
                    let category = classifyCategory(name: deviceName, minorType: minorType)
                    let isCharging: Bool = {
                        if let s = info["device_isCharging"] as? String {
                            return s.lowercased().contains("yes") || s.lowercased().contains("true")
                        }
                        if let n = info["device_isCharging"] as? NSNumber { return n.boolValue }
                        return false
                    }()

                    let stableID = address.isEmpty ? "bt-\(deviceName.lowercased())" : "bt-\(normalizeAddress(address))"
                    devices.append(ConnectedDeviceBattery(
                        id: stableID,
                        name: deviceName.trimmingCharacters(in: .whitespacesAndNewlines),
                        category: category,
                        percent: pct,
                        leftPercent: leftPct,
                        rightPercent: rightPct,
                        casePercent: casePct,
                        isCharging: isCharging,
                        transport: "Bluetooth"
                    ))
                }
            }
        }
        return devices
    }

    public static func mergeDevices(
        hid: [ConnectedDeviceBattery],
        bluetooth: [ConnectedDeviceBattery]
    ) -> [ConnectedDeviceBattery] {
        var byKey: [String: ConnectedDeviceBattery] = [:]
        var order: [String] = []

        func dedupKey(for d: ConnectedDeviceBattery) -> String {
            let normID = normalizeAddress(d.id.replacingOccurrences(of: "hid-", with: "").replacingOccurrences(of: "bt-", with: ""))
            if normID.count == 12 { return normID }
            return d.name.lowercased()
        }

        for d in bluetooth {
            let k = dedupKey(for: d)
            byKey[k] = d
            order.append(k)
        }
        for d in hid {
            let k = dedupKey(for: d)
            if var existing = byKey[k] {
                existing.percent = d.percent
                existing.isCharging = existing.isCharging || d.isCharging
                if !d.transport.isEmpty { existing.transport = d.transport }
                byKey[k] = existing
            } else {
                byKey[k] = d
                order.append(k)
            }
        }

        return order.compactMap { byKey[$0] }.sorted { lhs, rhs in
            if lhs.percent != rhs.percent { return lhs.percent < rhs.percent }
            return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
        }
    }

    // MARK: - Live Hardware Readers

    private func readIOKitHIDBatteries() -> [ConnectedDeviceBattery] {
        var iterator: io_iterator_t = 0
        let kr = IOServiceGetMatchingServices(
            kIOMainPortDefault,
            IOServiceMatching("AppleDeviceManagementHIDEventService"),
            &iterator
        )
        guard kr == KERN_SUCCESS else { return [] }
        defer { IOObjectRelease(iterator) }

        var results: [ConnectedDeviceBattery] = []
        var service = IOIteratorNext(iterator)
        while service != 0 {
            defer {
                IOObjectRelease(service)
                service = IOIteratorNext(iterator)
            }
            var cfProps: Unmanaged<CFMutableDictionary>?
            guard IORegistryEntryCreateCFProperties(service, &cfProps, kCFAllocatorDefault, 0) == KERN_SUCCESS,
                  let dict = cfProps?.takeRetainedValue() as? [String: Any] else {
                continue
            }
            guard let pct = Self.parsePercentValue(dict["BatteryPercent"]) else {
                continue
            }
            let product = (dict["Product"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "Wireless Accessory"
            let transport = (dict["Transport"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "Bluetooth"
            let address = (dict["DeviceAddress"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let category = Self.classifyCategory(name: product)
            let isCharging: Bool = {
                if let flags = (dict["BatteryStatusFlags"] as? NSNumber)?.intValue {
                    return (flags & 0x01) != 0
                }
                return false
            }()

            let id = address.isEmpty ? "hid-\(product.lowercased())" : "hid-\(Self.normalizeAddress(address))"
            results.append(ConnectedDeviceBattery(
                id: id,
                name: product,
                category: category,
                percent: pct,
                leftPercent: nil,
                rightPercent: nil,
                casePercent: nil,
                isCharging: isCharging,
                transport: transport
            ))
        }
        return results
    }

    private func readBluetoothProfilerBatteries() -> [ConnectedDeviceBattery] {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/system_profiler")
        process.arguments = ["SPBluetoothDataType", "-json"]
        var env = ProcessInfo.processInfo.environment
        env["LC_ALL"] = "C"
        process.environment = env

        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice

        do {
            try process.run()
        } catch {
            return []
        }

        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0, !data.isEmpty else { return [] }
        return Self.parseBluetoothProfilerJSON(data)
    }

    private static func normalizeAddress(_ raw: String) -> String {
        raw.lowercased().filter { $0.isHexDigit }
    }
}
