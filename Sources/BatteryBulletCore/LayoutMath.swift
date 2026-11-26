import Foundation

/// Pure geometry helpers that guarantee horizontal bars, segmented strips, and limit markers
/// never overflow their container bounds under any telemetry values or window sizes.
public enum SegmentedBarLayout {
    /// Computes widths for each segment in `values` so that:
    /// - Segments with value `<= 0.001` (or non-finite) receive width `0` and should be omitted from spacing.
    /// - Every positive segment receives at least `minPositiveWidth` (automatically capped if container is narrow).
    /// - `sum(positiveWidths) + spacing * max(0, positiveCount - 1) <= totalWidth` ALWAYS holds.
    public static func widths(
        values: [Double],
        totalWidth: Double,
        spacing: Double,
        minPositiveWidth: Double = 4.0
    ) -> [Double] {
        guard !values.isEmpty else { return [] }
        guard totalWidth.isFinite, totalWidth > 0 else {
            return Array(repeating: 0.0, count: values.count)
        }

        let safeSpacing = spacing.isFinite ? max(0.0, spacing) : 0.0
        let sanitized: [Double] = values.map { v in
            (v.isFinite && v > 0.001) ? v : 0.0
        }

        let activeIndices = sanitized.indices.filter { sanitized[$0] > 0.0 }
        guard !activeIndices.isEmpty else {
            return Array(repeating: 0.0, count: values.count)
        }

        let count = activeIndices.count
        let totalSpacing = safeSpacing * Double(max(0, count - 1))
        let usable = max(0.0, totalWidth - totalSpacing)
        guard usable > 0 else {
            return Array(repeating: 0.0, count: values.count)
        }

        let safeMin = minPositiveWidth.isFinite ? max(0.0, minPositiveWidth) : 0.0
        let effectiveMin = min(safeMin, usable / Double(count))
        let remainder = max(0.0, usable - effectiveMin * Double(count))
        let activeSum = activeIndices.reduce(0.0) { $0 + sanitized[$1] }

        var result = Array(repeating: 0.0, count: values.count)
        guard activeSum > 0 else {
            let equal = usable / Double(count)
            for idx in activeIndices { result[idx] = equal }
            return result
        }

        for idx in activeIndices {
            result[idx] = effectiveMin + remainder * (sanitized[idx] / activeSum)
        }
        return result
    }

    /// Clamps a single horizontal progress bar strictly within `[0, totalWidth]`.
    public static func clampedBarWidth(
        fraction: Double,
        totalWidth: Double,
        minWidth: Double = 0.0
    ) -> Double {
        guard totalWidth.isFinite, totalWidth > 0 else { return 0.0 }
        let safeFrac = fraction.isFinite ? min(1.0, max(0.0, fraction)) : 0.0
        let safeMin = minWidth.isFinite ? min(totalWidth, max(0.0, minWidth)) : 0.0
        return min(totalWidth, max(safeMin, totalWidth * safeFrac))
    }

    /// Clamps a vertical marker's leading X offset so the marker never pokes past either edge.
    public static func clampedMarkerOffset(
        fraction: Double,
        totalWidth: Double,
        markerWidth: Double
    ) -> Double {
        guard totalWidth.isFinite, totalWidth > 0 else { return 0.0 }
        let safeFrac = fraction.isFinite ? min(1.0, max(0.0, fraction)) : 0.0
        let safeMarker = markerWidth.isFinite ? max(0.0, markerWidth) : 0.0
        let raw = totalWidth * safeFrac - safeMarker * 0.5
        return min(max(0.0, totalWidth - safeMarker), max(0.0, raw))
    }
}
