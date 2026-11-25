import SwiftUI
import BatteryBulletCore

/// Animated hardware power-flow schematic:
/// [WALL · W / V] ──▶ [MAC · W] ⇄ [BATTERY · % · W · °C]
public struct PowerFlowDiagramView: View {
    public let snapshot: BatteryTelemetrySnapshot
    public let policy: ChargePolicy
    public var compact: Bool
    /// When non-nil, renders a crisp deterministic frame for offscreen snapshots instead of TimelineView animation.
    public var staticPhase: Double?

    public init(
        snapshot: BatteryTelemetrySnapshot,
        policy: ChargePolicy,
        compact: Bool = true,
        staticPhase: Double? = nil
    ) {
        self.snapshot = snapshot
        self.policy = policy
        self.compact = compact
        self.staticPhase = staticPhase
    }

    private var flowMode: PowerFlowMode {
        snapshot.powerFlow.flowMode
    }

    private var wallActive: Bool {
        snapshot.isExternalConnected && snapshot.powerFlow.wallInputWatts > 0.25 && !policy.activeDischargeEnabled
    }

    private var wallToMacColor: Color {
        guard wallActive else { return BBColors.textTertiary.opacity(0.4) }
        switch flowMode {
        case .directWallBypass: return BBColors.bypassEmerald
        case .charging: return BBColors.voltageCyan
        case .hybridBoost: return BBColors.voltageCyan
        case .onBattery: return BBColors.textTertiary.opacity(0.4)
        }
    }

    private var batteryLinkDirection: FlowDirection {
        if policy.activeDischargeEnabled || !wallActive {
            return .leftward // Battery -> Mac
        }
        if snapshot.powerFlow.batteryPowerWatts > 0.35 {
            return .rightward // Mac/Wall -> Battery (charging)
        }
        if snapshot.powerFlow.batteryPowerWatts < -0.35 {
            return .leftward // Battery -> Mac (hybrid boost)
        }
        return .idle // Direct wall bypass (0W resting!)
    }

    private var batteryLinkColor: Color {
        switch batteryLinkDirection {
        case .rightward: return BBColors.signalOrange
        case .leftward: return policy.activeDischargeEnabled ? BBColors.alertCrimson : BBColors.thermalAmber
        case .idle: return BBColors.bypassEmerald
        }
    }

    private enum FlowDirection {
        case rightward
        case leftward
        case idle
    }

    public var body: some View {
        Group {
            if let staticPhase {
                diagramBody(phase: staticPhase)
            } else {
                TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { context in
                    let t = context.date.timeIntervalSinceReferenceDate
                    diagramBody(phase: t)
                }
            }
        }
    }

