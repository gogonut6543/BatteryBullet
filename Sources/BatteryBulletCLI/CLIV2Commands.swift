import Foundation
import BatteryBulletCore
import BatteryBulletHardware
import BatteryBulletIPC
import BatteryBulletIntelligence

extension BatteryBulletCLIMain {

    // MARK: - bb rails [--json]

    static func runRails(
        ui: ANSIFormatter,
        hardware: HardwareTelemetryProvider,
        json: Bool
    ) {
        let rails = hardware.readPowerRails()

        if json {
            ANSIFormatter.printJSON(rails)
            return
        }

        let railSum = rails.cpuWatts + rails.gpuWatts + rails.aneWatts + rails.dramWatts + rails.otherWatts
        let total = max(0.01, rails.totalWatts > 0 ? rails.totalWatts : railSum)
        let rows: [(String, Double, ANSIFormatter.BadgeStyle)] = [
            ("CPU", rails.cpuWatts, .orange),
            ("GPU", rails.gpuWatts, .amber),
            ("ANE", rails.aneWatts, .emerald),
            ("DRAM", rails.dramWatts, .neutral),
            ("OTHER", rails.otherWatts, .neutral)
        ]

        var lines: [String] = [
            ui.kv("Total System", String(format: "%@   %@", ui.orangeBold(String(format: "%.2f W", rails.totalWatts)), ui.dim("source: \(rails.source)"))),
            ui.separator(width: 76)
        ]

        for (label, watts, style) in rows {
            let sharePct = min(100.0, max(0.0, (watts / total) * 100.0))
            let bar = ui.bar(percent: sharePct, width: 30, style: style)
            let wStr = ui.padLeft(String(format: "%.2f W", watts), to: 8)
            let pctStr = ui.padLeft(String(format: "%4.1f%%", sharePct), to: 6)
            lines.append("  \(ui.padRight(ui.whiteBold(label), to: 7))  \(bar)  \(ui.whiteBold(wStr))  \(ui.muted(pctStr))")
        }

        let badge = ui.badge(rails.source.uppercased(), style: rails.totalWatts > 0 ? .orange : .neutral)
        print(ui.panel(title: "APPLE SILICON POWER RAILS", badge: badge, lines: lines, width: 76))
    }

    // MARK: - bb sleep [--json]

    static func runSleep(
        ui: ANSIFormatter,
        hardware: HardwareTelemetryProvider,
        json: Bool
    ) {
        let report = hardware.readSleepForensics()

        if json {
            ANSIFormatter.printJSON(report)
            return
        }

        let badgeStyle: ANSIFormatter.BadgeStyle = report.totalPercentLostAsleep24h >= 8
            ? .crimson
            : (report.totalPercentLostAsleep24h >= 3 ? .amber : .emerald)
        let badge = ui.badge("-\(report.totalPercentLostAsleep24h)% / 24H", style: badgeStyle)

        var lines: [String] = [
            ui.kv("Sleep Drain 24h", ui.whiteBold("\(report.totalPercentLostAsleep24h)% lost") + "   \(ui.dim("│"))   DarkWakes: \(ui.whiteBold("\(report.totalDarkWakes24h)"))"),
            ui.kv("Top Wake Culprit", report.topWakeReason.map { ui.amberBold($0) } ?? ui.emerald("None detected"))
        ]

        lines.append(ui.separator(width: 78))
        if report.sessions.isEmpty {
            lines.append(ui.muted("No completed sleep sessions recorded in pmset log over the last 24–48h."))
        } else {
            let df = DateFormatter()
            df.dateFormat = "MM-dd HH:mm"
            let rows = report.sessions.prefix(8).map { s -> [String] in
                let lostStr = s.percentLost >= 5 ? ui.crimson("-\(s.percentLost)%")
                    : (s.percentLost > 0 ? ui.amber("-\(s.percentLost)%") : ui.emerald("0%"))
                let modeTag = s.wasOnBattery ? "Batt" : "AC"
                let topReason = s.wakeReasons.first ?? "—"
                let trimmedReason = topReason.count > 26 ? String(topReason.prefix(25)) + "…" : topReason
                return [
                    df.string(from: s.startDate),
                    formatMinutes(s.durationMinutes),
                    "\(s.startPercent)%→\(s.endPercent)% (\(modeTag))",
                    lostStr,
                    "\(s.darkWakeCount)",
                    trimmedReason
                ]
            }
            let tbl = ui.table(
                headers: ["Sleep Start", "Dur", "Battery", "Lost", "DW", "Top Wake Reason"],
                rows: rows,
                rightAlignColumns: [1, 3, 4]
            )
            lines.append(contentsOf: tbl.split(separator: "\n", omittingEmptySubsequences: false).map(String.init))
        }

        lines.append(ui.separator(width: 78))
        lines.append(ui.orangeBold("ACTIVE SLEEP-BLOCKING ASSERTIONS (\(report.activeAssertions.count))"))
        if report.activeAssertions.isEmpty {
            lines.append("  \(ui.emerald("●")) No active processes blocking system sleep.")
        } else {
            let rows = report.activeAssertions.prefix(8).map { item -> [String] in
                let trimmedName = item.assertionName.count > 30 ? String(item.assertionName.prefix(29)) + "…" : item.assertionName
                let trimmedProc = item.processName.count > 18 ? String(item.processName.prefix(17)) + "…" : item.processName
                return [
                    "\(item.pid)",
                    ui.whiteBold(trimmedProc),
                    item.assertionType,
                    item.durationText.isEmpty ? "—" : item.durationText,
                    trimmedName
                ]
            }
            let tbl = ui.table(
                headers: ["PID", "Process", "Assertion", "Age", "Reason"],
                rows: rows,
                rightAlignColumns: [0]
            )
            lines.append(contentsOf: tbl.split(separator: "\n", omittingEmptySubsequences: false).map(String.init))
        }

        print(ui.panel(title: "OVERNIGHT VAMPIRE-DRAIN DETECTIVE", badge: badge, lines: lines, width: 78))
    }

