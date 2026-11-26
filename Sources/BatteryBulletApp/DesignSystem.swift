import SwiftUI
import AppKit
import BatteryBulletCore

// MARK: - Adaptive Precision Color System (Apple meets Teenage Engineering)

public enum BBColors {
    /// Signal Orange (#FF5500) — Teenage Engineering hardware accent
    public static let signalOrange = Color(red: 1.0, green: 0.333, blue: 0.0)
    /// Bypass Emerald (#18C964) — Direct wall bypass & optimal longevity
    public static let bypassEmerald = Color(red: 0.094, green: 0.788, blue: 0.392)
    /// Thermal Amber (#F5A623) — Sailing hysteresis band & warm thermal warning
    public static let thermalAmber = Color(red: 0.961, green: 0.651, blue: 0.137)
    /// Voltage Cyan (#0EA5E9) — USB-PD rails & active system load telemetry
    public static let voltageCyan = Color(red: 0.055, green: 0.647, blue: 0.914)
    /// Alert Crimson (#EF4444) — Critical heat, high-severity conflicts, active discharge
    public static let alertCrimson = Color(red: 0.937, green: 0.267, blue: 0.267)

    // Adaptive chassis & machined surfaces (Dark = OP-1 Field matte graphite, Light = bead-blasted silver aluminum)
    public static let windowBackdrop = adaptive(
        light: NSColor(calibratedRed: 0.935, green: 0.941, blue: 0.949, alpha: 0.96),
        dark: NSColor(calibratedRed: 0.072, green: 0.076, blue: 0.084, alpha: 0.96)
    )

    public static let sidebarBackdrop = adaptive(
        light: NSColor(calibratedRed: 0.905, green: 0.913, blue: 0.925, alpha: 0.92),
        dark: NSColor(calibratedRed: 0.058, green: 0.062, blue: 0.070, alpha: 0.94)
    )

    public static let cardSurface = adaptive(
        light: NSColor(calibratedRed: 0.985, green: 0.987, blue: 0.992, alpha: 0.88),
        dark: NSColor(calibratedRed: 0.112, green: 0.118, blue: 0.130, alpha: 0.88)
    )

    public static let cardSurfaceElevated = adaptive(
        light: NSColor(calibratedRed: 1.0, green: 1.0, blue: 1.0, alpha: 0.96),
        dark: NSColor(calibratedRed: 0.145, green: 0.153, blue: 0.168, alpha: 0.94)
    )

    public static let recessedWell = adaptive(
        light: NSColor(calibratedRed: 0.885, green: 0.894, blue: 0.908, alpha: 0.85),
        dark: NSColor(calibratedRed: 0.050, green: 0.054, blue: 0.062, alpha: 0.92)
    )

    public static let hairline = adaptive(
        light: NSColor(calibratedWhite: 0.0, alpha: 0.09),
        dark: NSColor(calibratedWhite: 1.0, alpha: 0.095)
    )

    public static let topBevel = adaptive(
        light: NSColor(calibratedWhite: 1.0, alpha: 0.9),
        dark: NSColor(calibratedWhite: 1.0, alpha: 0.12)
    )

    public static let dotGrid = adaptive(
        light: NSColor(calibratedWhite: 0.0, alpha: 0.07),
        dark: NSColor(calibratedWhite: 1.0, alpha: 0.075)
    )

    public static let textPrimary = adaptive(
        light: NSColor(calibratedRed: 0.09, green: 0.10, blue: 0.12, alpha: 1.0),
        dark: NSColor(calibratedRed: 0.95, green: 0.96, blue: 0.97, alpha: 1.0)
    )

    public static let textSecondary = adaptive(
        light: NSColor(calibratedRed: 0.34, green: 0.37, blue: 0.42, alpha: 1.0),
        dark: NSColor(calibratedRed: 0.62, green: 0.65, blue: 0.70, alpha: 1.0)
    )

    public static let textTertiary = adaptive(
        light: NSColor(calibratedRed: 0.50, green: 0.53, blue: 0.58, alpha: 1.0),
        dark: NSColor(calibratedRed: 0.44, green: 0.47, blue: 0.52, alpha: 1.0)
    )

