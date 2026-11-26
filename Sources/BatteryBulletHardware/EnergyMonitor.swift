import Foundation
import AppKit
import CSMCKit
import BatteryBulletCore

/// Unprivileged real-time Per-App Energy Hog monitor using `proc_listallpids` + `proc_pid_rusage` (`rusage_info_v4`)
/// delta sampling with Mach timebase conversion and 5s-cached `NSWorkspace` metadata enrichment.
public final class EnergyMonitor: @unchecked Sendable {
    private struct ProcessSnapshot {
        let pid: Int32
        let cpuTimeNs: UInt64
        let physFootprintBytes: UInt64
        let name: String
    }

    private struct AppMeta {
        let name: String
        let bundleID: String?
    }

    private let lock = NSLock()
    private var previousSampleTime: TimeInterval?
    private var previousByPid: [Int32: ProcessSnapshot] = [:]
    private var appMetaCache: [Int32: AppMeta] = [:]
    private var appMetaCacheTime: TimeInterval = 0
    private static let appMetaTTL: TimeInterval = 5.0

    public init() {}

    /// Captures a real-time delta sample of top energy-consuming processes/apps.
    /// On cold start (first call), takes a short 250ms delta window so callers immediately get live CPU% and Watt estimates.
    public func sampleTopEnergyApps(
        limit: Int = 8,
        totalSystemWatts: Double,
        batteryRemainingWh: Double
    ) -> [AppEnergyUsage] {
        guard limit > 0 else { return [] }

        return autoreleasepool {
            let now = ProcessInfo.processInfo.systemUptime
            let prevTime: TimeInterval?
            let prevMap: [Int32: ProcessSnapshot]

            lock.lock()
            prevTime = previousSampleTime
            prevMap = previousByPid
            lock.unlock()

            let baselineTime: TimeInterval
            let baselineMap: [Int32: ProcessSnapshot]
            let currentTime: TimeInterval
            let currentMap: [Int32: ProcessSnapshot]

            if let pt = prevTime, !prevMap.isEmpty, (now - pt) >= 0.2 {
                baselineTime = pt
                baselineMap = prevMap
                currentMap = Self.captureProcesses()
                currentTime = ProcessInfo.processInfo.systemUptime
            } else {
                baselineMap = Self.captureProcesses()
                baselineTime = ProcessInfo.processInfo.systemUptime
                Thread.sleep(forTimeInterval: 0.25)
                currentMap = Self.captureProcesses()
                currentTime = ProcessInfo.processInfo.systemUptime
            }

            lock.lock()
            previousSampleTime = currentTime
            previousByPid = currentMap
            lock.unlock()

            let elapsedSec = max(0.05, currentTime - baselineTime)
            let elapsedNs = elapsedSec * 1_000_000_000.0
            let appMetaByPid = cachedAppMeta(now: currentTime)

            struct RawHog {
                let pid: Int32
                let name: String
                let bundleID: String?
                let cpuPercent: Double
                let memoryMB: Double
            }

            let selfPid = ProcessInfo.processInfo.processIdentifier
            var activeCandidates: [RawHog] = []
            activeCandidates.reserveCapacity(32)
            var idleAppFallbacks: [RawHog] = []

            var totalCpuPercent: Double = 0.0
            for (pid, cur) in currentMap {
                guard pid > 1, pid != selfPid else { continue }
                let deltaNs: UInt64
                if let prev = baselineMap[pid], cur.cpuTimeNs >= prev.cpuTimeNs {
                    deltaNs = cur.cpuTimeNs - prev.cpuTimeNs
                } else {
                    deltaNs = 0
                }

                // Skip 0.0% idle non-GUI processes immediately without allocating strings/structs
                let cpuPct = deltaNs > 0 ? (Double(deltaNs) / elapsedNs) * 100.0 : 0.0
                if cpuPct < 0.05 {
                    if let meta = appMetaByPid[pid] {
                        let memMB = Double(cur.physFootprintBytes) / (1024.0 * 1024.0)
                        if memMB >= 64.0 {
                            let resolvedName = meta.name.isEmpty ? (cur.name.isEmpty ? "PID \(pid)" : cur.name) : meta.name
                            idleAppFallbacks.append(RawHog(
                                pid: pid,
                                name: resolvedName,
                                bundleID: meta.bundleID,
                                cpuPercent: 0,
                                memoryMB: memMB
                            ))
                        }
                    }
                    continue
                }

                totalCpuPercent += cpuPct
                let memMB = Double(cur.physFootprintBytes) / (1024.0 * 1024.0)
                let meta = appMetaByPid[pid]
                let resolvedName: String
                if let appName = meta?.name, !appName.isEmpty {
                    resolvedName = appName
                } else if !cur.name.isEmpty {
                    resolvedName = cur.name
                } else {
                    resolvedName = "PID \(pid)"
                }

                activeCandidates.append(RawHog(
                    pid: pid,
                    name: resolvedName,
                    bundleID: meta?.bundleID,
                    cpuPercent: cpuPct,
                    memoryMB: memMB
                ))
            }

            // Only include idle GUI fallbacks when fewer than min(limit, 3) processes are actively using CPU
            var candidates = activeCandidates
            if candidates.count < min(limit, 3) && !idleAppFallbacks.isEmpty {
                idleAppFallbacks.sort { $0.memoryMB > $1.memoryMB }
                candidates.append(contentsOf: idleAppFallbacks.prefix(limit - candidates.count))
            }

            let effectiveSystemWatts = totalSystemWatts > 0.5 ? totalSystemWatts : 12.0
            let baselineIdleWatts = min(effectiveSystemWatts * 0.40, 7.0)
            let dynamicWatts = max(0.5, effectiveSystemWatts - baselineIdleWatts)
            let cpuDenom = max(totalCpuPercent, 100.0)

            var usages: [AppEnergyUsage] = candidates.map { item in
                let cpuWatts = dynamicWatts * (item.cpuPercent / cpuDenom)
                let memWatts = min(0.35, (item.memoryMB / 4096.0) * 0.15)
                let estWatts = min(effectiveSystemWatts, cpuWatts + (item.cpuPercent < 0.1 ? memWatts : 0.0))
                let roundedWatts = (estWatts * 100.0).rounded() / 100.0
                let roundedCpu = (item.cpuPercent * 10.0).rounded() / 10.0
                let roundedMem = (item.memoryMB * 10.0).rounded() / 10.0

                let minutesSaved = Self.estimateMinutesSaved(
                    appWatts: roundedWatts,
                    totalSystemWatts: effectiveSystemWatts,
                    batteryRemainingWh: batteryRemainingWh
                )

                return AppEnergyUsage(
                    pid: item.pid,
                    name: item.name,
                    bundleIdentifier: item.bundleID,
                    cpuPercent: roundedCpu,
                    estimatedWatts: roundedWatts,
                    estimatedMinutesSavedIfQuit: minutesSaved,
                    memoryMB: roundedMem
                )
            }

            usages.sort { lhs, rhs in
                if abs(lhs.estimatedWatts - rhs.estimatedWatts) > 0.01 {
                    return lhs.estimatedWatts > rhs.estimatedWatts
                }
                if abs(lhs.cpuPercent - rhs.cpuPercent) > 0.05 {
                    return lhs.cpuPercent > rhs.cpuPercent
                }
                return lhs.memoryMB > rhs.memoryMB
            }

            return Array(usages.prefix(limit))
        }
    }