    @ViewBuilder
    private func diagramBody(phase: Double) -> some View {
        VStack(spacing: compact ? 10 : 14) {
            if !compact {
                HStack(spacing: 8) {
                    MicroLabel("LIVE POWER TOPOLOGY", color: BBColors.textPrimary)
                    Spacer()
                    InstrumentPill(
                        policy.activeDischargeEnabled ? "ACTIVE DISCHARGE" : flowMode.displayLabel,
                        color: policy.activeDischargeEnabled ? BBColors.alertCrimson : BBColors.color(for: flowMode)
                    )
                    if snapshot.powerFlow.adapterEfficiencyLossWatts > 0.05 && wallActive {
                        Text(String(format: "LOSS %.1fW", snapshot.powerFlow.adapterEfficiencyLossWatts))
                            .font(.system(size: 9.5, weight: .medium, design: .monospaced))
                            .foregroundStyle(BBColors.textTertiary)
                    }
                }
            }

            // Three precision nodes connected by animated schematic conduits
            HStack(spacing: 0) {
                // NODE 1: WALL / USB-C PD
                schematicNode(
                    icon: wallActive ? "powerplug.fill" : "powerplug",
                    title: "WALL",
                    primaryValue: wallActive ? BBFormat.watts(snapshot.powerFlow.wallInputWatts) : "OFF",
                    secondaryValue: wallActive
                        ? String(format: "%.1fV · %dW", max(snapshot.powerFlow.inputVoltageVolts, snapshot.adapter.negotiatedVoltageVolts), max(1, snapshot.adapter.ratedWatts))
                        : "Unplugged",
                    accent: wallActive ? wallToMacColor : BBColors.textTertiary,
                    isDimmed: !wallActive
                )

                // CONDUIT 1: WALL -> MAC
                FlowConduitView(
                    direction: wallActive ? .rightward : .idle,
                    color: wallToMacColor,
                    isBypassResting: false,
                    speed: max(0.35, min(2.2, snapshot.powerFlow.wallInputWatts / 22.0)),
                    phase: phase,
                    label: compact ? nil : (wallActive ? BBFormat.amps(snapshot.powerFlow.inputCurrentAmps) : "OPEN")
                )
                .frame(minWidth: compact ? 28 : 54, maxWidth: compact ? 42 : 96)

                // NODE 2: MAC SYSTEM
                schematicNode(
                    icon: "laptopcomputer",
                    title: "MAC",
                    primaryValue: BBFormat.watts(snapshot.powerFlow.systemLoadWatts),
                    secondaryValue: compact
                        ? "SYS LOAD"
                        : String(format: "FAN %.0f RPM", snapshot.fan.rpmActual),
                    accent: BBColors.voltageCyan,
                    isHighlighted: true
                )

                // CONDUIT 2: MAC <-> BATTERY
                FlowConduitView(
                    direction: batteryLinkDirection,
                    color: batteryLinkColor,
                    isBypassResting: batteryLinkDirection == .idle,
                    speed: max(0.35, min(2.2, abs(snapshot.powerFlow.batteryPowerWatts) / 20.0)),
                    phase: phase,
                    label: compact ? (batteryLinkDirection == .idle ? "0W" : nil) : (batteryLinkDirection == .idle ? "BYPASS 0W" : BBFormat.watts(snapshot.powerFlow.batteryPowerWatts, signed: true))
                )
                .frame(minWidth: compact ? 28 : 54, maxWidth: compact ? 42 : 96)

                // NODE 3: BATTERY PACK
                schematicNode(
                    icon: batteryIconName,
                    title: "BATTERY",
                    primaryValue: "\(snapshot.stateOfCharge)%",
                    secondaryValue: "\(BBFormat.watts(snapshot.powerFlow.batteryPowerWatts, signed: true)) · \(BBFormat.tempC(snapshot.thermals.batteryTempC))",
                    accent: batteryLinkColor,
                    progressBar: Double(snapshot.stateOfCharge) / 100.0,
                    limitMarker: Double(policy.chargeLimit) / 100.0
                )
            }

            // Expanded footer telemetry strip
            if !compact {
                HStack(spacing: 14) {
                    miniLegendItem(
                        dotColor: BBColors.bypassEmerald,
                        title: "PATH",
                        value: flowDescription
                    )
                    Spacer()
                    miniLegendItem(
                        dotColor: BBColors.voltageCyan,
                        title: "ADAPTER",
                        value: snapshot.adapter.isConnected ? snapshot.adapter.description : "Battery Only"
                    )
                    miniLegendItem(
                        dotColor: BBColors.signalOrange,
                        title: "PACK RAIL",
                        value: String(format: "%.2fV · Δ%dmV", snapshot.powerFlow.batteryVoltageVolts, snapshot.cells.imbalanceMillivolts)
                    )
                }
                .padding(.top, 2)
            }
        }
    }

    private var batteryIconName: String {
        if snapshot.isCharging { return "battery.100percent.bolt" }
        if snapshot.stateOfCharge >= 75 { return "battery.75percent" }
        if snapshot.stateOfCharge >= 50 { return "battery.50percent" }
        return "battery.25percent"
    }

    private var flowDescription: String {
        if policy.activeDischargeEnabled {
            return "AC Isolated · Draining Pack to \(policy.dischargeTargetPercent ?? 60)%"
        }
        switch flowMode {
        case .directWallBypass:
            return "Direct Wall Bypass · Battery Resting at 0.0W"
        case .charging:
            return "Wall Feeding Mac + Charging Battery to \(policy.topUpActive ? 100 : policy.chargeLimit)%"
        case .hybridBoost:
            return "Wall + Battery Hybrid Boost Under Peak Load"
        case .onBattery:
            return "Running on Pack · Est. \(BBFormat.duration(minutes: snapshot.timeRemainingMinutes))"
        }
    }

    private func schematicNode(
        icon: String,
        title: String,
        primaryValue: String,
        secondaryValue: String,
        accent: Color,
        isHighlighted: Bool = false,
        isDimmed: Bool = false,
        progressBar: Double? = nil,
        limitMarker: Double? = nil
    ) -> some View {
        VStack(alignment: .leading, spacing: compact ? 3.5 : 5) {
            HStack(spacing: 4) {
                Image(systemName: icon)
                    .font(.system(size: compact ? 9.5 : 11, weight: .semibold))
                    .foregroundStyle(isDimmed ? BBColors.textTertiary : accent)
                Text(title)
                    .font(.system(size: compact ? 8.5 : 9.5, weight: .bold, design: .monospaced))
                    .tracking(0.9)
                    .foregroundStyle(isDimmed ? BBColors.textTertiary : BBColors.textSecondary)
                Spacer(minLength: 0)
            }

            Text(primaryValue)
                .font(.system(size: compact ? 14 : 18, weight: .bold, design: .monospaced))
                .monospacedDigit()
                .foregroundStyle(isDimmed ? BBColors.textTertiary : BBColors.textPrimary)
                .lineLimit(1)
                .minimumScaleFactor(0.75)

            if let progressBar {
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule()
                            .fill(BBColors.recessedWell)
                            .frame(height: 3.5)
                        Capsule()
                            .fill(accent)
                            .frame(width: max(4, geo.size.width * min(1, max(0, progressBar))), height: 3.5)
                        if let limitMarker {
                            Rectangle()
                                .fill(BBColors.signalOrange)
                                .frame(width: 1.5, height: 6)
                                .offset(x: geo.size.width * min(1, max(0, limitMarker)) - 0.75)
                        }
                    }
                }
                .frame(height: 6)
            }

