import SwiftUI

// Line, area and bar charts drawn with plain SwiftUI paths.
//
// Swift Charts renders through a GPU pipeline that costs roughly 50 MB of transient graphics
// memory whenever a chart pane is on screen (measured on the Power pane: peak 98 MB with
// Swift Charts, 49 MB with these). The app's charts are a handful of polylines and bars,
// so vector paths draw them at a fraction of that cost.

// MARK: - Model

/// One line in a `BBLineChart`.
struct BBChartSeries: Identifiable {
    let id: String
    var values: [Double]
    var color: Color
    var lineWidth: CGFloat = 1.75
    var dash: [CGFloat] = []
    /// Opacity of the fill under the line (at the line). 0 draws no fill.
    var areaOpacity: Double = 0
    /// When set, the fill fades from `areaOpacity` at the top of the plot to this at the bottom.
    var areaBottomOpacity: Double? = nil
}

/// A horizontal reference line with an optional caption above its trailing end.
struct BBChartRule: Identifiable {
    let id: String
    var value: Double
    var color: Color
    var lineWidth: CGFloat = 1.2
    var dash: [CGFloat] = [4, 3]
    var label: String? = nil
    var labelFont: Font = .system(size: 8.5, weight: .bold, design: .monospaced)
}

/// A vertical low-to-high bar at one x position (for example a day's average-to-peak range).
struct BBChartRangeBar {
    var low: Double
    var high: Double
}

/// One labelled bar in a `BBBarChart`.
struct BBChartBar: Identifiable {
    let id: String
    var label: String
    var value: Double
    var valueLabel: String
    var color: Color
}

struct BBChartStyle {
    var labelFont: Font = .caption2
    var labelColor: Color = .secondary
    var gridColor: Color = Color.secondary.opacity(0.22)
    var gridDash: [CGFloat] = []
    var xLabelFont: Font = .caption2
    var yAxisTrailing: Bool = false

    static let native = BBChartStyle()

    /// Monospaced labels and dashed hairline grid used by the Studio Instrument theme.
    static let studio = BBChartStyle(
        labelFont: .system(size: 9.5, weight: .medium, design: .monospaced),
        labelColor: BBColors.textTertiary,
        gridColor: BBColors.hairline,
        gridDash: [2, 3],
        xLabelFont: .system(size: 9, design: .monospaced)
    )
}

// MARK: - Math

enum BBChartMath {
    /// Vertical room so the top and bottom tick labels are not clipped.
    static let verticalInset: CGFloat = 7

    /// Axis ticks on 1 / 2 / 5 × 10ⁿ steps that cover `lo...hi`, about `desired` of them.
    static func niceTicks(lo: Double, hi: Double, desired: Int) -> [Double] {
        guard lo.isFinite, hi.isFinite else { return [0, 1] }
        let span = hi - lo
        guard span.isFinite, span > 0 else { return [lo, lo + 1] }
        let rawStep = span / Double(max(1, desired - 1))
        guard rawStep.isFinite, rawStep > 0 else { return [lo, hi] }
        let magnitude = pow(10.0, floor(log10(rawStep)))
        guard magnitude.isFinite, magnitude > 0 else { return [lo, hi] }
        let normalized = rawStep / magnitude
        let step: Double
        if normalized <= 1 { step = magnitude }
        else if normalized <= 2 { step = 2 * magnitude }
        else if normalized <= 5 { step = 5 * magnitude }
        else { step = 10 * magnitude }
        guard step.isFinite, step > 0 else { return [lo, hi] }

        let start = (lo / step).rounded(.down) * step
        let end = (hi / step).rounded(.up) * step
        guard start.isFinite, end.isFinite else { return [lo, hi] }
        let epsilon = step * 1e-6
        var ticks: [Double] = []
        var k = 0
        while k < 64 {
            let raw = start + Double(k) * step
            if raw > end + epsilon { break }
            let clean = abs(raw) < step * 1e-9 ? 0.0 : raw
            ticks.append(clean)
            k += 1
        }
        return ticks.isEmpty ? [lo, hi] : ticks
    }

