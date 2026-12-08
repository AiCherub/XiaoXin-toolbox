import SwiftUI
import AppKit
import ThinkBookKit

// On-screen popups for the hotkeys (Fn+Space backlight, Fn+Esc Fn lock, F4 mic, Fn+Q power mode),
// like Lenovo Vantage's on Windows. Modelled on macOS 26's own volume/brightness popup: clear
// glass in the top-right corner below the menu bar, the name on top and a thin level bar with an
// icon at each end underneath (or an icon and a word for on/off states). It never takes focus or
// clicks and hides itself after a moment.

struct HUDContent: Equatable {
    enum Row: Equatable {
        /// A level bar from `low` to `high` symbol, filled to `fraction` (0...1), with a tick for
        /// each of its `steps`.
        case bar(fraction: Double, low: String, high: String, steps: Int)
        /// An icon and a short state ("Muted", "On · function keys").
        case state(symbol: String, text: String)
    }
    var title: String
    var row: Row
}

private let hudSize = CGSize(width: 320, height: 76)
private let hudCornerRadius: CGFloat = 25

@MainActor
final class HUD {
    static let shared = HUD()
    private var panel: NSPanel?
    private let model = HUDModel()
    private var hideWork: DispatchWorkItem?

    func show(_ content: HUDContent, seconds: Double = 1.6) {
        model.content = content
        let p = panel ?? makePanel()
        panel = p
        position(p)
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if !p.isVisible {
            p.alphaValue = 0
            p.orderFrontRegardless()
        }
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = reduceMotion ? 0 : 0.15
            p.animator().alphaValue = 1
        }
        hideWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.hide() }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }

    private func hide() {
        guard let p = panel else { return }
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = reduceMotion ? 0 : 0.3
            p.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            Task { @MainActor in
                if let p = self?.panel, p.alphaValue == 0 { p.orderOut(nil) }
            }
        })
    }

    private func makePanel() -> NSPanel {
        let p = NSPanel(contentRect: NSRect(origin: .zero, size: hudSize),
                        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false            // the glass draws its own
        p.level = .statusBar
        p.ignoresMouseEvents = true
        p.isReleasedWhenClosed = false
        p.hidesOnDeactivate = false
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        let host = NSHostingView(rootView: HUDView(model: model))
        host.frame = p.contentLayoutRect
        host.autoresizingMask = [.width, .height]
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            // AppKit's Liquid Glass view. (SwiftUI's glassEffect inside a borderless panel that
            // never becomes key renders flat.) Glass variant 11, a private setting, is close to the
            // system volume popup's clear glass; a faded behind-window blur underneath adds the
            // slight softness the system's has. Tuned by eye against the macOS 26 popup.
            // Debug: `-hudVariant N` and `-hudBlur 0…1` (defaults args) try other values.
            let d = UserDefaults.standard
            let glass = NSGlassEffectView(frame: p.contentLayoutRect)
            glass.style = .clear
            glass.cornerRadius = hudCornerRadius
            if glass.responds(to: Selector(("set_variant:"))) {
                glass.setValue(d.object(forKey: "hudVariant") != nil ? d.integer(forKey: "hudVariant") : 11,
                               forKey: "_variant")
            }
            glass.contentView = host
            glass.autoresizingMask = [.width, .height]

            let container = NSView(frame: p.contentLayoutRect)
            let blur = NSVisualEffectView(frame: container.bounds)
            blur.blendingMode = .behindWindow
            blur.state = .active
            blur.material = .hudWindow
            blur.maskImage = Self.roundedMask(size: hudSize, radius: hudCornerRadius)
            blur.alphaValue = d.object(forKey: "hudBlur") != nil ? d.double(forKey: "hudBlur") : 0.76
            blur.autoresizingMask = [.width, .height]
            container.addSubview(blur)
            container.addSubview(glass)
            p.contentView = container
        } else {
            Self.installVisualEffectBackdrop(host: host, in: p)
        }
        #else
        Self.installVisualEffectBackdrop(host: host, in: p)
        #endif
        p.appearance = NSAppearance(named: .darkAqua)   // white text and icons, like the system's
        return p
    }

    private static func installVisualEffectBackdrop(host: NSView, in panel: NSPanel) {
        let blur = NSVisualEffectView(frame: panel.contentLayoutRect)
        blur.blendingMode = .behindWindow
        blur.state = .active
        blur.material = .hudWindow
        blur.maskImage = roundedMask(size: hudSize, radius: hudCornerRadius)
        blur.autoresizingMask = [.width, .height]
        host.frame = blur.bounds
        blur.addSubview(host)
        panel.contentView = blur
        panel.hasShadow = true
    }

    static func roundedMask(size: CGSize, radius: CGFloat) -> NSImage {
        let img = NSImage(size: size, flipped: false) { r in
            NSColor.black.setFill()
            NSBezierPath(roundedRect: r, xRadius: radius, yRadius: radius).fill()
            return true
        }
        img.capInsets = NSEdgeInsets(top: radius, left: radius, bottom: radius, right: radius)
        img.resizingMode = .stretch
        return img
    }

    /// Top-right of the screen with the mouse, just below the menu bar (where macOS's own sits).
    private func position(_ p: NSPanel) {
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main
        guard let vf = screen?.visibleFrame else { return }
        p.setFrameOrigin(NSPoint(x: vf.maxX - hudSize.width - 10, y: vf.maxY - hudSize.height - 6))
    }
}

