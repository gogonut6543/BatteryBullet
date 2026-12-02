import Foundation
import Darwin
import BatteryBulletCore
import BatteryBulletHardware
import BatteryBulletIPC
import BatteryBulletIntelligence

@main
struct BatteryBulletCLIMain {
    static let cliVersion = "2.0.0"

    static func main() {
        let rawArgs = Array(CommandLine.arguments.dropFirst())
        let parsed = parseGlobalFlags(rawArgs)
        let ui = ANSIFormatter(forceNoColor: parsed.noColor)
        // Without the daemon, drive macOS's own charge limit directly (works on macOS 27, no root).
        BatteryBulletIPCClient.localFallback = { LocalNativeControl.shared.handle($0) }
        let client = BatteryBulletIPCClient(socketPath: parsed.socketPath)
        let hardware = HardwareTelemetryProvider()

        guard let command = parsed.positional.first?.lowercased() else {
            runStatus(ui: ui, client: client, hardware: hardware, json: parsed.json)
            return
        }

        let subargs = Array(parsed.positional.dropFirst())

        switch command {
        case "help", "-h", "--help":
            printHelp(ui: ui)

        case "--version", "-v", "version":
            if parsed.json {
                ANSIFormatter.printJSON(["name": "bb", "product": "BatteryBullet", "version": cliVersion])
            } else {
                print("bb (BatteryBullet CLI) v\(cliVersion)")
            }

        case "status":
            runStatus(ui: ui, client: client, hardware: hardware, json: parsed.json)

        case "pd":
            runPD(ui: ui, client: client, hardware: hardware, json: parsed.json)

        case "cells":
            runCells(ui: ui, client: client, hardware: hardware, json: parsed.json)

        case "hogs":
            runHogs(ui: ui, client: client, hardware: hardware, json: parsed.json)

        case "health":
            runHealth(ui: ui, client: client, hardware: hardware, json: parsed.json)

        case "conflicts":
            runConflicts(ui: ui, hardware: hardware, json: parsed.json)

        case "limit":
            runLimit(args: subargs, ui: ui, client: client, json: parsed.json)

        case "sail", "sailing":
            runSail(args: subargs, ui: ui, client: client, json: parsed.json)

        case "heat":
            runHeat(args: subargs, ui: ui, client: client, json: parsed.json)

        case "topup":
            runTopUp(args: subargs, ui: ui, client: client, json: parsed.json)

        case "discharge":
            runDischarge(args: subargs, ui: ui, client: client, json: parsed.json)

        case "pause":
            sendControlCommand(.setManualPause(true), label: "Manual Charge Pause", ui: ui, client: client, json: parsed.json)

        case "resume":
            sendControlCommand(.setManualPause(false), label: "Resume Charging Policy", ui: ui, client: client, json: parsed.json)

        case "led":
            runLED(args: subargs, ui: ui, client: client, json: parsed.json)

        case "calibrate":
            runCalibrate(args: subargs, ui: ui, client: client, json: parsed.json)

        case "profiles":
            runProfiles(args: subargs, ui: ui, client: client, hardware: hardware, json: parsed.json)

        case "rails":
            runRails(ui: ui, hardware: hardware, json: parsed.json)

        case "sleep":
            runSleep(ui: ui, hardware: hardware, json: parsed.json)

        case "devices":
            runDevices(ui: ui, hardware: hardware, json: parsed.json)

        case "chargers":
            runChargers(args: subargs, ui: ui, client: client, hardware: hardware, json: parsed.json)

        case "routine":
            runRoutine(ui: ui, json: parsed.json)

        case "fan":
            runFan(args: subargs, ui: ui, client: client, hardware: hardware, json: parsed.json)

        case "lowpower", "lpm":
            runLowPower(args: subargs, ui: ui, client: client, hardware: hardware, json: parsed.json)

        case "daemon":
            runDaemon(args: subargs, ui: ui, client: client, json: parsed.json)

        default:
            fail(ui: ui, json: parsed.json, message: "Unknown command '\(command)'. Run 'bb help' for usage.", exitCode: 2)
        }
    }

    // MARK: - Argument Parsing

    struct ParsedArgs {
        var json: Bool = false
        var noColor: Bool = false
        var socketPath: String? = nil
        var positional: [String] = []
    }

    static func parseGlobalFlags(_ args: [String]) -> ParsedArgs {
        var out = ParsedArgs()
        var idx = 0
        while idx < args.count {
            let arg = args[idx]
            if arg == "--json" || arg == "-j" {
                out.json = true
                idx += 1
            } else if arg == "--no-color" {
                out.noColor = true
                idx += 1
            } else if arg == "--socket", idx + 1 < args.count {
                out.socketPath = args[idx + 1]
                idx += 2
            } else {
                out.positional.append(arg)
                idx += 1
            }
        }
        return out
    }

    static func fetchTelemetryAndStatus(
        client: BatteryBulletIPCClient,
        hardware: HardwareTelemetryProvider
    ) -> (snapshot: BatteryTelemetrySnapshot, daemonStatus: DaemonStatus?, daemonReachable: Bool) {
        if client.isDaemonReachable() {
            let response = client.send(.getStatus, timeout: 1.5)
            if response.ok, let status = response.status {
                let snap = status.latestTelemetry ?? hardware.readSnapshot()
                return (snap, status, true)
            }
        }
        return (hardware.readSnapshot(), nil, false)
    }

    // MARK: - Telemetry & Read Commands