    private static func adaptive(light: NSColor, dark: NSColor) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let match = appearance.bestMatch(from: [.darkAqua, .aqua])
            return match == .darkAqua ? dark : light
        })
    }

    public static func color(for flowMode: PowerFlowMode) -> Color {
        switch flowMode {
        case .directWallBypass: return bypassEmerald
        case .charging: return signalOrange
        case .hybridBoost: return thermalAmber
        case .onBattery: return voltageCyan
        }
    }

    public static func color(for thermalState: BatteryThermalState) -> Color {
        switch thermalState {
        case .optimal: return bypassEmerald
        case .cold: return voltageCyan
        case .warm: return thermalAmber
        case .critical: return alertCrimson
        }
    }

    public static func color(for controlState: DaemonControlState) -> Color {
        switch controlState {
        case .holdingAtLimit: return bypassEmerald
        case .sailingDrifting: return thermalAmber
        case .chargingToLimit, .toppingUp: return signalOrange
        case .discharging: return alertCrimson
        case .heatPaused: return thermalAmber
        case .manualPaused: return textSecondary
        case .calibrating: return voltageCyan
        case .onBattery: return voltageCyan
        case .monitoringOnly: return textSecondary
        }
    }

    public static func color(for severity: ConflictSeverity) -> Color {
        switch severity {
        case .high: return alertCrimson
        case .medium: return thermalAmber
        case .info: return voltageCyan
        }
    }
}

// MARK: - Typography Helpers

public enum BBTypography {
    public static func heroValue(_ size: CGFloat = 28) -> Font {
        .system(size: size, weight: .semibold, design: .monospaced)
    }

    public static func readout(_ size: CGFloat = 15, weight: Font.Weight = .semibold) -> Font {
        .system(size: size, weight: weight, design: .monospaced)
    }

    public static func code(_ size: CGFloat = 11, weight: Font.Weight = .medium) -> Font {
        .system(size: size, weight: weight, design: .monospaced)
    }

    public static let microLabel: Font = .system(size: 10, weight: .semibold, design: .default)
    public static let sectionTitle: Font = .system(size: 13, weight: .semibold, design: .default)
    public static let windowTitle: Font = .system(size: 18, weight: .semibold, design: .default)
    public static let body: Font = .system(size: 12.5, weight: .regular, design: .default)
    public static let caption: Font = .system(size: 11, weight: .medium, design: .default)
}

public struct MicroLabel: View {
    let text: String
    var color: Color = BBColors.textSecondary

    public init(_ text: String, color: Color = BBColors.textSecondary) {
        self.text = text
        self.color = color
    }

    public var body: some View {
        Text(text.uppercased())
            .font(BBTypography.microLabel)
            .tracking(1.1)
            .foregroundStyle(color)
            .lineLimit(1)
    }
}

// MARK: - Native macOS Vibrancy & Shared-Tile Dot-Matrix Background

public struct VisualEffectBackground: NSViewRepresentable {
    public var material: NSVisualEffectView.Material
    public var blendingMode: NSVisualEffectView.BlendingMode
    public var state: NSVisualEffectView.State

    public init(
        material: NSVisualEffectView.Material = .underWindowBackground,
        blendingMode: NSVisualEffectView.BlendingMode = .behindWindow,
        state: NSVisualEffectView.State = .followsWindowActiveState
    ) {
        self.material = material
        self.blendingMode = blendingMode
        self.state = state
    }

    public func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = material
        view.blendingMode = blendingMode
        view.state = state
        return view
    }

    public func updateNSView(_ nsView: NSVisualEffectView, context: Context) {
        if nsView.material != material { nsView.material = material }
        if nsView.blendingMode != blendingMode { nsView.blendingMode = blendingMode }
        if nsView.state != state { nsView.state = state }
    }
}

