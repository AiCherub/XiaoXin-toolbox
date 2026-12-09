import SwiftUI
import ThinkBookKit

/// A single timestamped sensor reading used to render inline temperature and fan trend charts.
struct SensorSample: Identifiable, Sendable {
    let id = UUID()
    let time: Date
    let mbTempC: Int?
    let cpuTempC: Int?
    let gpuTempC: Int?
    let fan1RPM: Int?
    let fan2RPM: Int?
}

struct TrendSeries {
    let label: String
    let color: Color
    let values: [Double?]
}

/// Compact glass-styled multi-series trend chart rendered inline under the Temperature or Fans row.
struct SensorTrendChart: View {
    let series: [TrendSeries]
    let sampleSpanSeconds: Int
    let unitSuffix: String
    let minBaseline: Double?
    let stepSize: Double

    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        let ink = PanelInk(scheme: scheme)
        let dark = scheme == .dark
        let shape = RoundedRectangle(cornerRadius: panelOptionCornerRadius, style: .continuous)
        let wellFill: Color = dark
            ? Color.black.opacity(reduceTransparency ? 0.35 : 0.22)
            : Color.black.opacity(reduceTransparency ? 0.06 : 0.04)

        VStack(alignment: .leading, spacing: 6) {
            legendHeader
            if hasEnoughData {
                chartBody(ink: ink)
                    .frame(height: 82)
            } else {
                Text("Collecting history…")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 54, alignment: .center)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(shape.fill(wellFill))
        .overlay(shape.strokeBorder(ink(dark ? 0.10 : 0.07), lineWidth: 0.5))
    }

    private var hasEnoughData: Bool {
        series.contains { s in s.values.contains(where: { $0 != nil }) }
    }

    private var legendHeader: some View {
        HStack(spacing: 8) {
            ForEach(Array(series.enumerated()), id: \.offset) { _, s in
                if s.values.contains(where: { $0 != nil }) {
                    HStack(spacing: 4) {
                        Circle()
                            .fill(s.color)
                            .frame(width: 6, height: 6)
                        Text(verbatim: s.label)
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(.secondary)
                    }
                }
            }
            Spacer(minLength: 4)
            if sampleSpanSeconds > 0 {
                Text(spanLabel)
                    .font(.caption2)
                    .monospacedDigit()
                    .foregroundStyle(.tertiary)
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

    private var yBounds: (min: Double, max: Double) {
        let all = series.flatMap { $0.values.compactMap { $0 } }
        guard let lo = all.min(), let hi = all.max() else {
            return (minBaseline ?? 0, (minBaseline ?? 0) + stepSize * 2)
        }
        var lower = floor((lo - stepSize * 0.4) / stepSize) * stepSize
        if let base = minBaseline {
            lower = max(base, lower)
        }
        var upper = ceil((hi + stepSize * 0.4) / stepSize) * stepSize
        if upper - lower < stepSize * 2 {
            upper = lower + stepSize * 2
        }
        return (lower, upper)
    }

    private func formatTick(_ v: Double) -> String {
        "\(Int(v.rounded()))\(unitSuffix)"
    }

    private func chartBody(ink: PanelInk) -> some View {
        let bounds = yBounds
        let mid = (bounds.min + bounds.max) / 2.0

        return HStack(spacing: 6) {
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

                let count = series.map { $0.values.count }.max() ?? 0
                guard count > 0 else { return }

                func point(index: Int, value: Double) -> CGPoint {
                    let x: CGFloat = count == 1
                        ? plotW - 3
                        : plotW * CGFloat(index) / CGFloat(max(1, count - 1))
                    let norm = (value - bounds.min) / max(1e-6, bounds.max - bounds.min)
                    let clamped = min(max(norm, 0), 1)
                    let y = padTop + plotH * (1 - clamped)
                    return CGPoint(x: x, y: y)
                }

                for s in series {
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

            // Compact right-hand Y-axis labels.
            VStack(alignment: .trailing, spacing: 0) {
                Text(verbatim: formatTick(bounds.max))
                Spacer(minLength: 0)
                Text(verbatim: formatTick(mid))
                Spacer(minLength: 0)
                Text(verbatim: formatTick(bounds.min))
            }
            .font(.system(size: 9.5).monospacedDigit())
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: true, vertical: false)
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