    static func runStatus(
        ui: ANSIFormatter,
        client: BatteryBulletIPCClient,
        hardware: HardwareTelemetryProvider,
        json: Bool
    ) {
        let (snap, daemonStatus, reachable) = fetchTelemetryAndStatus(client: client, hardware: hardware)
        let engine = AutomationEngine()
        let profiles = engine.loadProfiles()
        let charger = hardware.currentChargerFingerprint(snapshot: snap)
        let match = engine.evaluate(profiles: profiles, snapshot: snap, charger: charger)

        if json {
            struct StatusPayload: Encodable {
                let daemonReachable: Bool
                let daemonStatus: DaemonStatus?
                let telemetry: BatteryTelemetrySnapshot
                let matchedProfile: AutomationMatch?
            }
            ANSIFormatter.printJSON(
                StatusPayload(
                    daemonReachable: reachable,
                    daemonStatus: daemonStatus,
                    telemetry: snap,
                    matchedProfile: match
                )
            )
            return
        }

        let flowMode = snap.powerFlow.flowMode
        let modeBadge: String
        switch flowMode {
        case .directWallBypass: modeBadge = ui.badge("WALL BYPASS", style: .emerald)
        case .charging:         modeBadge = ui.badge("CHARGING", style: .orange)
        case .hybridBoost:      modeBadge = ui.badge("HYBRID BOOST", style: .amber)
        case .onBattery:        modeBadge = ui.badge("ON BATTERY", style: .neutral)
        }

        let barStyle: ANSIFormatter.BadgeStyle = snap.stateOfCharge <= 20
            ? .crimson
            : (flowMode == .directWallBypass ? .emerald : .orange)
        let socBar = ui.bar(percent: Double(snap.stateOfCharge), width: 26, style: barStyle)

        let wallStr = snap.isExternalConnected
            ? String(format: "%.1fW · %.1fV", snap.powerFlow.wallInputWatts, snap.powerFlow.inputVoltageVolts)
            : "UNPLUGGED"
        let macStr = String(format: "%.1fW", snap.powerFlow.systemLoadWatts)
        let batSign = snap.powerFlow.batteryPowerWatts >= 0 ? "+" : ""
        let batStr = String(format: "%@%.1fW", batSign, snap.powerFlow.batteryPowerWatts)
        let arrowColor = flowMode == .directWallBypass ? ui.emerald("──▶") : ui.orange("──▶")

        let schematic =
            ui.dim("[") + ui.whiteBold("WALL") + " " + ui.cyan(wallStr) + ui.dim("] ")
            + arrowColor + " "
            + ui.dim("[") + ui.whiteBold("MAC") + " " + ui.orangeBold(macStr) + ui.dim("] ")
            + arrowColor + " "
            + ui.dim("[") + ui.whiteBold("BAT") + " " + ui.whiteBold("\(snap.stateOfCharge)%") + " · " + batStr + ui.dim("]")

        let tempStr = formatTemp(snap.thermals.batteryTempC, ui: ui)
        let fanStr = snap.fan.fanCount > 0
            ? String(format: "%.0f RPM (%.0f%%)", snap.fan.rpmActual, snap.fan.percentOfMax)
            : "Fanless"

        let timeDetail: String
        if let ttf = snap.timeToFullMinutes, snap.isCharging, ttf > 0 {
            timeDetail = "Full in \(formatMinutes(ttf))"
        } else if let tte = snap.timeRemainingMinutes, !snap.isExternalConnected, tte > 0 {
            timeDetail = "Remaining \(formatMinutes(tte))"
        } else if flowMode == .directWallBypass {
            timeDetail = "Resting on direct AC power"
        } else {
            timeDetail = snap.isExternalConnected ? "External AC connected" : "On battery"
        }

        var lines: [String] = [
            schematic,
            ui.separator(width: 76),
            ui.kv("Charge Level", "\(socBar)  \(ui.whiteBold("\(snap.stateOfCharge)%")) " + ui.dim(String(format: "(raw %.1f%%)", snap.exactStateOfCharge))),
            ui.kv("Status", timeDetail),
            ui.kv(
                "Battery Health",
                String(
                    format: "%.1f%% design  %d / %d mAh  ·  %d cycles",
                    snap.capacity.healthPercentDesign,
                    snap.capacity.fullChargeCapacityMah,
                    snap.capacity.designCapacityMah,
                    snap.capacity.cycleCount
                )
            ),
            ui.kv("Thermals & Fan", "\(tempStr)   \(ui.dim("│"))   Fan: \(fanStr)"),
            ui.kv(
                "Pack & Cells",
                String(
                    format: "%.2fV (%.2fA)   ·   %d cells   ·   Δ %d mV (%@)",
                    snap.powerFlow.batteryVoltageVolts,
                    snap.powerFlow.batteryCurrentAmps,
                    snap.cells.cellMillivolts.count,
                    snap.cells.imbalanceMillivolts,
                    LongevityAnalyzer.cellBalanceGrade(forMillivolts: Double(snap.cells.imbalanceMillivolts))
                )
            )
        ]

        if let st = daemonStatus {
            let p = st.activePolicy
            let sailStr = p.sailing.enabled ? "ON (-\(p.sailing.dropPercent)%, floor \(p.sailingFloorPercent)%)" : "OFF"
            let heatStr = p.heatProtection.enabled
                ? String(format: "ON (≥%.0f°C / resume %.0f°C)", p.heatProtection.maxTempC, p.heatProtection.resumeTempC)
                : "OFF"
            let daemonBadge = st.isRunningAsRoot ? ui.emerald("ROOT DAEMON") : ui.amber("USER DAEMON")
            lines.append(ui.separator(width: 76))
            lines.append(ui.kv("Daemon", "\(daemonBadge)  \(ui.whiteBold(st.controlState.rawValue.uppercased()))  (\(st.smcCapabilities.chargeInhibitBackend.rawValue))"))
            lines.append(ui.kv("Charge Policy", "Limit \(ui.orangeBold("\(p.chargeLimit)%"))  ·  Sailing \(sailStr)"))
            lines.append(ui.kv("Heat & LED", "Heat Guard \(heatStr)  ·  LED \(p.magSafeLED.displayName)"))
        } else {
            lines.append(ui.separator(width: 76))
            lines.append(ui.kv("Daemon", ui.amber("MONITORING ONLY") + ui.dim(" (run 'bb daemon install' for hardware control)")))
        }

        if let match {
            lines.append(ui.kv("Smart Profile", ui.orangeBold(match.profile.name) + ui.dim(" — \(match.reason)")))
        }

        print(ui.panel(title: "BATTERYBULLET // LIVE TELEMETRY", badge: modeBadge, lines: lines, width: 76))
    }

