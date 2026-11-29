import WidgetKit
import SwiftUI

// Desktop / Notification Center widget for ThinkBook Toolbox.
// Built by build.sh with swiftc (together with ThinkBookKit/WidgetSnapshot.swift) into
// ThinkBookToolbox.app/Contents/PlugIns/ThinkBookWidget.appex. It is sandboxed and only reads
// the snapshot the app writes (~/Library/Application Support/ThinkBookToolbox/widget.json);
// the app asks WidgetKit to redraw whenever something in it changes.

struct Entry: TimelineEntry {
    let date: Date
    let snapshot: WidgetSnapshot?
}

struct Provider: TimelineProvider {
    func placeholder(in context: Context) -> Entry { Entry(date: .now, snapshot: .sample) }

    func getSnapshot(in context: Context, completion: @escaping (Entry) -> Void) {
        completion(Entry(date: .now, snapshot: context.isPreview ? (WidgetSnapshot.read() ?? .sample) : WidgetSnapshot.read()))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<Entry>) -> Void) {
        // The app reloads the widget when a setting changes; temperatures and fans are picked
        // up on this 5-minute schedule (macOS may stretch it to save power).
        completion(Timeline(entries: [Entry(date: .now, snapshot: WidgetSnapshot.read())],
                            policy: .after(.now.addingTimeInterval(5 * 60))))
    }
}

extension WidgetSnapshot {
    static var sample: WidgetSnapshot {
        var s = WidgetSnapshot()
        s.performanceMode = "intelligentCooling"; s.conservationMode = false
        s.speakerTuning = true; s.speakerProfile = "music"
        s.cpuTempC = 58; s.gpuTempC = 50; s.fan1RPM = 2600; s.fan2RPM = 2500
        return s
    }
}

// MARK: - Names and symbols (match the app)

func modeTitle(_ raw: String?) -> LocalizedStringKey {
    switch raw {
    case "batterySaving": return "Battery Saving"
    case "intelligentCooling": return "Intelligent Cooling"
    case "extremePerformance": return "Extreme Performance"
    default: return "Not available"
    }
}

func modeSymbol(_ raw: String?) -> String {
    switch raw {
    case "batterySaving": return "leaf"
    case "intelligentCooling": return "wind"
    case "extremePerformance": return "bolt"
    default: return "laptopcomputer"
    }
}

func modeColor(_ raw: String?) -> Color {
    switch raw {
    case "batterySaving": return .green
    case "extremePerformance": return .orange
    default: return .blue
    }
}

func profileTitle(_ raw: String?) -> LocalizedStringKey {
    switch raw {
    case "dynamic": return "Dynamic"
    case "movie": return "Movie"
    case "music": return "Music"
    case "game": return "Game"
    case "voice": return "Voice"
    default: return "On"
    }
}

// MARK: - Views

/// CPU temperature on a 30–100 °C arc, green → orange → red. The battery is left out on
/// purpose: the menu bar already shows it.
struct TempGauge: View {
    let temp: Int?
    var size: CGFloat

    static func color(_ t: Int) -> Color { t >= 85 ? .red : t >= 70 ? .orange : .green }

    var body: some View {
        let t = temp ?? 0
        let p = min(max(Double(t - 30) / 70, 0), 1)
        ZStack {
            Circle().trim(from: 0, to: 0.75)
                .stroke(.quaternary, style: StrokeStyle(lineWidth: size * 0.09, lineCap: .round))
                .rotationEffect(.degrees(135))
            Circle().trim(from: 0, to: 0.75 * p)
                .stroke(Self.color(t), style: StrokeStyle(lineWidth: size * 0.09, lineCap: .round))
                .rotationEffect(.degrees(135))
            VStack(spacing: 0) {
                Text(temp.map { "\($0)°" } ?? "—")
                    .font(.system(size: size * 0.3, weight: .semibold, design: .rounded))
                    .minimumScaleFactor(0.6)
                Text(verbatim: "CPU").font(.system(size: size * 0.12, weight: .medium)).foregroundStyle(.secondary)
            }
        }
        .frame(width: size, height: size)
        .widgetAccentable()
    }
}

