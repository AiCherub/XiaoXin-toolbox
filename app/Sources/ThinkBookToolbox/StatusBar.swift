import SwiftUI
import AppKit
import CoreText
import ThinkBookKit

/// A piece of live data the user can show to the right of the menu bar icon (Settings → Status Bar).
enum StatusBarItem: String, CaseIterable, Identifiable {
    case battery, battVoltage, battCurrent, cpuTemp, gpuTemp, mbTemp
    case cpuUsage, gpuUsage, fan1, fan2, upload, download, powerMode

    var id: String { rawValue }

    var title: String {
        switch self {
        case .battery: return L("Battery level")
        case .battVoltage: return L("Voltage")
        case .battCurrent: return L("Current")
        case .cpuTemp: return L("CPU temperature")
        case .gpuTemp: return L("GPU temperature")
        case .mbTemp: return L("Motherboard temperature")
        case .cpuUsage: return L("CPU usage")
        case .gpuUsage: return L("GPU usage")
        case .fan1: return L("Fan 1 speed")
        case .fan2: return L("Fan 2 speed")
        case .upload: return L("Upload rate")
        case .download: return L("Download rate")
        case .powerMode: return L("Power mode")
        }
    }

    var symbol: String {
        switch self {
        case .battery: return "battery.100"
        case .battVoltage: return "bolt.batteryblock"
        case .battCurrent: return "arrow.left.arrow.right"
        case .cpuTemp, .cpuUsage: return "cpu"
        case .gpuTemp, .gpuUsage: return "display"
        case .mbTemp: return "memorychip"
        case .fan1, .fan2: return "fan.fill"
        case .upload: return "arrow.up"
        case .download: return "arrow.down"
        case .powerMode: return "gauge.with.dots.needle.67percent"
        }
    }

    /// The same colours the panel's rows and charts use for these readings.
    var color: Color {
        switch self {
        case .battery, .battVoltage, .mbTemp: return .green
        case .battCurrent: return .orange
        case .cpuTemp: return .red
        case .gpuTemp: return .orange
        case .cpuUsage: return .pink
        case .gpuUsage: return .purple
        case .fan1: return .teal
        case .fan2: return .blue
        case .upload: return .orange
        case .download: return .blue
        case .powerMode: return .orange
        }
    }

    /// The compact text for the menu bar, or nil while the reading is unavailable.
    @MainActor
    func text(in model: ToolboxModel) -> String? {
        switch self {
        case .battery: return model.battery?.percent.map { L("Battery %@", "\($0)%") }
        case .battVoltage:
            let mv = model.sensors?.battVoltageMV ?? model.battery?.voltageMV
            return mv.map { L("Voltage %@", String(format: "%.2f V", Double($0) / 1000.0)) }
        case .battCurrent:
            let ma = model.sensors?.battCurrentMA ?? model.battery?.amperageMA
            return ma.map { L("Current %@", ($0 > 0 ? "+\($0)" : "\($0)") + " mA") }
        case .cpuTemp: return model.sensors?.cpuTempC.map { "CPU \($0)°C" }
        case .gpuTemp: return model.sensors?.gpuTempC.flatMap { $0 > 0 ? $0 : nil }.map { "GPU \($0)°C" }
        case .mbTemp: return model.sensors?.mbTempC.map { "\(L("MB")) \($0)°C" }
        case .cpuUsage: return model.cpuUsage.map { L("CPU usage %@", "\(Int($0.rounded()))%") }
        case .gpuUsage: return model.gpuUsage.map { L("GPU usage %@", "\(Int($0.rounded()))%") }
        case .fan1: return model.sensors?.fan1RPM.map { "\(L("FAN1")) \($0) rpm" }
        case .fan2: return model.sensors?.fan2RPM.map { "\(L("FAN2")) \($0) rpm" }
        case .upload: return model.network.map { "↑ " + ByteRate.string($0.upBytesPerSec) }
        case .download: return model.network.map { "↓ " + ByteRate.string($0.downBytesPerSec) }
        case .powerMode: return model.state.performanceMode.map { L("Mode %@", $0.title) }
        }
    }
}

/// The menu bar item: the power-mode icon, with the chosen data to its right.
///
/// SwiftUI's `MenuBarExtra` maps `HStack { Image; Text }` to `NSStatusBarButton.image` +
/// `title`, which strips `.baselineOffset` / `.monospacedDigit()` and leaves CJK/digit text
/// sitting slightly higher than the symbol's midline. When text is shown, we render a
/// resolution-independent template `NSImage` so the text's cap-height midline matches the
/// symbol's vertical center and digits stay monospaced.
struct StatusBarLabel: View {
    @ObservedObject var model: ToolboxModel

    var body: some View {
        let symbol = model.state.performanceMode?.symbol ?? "laptopcomputer"
        let text = model.statusBarText
        let spokenBase = model.state.performanceMode.map { "XiaoXin Toolbox, " + $0.title }
            ?? "XiaoXin Toolbox"

        if text.isEmpty {
            Image(systemName: symbol)
                .accessibilityLabel(spokenBase)
        } else {
            Image(nsImage: Self.cachedImage(symbol: symbol, text: text))
                .accessibilityLabel("\(spokenBase), \(text)")
        }
    }

    @MainActor
    private static var lastKey: (symbol: String, text: String)?
    @MainActor
    private static var lastImage: NSImage?

    @MainActor
    private static func cachedImage(symbol: String, text: String) -> NSImage {
        if let lastKey, lastKey.symbol == symbol, lastKey.text == text, let lastImage {
            return lastImage
        }
        let img = renderImage(symbol: symbol, text: text)
        lastKey = (symbol, text)
        lastImage = img
        return img
    }

    private static func renderImage(symbol: String, text: String) -> NSImage {
        let font = NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .regular)
        let symConfig = NSImage.SymbolConfiguration(pointSize: 13, weight: .regular)
        let icon = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(symConfig)

        let attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: NSColor.black
        ]
        let attrStr = NSAttributedString(string: text, attributes: attrs)
        let line = CTLineCreateWithAttributedString(attrStr)
        let textWidth = ceil(CTLineGetTypographicBounds(line, nil, nil, nil))

        let spacing: CGFloat = 5
        let iconSize = icon?.size ?? .zero
        let height: CGFloat = 20
        let width = ceil(iconSize.width + (icon != nil ? spacing : 0) + textWidth)

        let image = NSImage(size: NSSize(width: width, height: height), flipped: false) { rect in
            let midY = rect.height / 2
            if let icon {
                let iconY = (rect.height - iconSize.height) / 2
                icon.draw(
                    in: NSRect(x: 0, y: iconY, width: iconSize.width, height: iconSize.height),
                    from: .zero,
                    operation: .sourceOver,
                    fraction: 1.0
                )
            }
            if let ctx = NSGraphicsContext.current?.cgContext {
                let textX = icon != nil ? iconSize.width + spacing : 0
                let baselineY = midY - font.capHeight / 2
                ctx.textPosition = CGPoint(x: textX, y: baselineY)
                CTLineDraw(line, ctx)
            }
            return true
        }
        image.isTemplate = true
        return image
    }
}