    static func runPD(
        ui: ANSIFormatter,
        client: BatteryBulletIPCClient,
        hardware: HardwareTelemetryProvider,
        json: Bool
    ) {
        let (snap, _, _) = fetchTelemetryAndStatus(client: client, hardware: hardware)
        let ad = snap.adapter

        if json {
            struct PDPayload: Encodable {
                let adapter: AdapterPDMetrics
                let inputVoltageVolts: Double
                let inputCurrentAmps: Double
                let wallInputWatts: Double
                let adapterEfficiencyLossWatts: Double
            }
            ANSIFormatter.printJSON(
                PDPayload(
                    adapter: ad,
                    inputVoltageVolts: snap.powerFlow.inputVoltageVolts,
                    inputCurrentAmps: snap.powerFlow.inputCurrentAmps,
                    wallInputWatts: snap.powerFlow.wallInputWatts,
                    adapterEfficiencyLossWatts: snap.powerFlow.adapterEfficiencyLossWatts
                )
            )
            return
        }

        let badge = ad.isConnected ? ui.badge("\(ad.ratedWatts)W USB-PD", style: .emerald) : ui.badge("DISCONNECTED", style: .neutral)
        var lines: [String] = [
            ui.kv("Adapter", ad.isConnected ? ui.whiteBold(ad.description) : ui.muted("No external power adapter")),
            ui.kv("Rated Power", ad.isConnected ? "\(ad.ratedWatts)W  (ID: \(ad.adapterID)\(ad.isWireless ? ", Wireless" : ""))" : "—"),
            ui.kv("Negotiated Rail", ad.isConnected ? String(format: "%.2fV @ %.2fA  (Active PDO #%d)", ad.negotiatedVoltageVolts, ad.negotiatedCurrentAmps, ad.activePDOIndex) : "—"),
            ui.kv("Live DC-In", String(format: "%.2fW  (%.2fV / %.2fA · Loss %.2fW)", snap.powerFlow.wallInputWatts, snap.powerFlow.inputVoltageVolts, snap.powerFlow.inputCurrentAmps, snap.powerFlow.adapterEfficiencyLossWatts))
        ]

        if !ad.pdoProfiles.isEmpty {
            lines.append(ui.separator(width: 72))
            let rows = ad.pdoProfiles.map { pdo -> [String] in
                let isAct = pdo.isActive || pdo.index == ad.activePDOIndex
                let marker = isAct ? ui.orangeBold("▸ ACTIVE") : ui.dim("available")
                let idxStr = isAct ? ui.orangeBold("#\(pdo.index)") : "#\(pdo.index)"
                return [
                    idxStr,
                    String(format: "%.2f V", pdo.maxVoltageVolts),
                    String(format: "%.2f A", pdo.maxCurrentAmps),
                    String(format: "%.1f W", pdo.maxWatts),
                    marker
                ]
            }
            let tbl = ui.table(
                headers: ["PDO", "Voltage", "Current", "Max Power", "State"],
                rows: rows,
                rightAlignColumns: [1, 2, 3]
            )
            lines.append(contentsOf: tbl.split(separator: "\n", omittingEmptySubsequences: false).map(String.init))
        } else if ad.isConnected {
            lines.append(ui.dim("No USB-PD UsbHvcMenu PDO table reported by adapter."))
        }

        print(ui.panel(title: "USB-C POWER DELIVERY MATRIX", badge: badge, lines: lines, width: 72))
    }

    static func runCells(
        ui: ANSIFormatter,
        client: BatteryBulletIPCClient,
        hardware: HardwareTelemetryProvider,
        json: Bool
    ) {
        let (snap, _, _) = fetchTelemetryAndStatus(client: client, hardware: hardware)
        let cells = snap.cells
        let grade = LongevityAnalyzer.cellBalanceGrade(forMillivolts: Double(cells.imbalanceMillivolts))

        if json {
            struct CellsPayload: Encodable {
                let cells: CellVoltageMetrics
                let balanceGrade: String
                let packVoltageVolts: Double
                let batteryCurrentAmps: Double
                let batteryTempC: Double
            }
            ANSIFormatter.printJSON(
                CellsPayload(
                    cells: cells,
                    balanceGrade: grade,
                    packVoltageVolts: snap.powerFlow.batteryVoltageVolts,
                    batteryCurrentAmps: snap.powerFlow.batteryCurrentAmps,
                    batteryTempC: snap.thermals.batteryTempC
                )
            )
            return
        }

        let badgeStyle: ANSIFormatter.BadgeStyle = {
            switch grade {
            case "EXCELLENT": return .emerald
            case "GOOD": return .orange
            case "FAIR": return .amber
            default: return .crimson
            }
        }()

        var lines: [String] = [
            ui.kv("Pack Total", "\(ui.whiteBold("\(cells.packVoltageMillivolts) mV"))  " + ui.dim(String(format: "(%.3f V)", Double(cells.packVoltageMillivolts) / 1000.0))),
            ui.kv("Imbalance (Δ)", "\(ui.whiteBold("\(cells.imbalanceMillivolts) mV"))   Min \(cells.minCellMillivolts) mV  ·  Max \(cells.maxCellMillivolts) mV"),
            ui.separator(width: 72)
        ]

        if cells.cellMillivolts.isEmpty {
            lines.append(ui.amber("No per-cell SMC voltage keys (BC1V–BC3V) available on this system."))
        } else {
            let maxMv = max(4400, cells.maxCellMillivolts)
            let minScale = 3000
            for (idx, mv) in cells.cellMillivolts.enumerated() {
                let pct = Double(max(0, mv - minScale)) / Double(max(1, maxMv - minScale)) * 100.0
                let deltaFromMin = mv - cells.minCellMillivolts
                let deltaTag = deltaFromMin == 0 ? ui.dim("ref") : ui.muted("+\(deltaFromMin) mV")
                let bar = ui.bar(percent: pct, width: 28, style: badgeStyle)
                lines.append("  \(ui.whiteBold("CELL \(idx + 1)"))  \(bar)  \(ui.whiteBold("\(mv) mV"))  \(deltaTag)")
            }
        }

        print(ui.panel(title: "SERIES CELL VOLTAGE DIAGNOSTICS", badge: ui.badge(grade, style: badgeStyle), lines: lines, width: 72))
    }

