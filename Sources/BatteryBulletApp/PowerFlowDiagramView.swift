import SwiftUI
import AppKit
import QuartzCore
import BatteryBulletCore

/// Hardware power-flow schematic:
/// [WALL · W / V] ──▶ [MAC · W] ⇄ [BATTERY · % · W · °C]
///
/// Uses GPU-composited CoreAnimation (`CAShapeLayer` `lineDashPhase`) for active flow pulses
/// (~0.0% main-thread CPU) and pure static vectors when idle or in snapshot mode.
public struct PowerFlowDiagramView: View {
    public let snapshot: BatteryTelemetrySnapshot
    public let policy: ChargePolicy
    public var compact: Bool
    /// When non-nil, renders a crisp deterministic static frame for offscreen snapshots.
    public var staticPhase: Double?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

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

    fileprivate enum FlowDirection: Equatable {
        case rightward
        case leftward
        case idle
    }

    fileprivate enum SpeedTier: Equatable {
        case low
        case medium
        case high

        var cycleDuration: CFTimeInterval {
            switch self {
            case .low: return 1.35
            case .medium: return 0.90
            case .high: return 0.58
            }
        }

        static func fromWatts(_ watts: Double) -> SpeedTier {
            let w = abs(watts)
            if w >= 35.0 { return .high }
            if w >= 12.0 { return .medium }
            return .low
        }
    }

