import SwiftUI

// Shared controls. Standard SwiftUI/AppKit components first (HIG): system button styles, which
// macOS 26 draws as Liquid Glass where it applies (toolbars, windows), and no custom glass on the
// menu bar panel, which is already glass (glass can't sample glass).

extension View {
    /// The system's glass button style on macOS 26 (`.glass` / `.glassProminent`), bordered
    /// before. For buttons in ordinary windows.
    @ViewBuilder
    func glassButtonStyle(prominent: Bool = false) -> some View {
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            if prominent { buttonStyle(.glassProminent) } else { buttonStyle(.glass) }
        } else {
            if prominent { buttonStyle(.borderedProminent) } else { buttonStyle(.bordered) }
        }
        #else
        if prominent { buttonStyle(.borderedProminent) } else { buttonStyle(.bordered) }
        #endif
    }

    /// Round bordered buttons (macOS 14+; rounded rectangles before).
    @ViewBuilder
    func circleButtonShape() -> some View {
        if #available(macOS 14.0, *) { buttonBorderShape(.circle) } else { self }
    }

    /// Mode buttons: option tiles, accent-tinted and outlined when selected.
    func modeButtonStyle(selected: Bool) -> some View {
        buttonStyle(OptionButtonStyle(selected: selected))
    }
}

/// A row of mutually exclusive mode buttons (power modes, speaker modes): option tiles, the
/// selected one accent-tinted and outlined, and announced as selected. The selected
/// icon bounces once (off with Reduce Motion).
struct ModeButtonRow<Item: Identifiable & Hashable>: View {
    let items: [Item]
    let selected: Item?
    let symbol: (Item) -> String
    let title: (Item) -> String
    var minHeight: CGFloat = 40
    let action: (Item) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Bumped for an item each time it becomes the selected one, to play its icon animation once.
    @State private var bounces: [Item: Int] = [:]

    var body: some View {
        HStack(spacing: 6) {
                ForEach(items) { item in
                    Button { action(item) } label: {
                        VStack(spacing: 4) {
                            ModeIcon(name: symbol(item), trigger: bounces[item] ?? 0, animate: !reduceMotion)
                            Text(title(item)).font(.caption2).lineLimit(1).minimumScaleFactor(0.6)
                                .multilineTextAlignment(.center)
                        }
                        .frame(maxWidth: .infinity, minHeight: minHeight)
                    }
                    .modeButtonStyle(selected: item == selected)
                    .accessibilityAddTraits(item == selected ? .isSelected : [])
                }
        }
        .animation(reduceMotion ? nil : .smooth(duration: 0.25), value: selected)
        .onChange(of: selected) { new in
            if let new { bounces[new, default: 0] += 1 }
        }
    }
}

/// A mode's SF Symbol that plays a short bounce when `trigger` changes (macOS 14+), i.e. when the
/// mode becomes selected. Skipped with Reduce Motion.
private struct ModeIcon: View {
    let name: String
    let trigger: Int
    let animate: Bool

    var body: some View {
        if #available(macOS 14.0, *), animate {
            Image(systemName: name).symbolEffect(.bounce.up.byLayer, options: .nonRepeating, value: trigger)
        } else {
            Image(systemName: name)
        }
    }
}

// MARK: - Row icons and option buttons (System Settings look)

/// A coloured rounded-square icon with a white SF Symbol, as in System Settings' rows and sidebar.
struct IconBadge: View {
    let symbol: String
    let color: Color
    var size: CGFloat = 22
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: size * 5 / 22, style: .continuous)
        Image(systemName: symbol)
            .font(.system(size: size * 0.55, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(shape.fill(color.gradient))
            .overlay(shape.strokeBorder(.white.opacity(contrast == .increased ? 0.6 : 0.18), lineWidth: 0.5))
            .accessibilityHidden(true)
    }
}