    public static func estimateMinutesSaved(
        appWatts: Double,
        totalSystemWatts: Double,
        batteryRemainingWh: Double
    ) -> Int {
        guard batteryRemainingWh > 0.1, totalSystemWatts > 0.5, appWatts > 0.05 else {
            return 0
        }
        let currentHours = batteryRemainingWh / totalSystemWatts
        let reducedLoad = max(2.5, totalSystemWatts - appWatts)
        guard reducedLoad < totalSystemWatts else { return 0 }
        let improvedHours = batteryRemainingWh / reducedLoad
        let savedMinutes = Int(((improvedHours - currentHours) * 60.0).rounded())
        return min(600, max(0, savedMinutes))
    }

    private func cachedAppMeta(now: TimeInterval) -> [Int32: AppMeta] {
        lock.lock()
        if !appMetaCache.isEmpty && (now - appMetaCacheTime) < Self.appMetaTTL {
            let cached = appMetaCache
            lock.unlock()
            return cached
        }
        lock.unlock()

        var fresh: [Int32: AppMeta] = [:]
        for app in NSWorkspace.shared.runningApplications {
            let pid = app.processIdentifier
            if pid > 0 {
                let displayName = app.localizedName ?? app.executableURL?.lastPathComponent ?? ""
                fresh[pid] = AppMeta(name: displayName, bundleID: app.bundleIdentifier)
            }
        }

        lock.lock()
        appMetaCache = fresh
        appMetaCacheTime = now
        lock.unlock()
        return fresh
    }

    private static func captureProcesses() -> [Int32: ProcessSnapshot] {
        var rawPtr: UnsafeMutablePointer<BBProcUsageSample>?
        let count = bb_proc_sample_all(&rawPtr)
        guard count > 0, let ptr = rawPtr else { return [:] }
        defer { bb_proc_free_samples(ptr) }

        var map: [Int32: ProcessSnapshot] = [:]
        map.reserveCapacity(count)

        for i in 0..<count {
            let item = ptr[i]
            let nameStr = withUnsafeBytes(of: item.name) { buf -> String in
                let bytes = buf.prefix { $0 != 0 }
                return String(bytes: bytes, encoding: .utf8) ?? ""
            }
            map[item.pid] = ProcessSnapshot(
                pid: item.pid,
                cpuTimeNs: item.userTimeNs &+ item.systemTimeNs,
                physFootprintBytes: item.physFootprintBytes,
                name: nameStr
            )
        }
        return map
    }
}
