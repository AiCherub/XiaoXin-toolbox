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
        // The app triggers reloads on changes; this is only a fallback.
        completion(Timeline(entries: [Entry(date: .now, snapshot: WidgetSnapshot.read())],
                            policy: .after(.now.addingTimeInterval(15 * 60))))
    }
}

extension WidgetSnapshot {
    static var sample: WidgetSnapshot {
        var s = WidgetSnapshot()
        s.batteryPercent = 86; s.charging = false; s.pluggedIn = false; s.healthPercent = 92
        s.temperatureC = 31; s.performanceMode = "intelligentCooling"; s.conservationMode = false
        s.speakerTuning = true; s.speakerProfile = "music"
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

struct BatteryRing: View {
    let s: WidgetSnapshot
    var size: CGFloat

    var body: some View {
        let p = Double(s.batteryPercent ?? 0) / 100
        let color: Color = (s.batteryPercent ?? 100) <= 20 && s.pluggedIn != true ? .red : .green
        ZStack {
            Circle().stroke(.quaternary, lineWidth: size * 0.1)
            Circle().trim(from: 0, to: p)
                .stroke(color, style: StrokeStyle(lineWidth: size * 0.1, lineCap: .round))
                .rotationEffect(.degrees(-90))
            VStack(spacing: 0) {
                if s.charging == true || s.pluggedIn == true {
                    Image(systemName: s.charging == true ? "bolt.fill" : "powerplug.fill")
                        .font(.system(size: size * 0.14)).foregroundStyle(color)
                }
                Text(s.batteryPercent.map { "\($0)%" } ?? "—")
                    .font(.system(size: size * 0.24, weight: .semibold, design: .rounded))
                    .minimumScaleFactor(0.6)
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

struct SmallView: View {
    let s: WidgetSnapshot

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("ThinkBook").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                Spacer()
                Image(systemName: modeSymbol(s.performanceMode)).foregroundStyle(modeColor(s.performanceMode))
            }
            HStack { Spacer(); BatteryRing(s: s, size: 76); Spacer() }
            Spacer(minLength: 0)
            Text(modeTitle(s.performanceMode)).font(.caption.weight(.medium)).lineLimit(1).minimumScaleFactor(0.8)
        }
    }
}

struct MediumView: View {
    let s: WidgetSnapshot

    var body: some View {
        HStack(spacing: 14) {
            VStack(spacing: 6) {
                BatteryRing(s: s, size: 92)
                Text(s.charging == true ? "Charging" : s.pluggedIn == true ? "Plugged in" : "On battery")
                    .font(.caption2).foregroundStyle(.secondary)
            }
            VStack(alignment: .leading, spacing: 7) {
                Text("ThinkBook Toolbox").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                Row(symbol: modeSymbol(s.performanceMode), title: "Power mode",
                    value: Text(modeTitle(s.performanceMode)), tint: modeColor(s.performanceMode))
                Row(symbol: "hifispeaker.2", title: "Speaker tuning",
                    value: s.speakerTuning == true ? Text(profileTitle(s.speakerProfile)) : Text("Off"))
                Row(symbol: "battery.75percent", title: "Conservation mode",
                    value: s.conservationMode == true ? Text("On") : Text("Off"))
                Row(symbol: "heart", title: "Health",
                    value: Text(verbatim: [s.healthPercent.map { "\($0)%" }, s.temperatureC.map { "\(Int($0))°C" }]
                        .compactMap { $0 }.joined(separator: " · ")))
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
            .description("Battery, power mode and speaker tuning at a glance.")
            .supportedFamilies([.systemSmall, .systemMedium])
    }
}