    static func runHogs(
        ui: ANSIFormatter,
        client: BatteryBulletIPCClient,
        hardware: HardwareTelemetryProvider,
        json: Bool
    ) {
        let (snap, _, _) = fetchTelemetryAndStatus(client: client, hardware: hardware)
        let remainingWh = max(10.0, Double(snap.capacity.currentCapacityMah) * max(10.0, snap.powerFlow.batteryVoltageVolts) / 1000.0)
        let sysWatts = max(4.0, snap.powerFlow.systemLoadWatts)
        let hogs = hardware.sampleTopEnergyApps(limit: 10, totalSystemWatts: sysWatts, batteryRemainingWh: remainingWh)

        if json {
            struct HogsPayload: Encodable {
                let systemLoadWatts: Double
                let batteryRemainingWh: Double
                let processes: [AppEnergyUsage]
            }
            ANSIFormatter.printJSON(HogsPayload(systemLoadWatts: sysWatts, batteryRemainingWh: remainingWh, processes: hogs))
            return
        }

        var lines: [String] = [
            ui.kv("System Draw", String(format: "%.1fW total   ·   Est. Battery Energy %.1f Wh", sysWatts, remainingWh)),
            ui.separator(width: 78)
        ]

        if hogs.isEmpty {
            lines.append(ui.muted("No active energy-consuming processes sampled."))
        } else {
            let rows = hogs.map { app -> [String] in
                let wattsColor = app.estimatedWatts >= 6.0 ? ui.crimson(String(format: "%.2f W", app.estimatedWatts))
                    : (app.estimatedWatts >= 2.0 ? ui.amber(String(format: "%.2f W", app.estimatedWatts)) : ui.emerald(String(format: "%.2f W", app.estimatedWatts)))
                let saved = app.estimatedMinutesSavedIfQuit > 0 ? "+\(app.estimatedMinutesSavedIfQuit)m" : "—"
                let trimmedName = app.name.count > 24 ? String(app.name.prefix(23)) + "…" : app.name
                return [
                    "\(app.pid)",
                    ui.whiteBold(trimmedName),
                    String(format: "%.1f%%", app.cpuPercent),
                    wattsColor,
                    String(format: "%.0f MB", app.memoryMB),
                    ui.cyan(saved)
                ]
            }
            let tbl = ui.table(
                headers: ["PID", "Process", "CPU", "Est. Draw", "Mem", "Save If Quit"],
                rows: rows,
                rightAlignColumns: [0, 2, 3, 4, 5]
            )
            lines.append(contentsOf: tbl.split(separator: "\n", omittingEmptySubsequences: false).map(String.init))
        }

        print(ui.panel(title: "PER-APP ENERGY HOGS", badge: ui.badge("TOP \(hogs.count)", style: .orange), lines: lines, width: 78))
    }

    static func runHealth(
        ui: ANSIFormatter,
        client: BatteryBulletIPCClient,
        hardware: HardwareTelemetryProvider,
        json: Bool
    ) {
        let (snap, _, _) = fetchTelemetryAndStatus(client: client, hardware: hardware)
        let store = LongevityStore()
        let samples = store.recentSamples(hours: 168)
        let dailies = store.dailySummaries(days: 30)
        let calibrations = store.calibrationRecords()
        let analyzer = LongevityAnalyzer()
        let report = analyzer.analyze(
            snapshot: snap,
            samples: samples,
            dailies: dailies,
            calibrations: calibrations
        )

        if json {
            struct HealthPayload: Encodable {
                let capacity: CapacityMetrics
                let report: LongevityReport
                let sampleCount7d: Int
                let dailySummaryCount30d: Int
            }
            ANSIFormatter.printJSON(
                HealthPayload(
                    capacity: snap.capacity,
                    report: report,
                    sampleCount7d: samples.count,
                    dailySummaryCount30d: dailies.count
                )
            )
            return
        }

        let gradeStyle: ANSIFormatter.BadgeStyle = {
            switch report.grade {
            case "S", "A+": return .emerald
            case "A": return .orange
            case "B": return .amber
            default: return .crimson
            }
        }()

        let scoreBar = ui.bar(percent: Double(report.longevityScore), width: 26, style: gradeStyle)
        let monthsStr = report.projection.estimatedMonthsTo80Percent.map { $0 == 0 ? "At/below 80%" : "\($0) months" } ?? "60+ months"
        let calStr = report.calibrationDueInDays == 0 ? ui.amberBold("DUE NOW") : "Due in \(report.calibrationDueInDays) days"

        var lines: [String] = [
            ui.kv("Longevity Score", "\(scoreBar)  \(ui.whiteBold("\(report.longevityScore)/100"))"),
            ui.kv("Assessment", report.headline),
            ui.separator(width: 78),
            ui.kv("Design Health", String(format: "%.1f%%  (%d / %d mAh)", snap.capacity.healthPercentDesign, snap.capacity.fullChargeCapacityMah, snap.capacity.designCapacityMah)),
            ui.kv("Nominal Health", String(format: "%.1f%%  (%d / %d mAh)", snap.capacity.healthPercentNominal, snap.capacity.fullChargeCapacityMah, snap.capacity.nominalCapacityMah)),
            ui.kv("Cycle Projection", "\(report.projection.currentCycles) / \(report.projection.designCycleLimit) cycles  ·  ~\(String(format: "%.1f", report.projection.estimatedCyclesPerMonth))/mo  ·  80% in \(ui.whiteBold(monthsStr))"),
            ui.kv("Wear Rate", String(format: "%.2f%% per 100 cycles", report.projection.estimatedWearPercentPer100Cycles)),
            ui.separator(width: 78),
            ui.kv("7d Stress >85%", String(format: "%.0f min (%.1f hrs)", report.stress.highVoltageMinutesLast7Days, report.stress.highVoltageMinutesLast7Days / 60.0)),
            ui.kv("7d Stress >36°C", String(format: "%.0f min (%.1f hrs)", report.stress.thermalStressMinutesLast7Days, report.stress.thermalStressMinutesLast7Days / 60.0)),
            ui.kv("Cell Balance", String(format: "Avg Δ %.1f mV  [%@]", report.stress.averageCellImbalanceMv, report.stress.cellBalanceGrade)),
            ui.kv("Calibration", calStr)
        ]

        if !report.recommendations.isEmpty {
            lines.append(ui.separator(width: 78))
            lines.append(ui.orangeBold("RECOMMENDATIONS"))
            for rec in report.recommendations {
                for (idx, wrapped) in wrapText(rec, width: 70).enumerated() {
                    let prefix = idx == 0 ? "  \(ui.orange("▸")) " : "    "
                    lines.append("\(prefix)\(wrapped)")
                }
            }
        }

        print(ui.panel(title: "LONGEVITY INTELLIGENCE REPORT", badge: ui.badge("GRADE \(report.grade)", style: gradeStyle), lines: lines, width: 78))
    }