    // MARK: - bb devices [--json]

    static func runDevices(
        ui: ANSIFormatter,
        hardware: HardwareTelemetryProvider,
        json: Bool
    ) {
        let devices = hardware.readConnectedDevices()

        if json {
            ANSIFormatter.printJSON(devices)
            return
        }

        let badge = ui.badge("\(devices.count) CONNECTED", style: devices.isEmpty ? .neutral : .orange)
        var lines: [String] = []

        if devices.isEmpty {
            lines.append(ui.muted("No Bluetooth or HID peripherals reporting battery levels right now."))
            lines.append(ui.dim("Supports AirPods (L/R/Case), Magic Keyboard/Trackpad/Mouse, and game controllers."))
        } else {
            let rows = devices.map { dev -> [String] in
                let style: ANSIFormatter.BadgeStyle = dev.percent <= 15 ? .crimson : (dev.percent <= 35 ? .amber : .emerald)
                let bar = ui.bar(percent: Double(dev.percent), width: 12, style: style)
                let pctLabel = dev.percent <= 15 ? ui.crimsonBold("\(dev.percent)%") : ui.whiteBold("\(dev.percent)%")
                let chargeTag = dev.isCharging ? ui.orange(" ⚡") : ""

                var detailParts: [String] = []
                if let l = dev.leftPercent { detailParts.append("L:\(l)%") }
                if let r = dev.rightPercent { detailParts.append("R:\(r)%") }
                if let c = dev.casePercent { detailParts.append("Case:\(c)%") }
                let detailStr = detailParts.isEmpty ? "—" : detailParts.joined(separator: " ")

                let trimmedName = dev.name.count > 24 ? String(dev.name.prefix(23)) + "…" : dev.name
                return [
                    ui.whiteBold(trimmedName),
                    dev.category.displayName,
                    "\(bar) \(pctLabel)\(chargeTag)",
                    detailStr,
                    ui.muted(dev.transport)
                ]
            }
            let tbl = ui.table(
                headers: ["Device", "Type", "Battery", "Pods / Detail", "Link"],
                rows: rows
            )
            lines.append(contentsOf: tbl.split(separator: "\n", omittingEmptySubsequences: false).map(String.init))
        }

        print(ui.panel(title: "CONNECTED ACCESSORY BATTERIES", badge: badge, lines: lines, width: 78))
    }

    // MARK: - bb chargers [--json] [rename <sig> <name> | bind <sig> <profile|none>]

