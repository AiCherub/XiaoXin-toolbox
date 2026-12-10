import SwiftUI
import ThinkBookKit

/// A single timestamped sensor reading used to render inline temperature, fan, and battery trend charts.
struct SensorSample: Identifiable, Sendable {
    let id = UUID()
    let time: Date
    let mbTempC: Int?
    let cpuTempC: Int?
    let gpuTempC: Int?
    let fan1RPM: Int?
    let fan2RPM: Int?
    let battVoltageMV: Int?
    let battCurrentMA: Int?
}

/// One sample of the system's total network throughput, in bytes per second.
struct NetworkSample: Identifiable, Sendable {
    let id = UUID()
    let time: Date
    let upBytesPerSec: Double
    let downBytesPerSec: Double
}

/// Formats and scales network throughput. Rates use decimal units (1 KB/s = 1000 B/s), as link
/// speeds are usually quoted.
enum ByteRate {
    /// "0.0 KB/s", "850 KB/s", "12.3 MB/s"
    static func string(_ bytesPerSec: Double) -> String {
        let v = max(0, bytesPerSec)
        if v < 1_000_000 {
            let kb = v / 1_000
            return kb < 100 ? String(format: "%.1f KB/s", kb) : "\(Int(kb.rounded())) KB/s"
        }
        return String(format: "%.1f MB/s", v / 1_000_000)
    }

    /// The chart's unit and Y-axis, sized to the window's peak rate so upload and download stay
    /// readable from a few KB/s to hundreds of MB/s. `divisor` converts bytes/s into the unit.
    static func axis(peakBytesPerSec: Double) -> (divisor: Double, axis: TrendAxis) {
        let peak = max(0, peakBytesPerSec)
        let inKB = peak < 1_000_000
        let divisor = inKB ? 1_000.0 : 1_000_000.0
        let steps = inKB
            ? [10.0, 25, 50, 100, 250, 500, 1000]
            : [0.5, 1, 2, 5, 10, 25, 50, 100, 250, 500, 1000]
        let step = steps.first { peak / divisor <= $0 * 4 } ?? steps[steps.count - 1]
        // bounds() rounds out to whole steps and labels the midpoint, so stepping by 2× keeps all
        // three tick labels on whole numbers.
        return (divisor, TrendAxis(unitSuffix: inKB ? "KB/s" : "MB/s", minBaseline: 0,
                                   stepSize: step * 2, decimals: step < 1 ? 1 : 0))
    }
}

struct TrendSeries {
    let label: String
    let color: Color
    let values: [Double?]
}

struct TrendAxis {
    let unitSuffix: String
    let minBaseline: Double?
    let stepSize: Double
    let decimals: Int
    let showSign: Bool

    init(unitSuffix: String, minBaseline: Double? = nil, stepSize: Double, decimals: Int = 0, showSign: Bool = false) {
        self.unitSuffix = unitSuffix
        self.minBaseline = minBaseline
        self.stepSize = stepSize
        self.decimals = decimals
        self.showSign = showSign
    }

    func bounds(for series: [TrendSeries]) -> (min: Double, max: Double) {
        let all = series.flatMap { $0.values.compactMap { $0 } }
        guard let lo = all.min(), let hi = all.max() else {
            let base = minBaseline ?? 0
            return (base, base + stepSize * 2)
        }
        var lower = floor((lo - stepSize * 0.4) / stepSize) * stepSize
        if let base = minBaseline {
            lower = max(base, lower)
        }
        var upper = ceil((hi + stepSize * 0.4) / stepSize) * stepSize
        if upper - lower < stepSize * 2 {
            let pad = (stepSize * 2 - (upper - lower)) / 2
            lower = floor((lower - pad) / stepSize) * stepSize
            if let base = minBaseline {
                lower = max(base, lower)
            }
            upper = lower + stepSize * 2
        }
        return (lower, upper)
    }

    func formatTick(_ v: Double) -> String {
        let value = abs(v) < 1e-6 ? 0.0 : v
        let prefix = (showSign && value > 0) ? "+" : ""
        if decimals > 0 {
            return String(format: "%@%.\(decimals)f%@", prefix, value, unitSuffix)
        }
        return "\(prefix)\(Int(value.rounded()))\(unitSuffix)"
    }
}

/// Compact glass-styled multi-series trend chart rendered inline under Temperature, Fans, or Battery.
/// Supports a single right-hand Y-axis, or dual left/right Y-axes when `secondaryAxis` is provided.
struct SensorTrendChart: View {
    static let legendHeight: CGFloat = 14
    static let chartBodyHeight: CGFloat = 82
    static let emptyBodyHeight: CGFloat = 54
    static let contentSpacing: CGFloat = 6
    static let verticalPadding: CGFloat = 8