    static func runConflicts(
        ui: ANSIFormatter,
        hardware: HardwareTelemetryProvider,
        json: Bool
    ) {
        let conflicts = hardware.detectConflicts()

        if json {
            ANSIFormatter.printJSON(conflicts)
            return
        }

        let badge: String
        if conflicts.contains(where: { $0.severity == .high }) {
            badge = ui.badge("\(conflicts.count) CONFLICT(S)", style: .crimson)
        } else if !conflicts.isEmpty {
            badge = ui.badge("\(conflicts.count) NOTICE(S)", style: .amber)
        } else {
            badge = ui.badge("ALL CLEAR", style: .emerald)
        }

        var lines: [String] = []
        if conflicts.isEmpty {
            lines.append(ui.emeraldBold("● No competing battery charge limiters detected."))
            lines.append(ui.dim("Safe to run BatteryBullet hardware charge enforcement."))
        } else {
            for (idx, item) in conflicts.enumerated() {
                if idx > 0 { lines.append(ui.separator(width: 76)) }
                let sevBadge: String
                switch item.severity {
                case .high:   sevBadge = ui.badge("HIGH", style: .crimson)
                case .medium: sevBadge = ui.badge("MEDIUM", style: .amber)
                case .info:   sevBadge = ui.badge("INFO", style: .neutral)
                }
                let runTag = item.isRunning ? ui.crimson(" [RUNNING]") : ui.muted(" [INSTALLED]")
                lines.append("\(sevBadge)  \(ui.whiteBold(item.name))\(runTag)")
                for l in wrapText(item.detail, width: 70) {
                    lines.append("  \(l)")
                }
                for l in wrapText("Fix: \(item.remediation)", width: 70) {
                    lines.append("  \(ui.cyan(l))")
                }
            }
        }

        print(ui.panel(title: "CHARGE CONTROLLER CONFLICT SCAN", badge: badge, lines: lines, width: 76))
    }

    static func runProfiles(
        args: [String],
        ui: ANSIFormatter,
        client: BatteryBulletIPCClient,
        hardware: HardwareTelemetryProvider,
        json: Bool
    ) {
        if let first = args.first?.lowercased(), first != "list" {
            fail(ui: ui, json: json, message: "Usage: bb profiles [list] [--json]", exitCode: 2)
        }

        let engine = AutomationEngine()
        let profiles = engine.loadProfiles()
        let (snap, _, _) = fetchTelemetryAndStatus(client: client, hardware: hardware)
        let charger = hardware.currentChargerFingerprint(snapshot: snap)
        let match = engine.evaluate(profiles: profiles, snapshot: snap, charger: charger)

        if json {
            struct ProfilesPayload: Encodable {
                let profiles: [AutomationProfile]
                let activeMatch: AutomationMatch?
            }
            ANSIFormatter.printJSON(ProfilesPayload(profiles: profiles, activeMatch: match))
            return
        }

        let badge = match != nil ? ui.badge("ACTIVE: \(match!.profile.name.uppercased())", style: .orange) : ui.badge("\(profiles.count) PROFILES", style: .neutral)

        var lines: [String] = []
        if let match {
            lines.append(ui.kv("Matched Now", "\(ui.orangeBold(match.profile.name))  —  \(match.reason)"))
            lines.append(ui.separator(width: 78))
        }

        let rows = profiles.sorted { $0.priority > $1.priority }.map { p -> [String] in
            let isMatched = match?.profile.id == p.id
            let statusStr = !p.isEnabled ? ui.dim("OFF") : (isMatched ? ui.orangeBold("● LIVE") : ui.emerald("ON"))
            let nameStr = isMatched ? ui.orangeBold(p.name) : ui.whiteBold(p.name)
            let limitStr = p.topUpOnMatch ? ui.orange("100% Top-Up") : "\(p.chargeLimit)%"
            let sailStr = p.sailingEnabled ? "-\(p.sailingDrop)%" : "off"
            return [
                statusStr,
                "P\(p.priority)",
                nameStr,
                describeTrigger(p.trigger),
                limitStr,
                sailStr,
                String(format: "%.0f°C", p.heatProtectionMaxC)
            ]
        }

        let tbl = ui.table(
            headers: ["State", "Pri", "Profile", "Trigger", "Limit", "Sail", "Heat"],
            rows: rows,
            rightAlignColumns: [4, 5, 6]
        )
        lines.append(contentsOf: tbl.split(separator: "\n", omittingEmptySubsequences: false).map(String.init))

        print(ui.panel(title: "SMART AUTOMATION PROFILES", badge: badge, lines: lines, width: 78))
    }

    // MARK: - Control Commands

    static func runLimit(args: [String], ui: ANSIFormatter, client: BatteryBulletIPCClient, json: Bool) {
        guard let raw = args.first, let pct = Int(raw), (20...100).contains(pct) else {
            fail(ui: ui, json: json, message: "Usage: bb limit <20-100>", exitCode: 2)
        }
        sendControlCommand(.setLimit(pct), label: "Charge Limit -> \(pct)%", ui: ui, client: client, json: json)
    }

    static func runSail(args: [String], ui: ANSIFormatter, client: BatteryBulletIPCClient, json: Bool) {
        guard let toggle = args.first?.lowercased() else {
            fail(ui: ui, json: json, message: "Usage: bb sail <on|off> [dropPercent 1-30]", exitCode: 2)
        }
        let enabled: Bool
        switch toggle {
        case "on", "true", "enable", "1": enabled = true
        case "off", "false", "disable", "0": enabled = false
        default:
            fail(ui: ui, json: json, message: "Usage: bb sail <on|off> [dropPercent 1-30]", exitCode: 2)
        }
        var drop = 5
        if args.count >= 2 {
            guard let parsedDrop = Int(args[1]), (1...30).contains(parsedDrop) else {
                fail(ui: ui, json: json, message: "Sailing drop must be an integer between 1 and 30.", exitCode: 2)
            }
            drop = parsedDrop
        }
        sendControlCommand(
            .setSailing(enabled: enabled, dropPercent: drop),
            label: "Sailing Mode -> \(enabled ? "ON (-\(drop)%)" : "OFF")",
            ui: ui,
            client: client,
            json: json
        )
    }

    static func runHeat(args: [String], ui: ANSIFormatter, client: BatteryBulletIPCClient, json: Bool) {
        guard let toggle = args.first?.lowercased() else {
            fail(ui: ui, json: json, message: "Usage: bb heat <on|off> [maxC] [resumeC]", exitCode: 2)
        }
        let enabled: Bool
        switch toggle {
        case "on", "true", "enable", "1": enabled = true
        case "off", "false", "disable", "0": enabled = false
        default:
            fail(ui: ui, json: json, message: "Usage: bb heat <on|off> [maxC] [resumeC]", exitCode: 2)
        }

        var maxC = 36.0
        var resumeC = 32.0
        if args.count >= 2 {
            guard let parsedMax = Double(args[1]), (28.0...45.0).contains(parsedMax) else {
                fail(ui: ui, json: json, message: "maxC must be between 28 and 45 °C.", exitCode: 2)
            }
            maxC = parsedMax
            resumeC = max(20.0, maxC - 4.0)
        }
        if args.count >= 3 {
            guard let parsedResume = Double(args[2]), parsedResume >= 20.0, parsedResume < maxC else {
                fail(ui: ui, json: json, message: "resumeC must be between 20°C and maxC (\(Int(maxC))°C).", exitCode: 2)
            }
            resumeC = parsedResume
        }

        sendControlCommand(
            .setHeatProtection(enabled: enabled, maxTempC: maxC, resumeTempC: resumeC),
            label: enabled ? String(format: "Heat Protection -> ON (≥%.1f°C / resume %.1f°C)", maxC, resumeC) : "Heat Protection -> OFF",
            ui: ui,
            client: client,
            json: json
        )
    }

