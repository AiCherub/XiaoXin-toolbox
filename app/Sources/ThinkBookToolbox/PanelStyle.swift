import SwiftUI
import AppKit

// The menu bar panel's look, after QuotaView's island panel (design reference only, no code):
//   - Shell: the system panel's own Liquid Glass under a progressive tint: solid near the top,
//     then easing (quintic smoothstep) to a light veil, so the lower part turns into clear glass
//     with the wallpaper glowing through. Black tint in dark mode, white in light mode.
//   - Cards: translucent fill of the "ink" colour (white on dark, black on light), 16 pt
//     continuous corners, hairline edge.
//   - Options: outlined tiles with a round selection mark; the selected one brighter.
//   - Footer: round icon buttons with a faint fill.
// Appearance: Dark, Light or Auto (follows macOS), set in Settings → General.
// Reduce Transparency, and macOS before 26, get a solid shell instead of glass.

let panelCornerRadius: CGFloat = 24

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

/// The panel's background: a progressive tint over the system panel glass (or a solid fill),
/// with the window's appearance matched so the glass is the right variant.
struct PanelGlassBackground: View {
    let cornerRadius: CGFloat
    let appearance: PanelAppearance
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        ZStack {
            if #available(macOS 26.0, *), !reduceTransparency {
                shape.fill(Self.gradient(scheme))
            } else {
                // On macOS 13–15, MenuBarExtra clips its window to a smaller native corner radius.
                // Filling a full Rectangle avoids leaving translucent gaps at the four corners.
                Rectangle().fill(scheme == .dark ? Color(white: 0.08).opacity(0.97) : Color(white: 0.96).opacity(0.97))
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

/// A charcoal translucent card.
struct PanelCard<Content: View>: View {
    @ViewBuilder var content: Content
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let ink = PanelInk(scheme: scheme)
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        VStack(alignment: .leading, spacing: 10) { content }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(shape.fill(scheme == .dark ? ink(0.075) : Color.white.opacity(0.55)))
            .overlay(shape.strokeBorder(ink(0.08), lineWidth: 0.5))
    }
}

struct PanelDivider: View {
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        Rectangle().fill(PanelInk(scheme: scheme)(0.08)).frame(height: 0.5)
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

    func makeBody(configuration: Configuration) -> some View {
        let ink = PanelInk(scheme: scheme)
        let dark = scheme == .dark
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        let fill: Color = dark
            ? ink(selected ? 0.20 : (configuration.isPressed ? 0.14 : hovered ? 0.10 : 0.05))
            : (selected ? Color.white.opacity(0.95) : ink(configuration.isPressed ? 0.10 : hovered ? 0.07 : 0.04))
        configuration.label
            .padding(.horizontal, 8)
            .padding(.vertical, 8)
            .foregroundStyle(ink(selected ? 1 : 0.85))
            .background(shape.fill(fill))
            .overlay(shape.strokeBorder(ink(selected ? (dark ? 0.55 : 0.35) : 0.12), lineWidth: selected ? 1 : 0.5))
            .shadow(color: .black.opacity(!dark && selected ? 0.08 : 0), radius: 3, y: 1)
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

/// Round icon button with a faint white fill (footer tools).
struct PanelCircleButtonStyle: ButtonStyle {
    @State private var hovered = false
    @Environment(\.colorScheme) private var scheme
    func makeBody(configuration: Configuration) -> some View {
        let ink = PanelInk(scheme: scheme)
        configuration.label
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(ink(0.86))
            .frame(width: 28, height: 28)
            .background(Circle().fill(ink(configuration.isPressed ? 0.20 : hovered ? 0.14 : 0.08)))
            .overlay(Circle().strokeBorder(ink(0.10), lineWidth: 0.5))
            .contentShape(Circle())
            .onHover { hovered = $0 }
    }
}

/// Small pill button for in-card actions (Ask Again, Open Settings).
struct PanelPillButtonStyle: ButtonStyle {
    @Environment(\.colorScheme) private var scheme
    func makeBody(configuration: Configuration) -> some View {
        let ink = PanelInk(scheme: scheme)
        configuration.label
            .font(.caption.weight(.medium))
            .padding(.horizontal, 10).padding(.vertical, 5)
            .background(Capsule().fill(ink(configuration.isPressed ? 0.20 : 0.10)))
            .overlay(Capsule().strokeBorder(ink(0.12), lineWidth: 0.5))
    }
}

/// A 28 pt capsule with an icon and a label, matching the round footer buttons.
struct PanelCapsuleButtonStyle: ButtonStyle {
    @State private var hovered = false
    @Environment(\.colorScheme) private var scheme
    func makeBody(configuration: Configuration) -> some View {
        let ink = PanelInk(scheme: scheme)
        configuration.label
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(ink(0.86))
            .padding(.horizontal, 12)
            .frame(height: 28)
            .background(Capsule().fill(ink(configuration.isPressed ? 0.20 : hovered ? 0.14 : 0.08)))
            .overlay(Capsule().strokeBorder(ink(0.10), lineWidth: 0.5))
            .contentShape(Capsule())
            .onHover { hovered = $0 }
    }
}