/// Shared ~4 KB 2x pattern tiles for `DotGridBackground`, avoiding per-card full-size Retina Canvas bitmaps.
private enum DotGridTileCache {
    static let darkTile: NSImage = makeTile(spacing: 11, dotRadius: 0.85, color: NSColor(calibratedWhite: 1.0, alpha: 0.075))
    static let lightTile: NSImage = makeTile(spacing: 11, dotRadius: 0.85, color: NSColor(calibratedWhite: 0.0, alpha: 0.070))

    private static func makeTile(spacing: CGFloat, dotRadius: CGFloat, color: NSColor) -> NSImage {
        let scale: CGFloat = 2.0
        let px = Int(spacing * scale)
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: px,
            pixelsHigh: px,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else {
            return NSImage(size: NSSize(width: spacing, height: spacing))
        }
        rep.size = NSSize(width: spacing, height: spacing)

        NSGraphicsContext.saveGraphicsState()
        if let ctx = NSGraphicsContext(bitmapImageRep: rep) {
            NSGraphicsContext.current = ctx
            ctx.shouldAntialias = true
            color.setFill()
            let diameter = dotRadius * 2
            let dotRect = NSRect(
                x: spacing * 0.5 - dotRadius,
                y: spacing * 0.5 - dotRadius,
                width: diameter,
                height: diameter
            )
            NSBezierPath(ovalIn: dotRect).fill()
        }
        NSGraphicsContext.restoreGraphicsState()

        let image = NSImage(size: NSSize(width: spacing, height: spacing))
        image.addRepresentation(rep)
        return image
    }
}

public struct DotGridBackground: View {
    public var spacing: CGFloat = 11
    public var dotRadius: CGFloat = 0.85

    @Environment(\.colorScheme) private var colorScheme

    public init(spacing: CGFloat = 11, dotRadius: CGFloat = 0.85) {
        self.spacing = spacing
        self.dotRadius = dotRadius
    }

    public var body: some View {
        Image(nsImage: colorScheme == .dark ? DotGridTileCache.darkTile : DotGridTileCache.lightTile)
            .resizable(resizingMode: .tile)
            .allowsHitTesting(false)
    }
}

// MARK: - Instrument Primitives

public struct InstrumentCard<Content: View>: View {
    public var padding: CGFloat
    public var showDotGrid: Bool
    public var accentBorder: Color?
    /// Built when the card is created, not later in the card's own body. Whatever the content
    /// reads from the model is then read by the view that creates the card, so that view (a
    /// `PaneScope` in the dashboard) decides when the card follows the model. Built in the card's
    /// body, the content would go on following the model while its pane is hidden.
    public var content: Content

    public init(
        padding: CGFloat = 14,
        showDotGrid: Bool = false,
        accentBorder: Color? = nil,
        @ViewBuilder content: () -> Content
    ) {
        self.padding = padding
        self.showDotGrid = showDotGrid
        self.accentBorder = accentBorder
        self.content = content()
    }

    public var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(BBColors.cardSurface)

            if showDotGrid {
                DotGridBackground()
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            }

            content
                .padding(padding)
        }
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(
                    LinearGradient(
                        colors: [
                            accentBorder?.opacity(0.6) ?? BBColors.topBevel,
                            accentBorder?.opacity(0.35) ?? BBColors.hairline
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    ),
                    lineWidth: accentBorder != nil ? 1.0 : 0.75
                )
        )
    }
}

public struct InstrumentPill: View {
    public let text: String
    public var color: Color
    public var showDot: Bool
    public var filled: Bool

    public init(_ text: String, color: Color, showDot: Bool = true, filled: Bool = false) {
        self.text = text
        self.color = color
        self.showDot = showDot
        self.filled = filled
    }

    public var body: some View {
        HStack(spacing: 5) {
            if showDot {
                Circle()
                    .fill(filled ? Color.white : color)
                    .frame(width: 5.5, height: 5.5)
            }
            Text(text.uppercased())
                .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                .tracking(0.8)
                .foregroundStyle(filled ? Color.white : color)
                .lineLimit(1)
        }
        .padding(.horizontal, 7.5)
        .padding(.vertical, 3.5)
        .background(
            Capsule(style: .continuous)
                .fill(filled ? color : color.opacity(0.14))
        )
        .overlay(
            Capsule(style: .continuous)
                .strokeBorder(color.opacity(filled ? 0.0 : 0.34), lineWidth: 0.75)
        )
        .fixedSize(horizontal: true, vertical: false)
    }
}