    static func runTopUp(args: [String], ui: ANSIFormatter, client: BatteryBulletIPCClient, json: Bool) {
        if let first = args.first?.lowercased() {
            if first == "cancel" || first == "stop" || first == "off" {
                sendControlCommand(.cancelTopUp, label: "Cancel One-Shot Top-Up", ui: ui, client: client, json: json)
                return
            } else if first != "start" && first != "on" {
                fail(ui: ui, json: json, message: "Usage: bb topup [cancel]", exitCode: 2)
            }
        }
        sendControlCommand(.startTopUp, label: "Start One-Shot Top-Up to 100%", ui: ui, client: client, json: json)
    }

    static func runDischarge(args: [String], ui: ANSIFormatter, client: BatteryBulletIPCClient, json: Bool) {
        if let first = args.first?.lowercased(), first == "stop" || first == "cancel" || first == "off" {
            sendControlCommand(.stopDischarge, label: "Stop Active Discharge", ui: ui, client: client, json: json)
            return
        }

        var target: Int? = nil
        var idx = 0
        while idx < args.count {
            let token = args[idx].lowercased()
            if token == "--to" || token == "-t" {
                guard idx + 1 < args.count, let pct = Int(args[idx + 1]), (15...95).contains(pct) else {
                    fail(ui: ui, json: json, message: "Usage: bb discharge [--to <15-95> | stop]", exitCode: 2)
                }
                target = pct
                idx += 2
            } else if let pct = Int(token), (15...95).contains(pct) {
                target = pct
                idx += 1
            } else {
                fail(ui: ui, json: json, message: "Usage: bb discharge [--to <15-95> | stop]", exitCode: 2)
            }
        }

        let label = target.map { "Start Active Discharge -> \($0)%" } ?? "Start Active Discharge -> Charge Limit"
        sendControlCommand(.startDischarge(targetPercent: target), label: label, ui: ui, client: client, json: json)
    }

    static func runLED(args: [String], ui: ANSIFormatter, client: BatteryBulletIPCClient, json: Bool) {
        guard let raw = args.first?.lowercased() else {
            fail(ui: ui, json: json, message: "Usage: bb led <auto|off|green|amber|sync>", exitCode: 2)
        }
        let mode: MagSafeLEDMode
        switch raw {
        case "auto", "system": mode = .auto
        case "off": mode = .off
        case "green": mode = .green
        case "amber", "orange": mode = .amber
        case "sync", "syncstate", "smart": mode = .syncState
        default:
            fail(ui: ui, json: json, message: "Usage: bb led <auto|off|green|amber|sync>", exitCode: 2)
        }
        sendControlCommand(.setMagSafeLED(mode), label: "MagSafe LED -> \(mode.displayName)", ui: ui, client: client, json: json)
    }

    static func runCalibrate(args: [String], ui: ANSIFormatter, client: BatteryBulletIPCClient, json: Bool) {
        guard let sub = args.first?.lowercased() else {
            fail(ui: ui, json: json, message: "Usage: bb calibrate <start|cancel|status>", exitCode: 2)
        }

        switch sub {
        case "start":
            var low = 15
            var hold = 45
            var rest = 30
            var idx = 1
            while idx < args.count {
                let flag = args[idx].lowercased()
                if flag == "--low", idx + 1 < args.count, let v = Int(args[idx + 1]), (10...30).contains(v) {
                    low = v
                    idx += 2
                } else if flag == "--hold", idx + 1 < args.count, let v = Int(args[idx + 1]), (10...120).contains(v) {
                    hold = v
                    idx += 2
                } else if flag == "--rest", idx + 1 < args.count, let v = Int(args[idx + 1]), (10...120).contains(v) {
                    rest = v
                    idx += 2
                } else {
                    fail(ui: ui, json: json, message: "Usage: bb calibrate start [--low 10-30] [--hold 10-120] [--rest 10-120]", exitCode: 2)
                }
            }
            sendControlCommand(
                .startCalibration(lowTargetPercent: low, holdMinutesAtFull: hold, restMinutesAtLow: rest),
                label: "Start Guided Calibration (low \(low)%, hold \(hold)m, rest \(rest)m)",
                ui: ui,
                client: client,
                json: json
            )

        case "cancel", "stop":
            sendControlCommand(.cancelCalibration, label: "Cancel Guided Calibration", ui: ui, client: client, json: json)

        case "status":
            let store = LongevityStore()
            let lastRecord = store.calibrationRecords().first
            let response = client.isDaemonReachable() ? client.send(.getStatus) : DaemonResponse(ok: false, message: "Daemon not running")
            let calState = response.status?.calibration ?? CalibrationState()

            if json {
                struct CalStatusPayload: Encodable {
                    let daemonReachable: Bool
                    let state: CalibrationState
                    let lastRecord: CalibrationRecord?
                }
                ANSIFormatter.printJSON(
                    CalStatusPayload(
                        daemonReachable: response.ok,
                        state: calState,
                        lastRecord: lastRecord
                    )
                )
                return
            }

            let badge = calState.isRunning
                ? ui.badge(calState.phase.rawValue.uppercased(), style: .orange)
                : ui.badge(calState.phase.rawValue.uppercased(), style: .neutral)
            let progressBar = ui.bar(percent: calState.progressPercent, width: 28, style: calState.isRunning ? .orange : .emerald)

            var lines: [String] = [
                ui.kv("Phase", ui.whiteBold(calState.phase.rawValue)),
                ui.kv("Progress", "\(progressBar)  \(String(format: "%.0f%%", calState.progressPercent))"),
                ui.kv("Message", calState.statusMessage),
                ui.kv("Parameters", "Low \(calState.lowTargetPercent)%  ·  Hold \(calState.holdMinutesAtFull)m  ·  Rest \(calState.restMinutesAtLow)m")
            ]
            if let last = lastRecord {
                let df = DateFormatter()
                df.dateStyle = .medium
                df.timeStyle = .short
                lines.append(ui.separator(width: 72))
                lines.append(
                    ui.kv(
                        "Last Completed",
                        "\(df.string(from: last.completedAt))  (\(last.capacityBeforeMah) → \(last.capacityAfterMah) mAh @ \(last.cycleCountAtRun) cycles)"
                    )
                )
            } else {
                lines.append(ui.kv("Last Completed", ui.muted("No calibration recorded yet")))
            }
            print(ui.panel(title: "GUIDED CALIBRATION STATUS", badge: badge, lines: lines, width: 72))

        default:
            fail(ui: ui, json: json, message: "Usage: bb calibrate <start|cancel|status>", exitCode: 2)
        }
    }