    static func runChargers(
        args: [String],
        ui: ANSIFormatter,
        client: BatteryBulletIPCClient,
        hardware: HardwareTelemetryProvider,
        json: Bool
    ) {
        let (snap, _, _) = fetchTelemetryAndStatus(client: client, hardware: hardware)
        let current = hardware.currentChargerFingerprint(snapshot: snap)
        let saved = hardware.allSavedChargers()
        let profiles = AutomationEngine().loadProfiles()

        if let sub = args.first?.lowercased(), sub != "list" {
            switch sub {
            case "rename":
                guard args.count >= 3 else {
                    fail(ui: ui, json: json, message: "Usage: bb chargers rename <signature> <new name>", exitCode: 2)
                }
                let sigInput = args[1]
                let newName = args.dropFirst(2).joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
                guard !newName.isEmpty else {
                    fail(ui: ui, json: json, message: "Charger name cannot be empty.", exitCode: 2)
                }
                guard let resolvedSig = resolveChargerSignature(sigInput, current: current, saved: saved) else {
                    fail(ui: ui, json: json, message: "No saved charger matches signature '\(sigInput)'. Run 'bb chargers' to view signatures.", exitCode: 1)
                }
                guard let updated = hardware.renameCharger(signature: resolvedSig, name: newName) else {
                    fail(ui: ui, json: json, message: "Failed to rename charger '\(resolvedSig)'.", exitCode: 1)
                }
                if json {
                    ANSIFormatter.printJSON(updated)
                } else {
                    print("\(ui.emeraldBold("●")) Renamed charger \(ui.cyan(updated.signature)) -> \(ui.whiteBold(updated.customName))")
                }
                return

            case "bind":
                guard args.count >= 3 else {
                    fail(ui: ui, json: json, message: "Usage: bb chargers bind <signature> <profile-name|none>", exitCode: 2)
                }
                let sigInput = args[1]
                let targetName = args.dropFirst(2).joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
                guard let resolvedSig = resolveChargerSignature(sigInput, current: current, saved: saved) else {
                    fail(ui: ui, json: json, message: "No saved charger matches signature '\(sigInput)'.", exitCode: 1)
                }
                let boundID: UUID?
                if targetName.lowercased() == "none" || targetName.lowercased() == "clear" {
                    boundID = nil
                } else if let match = profiles.first(where: {
                    $0.name.caseInsensitiveCompare(targetName) == .orderedSame ||
                    $0.id.uuidString.caseInsensitiveCompare(targetName) == .orderedSame
                }) {
                    boundID = match.id
                } else {
                    fail(ui: ui, json: json, message: "Unknown profile '\(targetName)'. Run 'bb profiles' to list available profiles.", exitCode: 2)
                }
                guard let updated = hardware.bindCharger(signature: resolvedSig, profileID: boundID) else {
                    fail(ui: ui, json: json, message: "Failed to bind charger '\(resolvedSig)'.", exitCode: 1)
                }
                if json {
                    ANSIFormatter.printJSON(updated)
                } else {
                    let boundDesc = boundID.flatMap { id in profiles.first(where: { $0.id == id })?.name } ?? "None (auto)"
                    print("\(ui.emeraldBold("●")) Charger \(ui.whiteBold(updated.customName)) bound to profile: \(ui.orangeBold(boundDesc))")
                }
                return

            default:
                fail(ui: ui, json: json, message: "Usage: bb chargers [list | rename <sig> <name> | bind <sig> <profile|none>]", exitCode: 2)
            }
        }

        if json {
            struct ChargersPayload: Encodable {
                let current: ChargerFingerprint?
                let saved: [ChargerFingerprint]
            }
            ANSIFormatter.printJSON(ChargersPayload(current: current, saved: saved))
            return
        }

        let badge: String
        if let cur = current {
            badge = cur.isCableThrottled
                ? ui.badge("THROTTLED CABLE", style: .crimson)
                : ui.badge("\(cur.ratedWatts)W ACTIVE", style: .emerald)
        } else {
            badge = ui.badge("UNPLUGGED", style: .neutral)
        }

        var lines: [String] = []
        if let cur = current {
            let boundName = cur.boundProfileID.flatMap { id in profiles.first(where: { $0.id == id })?.name } ?? "Auto (no hard bind)"
            lines.append(ui.kv("Active Charger", "\(ui.whiteBold(cur.customName))  \(ui.dim("[\(cur.signature)]"))"))
            lines.append(ui.kv(
                "Negotiated",
                String(
                    format: "%.1fW / %dW rated  (%.2fV @ %.2fA · Loss %.1f%%)",
                    cur.negotiatedWatts,
                    cur.ratedWatts,
                    cur.negotiatedVoltageV,
                    cur.negotiatedCurrentA,
                    cur.efficiencyLossPercent
                )
            ))
            lines.append(ui.kv("Bound Profile", ui.orange(boundName)))
            if cur.isCableThrottled {
                lines.append(ui.kv("Cable Health", ui.crimsonBold("THROTTLED — \(cur.throttleReason ?? "Check USB-C e-marker cable rating")")))
            } else {
                lines.append(ui.kv("Cable Health", ui.emerald("Full USB-PD negotiation verified")))
            }
        } else {
            lines.append(ui.muted("No external USB-C power adapter currently connected."))
        }

        if !saved.isEmpty {
            lines.append(ui.separator(width: 80))
            let rows = saved.map { ch -> [String] in
                let isLive = current?.signature == ch.signature
                let marker = isLive ? ui.emeraldBold("● LIVE") : ui.dim("saved")
                let shortSig = ch.signature.count > 14 ? String(ch.signature.prefix(14)) : ch.signature
                let bound = ch.boundProfileID.flatMap { id in profiles.first(where: { $0.id == id })?.name } ?? "—"
                let health = ch.isCableThrottled ? ui.crimson("THROTTLED") : ui.emerald("OK")
                let trimmedName = ch.customName.count > 20 ? String(ch.customName.prefix(19)) + "…" : ch.customName
                return [
                    marker,
                    ui.cyan(shortSig),
                    ui.whiteBold(trimmedName),
                    String(format: "%.0f/%dW", ch.negotiatedWatts, ch.ratedWatts),
                    health,
                    bound
                ]
            }
            let tbl = ui.table(
                headers: ["State", "Signature", "Name", "Power", "Cable", "Bound Profile"],
                rows: rows,
                rightAlignColumns: [3]
            )
            lines.append(contentsOf: tbl.split(separator: "\n", omittingEmptySubsequences: false).map(String.init))
            lines.append(ui.dim("Tip: bb chargers rename <signature> \"Desk 100W GaN\""))
        }

        print(ui.panel(title: "USB-C CHARGER & CABLE FINGERPRINTS", badge: badge, lines: lines, width: 80))
    }