public struct MetricReadout: View {
    public let label: String
    public let value: String
    public var unit: String = ""
    public var accent: Color = BBColors.textPrimary
    public var valueSize: CGFloat = 17
    public var alignment: HorizontalAlignment = .leading

    public init(
        label: String,
        value: String,
        unit: String = "",
        accent: Color = BBColors.textPrimary,
        valueSize: CGFloat = 17,
        alignment: HorizontalAlignment = .leading
    ) {
        self.label = label
        self.value = value
        self.unit = unit
        self.accent = accent
        self.valueSize = valueSize
        self.alignment = alignment
    }

    public var body: some View {
        VStack(alignment: alignment, spacing: 3) {
            MicroLabel(label)
            HStack(alignment: .firstTextBaseline, spacing: 2.5) {
                Text(value)
                    .font(BBTypography.readout(valueSize, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(accent)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                if !unit.isEmpty {
                    Text(unit)
                        .font(.system(size: max(10, valueSize * 0.58), weight: .medium, design: .monospaced))
                        .foregroundStyle(BBColors.textSecondary)
                        .lineLimit(1)
                }
            }
        }
    }
}

public struct CardHeaderRow<Trailing: View>: View {
    public let title: String
    public var subtitle: String?
    public var icon: String?
    public var iconColor: Color
    /// Built when the row is created, for the same reason as `InstrumentCard.content`.
    public var trailing: Trailing

    public init(
        title: String,
        subtitle: String? = nil,
        icon: String? = nil,
        iconColor: Color = BBColors.signalOrange,
        @ViewBuilder trailing: () -> Trailing = { EmptyView() }
    ) {
        self.title = title
        self.subtitle = subtitle
        self.icon = icon
        self.iconColor = iconColor
        self.trailing = trailing()
    }

    public var body: some View {
        HStack(alignment: .center, spacing: 8) {
            if let icon {
                Image(systemName: icon)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(iconColor)
                    .frame(width: 22, height: 22)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(iconColor.opacity(0.13))
                    )
            }
            VStack(alignment: .leading, spacing: 1.5) {
                MicroLabel(title, color: BBColors.textPrimary)
                if let subtitle {
                    Text(subtitle)
                        .font(.system(size: 11))
                        .foregroundStyle(BBColors.textSecondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 8)
            trailing
        }
    }
}

// MARK: - Tactile Hardware Button Styles

public struct TactileInstrumentButtonStyle: ButtonStyle {
    public var isActive: Bool
    public var accent: Color
    public var compact: Bool

    public init(isActive: Bool = false, accent: Color = BBColors.signalOrange, compact: Bool = false) {
        self.isActive = isActive
        self.accent = accent
        self.compact = compact
    }

    public func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .padding(.horizontal, compact ? 9 : 11)
            .padding(.vertical, compact ? 6 : 8)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(isActive ? accent.opacity(0.16) : BBColors.recessedWell)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(
                        isActive ? accent.opacity(0.65) : BBColors.hairline,
                        lineWidth: isActive ? 1.1 : 0.75
                    )
            )
            .scaleEffect(configuration.isPressed ? 0.975 : 1.0)
            .opacity(configuration.isPressed ? 0.88 : 1.0)
            .animation(.spring(response: 0.18, dampingFraction: 0.78), value: configuration.isPressed)
    }
}

public struct PrimarySignalButtonStyle: ButtonStyle {
    public var accent: Color = BBColors.signalOrange

    public init(accent: Color = BBColors.signalOrange) {
        self.accent = accent
    }

    public func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 11.5, weight: .semibold))
            .foregroundStyle(Color.white)
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(accent)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.22), lineWidth: 0.75)
            )
            .scaleEffect(configuration.isPressed ? 0.97 : 1.0)
            .opacity(configuration.isPressed ? 0.9 : 1.0)
            .animation(.spring(response: 0.16, dampingFraction: 0.8), value: configuration.isPressed)
    }
}