    static func naturalHeight(hasData: Bool) -> CGFloat {
        verticalPadding * 2 + legendHeight + contentSpacing + (hasData ? chartBodyHeight : emptyBodyHeight)
    }

    let series: [TrendSeries]
    let secondarySeries: [TrendSeries]
    let sampleSpanSeconds: Int
    let primaryAxis: TrendAxis
    let secondaryAxis: TrendAxis?

    init(series: [TrendSeries], sampleSpanSeconds: Int, unitSuffix: String, minBaseline: Double?, stepSize: Double) {
        self.series = series
        self.secondarySeries = []
        self.sampleSpanSeconds = sampleSpanSeconds
        self.primaryAxis = TrendAxis(unitSuffix: unitSuffix, minBaseline: minBaseline, stepSize: stepSize)
        self.secondaryAxis = nil
    }

    init(series: [TrendSeries], sampleSpanSeconds: Int, axis: TrendAxis) {
        self.series = series
        self.secondarySeries = []
        self.sampleSpanSeconds = sampleSpanSeconds
        self.primaryAxis = axis
        self.secondaryAxis = nil
    }

    init(primarySeries: [TrendSeries], primaryAxis: TrendAxis,
         secondarySeries: [TrendSeries], secondaryAxis: TrendAxis,
         sampleSpanSeconds: Int) {
        self.series = primarySeries
        self.secondarySeries = secondarySeries
        self.sampleSpanSeconds = sampleSpanSeconds
        self.primaryAxis = primaryAxis
        self.secondaryAxis = secondaryAxis
    }

    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        let ink = PanelInk(scheme: scheme)
        let dark = scheme == .dark
        let shape = RoundedRectangle(cornerRadius: panelOptionCornerRadius, style: .continuous)
        let wellFill: Color = dark
            ? Color.black.opacity(reduceTransparency ? 0.35 : 0.22)
            : Color.black.opacity(reduceTransparency ? 0.06 : 0.04)

