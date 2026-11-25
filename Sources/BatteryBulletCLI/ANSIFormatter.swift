import Foundation
import Darwin

/// Teenage-Engineering-inspired industrial ANSI terminal renderer with automatic TTY/NO_COLOR detection
/// and ANSI-aware column width accounting so Unicode box frames align to the exact cell.
struct ANSIFormatter {
    let colorEnabled: Bool

    init(forceNoColor: Bool = false) {
        let envNoColor = ProcessInfo.processInfo.environment["NO_COLOR"] != nil
        let isTTY = isatty(STDOUT_FILENO) != 0
        self.colorEnabled = !forceNoColor && !envNoColor && isTTY
    }

    // MARK: - Industrial Color Palette

    private func wrap(_ code: String, _ text: String) -> String {
        guard colorEnabled else { return text }
        return "\u{1B}[\(code)m\(text)\u{1B}[0m"
    }

    func orange(_ s: String) -> String { wrap("38;5;202", s) }      // Signal Orange (#FF5500)
    func orangeBold(_ s: String) -> String { wrap("1;38;5;202", s) }
    func emerald(_ s: String) -> String { wrap("38;5;41", s) }      // Wall Bypass / Optimal (#18C964)
    func emeraldBold(_ s: String) -> String { wrap("1;38;5;41", s) }
    func amber(_ s: String) -> String { wrap("38;5;214", s) }       // Sailing / Warm (#F5A524)
    func amberBold(_ s: String) -> String { wrap("1;38;5;214", s) }
    func crimson(_ s: String) -> String { wrap("38;5;197", s) }     // Critical / Alert (#F31260)
    func crimsonBold(_ s: String) -> String { wrap("1;38;5;197", s) }
    func cyan(_ s: String) -> String { wrap("38;5;45", s) }         // Telemetry Accent
    func whiteBold(_ s: String) -> String { wrap("1;97", s) }
    func bold(_ s: String) -> String { wrap("1", s) }
    func dim(_ s: String) -> String { wrap("2;37", s) }
    func muted(_ s: String) -> String { wrap("38;5;244", s) }

    func badge(_ text: String, style: BadgeStyle) -> String {
        let padded = " \(text) "
        guard colorEnabled else { return "[\(text)]" }
        switch style {
        case .orange:  return "\u{1B}[1;97;48;5;202m\(padded)\u{1B}[0m"
        case .emerald: return "\u{1B}[1;30;48;5;41m\(padded)\u{1B}[0m"
        case .amber:   return "\u{1B}[1;30;48;5;214m\(padded)\u{1B}[0m"
        case .crimson: return "\u{1B}[1;97;48;5;197m\(padded)\u{1B}[0m"
        case .neutral: return "\u{1B}[1;97;48;5;238m\(padded)\u{1B}[0m"
        }
    }

    enum BadgeStyle {
        case orange, emerald, amber, crimson, neutral
    }

    // MARK: - Layout Primitives

    func stripANSI(_ text: String) -> String {
        var result = ""
        result.reserveCapacity(text.count)
        var i = text.startIndex
        while i < text.endIndex {
            if text[i] == "\u{1B}" {
                let next = text.index(after: i)
                if next < text.endIndex && text[next] == "[" {
                    var j = text.index(after: next)
                    while j < text.endIndex {
                        let ch = text[j]
                        j = text.index(after: j)
                        if (ch >= "A" && ch <= "Z") || (ch >= "a" && ch <= "z") {
                            break
                        }
                    }
                    i = j
                    continue
                }
            }
            result.append(text[i])
            i = text.index(after: i)
        }
        return result
    }

    func visibleWidth(_ text: String) -> Int {
        stripANSI(text).count
    }

    func padRight(_ text: String, to width: Int) -> String {
        let vis = visibleWidth(text)
        if vis >= width { return text }
        return text + String(repeating: " ", count: width - vis)
    }

    func padLeft(_ text: String, to width: Int) -> String {
        let vis = visibleWidth(text)
        if vis >= width { return text }
        return String(repeating: " ", count: width - vis) + text
    }

