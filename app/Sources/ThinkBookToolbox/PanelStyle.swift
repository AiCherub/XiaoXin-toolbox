import SwiftUI
import AppKit

// The menu bar panel's look:
//   - Shell: on macOS 26+, the system panel's Liquid Glass under a progressive tint; on macOS
//     13–15, MenuBarExtraWindow's native behind-window frosted glass (same CABackdropLayer /
//     CAChameleonLayer material stack as Control Center & Wi-Fi popovers). Reduce Transparency
//     falls back to a solid surface.
//   - Cards: airy translucent surfaces with concentric corners and a hairline edge so the blurred
//     desktop wallpaper softly glows through the entire panel.
//   - Options: outlined tiles with a round selection mark; the selected one brighter.
//   - Footer: round icon buttons and capsule button matching the translucent card surface.
// Appearance: Dark, Light or Auto (follows macOS), set in Settings → General.

let panelCornerRadius: CGFloat = 24

var panelCardCornerRadius: CGFloat {
    if #available(macOS 26.0, *) { return 16 } else { return 12 }
}

var panelOptionCornerRadius: CGFloat {
    if #available(macOS 26.0, *) { return 12 } else { return 9 }
}

enum PanelAppearance: String, CaseIterable, Identifiable {
    case auto, dark, light
    var id: String { rawValue }
    static let key = "panelAppearance"

    var title: LocalizedStringKey {
        switch self {
        case .auto: return "Auto"
        case .dark: return "Dark"
        case .light: return "Light"
        }
    }
    var scheme: ColorScheme? {
        switch self {
        case .auto: return nil
        case .dark: return .dark
        case .light: return .light
        }
    }
    var nsAppearance: NSAppearance? {
        switch self {
        case .auto: return nil
        case .dark: return NSAppearance(named: .darkAqua)
        case .light: return NSAppearance(named: .aqua)
        }
    }
}

extension View {
    /// Applies the chosen panel appearance (Auto leaves the system's).
    @ViewBuilder
    func panelAppearance(_ a: PanelAppearance) -> some View {
        if let s = a.scheme { environment(\.colorScheme, s) } else { self }
    }
}

/// White on dark, black on light: the colour panel fills, edges and text are mixed from.
struct PanelInk {
    let scheme: ColorScheme
    var color: Color { scheme == .dark ? .white : .black }
    func callAsFunction(_ opacity: Double) -> Color { color.opacity(opacity) }
}

/// The panel's background: Liquid Glass progressive tint on macOS 26+, transparent over
/// MenuBarExtraWindow's native behind-window frosted glass on macOS 13–15, or a solid fill when
/// Reduce Transparency is enabled. Window appearance is matched so the backdrop uses the right variant.
struct PanelGlassBackground: View {
    let cornerRadius: CGFloat
    let appearance: PanelAppearance
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        ZStack {
            if reduceTransparency {
                Rectangle().fill(scheme == .dark ? Color(white: 0.11) : Color(white: 0.95))
            } else if #available(macOS 26.0, *) {
                shape.fill(Self.gradient(scheme))
            } else {
                // Let MenuBarExtraWindow's native CABackdropLayer + CAChameleonLayer frosted glass
                // shine through edge-to-edge (matching Control Center / Wi-Fi menu bar popovers).
                Color.clear
            }
        }
        .ignoresSafeArea()
        .background(WindowAppearance(appearance: appearance.nsAppearance))
    }

    /// Solid tint over the top third, then a smooth fade to a light veil by 85% of the height;
    /// the bottom stays clear glass with just that veil.
    static func gradient(_ scheme: ColorScheme) -> LinearGradient {
        let dark = scheme == .dark
        let tint: Color = dark ? .black : .white
        let top = dark ? 0.86 : 0.80, bottom = dark ? 0.16 : 0.28
        let start = 0.30, end = 0.85, steps = 24
        var stops: [Gradient.Stop] = [.init(color: tint.opacity(top), location: 0)]
        for i in 0...steps {
            let t = Double(i) / Double(steps)
            let e = t * t * t * (t * (t * 6 - 15) + 10)
            stops.append(.init(color: tint.opacity(top + (bottom - top) * e), location: start + (end - start) * t))
        }
        stops.append(.init(color: tint.opacity(bottom), location: 1))
        return LinearGradient(stops: stops, startPoint: .top, endPoint: .bottom)
    }
}

/// Sets the hosting window's appearance (the menu bar panel's glass follows it); nil = system.
private struct WindowAppearance: NSViewRepresentable {
    let appearance: NSAppearance?
    func makeNSView(context: Context) -> Probe { Probe() }
    func updateNSView(_ v: Probe, context: Context) { v.appearanceToSet = appearance }
    final class Probe: NSView {
        var appearanceToSet: NSAppearance? { didSet { window?.appearance = appearanceToSet } }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            window?.appearance = appearanceToSet
        }
    }
}

/// A translucent glass card that softly separates groups while preserving desktop vibrancy.
struct PanelCard<Content: View>: View {
    @ViewBuilder var content: Content
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        let dark = scheme == .dark
        let shape = RoundedRectangle(cornerRadius: panelCardCornerRadius, style: .continuous)
        let fill: Color = dark
            ? Color.white.opacity(reduceTransparency ? 0.09 : 0.06)
            : Color.white.opacity(reduceTransparency ? 0.78 : 0.34)
        let stroke: Color = dark
            ? Color.white.opacity(reduceTransparency ? 0.14 : 0.11)
            : Color.black.opacity(reduceTransparency ? 0.10 : 0.07)
        VStack(alignment: .leading, spacing: 10) { content }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(shape.fill(fill))
            .overlay(shape.strokeBorder(stroke, lineWidth: 0.5))
    }
}