    /// The y-range to plot and the ticks to label.
    /// With an explicit domain the range is used as given and only ticks inside it are kept.
    /// Without one the range starts at zero (or the lowest negative value) and is widened to whole ticks.
    static func scale(
        values: [Double],
        explicitDomain: ClosedRange<Double>?,
        desiredTicks: Int
    ) -> (domain: ClosedRange<Double>, ticks: [Double]) {
        if let explicitDomain,
           explicitDomain.lowerBound.isFinite,
           explicitDomain.upperBound.isFinite,
           explicitDomain.upperBound > explicitDomain.lowerBound {
            // A fixed range rarely starts and ends on a tick, so a coarse step can leave only one or
            // two labels inside it. Ask for progressively more ticks until enough of them fit.
            let span = explicitDomain.upperBound - explicitDomain.lowerBound
            let eps = span * 1e-6
            let wanted = max(2, desiredTicks - 1)
            var ticks: [Double] = []
            for extra in 0..<4 {
                ticks = niceTicks(
                    lo: explicitDomain.lowerBound,
                    hi: explicitDomain.upperBound,
                    desired: desiredTicks + extra * 2
                )
                .compactMap { tick in
                    guard tick >= explicitDomain.lowerBound - eps,
                          tick <= explicitDomain.upperBound + eps else {
                        return nil
                    }
                    let clamped = min(explicitDomain.upperBound, max(explicitDomain.lowerBound, tick))
                    return abs(clamped) < span * 1e-9 ? 0.0 : clamped
                }
                if ticks.count >= wanted { break }
            }
            return (explicitDomain, ticks)
        }
        let finite = values.filter(\.isFinite)
        let lo = min(0, finite.min() ?? 0)
        let hi = max(finite.max() ?? 1, lo + 1)
        let ticks = niceTicks(lo: lo, hi: hi, desired: desiredTicks)
        let domainLo = ticks.first ?? lo
        let domainHi = max(domainLo + 1e-9, ticks.last ?? hi)
        return (domainLo...domainHi, ticks)
    }

    /// Drops ticks that format to the same y-axis label (for example `0.0` and `0.5` under `"%.0f"`),
    /// preferring the tick closer to a whole number so gridlines sit on exact labelled values.
    static func deduplicatedTicks(_ ticks: [Double], label: (Double) -> String) -> [Double] {
        var result: [(tick: Double, text: String)] = []
        for tick in ticks {
            let text = label(tick)
            if let existingIdx = result.firstIndex(where: { $0.text == text }) {
                let existingDist = abs(result[existingIdx].tick - result[existingIdx].tick.rounded())
                let candidateDist = abs(tick - tick.rounded())
                if candidateDist < existingDist {
                    result[existingIdx] = (tick, text)
                }
            } else {
                result.append((tick, text))
            }
        }
        return result.map(\.tick)
    }

    @MainActor
    private static let monthDayFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.setLocalizedDateFormatFromTemplate("MMMd")
        return formatter
    }()

    /// Up to `count` evenly spaced date labels (such as "Nov 25") for an x axis.
    @MainActor
    static func dateLabels(_ dates: [Date], count: Int = 3) -> [String] {
        guard dates.count > 1, count > 1 else { return [] }
        let labelCount = min(count, dates.count)
        return (0..<labelCount).map { index in
            monthDayFormatter.string(from: dates[index * (dates.count - 1) / (labelCount - 1)])
        }
    }

    static func yPosition(_ value: Double, height: CGFloat, domain: ClosedRange<Double>) -> CGFloat {
        let span = domain.upperBound - domain.lowerBound
        let usable = max(1, height - verticalInset * 2)
        let safeValue = value.isFinite ? value : domain.lowerBound
        let fraction = (span.isFinite && span > 0) ? (safeValue - domain.lowerBound) / span : 0
        return verticalInset + usable * (1 - CGFloat(fraction))
    }

    /// A smooth curve through `points` (Catmull-Rom, expressed as cubic Béziers) with control-point
    /// y-clamping so sharp drops (such as charging stopping at 0 W) never overshoot past the baseline.
    static func smoothPath(through points: [CGPoint]) -> Path {
        var path = Path()
        guard let first = points.first else { return path }
        path.move(to: first)
        guard points.count > 2 else {
            points.dropFirst().forEach { path.addLine(to: $0) }
            return path
        }
        for i in 0..<(points.count - 1) {
            let p0 = points[max(i - 1, 0)]
            let p1 = points[i]
            let p2 = points[i + 1]
            let p3 = points[min(i + 2, points.count - 1)]
            let minY = min(p1.y, p2.y)
            let maxY = max(p1.y, p2.y)
            let c1 = CGPoint(
                x: p1.x + (p2.x - p0.x) / 6,
                y: min(maxY, max(minY, p1.y + (p2.y - p0.y) / 6))
            )
            let c2 = CGPoint(
                x: p2.x - (p3.x - p1.x) / 6,
                y: min(maxY, max(minY, p2.y - (p3.y - p1.y) / 6))
            )
            path.addCurve(to: p2, control1: c1, control2: c2)
        }
        return path
    }
}