    private static func resolveChargerSignature(
        _ input: String,
        current: ChargerFingerprint?,
        saved: [ChargerFingerprint]
    ) -> String? {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.lowercased() == "current", let cur = current {
            return cur.signature
        }
        var pool = saved
        if let cur = current, !pool.contains(where: { $0.signature == cur.signature }) {
            pool.insert(cur, at: 0)
        }
        if let exact = pool.first(where: { $0.signature.caseInsensitiveCompare(trimmed) == .orderedSame }) {
            return exact.signature
        }
        let prefixMatches = pool.filter { $0.signature.lowercased().hasPrefix(trimmed.lowercased()) }
        if prefixMatches.count == 1 {
            return prefixMatches[0].signature
        }
        return nil
    }

    // MARK: - bb routine [--json]

    static func runRoutine(
        ui: ANSIFormatter,
        json: Bool
    ) {
        let store = LongevityStore()
        let trainer = RoutineTrainer()
        let historical = store.recentSamples(hours: 24 * 30)
        if !historical.isEmpty {
            trainer.observe(samples: historical)
        }

        let prediction = trainer.predict()
        let slots = trainer.routineSlots()
        let totalSessions = trainer.totalLearnedSessions()
        let recentR = trainer.resistanceSamples(limit: 20)
        let latestR = trainer.latestResistance()
        let medianR = trainer.medianResistanceMilliohms()
        let rInterp = trainer.resistanceHealthInterpretation(milliohms: medianR ?? latestR?.milliohms)

        if json {
            struct RoutinePayload: Encodable {
                let prediction: RoutinePrediction
                let slots: [RoutineSlot]
                let totalSessions: Int
                let latestResistance: InternalResistanceSample?
                let medianResistanceMilliohms: Double?
                let resistanceInterpretation: String
                let recentResistanceSamples: [InternalResistanceSample]
            }
            ANSIFormatter.printJSON(
                RoutinePayload(
                    prediction: prediction,
                    slots: slots,
                    totalSessions: totalSessions,
                    latestResistance: latestR,
                    medianResistanceMilliohms: medianR,
                    resistanceInterpretation: rInterp,
                    recentResistanceSamples: recentR
                )
            )
            return
        }

        let confPct = prediction.confidence * 100.0
        let confStyle: ANSIFormatter.BadgeStyle = confPct >= 70 ? .emerald : (confPct >= 35 ? .orange : .neutral)
        let badge = ui.badge(String(format: "%.0f%% CONF", confPct), style: confStyle)

        let df = DateFormatter()
        df.dateFormat = "EEE MMM d, HH:mm"

        let sessionWord = totalSessions == 1 ? "session" : "sessions"
        var lines: [String] = [
            ui.kv("Confidence", "\(ui.bar(percent: confPct, width: 22, style: confStyle))  \(String(format: "%.0f%%", confPct))  (\(totalSessions) \(sessionWord))"),
            ui.kv("Recommended Cap", "\(ui.orangeBold("\(prediction.recommendedDeskCap)%")) desk cap   ·   Pre-charge target \(ui.whiteBold("\(prediction.targetDeparturePercent)%"))"),
            ui.kv("Next Unplug", prediction.nextExpectedUnplug.map { ui.whiteBold(df.string(from: $0)) } ?? ui.muted("Learning…")),
            ui.kv("Pre-Charge Start", prediction.recommendedPreChargeStart.map { ui.cyan(df.string(from: $0)) } ?? ui.muted("Awaiting routine baseline"))
        ]
        for (idx, wrapped) in wrapText(prediction.explanation, width: 72).enumerated() {
            lines.append(idx == 0 ? ui.kv("Summary", wrapped) : ui.kv("", wrapped))
        }

        if !slots.isEmpty {
            lines.append(ui.separator(width: 78))
            let dayNames = ["", "Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"]
            let rows = slots.map { slot -> [String] in
                let day = (1...7).contains(slot.weekday) ? dayNames[slot.weekday] : "D\(slot.weekday)"
                return [
                    ui.whiteBold(day),
                    formatFractionalHour(slot.unplugHour),
                    formatFractionalHour(slot.plugInHour),
                    String(format: "%.0f%%", slot.typicalDrainPercent),
                    "\(slot.sampleCount)"
                ]
            }
            let tbl = ui.table(
                headers: ["Weekday", "Typical Unplug", "Plug-In", "Avg Drain", "Sessions"],
                rows: rows,
                rightAlignColumns: [3, 4]
            )
            lines.append(contentsOf: tbl.split(separator: "\n", omittingEmptySubsequences: false).map(String.init))
        }

        lines.append(ui.separator(width: 78))
        lines.append(ui.orangeBold("PACK DC INTERNAL RESISTANCE (mΩ)"))
        if let latest = latestR {
            let medianStr = medianR.map { String(format: "%.1f mΩ", $0) } ?? "—"
            lines.append(ui.kv("Impedance", "Latest \(ui.whiteBold(String(format: "%.1f mΩ", latest.milliohms)))   ·   Median \(ui.cyan(medianStr))   ·   \(recentR.count) samples"))
            lines.append(ui.kv("Last Step", String(format: "ΔV %.1f mV / ΔI %.0f mA @ %.1f°C", latest.deltaVoltageMv, latest.deltaCurrentMa, latest.tempC)))
        } else {
            lines.append(ui.kv("Impedance", ui.muted("No clean ≥600 mA load step captured yet")))
        }
        for (idx, wrapped) in wrapText(rInterp, width: 70).enumerated() {
            lines.append(idx == 0 ? ui.kv("Chemistry", wrapped) : ui.kv("", wrapped))
        }

        print(ui.panel(title: "ADAPTIVE ROUTINE & PACK IMPEDANCE", badge: badge, lines: lines, width: 78))
    }