            Text(secondaryValue)
                .font(.system(size: compact ? 8.5 : 10, weight: .medium, design: .monospaced))
                .monospacedDigit()
                .foregroundStyle(isDimmed ? BBColors.textTertiary : BBColors.textSecondary)
                .lineLimit(1)
                .minimumScaleFactor(0.72)
        }
        .padding(.horizontal, compact ? 8 : 12)
        .padding(.vertical, compact ? 7 : 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(isHighlighted ? BBColors.cardSurfaceElevated : BBColors.recessedWell.opacity(0.85))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(
                    isDimmed ? BBColors.hairline : accent.opacity(isHighlighted ? 0.45 : 0.30),
                    lineWidth: isHighlighted ? 1.0 : 0.8
                )
        )
    }

    private func miniLegendItem(dotColor: Color, title: String, value: String) -> some View {
        HStack(spacing: 6) {
            Circle()
                .fill(dotColor)
                .frame(width: 5, height: 5)
            Text(title)
                .font(.system(size: 9, weight: .bold, design: .monospaced))
                .tracking(0.8)
                .foregroundStyle(BBColors.textTertiary)
            Text(value)
                .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                .foregroundStyle(BBColors.textSecondary)
                .lineLimit(1)
        }
    }

    // MARK: - Animated Conduit Trace

    private struct FlowConduitView: View {
        let direction: FlowDirection
        let color: Color
        let isBypassResting: Bool
        let speed: Double
        let phase: Double
        let label: String?

        var body: some View {
            VStack(spacing: 3) {
                Canvas { context, size in
                    let midY = size.height * 0.5
                    let startX: CGFloat = 2
                    let endX: CGFloat = size.width - 2
                    let span = max(1, endX - startX)

                    // Base schematic trace
                    var trace = Path()
                    trace.move(to: CGPoint(x: startX, y: midY))
                    trace.addLine(to: CGPoint(x: endX, y: midY))

                    if isBypassResting {
                        context.stroke(
                            trace,
                            with: .color(color.opacity(0.45)),
                            style: StrokeStyle(lineWidth: 1.4, lineCap: .round, dash: [3, 4])
                        )
                        // Center bypass shield node
                        let cx = size.width * 0.5
                        let dotRect = CGRect(x: cx - 3.5, y: midY - 3.5, width: 7, height: 7)
                        context.fill(Path(ellipseIn: dotRect), with: .color(color.opacity(0.22)))
                        context.stroke(Path(ellipseIn: dotRect), with: .color(color), lineWidth: 1.2)
                    } else if direction == .idle {
                        context.stroke(
                            trace,
                            with: .color(color.opacity(0.35)),
                            style: StrokeStyle(lineWidth: 1.2, dash: [2, 3])
                        )
                    } else {
                        context.stroke(
                            trace,
                            with: .color(color.opacity(0.30)),
                            style: StrokeStyle(lineWidth: 2.0, lineCap: .round)
                        )

                        // Directional arrowhead near destination
                        let arrowX = direction == .rightward ? endX - 3 : startX + 3
                        let dirSign: CGFloat = direction == .rightward ? -1 : 1
                        var arrow = Path()
                        arrow.move(to: CGPoint(x: arrowX + dirSign * 4.5, y: midY - 3.5))
                        arrow.addLine(to: CGPoint(x: arrowX, y: midY))
                        arrow.addLine(to: CGPoint(x: arrowX + dirSign * 4.5, y: midY + 3.5))
                        context.stroke(arrow, with: .color(color.opacity(0.9)), style: StrokeStyle(lineWidth: 1.4, lineCap: .round, lineJoin: .round))

                        // 3 crisp traveling energy beads
                        let count = 3
                        for i in 0..<count {
                            let raw = (phase * speed * 0.55 + Double(i) / Double(count)).truncatingRemainder(dividingBy: 1.0)
                            let normalized = raw < 0 ? raw + 1.0 : raw
                            let frac = direction == .rightward ? normalized : (1.0 - normalized)
                            let x = startX + span * CGFloat(frac)
                            let edgeFade = min(1.0, min(frac, 1.0 - frac) * 5.0)

                            let haloRect = CGRect(x: x - 4.2, y: midY - 4.2, width: 8.4, height: 8.4)
                            context.fill(Path(ellipseIn: haloRect), with: .color(color.opacity(0.24 * edgeFade)))

                            let coreRect = CGRect(x: x - 2.2, y: midY - 2.2, width: 4.4, height: 4.4)
                            context.fill(Path(ellipseIn: coreRect), with: .color(color.opacity(0.95 * edgeFade)))
                        }
                    }
                }
                .frame(height: 16)

                if let label {
                    Text(label)
                        .font(.system(size: 8.5, weight: .bold, design: .monospaced))
                        .foregroundStyle(isBypassResting ? color : BBColors.textTertiary)
                        .lineLimit(1)
                }
            }
        }
    }
}