// MARK: - Precision Tactile Detent Slider (20%–100% with 5% tick detents & Sailing Band)

public struct TactileDetentSlider: View {
    @Binding public var value: Int
    public var currentSoc: Int
    public var sailingEnabled: Bool
    public var sailingDrop: Int
    public var onCommit: ((Int) -> Void)?

    private let minValue = 20
    private let maxValue = 100

    @State private var isDragging = false
    @State private var lastDetentTick: Int = -1

    public init(
        value: Binding<Int>,
        currentSoc: Int,
        sailingEnabled: Bool,
        sailingDrop: Int,
        onCommit: ((Int) -> Void)? = nil
    ) {
        self._value = value
        self.currentSoc = currentSoc
        self.sailingEnabled = sailingEnabled
        self.sailingDrop = sailingDrop
        self.onCommit = onCommit
    }

    private var clampedValue: Int {
        min(maxValue, max(minValue, value))
    }

    private var sailingFloor: Int {
        guard sailingEnabled else { return clampedValue }
        return max(minValue, clampedValue - sailingDrop)
    }

    private func fraction(for pct: Int) -> CGFloat {
        let clamped = min(maxValue, max(minValue, pct))
        return CGFloat(clamped - minValue) / CGFloat(maxValue - minValue)
    }

    public var body: some View {
        VStack(spacing: 6) {
            GeometryReader { geo in
                let trackPadding: CGFloat = 9
                let usableWidth = max(1, geo.size.width - trackPadding * 2)
                let limitX = trackPadding + usableWidth * fraction(for: clampedValue)
                let sailStartX = trackPadding + usableWidth * fraction(for: sailingFloor)
                let socX = trackPadding + usableWidth * fraction(for: currentSoc)
                let trackY: CGFloat = 17

                ZStack(alignment: .topLeading) {
                    // Recessed precision channel
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(BBColors.recessedWell)
                        .frame(width: geo.size.width, height: 10)
                        .overlay(
                            RoundedRectangle(cornerRadius: 5, style: .continuous)
                                .strokeBorder(BBColors.hairline, lineWidth: 0.75)
                        )
                        .position(x: geo.size.width / 2, y: trackY)

                    // Signal Orange filled bar up to sailing floor (or limit)
                    let solidEnd = sailingEnabled ? sailStartX : limitX
                    let solidWidth = max(4, solidEnd - 2)
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(
                            LinearGradient(
                                colors: [BBColors.signalOrange.opacity(0.75), BBColors.signalOrange],
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                        )
                        .frame(width: solidWidth, height: 8)
                        .position(x: 2 + solidWidth / 2, y: trackY)

                    // Sailing Band shaded zone
                    if sailingEnabled && limitX > sailStartX {
                        let bandW = max(3, limitX - sailStartX)
                        RoundedRectangle(cornerRadius: 3, style: .continuous)
                            .fill(BBColors.thermalAmber.opacity(0.32))
                            .overlay(
                                RoundedRectangle(cornerRadius: 3, style: .continuous)
                                    .strokeBorder(BBColors.thermalAmber.opacity(0.85), lineWidth: 0.9)
                            )
                            .frame(width: bandW, height: 10)
                            .position(x: sailStartX + bandW / 2, y: trackY)
                    }

                    // Live current battery SoC precision needle
                    if currentSoc >= minValue {
                        VStack(spacing: 0) {
                            Rectangle()
                                .fill(BBColors.voltageCyan)
                                .frame(width: 2, height: 15)
                                .cornerRadius(1)
                        }
                        .position(x: socX, y: trackY)
                    }

                    // Millimeter tick scale (every 5%, major at 20/40/60/80/100)
                    ForEach(Array(stride(from: 20, through: 100, by: 5)), id: \.self) { tick in
                        let x = trackPadding + usableWidth * fraction(for: tick)
                        let isMajor = tick % 20 == 0
                        Rectangle()
                            .fill(tick <= clampedValue ? BBColors.textSecondary.opacity(0.8) : BBColors.textTertiary.opacity(0.45))
                            .frame(width: isMajor ? 1.2 : 0.8, height: isMajor ? 6 : 3.5)
                            .position(x: x, y: trackY + 12)
                    }

                    // Machined Teenage Engineering tactile fader cap
                    ZStack {
                        RoundedRectangle(cornerRadius: 4.5, style: .continuous)
                            .fill(isDragging ? BBColors.signalOrange : BBColors.cardSurfaceElevated)
                            .frame(width: 14, height: 22)
                            .overlay(
                                RoundedRectangle(cornerRadius: 4.5, style: .continuous)
                                    .strokeBorder(
                                        isDragging ? Color.white.opacity(0.55) : BBColors.signalOrange,
                                        lineWidth: 1.5
                                    )
                            )

                        // Center tactile notch line
                        Rectangle()
                            .fill(isDragging ? Color.white : BBColors.signalOrange)
                            .frame(width: 1.8, height: 10)
                            .cornerRadius(0.9)
                    }
                    .position(x: limitX, y: trackY)
                    .animation(.interactiveSpring(response: 0.14, dampingFraction: 0.82), value: clampedValue)
                }
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { gesture in
                            isDragging = true
                            let rel = (gesture.location.x - trackPadding) / usableWidth
                            let clampedRel = min(1, max(0, rel))
                            let rawPct = Double(minValue) + clampedRel * Double(maxValue - minValue)
                            // Magnetic snap to 5% detents when within 1.1%, otherwise 1% precision
                            let nearestFive = Int((rawPct / 5.0).rounded()) * 5
                            let snapped: Int
                            if abs(rawPct - Double(nearestFive)) <= 1.15 {
                                snapped = min(maxValue, max(minValue, nearestFive))
                            } else {
                                snapped = min(maxValue, max(minValue, Int(rawPct.rounded())))
                            }
                            if snapped != value {
                                value = snapped
                                if snapped % 5 == 0 && snapped != lastDetentTick {
                                    lastDetentTick = snapped
                                    NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
                                }
                            }
                        }
                        .onEnded { _ in
                            isDragging = false
                            onCommit?(clampedValue)
                        }
                )
            }
            .frame(height: 36)

            // Scale labels
            HStack {
                ForEach([20, 40, 60, 80, 100], id: \.self) { mark in
                    Text("\(mark)%")
                        .font(.system(size: 9, weight: mark == clampedValue ? .bold : .medium, design: .monospaced))
                        .foregroundStyle(mark == clampedValue ? BBColors.signalOrange : BBColors.textTertiary)
                    if mark != 100 {
                        Spacer()
                    }
                }
            }
            .padding(.horizontal, 1)
        }
    }
}