        VStack(alignment: .leading, spacing: Self.contentSpacing) {
            legendHeader
                .frame(height: Self.legendHeight)
            if hasEnoughData {
                chartBody(ink: ink)
                    .frame(height: Self.chartBodyHeight)
            } else {
                Text("Collecting history…")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: Self.emptyBodyHeight, maxHeight: Self.emptyBodyHeight, alignment: .center)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, Self.verticalPadding)
        .background(shape.fill(wellFill))
        .overlay(shape.strokeBorder(ink(dark ? 0.10 : 0.07), lineWidth: 0.5))
    }

    private var allSeries: [TrendSeries] {
        series + secondarySeries
    }

    private var primaryHasData: Bool {
        series.contains { s in s.values.contains(where: { $0 != nil }) }
    }

    private var secondaryHasData: Bool {
        secondarySeries.contains { s in s.values.contains(where: { $0 != nil }) }
    }

    private var hasEnoughData: Bool {
        primaryHasData || secondaryHasData
    }

    private var legendHeader: some View {
        HStack(spacing: 8) {
            ForEach(Array(allSeries.enumerated()), id: \.offset) { _, s in
                if s.values.contains(where: { $0 != nil }) {
                    HStack(spacing: 4) {
                        Circle()
                            .fill(s.color)
                            .frame(width: 6, height: 6)
                        Text(verbatim: s.label)
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
            }
            Spacer(minLength: 4)
            if sampleSpanSeconds > 0 {
                Text(spanLabel)
                    .font(.caption2)
                    .monospacedDigit()
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
            }
        }
    }

    private var spanLabel: String {
        if sampleSpanSeconds >= 60 {
            let mins = max(1, Int((Double(sampleSpanSeconds) / 60.0).rounded()))
            return L("Last %ld min", mins)
        }
        return L("Last %ld s", sampleSpanSeconds)
    }

    private func axisLabels(axis: TrendAxis, bounds: (min: Double, max: Double), alignment: HorizontalAlignment) -> some View {
        let mid = (bounds.min + bounds.max) / 2.0
        return VStack(alignment: alignment, spacing: 0) {
            Text(verbatim: axis.formatTick(bounds.max))
            Spacer(minLength: 0)
            Text(verbatim: axis.formatTick(mid))
            Spacer(minLength: 0)
            Text(verbatim: axis.formatTick(bounds.min))
        }
        .font(.system(size: 9.5).monospacedDigit())
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: true, vertical: false)
    }

    private func chartBody(ink: PanelInk) -> some View {
        let primaryBounds = primaryAxis.bounds(for: series)
        let secBounds = secondaryAxis?.bounds(for: secondarySeries)
        let isDualAxis = secondaryAxis != nil

        return HStack(spacing: 6) {
            if isDualAxis && primaryHasData {
                axisLabels(axis: primaryAxis, bounds: primaryBounds, alignment: .leading)
            }

            Canvas { ctx, size in
                guard size.width > 4, size.height > 4 else { return }
                let padTop: CGFloat = 4
                let padBottom: CGFloat = 4
                let plotH = max(1, size.height - padTop - padBottom)
                let plotW = size.width

                // 3 faint horizontal grid lines (top, mid, bottom).
                for frac in [0.0, 0.5, 1.0] {
                    let y = padTop + plotH * frac
                    var grid = Path()
                    grid.move(to: CGPoint(x: 0, y: y))
                    grid.addLine(to: CGPoint(x: plotW, y: y))
                    ctx.stroke(grid, with: .color(ink(scheme == .dark ? 0.12 : 0.09)),
                               style: StrokeStyle(lineWidth: 0.5, dash: frac == 0.5 ? [3, 3] : []))
                }

                let count = allSeries.map { $0.values.count }.max() ?? 0
                guard count > 0 else { return }

                func drawGroup(_ group: [TrendSeries], bounds: (min: Double, max: Double)) {
                    func point(index: Int, value: Double) -> CGPoint {
                        let x: CGFloat = count == 1
                            ? plotW - 3
                            : plotW * CGFloat(index) / CGFloat(max(1, count - 1))
                        let norm = (value - bounds.min) / max(1e-6, bounds.max - bounds.min)
                        let clamped = min(max(norm, 0), 1)
                        let y = padTop + plotH * (1 - clamped)
                        return CGPoint(x: x, y: y)
                    }

                    for s in group {
                        // Build contiguous segments so missing readings don't bridge falsely.
                        var segments: [[CGPoint]] = []
                        var cur: [CGPoint] = []
                        for (idx, maybeVal) in s.values.enumerated() {
                            if let v = maybeVal {
                                cur.append(point(index: idx, value: v))
                            } else if !cur.isEmpty {
                                segments.append(cur)
                                cur = []
                            }
                        }
                        if !cur.isEmpty { segments.append(cur) }

                        for seg in segments {
                            if seg.count == 1 {
                                let pt = seg[0]
                                let dot = Path(ellipseIn: CGRect(x: pt.x - 2.5, y: pt.y - 2.5, width: 5, height: 5))
                                ctx.fill(dot, with: .color(s.color))
                                continue
                            }

                            let line = smoothPath(points: seg)
                            // Subtle gradient area fill underneath each curve.
                            var area = line
                            if let last = seg.last, let first = seg.first {
                                area.addLine(to: CGPoint(x: last.x, y: padTop + plotH))
                                area.addLine(to: CGPoint(x: first.x, y: padTop + plotH))
                                area.closeSubpath()
                                ctx.fill(area, with: .linearGradient(
                                    Gradient(colors: [s.color.opacity(scheme == .dark ? 0.18 : 0.14), s.color.opacity(0.0)]),
                                    startPoint: CGPoint(x: 0, y: padTop),
                                    endPoint: CGPoint(x: 0, y: padTop + plotH)
                                ))
                            }

                            ctx.stroke(line, with: .color(s.color),
                                       style: StrokeStyle(lineWidth: 1.6, lineCap: .round, lineJoin: .round))

                            // Highlight latest sample point.
                            if let last = seg.last {
                                let dot = Path(ellipseIn: CGRect(x: last.x - 2.2, y: last.y - 2.2, width: 4.4, height: 4.4))
                                ctx.fill(dot, with: .color(s.color))
                            }
                        }
                    }
                }

                drawGroup(series, bounds: primaryBounds)
                if let secBounds {
                    drawGroup(secondarySeries, bounds: secBounds)
                }
            }

            if let secondaryAxis, let secBounds {
                if secondaryHasData {
                    axisLabels(axis: secondaryAxis, bounds: secBounds, alignment: .trailing)
                }
            } else {
                axisLabels(axis: primaryAxis, bounds: primaryBounds, alignment: .trailing)
            }
        }
    }

    private func smoothPath(points: [CGPoint]) -> Path {
        var path = Path()
        guard let first = points.first else { return path }
        path.move(to: first)
        if points.count == 2 {
            path.addLine(to: points[1])
            return path
        }
        for i in 1..<points.count {
            let prev = points[i - 1]
            let curr = points[i]
            let mid = CGPoint(x: (prev.x + curr.x) / 2, y: (prev.y + curr.y) / 2)
            if i == 1 {
                path.addLine(to: mid)
            } else {
                path.addQuadCurve(to: mid, control: prev)
            }
        }
        if let last = points.last {
            path.addLine(to: last)
        }
        return path
    }
}