@MainActor
private final class HUDModel: ObservableObject {
    @Published var content = HUDContent(title: "", row: .state(symbol: "keyboard", text: ""))
}

private struct HUDView: View {
    @ObservedObject var model: HUDModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let c = model.content
        VStack(alignment: .leading, spacing: 10) {
            Text(c.title).font(.system(size: 15, weight: .semibold)).lineLimit(1)
            switch c.row {
            case let .bar(fraction, low, high, steps):
                HStack(spacing: 10) {
                    Image(systemName: low).font(.system(size: 13, weight: .semibold)).frame(width: 18)
                    LevelBar(fraction: fraction, ticks: steps)
                        .animation(reduceMotion ? nil : .smooth(duration: 0.2), value: fraction)
                    Image(systemName: high).font(.system(size: 13, weight: .semibold)).frame(width: 22)
                }
            case let .state(symbol, text):
                HStack(spacing: 8) {
                    icon(symbol).font(.system(size: 14, weight: .semibold)).frame(width: 18)
                    Text(text).font(.system(size: 13, weight: .medium)).lineLimit(1)
                    Spacer(minLength: 0)
                }
            }
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 18)
        .frame(width: hudSize.width, height: hudSize.height, alignment: .leading)
        .hudGlass()
        .environment(\.colorScheme, .dark)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private func icon(_ name: String) -> some View {
        if #available(macOS 14.0, *), !reduceMotion {
            Image(systemName: name).contentTransition(.symbolEffect(.replace))
        } else {
            Image(systemName: name)
        }
    }
}

/// A thin rounded track with a white fill and faint tick dots underneath (one per step), like
/// the system volume bar.
private struct LevelBar: View {
    let fraction: Double
    /// One tick per step, at the position each step fills the bar to.
    let ticks: Int
    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(0.22))
                Capsule().fill(.white)
                    .frame(width: max(0, min(1, fraction)) * g.size.width)
            }
        }
        .frame(height: 6)
        .overlay(alignment: .top) {
            // Drawn outside the bar's frame so the bar stays centred on its icons.
            GeometryReader { g in
                ForEach(1..<(ticks + 1), id: \.self) { i in
                    Circle().fill(.white.opacity(0.35))
                        .frame(width: 2.5, height: 2.5)
                        .position(x: 1.25 + (g.size.width - 2.5) * CGFloat(i) / CGFloat(ticks), y: 1.25)
                }
            }
            .frame(height: 3)
            .offset(y: 11)
        }
    }
}

private extension View {
    @ViewBuilder
    func hudGlass() -> some View {
        // macOS 26: the panel's NSGlassEffectView is the background.
        // macOS 13–15: the panel's NSVisualEffectView provides true behind-window blur; add a crisp hairline rim.
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            self
        } else {
            overlay(RoundedRectangle(cornerRadius: hudCornerRadius, style: .continuous)
                .strokeBorder(.white.opacity(0.16), lineWidth: 0.5))
        }
        #else
        overlay(RoundedRectangle(cornerRadius: hudCornerRadius, style: .continuous)
            .strokeBorder(.white.opacity(0.16), lineWidth: 0.5))
        #endif
    }
}

// MARK: - Content for each hotkey

extension HUDContent {
    static func fnLock(_ on: Bool) -> HUDContent {
        HUDContent(title: L("Fn lock"),
                   row: .state(symbol: on ? "lock.fill" : "lock.open.fill",
                               text: on ? L("On · function keys") : L("Off · media keys")))
    }

    static func backlight(_ level: KeyboardBacklight, levels: [KeyboardBacklight]) -> HUDContent {
        let title = L("Keyboard backlight")
        if level == .auto {
            return HUDContent(title: title, row: .state(symbol: "light.max", text: level.title))
        }
        let steps = levels.filter { $0 != .off && $0 != .auto }
        let filled = level == .off ? 0 : (steps.firstIndex(of: level).map { $0 + 1 } ?? 0)
        return HUDContent(title: title,
                          row: .bar(fraction: steps.isEmpty ? 0 : Double(filled) / Double(steps.count),
                                    low: "light.min", high: "light.max", steps: steps.count))
    }

    static func mic(muted: Bool) -> HUDContent {
        HUDContent(title: L("Microphone"),
                   row: .state(symbol: muted ? "mic.slash.fill" : "mic.fill", text: muted ? L("Muted") : L("On")))
    }

    static func touchpad(disabled: Bool) -> HUDContent {
        HUDContent(title: L("Touchpad"),
                   row: .state(symbol: disabled ? "hand.raised.slash.fill" : "hand.tap.fill",
                               text: disabled ? L("Disabled") : L("Enabled")))
    }

    static func airplaneMode(on: Bool) -> HUDContent {
        HUDContent(title: L("Airplane mode"),
                   row: .state(symbol: "airplane",
                               text: on ? L("On") : L("Off")))
    }

    static func accessibilityNeeded(title: String) -> HUDContent {
        HUDContent(title: title,
                   row: .state(symbol: "exclamationmark.triangle.fill", text: L("Needs Accessibility permission")))
    }

    static func power(_ mode: PerformanceMode) -> HUDContent {
        let all = PerformanceMode.allCases
        let i = Double((all.firstIndex(of: mode) ?? 0) + 1)
        return HUDContent(title: mode.title,
                          row: .bar(fraction: i / Double(all.count),
                                    low: PerformanceMode.batterySaving.symbol,
                                    high: PerformanceMode.extremePerformance.symbol, steps: all.count))
    }
}