// MARK: - Precision Battery Gauge Ring (Sidebar & Charge Tab Hero)

public struct BatteryGaugeRingView: View {
    public var stateOfCharge: Int
    public var chargeLimit: Int
    public var sailingFloor: Int
    public var sailingEnabled: Bool
    public var accentColor: Color
    public var size: CGFloat
    public var lineWidth: CGFloat
    public var subtitle: String?

    public init(
        stateOfCharge: Int,
        chargeLimit: Int,
        sailingFloor: Int,
        sailingEnabled: Bool,
        accentColor: Color,
        size: CGFloat = 112,
        lineWidth: CGFloat = 9,
        subtitle: String? = nil
    ) {
        self.stateOfCharge = stateOfCharge
        self.chargeLimit = chargeLimit
        self.sailingFloor = sailingFloor
        self.sailingEnabled = sailingEnabled
        self.accentColor = accentColor
        self.size = size
        self.lineWidth = lineWidth
        self.subtitle = subtitle
    }

    private var socFraction: Double {
        min(1.0, max(0.0, Double(stateOfCharge) / 100.0))
    }

    private var limitFraction: Double {
        min(1.0, max(0.0, Double(chargeLimit) / 100.0))
    }

    private var sailingFraction: Double {
        min(1.0, max(0.0, Double(sailingFloor) / 100.0))
    }