    static func runDaemon(args: [String], ui: ANSIFormatter, client: BatteryBulletIPCClient, json: Bool) {
        let sub = args.first?.lowercased() ?? "status"

        switch sub {
        case "status":
            let installed = DaemonInstaller.isInstalled()
            let reachable = client.isDaemonReachable()
            let response = reachable ? client.send(.getStatus) : nil
            let status = response?.status

            if json {
                struct DaemonStatusPayload: Encodable {
                    let installed: Bool
                    let reachable: Bool
                    let socketPath: String?
                    let status: DaemonStatus?
                }
                ANSIFormatter.printJSON(
                    DaemonStatusPayload(
                        installed: installed,
                        reachable: reachable,
                        socketPath: client.activeSocketPath,
                        status: status
                    )
                )
                return
            }

            let badge: String
            if let st = status, st.isRunningAsRoot {
                badge = ui.badge("ROOT ACTIVE", style: .emerald)
            } else if reachable {
                badge = ui.badge("USER MODE", style: .amber)
            } else {
                badge = ui.badge("OFFLINE", style: .crimson)
            }

            var lines: [String] = [
                ui.kv("LaunchDaemon", installed ? ui.emerald("Installed (\(BatteryBulletPaths.daemonPlistPath))") : ui.muted("Not installed")),
                ui.kv("IPC Socket", client.activeSocketPath ?? ui.muted("Not reachable"))
            ]
            if let st = status {
                lines.append(ui.separator(width: 74))
                lines.append(ui.kv("Version & Uptime", "v\(st.daemonVersion)  ·  up \(formatDuration(st.uptimeSeconds))"))
                lines.append(ui.kv("Control State", ui.whiteBold(st.controlState.rawValue.uppercased())))
                lines.append(ui.kv("Hardware Backend", "Inhibit: \(st.smcCapabilities.chargeInhibitBackend.rawValue)  ·  Discharge: \(st.smcCapabilities.dischargeBackend.rawValue)  ·  LED: \(st.smcCapabilities.supportsMagSafeLED ? "yes" : "no")"))
                lines.append(ui.kv("Last Action", st.lastHardwareAction))
                if let err = st.lastError, !err.isEmpty {
                    lines.append(ui.kv("Last Error", ui.crimson(err)))
                }
            } else {
                lines.append(ui.dim("Start privileged control with 'bb daemon install' or test with 'batterybulletd --user-mode'."))
            }

            print(ui.panel(title: "BATTERYBULLET DAEMON STATUS", badge: badge, lines: lines, width: 74))

        case "install":
            var customBinary: URL? = nil
            if args.count >= 3 && args[1] == "--binary" {
                customBinary = URL(fileURLWithPath: args[2])
            }
            guard let binaryURL = locateDaemonBinary(explicit: customBinary) else {
                fail(
                    ui: ui,
                    json: json,
                    message: "Could not locate 'batterybulletd' binary. Pass --binary <path> or run from an installed BatteryBullet.app bundle.",
                    exitCode: 1
                )
            }
            let result = DaemonInstaller.installWithAdminPrompt(daemonBinarySource: binaryURL)
            switch result {
            case .success(let msg):
                if json {
                    ANSIFormatter.printJSON(CLIActionPayload(ok: true, message: msg, binary: binaryURL.path))
                } else {
                    print(ui.emeraldBold("● Daemon installed: ") + msg)
                }
            case .failure(let err):
                fail(ui: ui, json: json, message: "Daemon install failed: \(err.localizedDescription)", exitCode: 1)
            }

        case "uninstall":
            let result = DaemonInstaller.uninstallWithAdminPrompt()
            switch result {
            case .success(let msg):
                if json {
                    ANSIFormatter.printJSON(CLIActionPayload(ok: true, message: msg))
                } else {
                    print(ui.emeraldBold("● Daemon uninstalled: ") + msg)
                }
            case .failure(let err):
                fail(ui: ui, json: json, message: "Daemon uninstall failed: \(err.localizedDescription)", exitCode: 1)
            }

        default:
            fail(ui: ui, json: json, message: "Usage: bb daemon <status|install|uninstall>", exitCode: 2)
        }
    }

    static func sendControlCommand(
        _ command: DaemonCommand,
        label: String,
        ui: ANSIFormatter,
        client: BatteryBulletIPCClient,
        json: Bool
    ) {
        let response = client.send(command)
        if json {
            ANSIFormatter.printJSON(response)
            if !response.ok { exit(1) }
            return
        }

        if response.ok {
            let stateTag = response.status.map { " [\($0.controlState.rawValue.uppercased())]" } ?? ""
            print("\(ui.emeraldBold("●")) \(ui.whiteBold(label))\(ui.orange(stateTag))")
            if !response.message.isEmpty {
                print("  \(ui.muted(response.message))")
            }
        } else {
            let hint = client.isDaemonReachable()
                ? ""
                : "\n  Hint: Install the helper via 'bb daemon install' or run 'batterybulletd --user-mode'."
            fputs("\(ui.crimsonBold("✖")) \(label) failed: \(response.message)\(hint)\n", stderr)
            exit(1)
        }
    }

    // MARK: - Help & Formatting Helpers