struct Row: View {
    let symbol: String
    let title: LocalizedStringKey
    let value: Text
    var tint: Color = .secondary

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: symbol).foregroundStyle(tint).frame(width: 16)
            Text(title).foregroundStyle(.secondary)
            Spacer(minLength: 4)
            value.fontWeight(.medium)
        }
        .font(.system(size: 12))
        .lineLimit(1)
    }
}

struct NoData: View {
    var body: some View {
        VStack(spacing: 6) {
            Image(systemName: "laptopcomputer").font(.title2)
            Text("Open ThinkBook Toolbox to start the widget.")
                .font(.caption).multilineTextAlignment(.center).foregroundStyle(.secondary)
        }
    }
}

func fansText(_ s: WidgetSnapshot) -> Text {
    let v = [s.fan1RPM, s.fan2RPM].compactMap { $0 }
    if v.isEmpty { return Text(verbatim: "—") }
    if v.allSatisfy({ $0 == 0 }) { return Text("Off") }
    return Text(verbatim: v.map { $0.formatted(.number.grouping(.automatic)) }.joined(separator: " · ") + " rpm")
}

func gpuText(_ s: WidgetSnapshot) -> Text {
    Text(verbatim: s.gpuTempC.map { $0 > 0 ? "\($0)°C" : "—" } ?? "—")
}

struct SmallView: View {
    let s: WidgetSnapshot

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 4) {
                Image(systemName: modeSymbol(s.performanceMode)).foregroundStyle(modeColor(s.performanceMode))
                Text(modeTitle(s.performanceMode)).lineLimit(1).minimumScaleFactor(0.7)
            }
            .font(.caption.weight(.semibold))
            HStack { Spacer(); TempGauge(temp: s.cpuTempC, size: 74); Spacer() }
            Spacer(minLength: 0)
            HStack(spacing: 4) {
                Label { gpuText(s) } icon: { Text(verbatim: "GPU").foregroundStyle(.secondary) }
                    .labelStyle(.titleAndIcon)
                Spacer(minLength: 2)
                Image(systemName: "fan").foregroundStyle(.secondary)
                Text(verbatim: s.fan1RPM.map { $0 == 0 ? "0" : String(format: "%.1fk", Double($0) / 1000) } ?? "—")
            }
            .font(.caption2.weight(.medium))
            .lineLimit(1)
        }
    }
}

struct MediumView: View {
    let s: WidgetSnapshot

    var body: some View {
        HStack(spacing: 16) {
            TempGauge(temp: s.cpuTempC, size: 100)
            VStack(alignment: .leading, spacing: 6) {
                Text("ThinkBook Toolbox").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                Row(symbol: modeSymbol(s.performanceMode), title: "Power mode",
                    value: Text(modeTitle(s.performanceMode)), tint: modeColor(s.performanceMode))
                Row(symbol: "cpu", title: "GPU", value: gpuText(s))
                Row(symbol: "fan", title: "Fans", value: fansText(s))
                Row(symbol: "hifispeaker.2", title: "Speaker tuning",
                    value: s.speakerTuning == true ? Text(profileTitle(s.speakerProfile)) : Text("Off"))
                Row(symbol: "battery.75percent", title: "Conservation mode",
                    value: s.conservationMode == true ? Text("On") : Text("Off"))
            }
        }
    }
}

struct WidgetView: View {
    @Environment(\.widgetFamily) var family
    let entry: Entry

    var body: some View {
        Group {
            if let s = entry.snapshot {
                if family == .systemSmall { SmallView(s: s) } else { MediumView(s: s) }
            } else {
                NoData()
            }
        }
        .containerBackground(.fill.tertiary, for: .widget)
    }
}

#if !RENDER_TEST   // render-test harness builds the views without the entry point
@main
#endif
struct ThinkBookWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "ThinkBookStatus", provider: Provider()) { WidgetView(entry: $0) }
            .configurationDisplayName("ThinkBook Status")
            .description("Power mode, temperatures, fans and speaker tuning at a glance.")
            .supportedFamilies([.systemSmall, .systemMedium])
    }
}