    func bar(percent: Double, width: Int = 24, style: BadgeStyle = .orange) -> String {
        let clamped = min(100.0, max(0.0, percent))
        let filled = Int(round((clamped / 100.0) * Double(width)))
        let empty = max(0, width - filled)
        let fillStr = String(repeating: "█", count: filled)
        let emptyStr = String(repeating: "░", count: empty)
        let coloredFill: String
        switch style {
        case .orange:  coloredFill = orange(fillStr)
        case .emerald: coloredFill = emerald(fillStr)
        case .amber:   coloredFill = amber(fillStr)
        case .crimson: coloredFill = crimson(fillStr)
        case .neutral: coloredFill = whiteBold(fillStr)
        }
        return coloredFill + dim(emptyStr)
    }

    func kv(_ label: String, _ value: String, labelWidth: Int = 18) -> String {
        let minWidth = label.isEmpty ? labelWidth : max(labelWidth, visibleWidth(label) + 2)
        return padRight(muted(label), to: minWidth) + value
    }

    static let separatorSentinel = "__BB_PANEL_SEPARATOR__"

    func separator(width: Int = 72) -> String {
        Self.separatorSentinel
    }

    func panel(title: String, badge: String? = nil, lines: [String], width: Int = 72) -> String {
        let titleSegment = " " + orangeBold("▪") + " " + whiteBold(title) + " "
        let badgeSegment = badge.map { " \($0) " } ?? ""
        let headerMinWidth = visibleWidth(titleSegment) + visibleWidth(badgeSegment) + 6
        let maxContentWidth = lines
            .filter { $0 != Self.separatorSentinel }
            .map { visibleWidth($0) }
            .max() ?? 0
        let effectiveWidth = max(width, max(headerMinWidth, maxContentWidth + 4))
        let innerWidth = effectiveWidth - 4 // "│ " + content + " │"

        let used = visibleWidth(titleSegment) + visibleWidth(badgeSegment)
        let remaining = max(2, (effectiveWidth - 2) - used)
        let topRule: String
        if badge != nil {
            topRule = dim("┌─") + titleSegment + dim(String(repeating: "─", count: max(1, remaining - 2))) + badgeSegment + dim("─┐")
        } else {
            topRule = dim("┌─") + titleSegment + dim(String(repeating: "─", count: max(1, remaining - 1))) + dim("┐")
        }

        var out: [String] = [topRule]
        for line in lines {
            if line == Self.separatorSentinel {
                out.append(dim("│ ") + dim(String(repeating: "─", count: innerWidth)) + dim(" │"))
            } else {
                let padded = padRight(line, to: innerWidth)
                out.append(dim("│ ") + padded + dim(" │"))
            }
        }
        out.append(dim("└" + String(repeating: "─", count: effectiveWidth - 2) + "┘"))
        return out.joined(separator: "\n")
    }

    func table(headers: [String], rows: [[String]], rightAlignColumns: Set<Int> = []) -> String {
        var widths = headers.map { visibleWidth($0) }
        for row in rows {
            for (idx, cell) in row.enumerated() where idx < widths.count {
                widths[idx] = max(widths[idx], visibleWidth(cell))
            }
        }

        func formatRow(_ cells: [String], isHeader: Bool) -> String {
            var parts: [String] = []
            for idx in 0..<widths.count {
                let raw = idx < cells.count ? cells[idx] : ""
                let formatted = isHeader ? muted(raw.uppercased()) : raw
                if rightAlignColumns.contains(idx) {
                    parts.append(padLeft(formatted, to: widths[idx]))
                } else {
                    parts.append(padRight(formatted, to: widths[idx]))
                }
            }
            return parts.joined(separator: "  ")
        }

        var lines: [String] = []
        lines.append(formatRow(headers, isHeader: true))
        let totalWidth = widths.reduce(0, +) + max(0, (widths.count - 1) * 2)
        lines.append(dim(String(repeating: "─", count: totalWidth)))
        for row in rows {
            lines.append(formatRow(row, isHeader: false))
        }
        return lines.joined(separator: "\n")
    }

    static func printJSON<T: Encodable>(_ value: T) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(value),
           let text = String(data: data, encoding: .utf8) {
            print(text)
        }
    }
}