    static func printHelp(ui: ANSIFormatter) {
        func cmdRow(_ cmd: String, _ desc: String) -> String {
            "  " + ui.padRight(ui.whiteBold(cmd), to: 42) + desc
        }
        let lines: [String] = [
            ui.orangeBold("TELEMETRY & DIAGNOSTICS") + ui.dim("  (all support --json)"),
            cmdRow("bb status", "Live power flow, SoC, thermals, policy & profile"),
            cmdRow("bb rails", "Apple Silicon CPU / GPU / ANE / DRAM / Other watts"),
            cmdRow("bb pd", "USB-C PD negotiated rail & PDO voltage matrix"),
            cmdRow("bb cells", "3-cell individual mV balance & ΔmV grade"),
            cmdRow("bb hogs", "Top per-app energy consumers & minutes saved"),
            cmdRow("bb sleep", "Overnight vampire-drain sessions, DarkWakes & assertions"),
            cmdRow("bb devices", "Connected AirPods, Magic Keyboard/Mouse & HID batteries"),
            cmdRow("bb chargers [rename|bind <sig> <val>]", "USB-C charger fingerprints, cable health & profile binds"),
            cmdRow("bb routine", "Learned unplug routine, pre-charge ETA & pack mΩ"),
            cmdRow("bb health", "Longevity Score, Grade, cycle projection & tips"),
            cmdRow("bb conflicts", "Scan for competing limiters (AlDente, BatFi, batt)"),
            cmdRow("bb profiles [list]", "List Smart Automation profiles & live match"),
            "",
            ui.orangeBold("CHARGE & HARDWARE CONTROL"),
            cmdRow("bb limit <20-100>", "Set hardware charge limit percentage"),
            cmdRow("bb sail <on|off> [drop]", "Configure Sailing hysteresis band (1–30%)"),
            cmdRow("bb heat <on|off> [maxC] [resC]", "Configure Heat Protection threshold & resume"),
            cmdRow("bb topup [cancel]", "One-shot charge to 100%, auto-reverts when full"),
            cmdRow("bb discharge [--to 15-95|stop]", "Active wall-isolation discharge (15% safety floor)"),
            cmdRow("bb pause / bb resume", "Hard pause / resume battery charging"),
            cmdRow("bb led <auto|off|green|amber|sync>", "Control MagSafe connector LED state"),
            cmdRow("bb fan <status|auto|cool|rpm <N>>", "Inspect or control Cool-Charge acoustic fan curve"),
            cmdRow("bb lowpower <status|on|off|auto <N%>>", "Configure automatic macOS Low Power Mode on battery"),
            cmdRow("bb calibrate <start|cancel|status>", "Guided 6-phase battery calibration"),
            "",
            ui.orangeBold("DAEMON & OPTIONS"),
            cmdRow("bb daemon <status|install|uninstall>", "Manage privileged LaunchDaemon helper"),
            cmdRow("bb --version / bb help", "Print version or this reference"),
            "  \(ui.muted("Global flags:"))  --json (-j)  ·  --no-color  ·  --socket <path>"
        ]
        print(ui.panel(title: "BB // BATTERYBULLET PRECISION CLI", badge: ui.badge("v\(cliVersion)", style: .orange), lines: lines, width: 88))
    }

    static func locateDaemonBinary(explicit: URL?) -> URL? {
        let fm = FileManager.default
        if let explicit, fm.isExecutableFile(atPath: explicit.path) {
            return explicit
        }

        let selfURL = URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath()
        let candidates: [URL] = [
            selfURL.deletingLastPathComponent().appendingPathComponent("batterybulletd"),
            selfURL.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Resources/Helpers/batterybulletd"),
            URL(fileURLWithPath: "/Applications/BatteryBullet.app/Contents/Resources/Helpers/batterybulletd"),
            URL(fileURLWithPath: fm.currentDirectoryPath).appendingPathComponent("dist/BatteryBullet.app/Contents/Resources/Helpers/batterybulletd"),
            URL(fileURLWithPath: fm.currentDirectoryPath).appendingPathComponent(".build/release/batterybulletd"),
            URL(fileURLWithPath: fm.currentDirectoryPath).appendingPathComponent(".build/debug/batterybulletd")
        ]
        return candidates.first { fm.isExecutableFile(atPath: $0.path) }
    }

    static func describeTrigger(_ t: AutomationTrigger) -> String {
        switch t.kind {
        case .manual:
            return "Manual"
        case .schedule:
            return String(format: "%02d:%02d–%02d:%02d", t.startHour ?? 0, t.startMinute ?? 0, t.endHour ?? 23, t.endMinute ?? 59)
        case .wifiSSID:
            return "Wi-Fi: \(t.wifiSSID ?? "*")"
        case .chargerWattage:
            if let lo = t.minChargerWatts, let hi = t.maxChargerWatts {
                return "\(lo)–\(hi)W PD"
            } else if let lo = t.minChargerWatts {
                return "≥\(lo)W PD"
            } else if let hi = t.maxChargerWatts {
                return "≤\(hi)W PD"
            }
            return "Any PD"
        case .calendarEvent:
            return "Cal (\(t.calendarLeadHours ?? 3)h lead)"
        case .highLoadThermal:
            return "≥\(Int(t.minSystemWatts ?? 35))W Load"
        }
    }

    static func formatTemp(_ c: Double, ui: ANSIFormatter) -> String {
        let s = String(format: "%.1f°C", c)
        if c >= 40.0 { return ui.crimsonBold(s) }
        if c >= 35.0 { return ui.amberBold(s) }
        return ui.emerald(s)
    }

    static func formatMinutes(_ mins: Int) -> String {
        let h = mins / 60
        let m = mins % 60
        return h > 0 ? "\(h)h \(m)m" : "\(m)m"
    }

    static func formatDuration(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds))
        let d = total / 86400
        let h = (total % 86400) / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        if d > 0 { return "\(d)d \(h)h" }
        if h > 0 { return "\(h)h \(m)m" }
        if m > 0 { return "\(m)m \(s)s" }
        return "\(s)s"
    }

    static func wrapText(_ text: String, width: Int) -> [String] {
        var result: [String] = []
        var current = ""
        for word in text.split(separator: " ") {
            if current.isEmpty {
                current = String(word)
            } else if current.count + 1 + word.count <= width {
                current += " " + word
            } else {
                result.append(current)
                current = String(word)
            }
        }
        if !current.isEmpty { result.append(current) }
        return result.isEmpty ? [""] : result
    }

    struct CLIActionPayload: Encodable {
        let ok: Bool
        let message: String
        let binary: String?

        init(ok: Bool, message: String, binary: String? = nil) {
            self.ok = ok
            self.message = message
            self.binary = binary
        }
    }

    static func fail(ui: ANSIFormatter, json: Bool, message: String, exitCode: Int32) -> Never {
        if json {
            ANSIFormatter.printJSON(CLIActionPayload(ok: false, message: message))
        } else {
            fputs("\(ui.crimsonBold("Error:")) \(message)\n", stderr)
        }
        exit(exitCode)
    }
}
