import Foundation
import BatteryBulletCore

/// Parses `batterybullet://` deep links for Apple Shortcuts, Raycast, Alfred, and shell automation.
public enum URLSchemeRouter {
    public static func parse(url: URL) -> DaemonCommand? {
        guard url.scheme?.lowercased() == "batterybullet" else {
            return nil
        }

        let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        let hostAction = (components?.host ?? url.host ?? "").lowercased()
        let pathParts = url.pathComponents
            .filter { $0 != "/" && !$0.isEmpty }
            .map { $0.lowercased() }

        let queryMap: [String: String] = {
            var dict: [String: String] = [:]
            for item in components?.queryItems ?? [] {
                if let value = item.value {
                    dict[item.name.lowercased()] = value
                }
            }
            return dict
        }()

        // Support both `batterybullet://action/...` and `batterybullet:///action/...`
        let action: String
        let subpaths: [String]
        if !hostAction.isEmpty {
            action = hostAction
            subpaths = pathParts
        } else if let first = pathParts.first {
            action = first
            subpaths = Array(pathParts.dropFirst())
        } else {
            return nil
        }

        switch action {
        case "limit":
            let raw = queryMap["percent"] ?? queryMap["value"] ?? subpaths.first
            guard let raw, let pct = Int(raw) else { return nil }
            return .setLimit(min(100, max(20, pct)))

        case "sail", "sailing":
            let enabledStr = queryMap["enabled"] ?? subpaths.first
            guard let enabledStr, let enabled = parseBool(enabledStr) else { return nil }
            let rawDrop = queryMap["drop"] ?? queryMap["droppercent"] ?? (subpaths.count > 1 ? subpaths[1] : nil)
            let drop: Int
            if let rawDrop {
                guard let parsedDrop = Int(rawDrop) else { return nil }
                drop = min(30, max(1, parsedDrop))
            } else {
                drop = 5
            }
            return .setSailing(enabled: enabled, dropPercent: drop)

        case "heat", "heatprotection":
            let enabledStr = queryMap["enabled"] ?? subpaths.first
            guard let enabledStr, let enabled = parseBool(enabledStr) else { return nil }
            let maxC = queryMap["max"].flatMap(Double.init) ?? queryMap["maxc"].flatMap(Double.init) ?? 36.0
            let clampedMax = min(45.0, max(28.0, maxC))
            let resumeDefault = max(22.0, clampedMax - 4.0)
            let resumeC = queryMap["resume"].flatMap(Double.init) ?? queryMap["resumec"].flatMap(Double.init) ?? resumeDefault
            let clampedResume = min(clampedMax - 1.0, max(20.0, resumeC))
            return .setHeatProtection(enabled: enabled, maxTempC: clampedMax, resumeTempC: clampedResume)

        case "topup":
            if let sub = subpaths.first {
                switch sub {
                case "cancel", "stop", "off":
                    return .cancelTopUp
                case "start", "on":
                    return .startTopUp
                default:
                    return nil
                }
            }
            if let cancelStr = queryMap["cancel"], parseBool(cancelStr) == true {
                return .cancelTopUp
            }
            return .startTopUp

        case "discharge":
            if let sub = subpaths.first {
                switch sub {
                case "stop", "cancel", "off":
                    return .stopDischarge
                default:
                    if let target = Int(sub) {
                        return .startDischarge(targetPercent: min(95, max(15, target)))
                    }
                    return nil
                }
            }
            if let rawTarget = queryMap["to"] ?? queryMap["target"] ?? queryMap["percent"] {
                guard let target = Int(rawTarget) else { return nil }
                return .startDischarge(targetPercent: min(95, max(15, target)))
            }
            return .startDischarge(targetPercent: nil)

        case "pause":
            return .setManualPause(true)

        case "resume":
            return .setManualPause(false)

        case "led", "magsafe":
            guard let rawMode = (queryMap["mode"] ?? subpaths.first)?.lowercased() else {
                return nil
            }
            guard let mode = parseLEDMode(rawMode) else { return nil }
            return .setMagSafeLED(mode)

        case "calibrate", "calibration":
            guard let sub = subpaths.first ?? queryMap["action"]?.lowercased() else {
                return nil
            }
            switch sub {
            case "start", "begin", "run":
                let low = min(30, max(10, queryMap["low"].flatMap(Int.init) ?? 15))
                let hold = min(120, max(10, queryMap["hold"].flatMap(Int.init) ?? 45))
                let rest = min(120, max(10, queryMap["rest"].flatMap(Int.init) ?? 30))
                return .startCalibration(lowTargetPercent: low, holdMinutesAtFull: hold, restMinutesAtLow: rest)
            case "cancel", "stop", "abort":
                return .cancelCalibration
            default:
                return nil
            }

        case "restore", "reset":
            return .restoreDefaults

        case "status":
            return .getStatus

        case "ping":
            return .ping

        default:
            return nil
        }
    }

    private static func parseBool(_ raw: String) -> Bool? {
        switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "true", "1", "yes", "on", "enable", "enabled":
            return true
        case "false", "0", "no", "off", "disable", "disabled":
            return false
        default:
            return nil
        }
    }

    private static func parseLEDMode(_ raw: String) -> MagSafeLEDMode? {
        switch raw {
        case "auto", "system":
            return .auto
        case "off", "none", "dark":
            return .off
        case "green":
            return .green
        case "amber", "orange":
            return .amber
        case "sync", "syncstate", "smart":
            return .syncState
        default:
            return nil
        }
    }
}