// MARK: - Shared frame (axis labels, grid, rules)

/// Lays out the y-axis gutter, grid lines, reference rules and optional x labels around a plot.
private struct BBChartFrame<Plot: View>: View {
    var scale: (domain: ClosedRange<Double>, ticks: [Double])
    var style: BBChartStyle
    var rules: [BBChartRule]
    var xLabels: [String]
    var centeredXLabels: Bool = false
    var yLabel: (Double) -> String
    @ViewBuilder var plot: (CGSize) -> Plot

    var body: some View {
        let ticks = BBChartMath.deduplicatedTicks(scale.ticks, label: yLabel)
        VStack(spacing: 3) {
            HStack(alignment: .top, spacing: 6) {
                if !style.yAxisTrailing { gutter(ticks: ticks) }
                plotArea(ticks: ticks)
                if style.yAxisTrailing { gutter(ticks: ticks) }
            }
            if !xLabels.isEmpty {
                HStack(spacing: 6) {
                    if !style.yAxisTrailing {
                        gutterSizing(ticks: ticks).frame(height: 0)
                    }
                    HStack(spacing: 0) {
                        ForEach(Array(xLabels.enumerated()), id: \.offset) { index, label in
                            Text(label)
                                .font(style.xLabelFont)
                                .foregroundStyle(style.labelColor)
                                .lineLimit(1)
                                .frame(
                                    maxWidth: .infinity,
                                    alignment: (centeredXLabels || xLabels.count == 1)
                                        ? .center
                                        : (index == 0 ? .leading : (index == xLabels.count - 1 ? .trailing : .center))
                                )
                        }
                    }
                    if style.yAxisTrailing {
                        gutterSizing(ticks: ticks).frame(height: 0)
                    }
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Chart")
    }

    private func gutterSizing(ticks: [Double]) -> some View {
        ZStack {
            ForEach(ticks, id: \.self) { tick in
                Text(yLabel(tick)).font(style.labelFont).monospacedDigit().hidden()
            }
        }
    }

    /// Invisible copies size the gutter to the widest label; the visible labels are an overlay,
    /// so the gutter never grows wider than the text it holds.
    private func gutter(ticks: [Double]) -> some View {
        gutterSizing(ticks: ticks)
            .frame(maxHeight: .infinity)
            .overlay {
                GeometryReader { geo in
                    ForEach(ticks, id: \.self) { tick in
                        Text(yLabel(tick))
                            .font(style.labelFont)
                            .monospacedDigit()
                            .foregroundStyle(style.labelColor)
                            .frame(width: geo.size.width, alignment: style.yAxisTrailing ? .leading : .trailing)
                            .position(
                                x: geo.size.width / 2,
                                y: BBChartMath.yPosition(tick, height: geo.size.height, domain: scale.domain)
                            )
                    }
                }
            }
    }

    private func plotArea(ticks: [Double]) -> some View {
        GeometryReader { geo in
            let size = geo.size
            ZStack {
                Path { path in
                    for tick in ticks {
                        let y = BBChartMath.yPosition(tick, height: size.height, domain: scale.domain)
                        path.move(to: CGPoint(x: 0, y: y))
                        path.addLine(to: CGPoint(x: size.width, y: y))
                    }
                }
                .stroke(style.gridColor, style: StrokeStyle(lineWidth: 0.5, dash: style.gridDash))

                plot(size)
                    .clipped()

                ForEach(rules) { rule in
                    if rule.value.isFinite, scale.domain.contains(rule.value) {
                        let y = BBChartMath.yPosition(rule.value, height: size.height, domain: scale.domain)
                        Path { path in
                            path.move(to: CGPoint(x: 0, y: y))
                            path.addLine(to: CGPoint(x: size.width, y: y))
                        }
                        .stroke(rule.color, style: StrokeStyle(lineWidth: rule.lineWidth, dash: rule.dash))

                        if let label = rule.label {
                            Text(label)
                                .font(rule.labelFont)
                                .foregroundStyle(rule.color)
                                .lineLimit(1)
                                .frame(width: size.width, alignment: .trailing)
                                .position(x: size.width / 2, y: max(6, y - 8))
                        }
                    }
                }
            }
            .clipped()
        }
    }
}

// MARK: - Line chart

/// A small multi-series line chart with y-axis labels, grid lines, optional range bars and rules.
struct BBLineChart: View {
    var series: [BBChartSeries]
    /// Optional low-to-high bars, one per x position, drawn behind the lines.
    var rangeBars: [BBChartRangeBar] = []
    var rangeBarColor: Color = .secondary
    var rules: [BBChartRule] = []
    /// Fixed y-range. Leave nil to fit the data (starting at zero).
    var yDomain: ClosedRange<Double>? = nil
    var desiredTicks: Int = 4
    /// Optional labels spread evenly under the plot (for example first, middle and last date).
    var xLabels: [String] = []
    var style: BBChartStyle = .native
    var yLabel: (Double) -> String

    var body: some View {
        let scale = BBChartMath.scale(
            values: series.flatMap(\.values) + rangeBars.flatMap { [$0.low, $0.high] },
            explicitDomain: yDomain,
            desiredTicks: desiredTicks
        )
        BBChartFrame(
            scale: scale,
            style: style,
            rules: rules,
            xLabels: xLabels,
            centeredXLabels: !rangeBars.isEmpty,
            yLabel: yLabel
        ) { size in
            ZStack {
                if !rangeBars.isEmpty {
                    rangeBarPath(size: size, domain: scale.domain)
                        .fill(rangeBarColor)
                }
                ForEach(series) { item in
                    let points = plotPoints(item.values, size: size, domain: scale.domain)
                    if points.count >= 2 {
                        let line = BBChartMath.smoothPath(through: points)
                        if item.areaOpacity > 0 {
                            areaPath(under: line, points: points, height: size.height, domain: scale.domain)
                                .fill(areaFill(for: item))
                        }
                        line.stroke(
                            item.color,
                            style: StrokeStyle(lineWidth: item.lineWidth, lineCap: .round, lineJoin: .round, dash: item.dash)
                        )
                    } else if let only = points.first {
                        Circle()
                            .fill(item.color)
                            .frame(width: 10, height: 10)
                            .position(only)
                    }
                }
            }
        }
    }

    /// With range bars the x positions are centred in equal bands so the bars are not clipped at
    /// the edges; plain lines run edge to edge.
    private func xPosition(_ index: Int, count: Int, width: CGFloat) -> CGFloat {
        if !rangeBars.isEmpty || count == 1 {
            return (CGFloat(index) + 0.5) * width / CGFloat(max(1, count))
        }
        return CGFloat(index) * width / CGFloat(count - 1)
    }

    private func plotPoints(_ values: [Double], size: CGSize, domain: ClosedRange<Double>) -> [CGPoint] {
        values.enumerated().map { index, value in
            CGPoint(
                x: xPosition(index, count: values.count, width: size.width),
                y: BBChartMath.yPosition(value.isFinite ? value : domain.lowerBound, height: size.height, domain: domain)
            )
        }
    }

    private func areaPath(under line: Path, points: [CGPoint], height: CGFloat, domain: ClosedRange<Double>) -> Path {
        guard let first = points.first, let last = points.last else { return Path() }
        let baseline = BBChartMath.yPosition(domain.lowerBound, height: height, domain: domain)
        var path = line
        path.addLine(to: CGPoint(x: last.x, y: baseline))
        path.addLine(to: CGPoint(x: first.x, y: baseline))
        path.closeSubpath()
        return path
    }

    private func areaFill(for item: BBChartSeries) -> AnyShapeStyle {
        if let bottom = item.areaBottomOpacity {
            return AnyShapeStyle(
                LinearGradient(
                    colors: [item.color.opacity(item.areaOpacity), item.color.opacity(bottom)],
                    startPoint: .top,
                    endPoint: .bottom
                )
            )
        }
        return AnyShapeStyle(item.color.opacity(item.areaOpacity))
    }

    private func rangeBarPath(size: CGSize, domain: ClosedRange<Double>) -> Path {
        var path = Path()
        guard size.width > 0, size.height > 0 else { return path }
        let count = rangeBars.count
        let band = size.width / CGFloat(max(1, count))
        let barWidth = max(2, min(18, band * 0.6))
        for (index, bar) in rangeBars.enumerated() {
            guard bar.low.isFinite, bar.high.isFinite else { continue }
            let x = xPosition(index, count: count, width: size.width)
            let top = BBChartMath.yPosition(max(bar.low, bar.high), height: size.height, domain: domain)
            let bottom = BBChartMath.yPosition(min(bar.low, bar.high), height: size.height, domain: domain)
            let rect = CGRect(x: x - barWidth / 2, y: top, width: barWidth, height: max(1, bottom - top))
            path.addRoundedRect(in: rect, cornerSize: CGSize(width: 2, height: 2))
        }
        return path
    }
}

// MARK: - Bar chart

/// A few labelled bars rising from `floor`, each with its value printed above it.
struct BBBarChart: View {
    var bars: [BBChartBar]
    var floor: Double
    var yDomain: ClosedRange<Double>
    var rules: [BBChartRule] = []
    var desiredTicks: Int = 4
    var barWidth: CGFloat = 46
    var valueFont: Font = .system(size: 9.5, weight: .bold, design: .monospaced)
    var style: BBChartStyle = .native
    var yLabel: (Double) -> String

    var body: some View {
        let scale = BBChartMath.scale(values: [], explicitDomain: yDomain, desiredTicks: desiredTicks)
        let safeFloor = floor.isFinite ? floor : scale.domain.lowerBound
        BBChartFrame(
            scale: scale,
            style: style,
            rules: rules,
            xLabels: bars.map(\.label),
            centeredXLabels: true,
            yLabel: yLabel
        ) { size in
            let band = size.width / CGFloat(max(1, bars.count))
            let effectiveBarWidth = min(barWidth, max(4, band * 0.7))
            let bottom = BBChartMath.yPosition(safeFloor, height: size.height, domain: scale.domain)
            ZStack {
                ForEach(Array(bars.enumerated()), id: \.element.id) { index, bar in
                    let x = (CGFloat(index) + 0.5) * band
                    let rawValue = bar.value.isFinite ? bar.value : safeFloor
                    let clampedValue = max(safeFloor, rawValue)
                    let top = BBChartMath.yPosition(clampedValue, height: size.height, domain: scale.domain)
                    let clampedTop = min(bottom, max(BBChartMath.verticalInset, top))
                    let barHeight = max(1, bottom - clampedTop)
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(
                            LinearGradient(
                                colors: [bar.color, bar.color.opacity(0.65)],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )
                        .frame(width: effectiveBarWidth, height: barHeight)
                        .position(x: x, y: (clampedTop + bottom) / 2)
                    let labelAboveY = clampedTop - 8
                    let fitsAbove = labelAboveY >= 7
                    Text(bar.valueLabel)
                        .font(valueFont)
                        .foregroundStyle(fitsAbove ? bar.color : Color.white)
                        .shadow(color: fitsAbove ? .clear : Color.black.opacity(0.45), radius: 1, y: 0.5)
                        .lineLimit(1)
                        .position(x: x, y: fitsAbove ? labelAboveY : min(bottom - 7, clampedTop + 10))
                }
            }
        }
    }
}
