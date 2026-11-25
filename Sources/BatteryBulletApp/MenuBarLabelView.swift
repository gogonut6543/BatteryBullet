import SwiftUI
import BatteryBulletCore

/// Renders all 5 native MenuBarStyle appearances cleanly in the macOS Menu Bar AND inside Settings previews.
public struct MenuBarLabelView: View {
    public let style: MenuBarStyle
    public let snapshot: BatteryTelemetrySnapshot
    public let controlState: DaemonControlState
    public let isPreview: Bool

    public init(
        style: MenuBarStyle,
        snapshot: BatteryTelemetrySnapshot,
        controlState: DaemonControlState,
        isPreview: Bool = false
    ) {
        self.style = style
        self.snapshot = snapshot
        self.controlState = controlState
        self.isPreview = isPreview
    }

    private var accentColor: Color {
        if controlState == .monitoringOnly {
            return BBColors.color(for: snapshot.powerFlow.flowMode)
        }
        return BBColors.color(for: controlState)
    }

    private var primaryWattsText: String {
        let watts: Double
        if snapshot.powerFlow.wallInputWatts > 0.3 {
            watts = snapshot.powerFlow.systemLoadWatts
        } else {
            watts = abs(snapshot.powerFlow.batteryPowerWatts)
        }
        return String(format: "%.1fW", watts)
    }

    private var glyphName: String {
        switch controlState {
        case .chargingToLimit, .toppingUp:
            return "bolt.fill"
        case .holdingAtLimit:
            return "powerplug.fill"
        case .sailingDrifting:
            return "wind"
        case .discharging:
            return "arrow.down.circle.fill"
        case .heatPaused:
            return "thermometer.high"
        case .calibrating:
            return "gauge.with.dots.needle.67percent"
        default:
            return snapshot.isCharging ? "bolt.fill" : "battery.75percent"
        }
    }

    public var body: some View {
        switch style {
        case .precisionPill:
            HStack(spacing: 4.5) {
                Circle()
                    .fill(accentColor)
                    .frame(width: 6.5, height: 6.5)
                Text("\(snapshot.stateOfCharge)%")
                    .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                    .monospacedDigit()
                Text("·")
                    .foregroundStyle(.secondary)
                Text(primaryWattsText)
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                    .monospacedDigit()
            }
            .padding(.horizontal, isPreview ? 7 : 2)
            .padding(.vertical, isPreview ? 2.5 : 0)
            .background(
                Group {
                    if isPreview {
                        Capsule().fill(BBColors.recessedWell)
                    }
                }
            )

        case .wattsFlow:
            HStack(spacing: 3.5) {
                Image(systemName: glyphName)
                    .font(.system(size: 10.5, weight: .bold))
                    .foregroundStyle(accentColor)
                Text(primaryWattsText)
                    .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                    .monospacedDigit()
            }

        case .minimalPercent:
            HStack(spacing: 3) {
                Text("\(snapshot.stateOfCharge)%")
                    .font(.system(size: 12, weight: .bold, design: .monospaced))
                    .monospacedDigit()
                if controlState == .holdingAtLimit {
                    Circle()
                        .fill(BBColors.bypassEmerald)
                        .frame(width: 4.5, height: 4.5)
                }
            }

        case .compactRing:
            HStack(spacing: 4) {
                ZStack {
                    Circle()
                        .stroke(Color.primary.opacity(0.22), lineWidth: 2)
                    Circle()
                        .trim(from: 0, to: min(1.0, max(0.0, Double(snapshot.stateOfCharge) / 100.0)))
                        .stroke(accentColor, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                }
                .frame(width: 13, height: 13)

                Text("\(snapshot.stateOfCharge)")
                    .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                    .monospacedDigit()
            }

        case .dualTelemetry:
            HStack(spacing: 4) {
                Text("\(snapshot.stateOfCharge)%")
                    .font(.system(size: 11, weight: .bold, design: .monospaced))
                    .monospacedDigit()
                Text("|")
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(.tertiary)
                Text(String(format: "%.0f°C", snapshot.thermals.batteryTempC))
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                    .monospacedDigit()
                Text("|")
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(.tertiary)
                Text(primaryWattsText)
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                    .monospacedDigit()
            }
        }
    }
}