    private static func formatFractionalHour(_ hour: Double) -> String {
        let totalMinutes = max(0, min(23 * 60 + 59, Int(round(hour * 60.0))))
        return String(format: "%02d:%02d", totalMinutes / 60, totalMinutes % 60)
    }

    // MARK: - bb fan <status|auto|cool|rpm <N>> [--json]

    static func runFan(
        args: [String],
        ui: ANSIFormatter,
        client: BatteryBulletIPCClient,
        hardware: HardwareTelemetryProvider,
        json: Bool
    ) {
        let sub = args.first?.lowercased() ?? "status"

        switch sub {
        case "status":
            let (snap, status, reachable) = fetchTelemetryAndStatus(client: client, hardware: hardware)
            let fanCfg = status?.fanControl ?? CoolChargeFanConfig()
            let overrideActive = status?.fanOverrideActive ?? false

            if json {
                struct FanStatusPayload: Encodable {
                    let daemonReachable: Bool
                    let fan: FanMetrics
                    let config: CoolChargeFanConfig
                    let overrideActive: Bool
                }
                ANSIFormatter.printJSON(
                    FanStatusPayload(
                        daemonReachable: reachable,
                        fan: snap.fan,
                        config: fanCfg,
                        overrideActive: overrideActive
                    )
                )
                return
            }

            let badge: String
            if overrideActive {
                badge = ui.badge("COOL-CHARGE ACTIVE", style: .orange)
            } else if fanCfg.enabled {
                badge = ui.badge("ARMED", style: .emerald)
            } else {
                badge = ui.badge("SYSTEM AUTO", style: .neutral)
            }

            let rpmBar = ui.bar(percent: snap.fan.percentOfMax, width: 24, style: overrideActive ? .orange : .emerald)
            let lines: [String] = [
                ui.kv("Live Fan Speed", "\(rpmBar)  \(ui.whiteBold(String(format: "%.0f RPM", snap.fan.rpmActual)))  " + ui.dim(String(format: "(%.0f–%.0f RPM)", snap.fan.rpmMin, snap.fan.rpmMax))),
                ui.kv("Battery Temp", formatTemp(snap.thermals.batteryTempC, ui: ui)),
                ui.separator(width: 74),
                ui.kv("Cool-Charge", fanCfg.enabled ? ui.emeraldBold("ENABLED") : ui.muted("DISABLED (macOS Auto)")),
                ui.kv("Target Curve", String(format: "%d RPM  ·  Trigger ≥%.1f°C  ·  Release ≤%.1f°C", fanCfg.targetRPM, fanCfg.triggerTempC, fanCfg.releaseTempC)),
                ui.kv("Fast-Charge Cool", fanCfg.coolWhileFastCharging ? String(format: "ON (≥%.0fW charge)", fanCfg.fastChargeThresholdWatts) : "OFF")
            ]
            print(ui.panel(title: "COOL-CHARGE ACOUSTIC FAN ENGINE", badge: badge, lines: lines, width: 74))

        case "auto", "off":
            let cfg = CoolChargeFanConfig(enabled: false)
            sendControlCommand(.setFanControl(cfg), label: "Fan Control -> System Auto (F0md=0x00)", ui: ui, client: client, json: json)

        case "cool", "on":
            var rpm = 3800
            var triggerC = 34.0
            var releaseC = 30.0
            if args.count >= 2 {
                guard let parsed = Int(args[1]), (1500...6500).contains(parsed) else {
                    fail(ui: ui, json: json, message: "Usage: bb fan cool [targetRPM 1500-6500] [triggerC] [releaseC]", exitCode: 2)
                }
                rpm = parsed
            }
            if args.count >= 3 {
                guard let parsed = Double(args[2]), (28.0...45.0).contains(parsed) else {
                    fail(ui: ui, json: json, message: "triggerC must be between 28 and 45 °C.", exitCode: 2)
                }
                triggerC = parsed
                releaseC = max(22.0, triggerC - 4.0)
            }
            if args.count >= 4 {
                guard let parsed = Double(args[3]), parsed >= 22.0, parsed < triggerC else {
                    fail(ui: ui, json: json, message: "releaseC must be between 22°C and triggerC.", exitCode: 2)
                }
                releaseC = parsed
            }
            let cfg = CoolChargeFanConfig(
                enabled: true,
                targetRPM: rpm,
                triggerTempC: triggerC,
                releaseTempC: releaseC,
                coolWhileFastCharging: true,
                fastChargeThresholdWatts: 35.0
            )
            sendControlCommand(
                .setFanControl(cfg),
                label: String(format: "Cool-Charge Fan -> %d RPM (≥%.0f°C / release %.0f°C)", rpm, triggerC, releaseC),
                ui: ui,
                client: client,
                json: json
            )

        case "rpm":
            guard args.count >= 2, let target = Int(args[1]), (1500...6500).contains(target) else {
                fail(ui: ui, json: json, message: "Usage: bb fan rpm <1500-6500>", exitCode: 2)
            }
            let cfg = CoolChargeFanConfig(
                enabled: true,
                targetRPM: target,
                triggerTempC: 30.0,
                releaseTempC: 26.0,
                coolWhileFastCharging: true,
                fastChargeThresholdWatts: 25.0
            )
            sendControlCommand(.setFanControl(cfg), label: "Cool-Charge Target RPM -> \(target) RPM", ui: ui, client: client, json: json)

        default:
            fail(ui: ui, json: json, message: "Usage: bb fan <status|auto|cool [rpm]|rpm <1500-6500>>", exitCode: 2)
        }
    }