    public var body: some View {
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

            // Three precision nodes connected by GPU-driven / static schematic conduits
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
                    speedTier: SpeedTier.fromWatts(snapshot.powerFlow.wallInputWatts),
                    staticPhase: staticPhase,
                    reduceMotion: reduceMotion,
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
                    speedTier: SpeedTier.fromWatts(snapshot.powerFlow.batteryPowerWatts),
                    staticPhase: staticPhase,
                    reduceMotion: reduceMotion,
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
                            .frame(width: CGFloat(SegmentedBarLayout.clampedBarWidth(fraction: progressBar, totalWidth: Double(geo.size.width), minWidth: 4)), height: 3.5)
                        if let limitMarker {
                            Rectangle()
                                .fill(BBColors.signalOrange)
                                .frame(width: 1.5, height: 6)
                                .offset(x: CGFloat(SegmentedBarLayout.clampedMarkerOffset(fraction: limitMarker, totalWidth: Double(geo.size.width), markerWidth: 1.5)))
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

    // MARK: - Zero-CPU Conduit View (Static Vector when Idle/Snapshot, GPU CoreAnimation when Flowing)

    private struct FlowConduitView: View {
        let direction: FlowDirection
        let color: Color
        let isBypassResting: Bool
        let speedTier: SpeedTier
        let staticPhase: Double?
        let reduceMotion: Bool
        let label: String?

        var body: some View {
            VStack(spacing: 3) {
                Group {
                    if let phase = staticPhase {
                        StaticConduitTrack(
                            direction: direction,
                            color: color,
                            isBypassResting: isBypassResting,
                            phase: phase
                        )
                    } else if direction == .idle || reduceMotion {
                        StaticConduitTrack(
                            direction: direction,
                            color: color,
                            isBypassResting: isBypassResting,
                            phase: 0.42
                        )
                    } else {
                        CoreAnimationFlowTrack(
                            direction: direction,
                            color: color,
                            cycleDuration: speedTier.cycleDuration
                        )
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

    /// Lightweight pure SwiftUI vector conduit (zero Canvas bitmap allocation, zero timers).
    private struct StaticConduitTrack: View {
        let direction: FlowDirection
        let color: Color
        let isBypassResting: Bool
        let phase: Double

        var body: some View {
            GeometryReader { geo in
                let midY = geo.size.height * 0.5
                let startX: CGFloat = 2
                let endX = max(startX + 1, geo.size.width - 2)
                let span = endX - startX

                ZStack {
                    if isBypassResting {
                        Path { p in
                            p.move(to: CGPoint(x: startX, y: midY))
                            p.addLine(to: CGPoint(x: endX, y: midY))
                        }
                        .stroke(color.opacity(0.45), style: StrokeStyle(lineWidth: 1.4, lineCap: .round, dash: [3, 4]))

                        Circle()
                            .fill(color.opacity(0.22))
                            .overlay(Circle().stroke(color, lineWidth: 1.2))
                            .frame(width: 7, height: 7)
                            .position(x: geo.size.width * 0.5, y: midY)
                    } else if direction == .idle {
                        Path { p in
                            p.move(to: CGPoint(x: startX, y: midY))
                            p.addLine(to: CGPoint(x: endX, y: midY))
                        }
                        .stroke(color.opacity(0.35), style: StrokeStyle(lineWidth: 1.2, dash: [2, 3]))
                    } else {
                        // Solid faint trace + directional arrow
                        Path { p in
                            p.move(to: CGPoint(x: startX, y: midY))
                            p.addLine(to: CGPoint(x: endX, y: midY))
                        }
                        .stroke(color.opacity(0.30), style: StrokeStyle(lineWidth: 2.0, lineCap: .round))

                        Path { p in
                            let arrowX = direction == .rightward ? endX - 3 : startX + 3
                            let dirSign: CGFloat = direction == .rightward ? -1 : 1
                            p.move(to: CGPoint(x: arrowX + dirSign * 4.5, y: midY - 3.5))
                            p.addLine(to: CGPoint(x: arrowX, y: midY))
                            p.addLine(to: CGPoint(x: arrowX + dirSign * 4.5, y: midY + 3.5))
                        }
                        .stroke(color.opacity(0.9), style: StrokeStyle(lineWidth: 1.4, lineCap: .round, lineJoin: .round))

                        // Crisp deterministic beads for snapshots / reduced motion
                        ForEach(0..<3, id: \.self) { i in
                            let raw = (phase * 0.55 + Double(i) / 3.0).truncatingRemainder(dividingBy: 1.0)
                            let normalized = raw < 0 ? raw + 1.0 : raw
                            let frac = direction == .rightward ? normalized : (1.0 - normalized)
                            let x = startX + span * CGFloat(frac)
                            let edgeFade = min(1.0, min(frac, 1.0 - frac) * 5.0)

                            ZStack {
                                Circle()
                                    .fill(color.opacity(0.24 * edgeFade))
                                    .frame(width: 8.4, height: 8.4)
                                Circle()
                                    .fill(color.opacity(0.95 * edgeFade))
                                    .frame(width: 4.4, height: 4.4)
                            }
                            .position(x: x, y: midY)
                        }
                    }
                }
            }
        }
    }

    /// GPU-driven CoreAnimation conduit (`CAShapeLayer` + `CABasicAnimation(keyPath: "lineDashPhase")`).
    /// Runs entirely inside WindowServer GPU at ~0.0% main-thread CPU and pauses automatically when occluded/inactive.
    private struct CoreAnimationFlowTrack: NSViewRepresentable {
        let direction: FlowDirection
        let color: Color
        let cycleDuration: CFTimeInterval

        func makeNSView(context: Context) -> FlowConduitNSView {
            let view = FlowConduitNSView()
            view.configure(direction: direction, color: NSColor(color), cycleDuration: cycleDuration)
            return view
        }

        func updateNSView(_ nsView: FlowConduitNSView, context: Context) {
            nsView.configure(direction: direction, color: NSColor(color), cycleDuration: cycleDuration)
        }
    }

    private final class FlowConduitNSView: NSView {
        private let baseLineLayer = CAShapeLayer()
        private let arrowLayer = CAShapeLayer()
        private let pulseLayer = CAShapeLayer()

        private var currentDirection: FlowDirection = .rightward
        private var currentColor: NSColor = .systemGreen
        private var currentDuration: CFTimeInterval = 0.90
        private var lastBoundsSize: CGSize = .zero
        private var isAnimating: Bool = false
        private var windowObservers: [NSObjectProtocol] = []
        private var appObservers: [NSObjectProtocol] = []

        private static let dashOn: CGFloat = 3.5
        private static let dashOff: CGFloat = 14.5
        private static let dashPeriod: CGFloat = dashOn + dashOff

        override init(frame frameRect: NSRect) {
            super.init(frame: frameRect)
            wantsLayer = true
            layerContentsRedrawPolicy = .onSetNeedsDisplay
            setupLayers()
            observeApplicationActivity()
        }

        required init?(coder: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }

        deinit {
            removeWindowObservers()
            for obs in appObservers {
                NotificationCenter.default.removeObserver(obs)
            }
            pulseLayer.removeAllAnimations()
        }

        private func setupLayers() {
            guard let root = layer else { return }
            root.masksToBounds = true

            baseLineLayer.fillColor = nil
            baseLineLayer.lineWidth = 2.0
            baseLineLayer.lineCap = .round

            arrowLayer.fillColor = nil
            arrowLayer.lineWidth = 1.4
            arrowLayer.lineCap = .round
            arrowLayer.lineJoin = .round

            pulseLayer.fillColor = nil
            pulseLayer.lineWidth = 3.6
            pulseLayer.lineCap = .round
            pulseLayer.lineDashPattern = [NSNumber(value: Double(Self.dashOn)), NSNumber(value: Double(Self.dashOff))]

            root.addSublayer(baseLineLayer)
            root.addSublayer(pulseLayer)
            root.addSublayer(arrowLayer)
        }

        func configure(direction: FlowDirection, color: NSColor, cycleDuration: CFTimeInterval) {
            let needsRebuildPaths = (direction != currentDirection)
            let needsAnimUpdate = (direction != currentDirection) || abs(cycleDuration - currentDuration) > 0.01

            currentDirection = direction
            currentColor = color
            currentDuration = cycleDuration

            applyColors()
            if needsRebuildPaths {
                rebuildPaths()
            }
            if needsAnimUpdate || !isAnimating {
                syncAnimationState(forceRestart: needsAnimUpdate)
            }
        }

        override func layout() {
            super.layout()
            if bounds.size != lastBoundsSize {
                lastBoundsSize = bounds.size
                rebuildPaths()
            }
        }

        override func viewDidChangeEffectiveAppearance() {
            super.viewDidChangeEffectiveAppearance()
            applyColors()
        }

        override func viewDidHide() {
            super.viewDidHide()
            syncAnimationState(forceRestart: false)
        }

        override func viewDidUnhide() {
            super.viewDidUnhide()
            syncAnimationState(forceRestart: false)
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            removeWindowObservers()
            if let win = window {
                let nc = NotificationCenter.default
                windowObservers.append(
                    nc.addObserver(forName: NSWindow.didChangeOcclusionStateNotification, object: win, queue: .main) { [weak self] _ in
                        self?.syncAnimationState(forceRestart: false)
                    }
                )
                windowObservers.append(
                    nc.addObserver(forName: NSWindow.didMiniaturizeNotification, object: win, queue: .main) { [weak self] _ in
                        self?.syncAnimationState(forceRestart: false)
                    }
                )
                windowObservers.append(
                    nc.addObserver(forName: NSWindow.didDeminiaturizeNotification, object: win, queue: .main) { [weak self] _ in
                        self?.syncAnimationState(forceRestart: false)
                    }
                )
                windowObservers.append(
                    nc.addObserver(forName: NSWindow.willCloseNotification, object: win, queue: .main) { [weak self] _ in
                        self?.stopAnimation()
                    }
                )
            }
            syncAnimationState(forceRestart: false)
        }

        private func observeApplicationActivity() {
            let nc = NotificationCenter.default
            appObservers.append(
                nc.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
                    self?.syncAnimationState(forceRestart: false)
                }
            )
            appObservers.append(
                nc.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
                    self?.syncAnimationState(forceRestart: false)
                }
            )
        }

        private func removeWindowObservers() {
            for obs in windowObservers {
                NotificationCenter.default.removeObserver(obs)
            }
            windowObservers.removeAll()
        }

        private func applyColors() {
            effectiveAppearance.performAsCurrentDrawingAppearance {
                let cg = currentColor.cgColor
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                baseLineLayer.strokeColor = cg.copy(alpha: 0.28)
                arrowLayer.strokeColor = cg.copy(alpha: 0.90)
                pulseLayer.strokeColor = cg.copy(alpha: 0.92)
                CATransaction.commit()
            }
        }

        private func rebuildPaths() {
            let w = bounds.width
            let h = bounds.height
            guard w > 4, h > 2 else { return }

            let midY = h * 0.5
            let startX: CGFloat = 2
            let endX: CGFloat = w - 2

            let linePath = CGMutablePath()
            linePath.move(to: CGPoint(x: startX, y: midY))
            linePath.addLine(to: CGPoint(x: endX, y: midY))

            let pulsePath = CGMutablePath()
            let insetStart = startX + 3
            let insetEnd = max(insetStart + 1, endX - 6)
            pulsePath.move(to: CGPoint(x: insetStart, y: midY))
            pulsePath.addLine(to: CGPoint(x: insetEnd, y: midY))

            let arrowPath = CGMutablePath()
            if currentDirection != .idle {
                let arrowX = currentDirection == .rightward ? endX - 3 : startX + 3
                let dirSign: CGFloat = currentDirection == .rightward ? -1 : 1
                arrowPath.move(to: CGPoint(x: arrowX + dirSign * 4.5, y: midY - 3.5))
                arrowPath.addLine(to: CGPoint(x: arrowX, y: midY))
                arrowPath.addLine(to: CGPoint(x: arrowX + dirSign * 4.5, y: midY + 3.5))
            }

            CATransaction.begin()
            CATransaction.setDisableActions(true)
            baseLineLayer.path = linePath
            pulseLayer.path = pulsePath
            arrowLayer.path = arrowPath
            CATransaction.commit()
        }

        private var shouldAnimateNow: Bool {
            guard currentDirection != .idle, !isHiddenOrHasHiddenAncestor, let win = window else { return false }
            guard win.isVisible, !win.isMiniaturized, win.occlusionState.contains(.visible) else { return false }
            // Popover/floating panels can be visible while app is non-activating; animate if window is visible & either active or non-activating panel
            if win is NSPanel {
                return true
            }
            return NSApp.isActive
        }

        private func syncAnimationState(forceRestart: Bool) {
            if !shouldAnimateNow {
                stopAnimation()
                return
            }
            if isAnimating && !forceRestart {
                return
            }
            pulseLayer.removeAnimation(forKey: "bbFlowDashPhase")
            let anim = CABasicAnimation(keyPath: "lineDashPhase")
            anim.fromValue = 0.0
            anim.toValue = currentDirection == .rightward ? -Self.dashPeriod : Self.dashPeriod
            anim.duration = currentDuration
            anim.repeatCount = .infinity
            anim.isRemovedOnCompletion = false
            pulseLayer.add(anim, forKey: "bbFlowDashPhase")
            isAnimating = true
        }

        private func stopAnimation() {
            if isAnimating {
                pulseLayer.removeAnimation(forKey: "bbFlowDashPhase")
                isAnimating = false
            }
        }
    }
}