struct PanelDivider: View {
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        Rectangle()
            .fill(PanelInk(scheme: scheme)(scheme == .dark ? 0.12 : 0.08))
            .frame(height: 0.5)
    }
}

/// Coloured icon, title (+ subtitle) on the left, an optional control or value on the right.
struct PanelRow<Trailing: View>: View {
    let title: LocalizedStringKey
    var subtitle: LocalizedStringKey? = nil
    let symbol: String
    let color: Color
    var bold = true
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack(spacing: 10) {
            IconBadge(symbol: symbol, color: color)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).fontWeight(bold ? .semibold : .regular)
                if let subtitle { Text(subtitle).font(.caption).foregroundStyle(.secondary) }
            }
            Spacer(minLength: 8)
            trailing
        }
    }
}

extension PanelRow where Trailing == EmptyView {
    init(title: LocalizedStringKey, subtitle: LocalizedStringKey? = nil, symbol: String, color: Color, bold: Bool = true) {
        self.init(title: title, subtitle: subtitle, symbol: symbol, color: color, bold: bold) { EmptyView() }
    }
}

/// QuotaView-style option tile: faint fill and edge with an empty round mark; selected is
/// brighter with a white edge and a filled check mark. Same size either way.
struct OptionButtonStyle: ButtonStyle {
    let selected: Bool
    @State private var hovered = false
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    func makeBody(configuration: Configuration) -> some View {
        let ink = PanelInk(scheme: scheme)
        let dark = scheme == .dark
        let shape = RoundedRectangle(cornerRadius: panelOptionCornerRadius, style: .continuous)
        let fill: Color = dark
            ? ink(selected ? 0.18 : (configuration.isPressed ? 0.14 : hovered ? 0.10 : 0.045))
            : (selected
               ? Color.white.opacity(reduceTransparency ? 0.95 : 0.72)
               : ink(configuration.isPressed ? 0.10 : hovered ? 0.065 : 0.035))
        configuration.label
            .padding(.horizontal, 8)
            .padding(.vertical, 8)
            .foregroundStyle(ink(selected ? 1 : 0.85))
            .background(shape.fill(fill))
            .overlay(shape.strokeBorder(ink(selected ? (dark ? 0.45 : 0.22) : (dark ? 0.11 : 0.08)), lineWidth: selected ? 1 : 0.5))
            .shadow(color: .black.opacity(!dark && selected ? 0.07 : 0), radius: 3, y: 1)
            .overlay(alignment: .topTrailing) {
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(ink(selected ? 0.95 : 0.35))
                    .padding(6)
                    .accessibilityHidden(true)
            }
            .contentShape(shape)
            .opacity(isEnabled ? 1 : 0.4)
            .onHover { hovered = $0 }
    }
}

/// Round icon button with a translucent glass fill (footer tools).
struct PanelCircleButtonStyle: ButtonStyle {
    @State private var hovered = false
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    func makeBody(configuration: Configuration) -> some View {
        let ink = PanelInk(scheme: scheme)
        let dark = scheme == .dark
        let fill: Color = dark
            ? ink(configuration.isPressed ? 0.22 : hovered ? 0.14 : 0.08)
            : (reduceTransparency
               ? ink(configuration.isPressed ? 0.18 : hovered ? 0.12 : 0.07)
               : Color.white.opacity(configuration.isPressed ? 0.72 : hovered ? 0.56 : 0.36))
        configuration.label
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(ink(0.86))
            .frame(width: 28, height: 28)
            .background(Circle().fill(fill))
            .overlay(Circle().strokeBorder(ink(dark ? 0.13 : 0.09), lineWidth: 0.5))
            .contentShape(Circle())
            .onHover { hovered = $0 }
    }
}

/// Small pill button for in-card actions (Ask Again, Open Settings).
struct PanelPillButtonStyle: ButtonStyle {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    func makeBody(configuration: Configuration) -> some View {
        let ink = PanelInk(scheme: scheme)
        let dark = scheme == .dark
        let fill: Color = dark
            ? ink(configuration.isPressed ? 0.22 : 0.10)
            : (reduceTransparency
               ? ink(configuration.isPressed ? 0.18 : 0.09)
               : Color.white.opacity(configuration.isPressed ? 0.72 : 0.45))
        configuration.label
            .font(.caption.weight(.medium))
            .padding(.horizontal, 10).padding(.vertical, 5)
            .background(Capsule().fill(fill))
            .overlay(Capsule().strokeBorder(ink(dark ? 0.14 : 0.10), lineWidth: 0.5))
    }
}

/// A 28 pt capsule with an icon and a label, matching the round footer buttons.
struct PanelCapsuleButtonStyle: ButtonStyle {
    @State private var hovered = false
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    func makeBody(configuration: Configuration) -> some View {
        let ink = PanelInk(scheme: scheme)
        let dark = scheme == .dark
        let fill: Color = dark
            ? ink(configuration.isPressed ? 0.22 : hovered ? 0.14 : 0.08)
            : (reduceTransparency
               ? ink(configuration.isPressed ? 0.18 : hovered ? 0.12 : 0.07)
               : Color.white.opacity(configuration.isPressed ? 0.72 : hovered ? 0.56 : 0.36))
        configuration.label
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(ink(0.86))
            .padding(.horizontal, 12)
            .frame(height: 28)
            .background(Capsule().fill(fill))
            .overlay(Capsule().strokeBorder(ink(dark ? 0.13 : 0.09), lineWidth: 0.5))
            .contentShape(Capsule())
            .onHover { hovered = $0 }
    }
}