    // MARK: - bb lowpower <status|on|off|auto <threshold%>> [--json]

    static func runLowPower(
        args: [String],
        ui: ANSIFormatter,
        client: BatteryBulletIPCClient,
        hardware: HardwareTelemetryProvider,
        json: Bool
    ) {
        let sub = args.first?.lowercased() ?? "status"

        switch sub {
        case "status":
            let (_, status, reachable) = fetchTelemetryAndStatus(client: client, hardware: hardware)
            let policy = status?.lowPowerPolicy ?? LowPowerModePolicy()
            let active = status?.lowPowerModeActive ?? readSystemLowPowerMode()

            if json {
                struct LowPowerPayload: Encodable {
                    let daemonReachable: Bool
                    let lowPowerModeActive: Bool
                    let policy: LowPowerModePolicy
                }
                ANSIFormatter.printJSON(
                    LowPowerPayload(
                        daemonReachable: reachable,
                        lowPowerModeActive: active,
                        policy: policy
                    )
                )
                return
            }

            let badge = active ? ui.badge("LPM ACTIVE", style: .amber) : ui.badge("NORMAL", style: .emerald)
            let lines: [String] = [
                ui.kv("macOS Low Power", active ? ui.amberBold("ENABLED") : ui.emerald("OFF")),
                ui.kv("Auto on Battery", policy.autoEnableOnBattery ? ui.emeraldBold("ON (≤\(policy.batteryThresholdPercent)% SoC)") : ui.muted("OFF")),
                ui.kv("Auto Restore AC", policy.autoRestoreOnAC ? ui.emerald("ON (restores normal power on AC)") : ui.muted("OFF"))
            ]
            print(ui.panel(title: "AUTOMATIC LOW POWER MODE", badge: badge, lines: lines, width: 72))

        case "on":
            let policy = LowPowerModePolicy(autoEnableOnBattery: true, batteryThresholdPercent: 100, autoRestoreOnAC: true)
            sendControlCommand(.setLowPowerPolicy(policy), label: "Auto Low Power Mode -> ON (whenever on battery)", ui: ui, client: client, json: json)

        case "off":
            let policy = LowPowerModePolicy(autoEnableOnBattery: false, batteryThresholdPercent: 100, autoRestoreOnAC: true)
            sendControlCommand(.setLowPowerPolicy(policy), label: "Auto Low Power Mode -> OFF", ui: ui, client: client, json: json)

        case "auto":
            var threshold = 100
            if args.count >= 2 {
                let cleaned = args[1].replacingOccurrences(of: "%", with: "")
                guard let parsed = Int(cleaned), (5...100).contains(parsed) else {
                    fail(ui: ui, json: json, message: "Usage: bb lowpower auto <5-100>%", exitCode: 2)
                }
                threshold = parsed
            }
            let policy = LowPowerModePolicy(autoEnableOnBattery: true, batteryThresholdPercent: threshold, autoRestoreOnAC: true)
            sendControlCommand(.setLowPowerPolicy(policy), label: "Auto Low Power Mode -> ON (≤\(threshold)% on battery, restore on AC)", ui: ui, client: client, json: json)

        default:
            fail(ui: ui, json: json, message: "Usage: bb lowpower <status|on|off|auto <threshold%>>", exitCode: 2)
        }
    }

    private static func readSystemLowPowerMode() -> Bool {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
        proc.arguments = ["-g"]
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = Pipe()
        do {
            try proc.run()
            proc.waitUntilExit()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            if let text = String(data: data, encoding: .utf8) {
                for line in text.split(whereSeparator: \.isNewline) {
                    let trimmed = line.trimmingCharacters(in: .whitespaces).lowercased()
                    if trimmed.hasPrefix("lowpowermode") {
                        return trimmed.hasSuffix("1")
                    }
                }
            }
        } catch {
            return false
        }
        return false
    }
}