    public var body: some View {
        ZStack {
            // Outer precision tick ring
            Circle()
                .stroke(BBColors.hairline, style: StrokeStyle(lineWidth: 1, dash: [1.5, 4.5]))
                .frame(width: size + lineWidth + 6, height: size + lineWidth + 6)

            // Base track
            Circle()
                .stroke(BBColors.recessedWell, lineWidth: lineWidth)
                .frame(width: size, height: size)

            // Sailing band arc
            if sailingEnabled && limitFraction > sailingFraction {
                Circle()
                    .trim(from: sailingFraction, to: limitFraction)
                    .stroke(BBColors.thermalAmber.opacity(0.45), style: StrokeStyle(lineWidth: lineWidth, lineCap: .butt))
                    .rotationEffect(.degrees(-90))
                    .frame(width: size, height: size)
            }

            // Live State of Charge arc
            Circle()
                .trim(from: 0, to: socFraction)
                .stroke(
                    AngularGradient(
                        gradient: Gradient(colors: [accentColor.opacity(0.7), accentColor]),
                        center: .center,
                        startAngle: .degrees(0),
                        endAngle: .degrees(360 * max(0.05, socFraction))
                    ),
                    style: StrokeStyle(lineWidth: lineWidth, lineCap: .round)
                )
                .rotationEffect(.degrees(-90))
                .frame(width: size, height: size)
                .animation(.spring(response: 0.45, dampingFraction: 0.85), value: socFraction)

            // Limit notch indicator on ring perimeter
            let angle = Angle.degrees(limitFraction * 360 - 90)
            let radius = size / 2
            RoundedRectangle(cornerRadius: 1.5)
                .fill(BBColors.signalOrange)
                .frame(width: 3, height: lineWidth + 5)
                .rotationEffect(.degrees(limitFraction * 360))
                .offset(
                    x: cos(angle.radians) * radius,
                    y: sin(angle.radians) * radius
                )

            // Center digital readout
            VStack(spacing: 1) {
                HStack(alignment: .firstTextBaseline, spacing: 1) {
                    Text("\(stateOfCharge)")
                        .font(.system(size: size * 0.28, weight: .bold, design: .monospaced))
                        .monospacedDigit()
                        .foregroundStyle(BBColors.textPrimary)
                    Text("%")
                        .font(.system(size: size * 0.13, weight: .semibold, design: .monospaced))
                        .foregroundStyle(BBColors.textSecondary)
                }
                if let subtitle {
                    Text(subtitle.uppercased())
                        .font(.system(size: max(8, size * 0.085), weight: .bold, design: .monospaced))
                        .tracking(0.8)
                        .foregroundStyle(accentColor)
                        .lineLimit(1)
                }
            }
        }
        .frame(width: size + lineWidth + 10, height: size + lineWidth + 10)
    }
}

// MARK: - Formatting Helpers

public enum BBFormat {
    public static func watts(_ value: Double, signed: Bool = false) -> String {
        if signed {
            let prefix = value > 0.05 ? "+" : (value < -0.05 ? "-" : "")
            return String(format: "%@%.1fW", prefix, abs(value))
        }
        return String(format: "%.1fW", abs(value))
    }

    public static func volts(_ value: Double) -> String {
        String(format: "%.2fV", value)
    }

    public static func amps(_ value: Double) -> String {
        String(format: "%.2fA", abs(value))
    }

    public static func tempC(_ value: Double) -> String {
        String(format: "%.1f°C", value)
    }

    public static func duration(minutes: Int?) -> String {
        guard let minutes, minutes > 0, minutes < 6000 else { return "—" }
        let h = minutes / 60
        let m = minutes % 60
        if h > 0 {
            return "\(h)h \(m)m"
        }
        return "\(m)m"
    }

    public static func uptime(_ seconds: TimeInterval) -> String {
        let total = Int(max(0, seconds))
        let d = total / 86400
        let h = (total % 86400) / 3600
        let m = (total % 3600) / 60
        if d > 0 { return "\(d)d \(h)h" }
        if h > 0 { return "\(h)h \(m)m" }
        return "\(m)m \(total % 60)s"
    }
}
