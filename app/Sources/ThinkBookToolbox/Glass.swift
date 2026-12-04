import SwiftUI

// Liquid Glass styling, following Apple's HIG ("Materials", "Adopting Liquid Glass"):
//   - Glass is for the functional layer (controls, chips, toolbars), never for content.
//     Cards that hold settings and readouts stay a plain fill.
//   - Use it sparingly; at most one or two prominent (tinted) controls per view.
//   - Group neighbouring glass in a GlassEffectContainer (rendering + morphing).
//   - Inner corners are concentric with their container.
//   - No glass on glass: glass can't sample other glass, so a glass button on the menu bar
//     panel (itself glass) renders flat, without its tint or shadow. Buttons inside the panel
//     are solid tiles instead (`tileButtonStyle`); glass buttons are for ordinary windows.
// Everything here is macOS 26+; macOS 13–15 keep the previous look.

extension View {
    /// System glass button style (`.glass` / `.glassProminent`), or bordered on older macOS.
    /// For buttons in ordinary windows, not on the glass panel (see above).
    @ViewBuilder
    func glassButtonStyle(prominent: Bool = false) -> some View {
        if #available(macOS 26.0, *) {
            if prominent { buttonStyle(.glassProminent) } else { buttonStyle(.glass) }
        } else {
            if prominent { buttonStyle(.borderedProminent) } else { buttonStyle(.bordered) }
        }
    }

    /// A solid tile button for the menu bar panel: white (light) or faint white (dark) with a soft
    /// shadow, or the accent colour when `prominent`. Same size either way.
    func tileButtonStyle(prominent: Bool = false) -> some View {
        buttonStyle(TileButtonStyle(prominent: prominent))
    }

    /// A small floating chip (status/badge) on regular glass, optionally tinted.
    @ViewBuilder
    func glassChip(tint: Color? = nil) -> some View {
        if #available(macOS 26.0, *) {
            glassEffect(tint.map { Glass.regular.tint($0).interactive() } ?? Glass.regular.interactive(), in: .capsule)
        } else {
            background(.regularMaterial, in: Capsule())
        }
    }

    /// A content-layer card: a plain fill (never glass) whose corners are concentric with the
    /// enclosing container shape, but never tighter than `minRadius`.
    @ViewBuilder
    func contentCard(minRadius: CGFloat) -> some View {
        if #available(macOS 26.0, *) {
            modifier(ContentCardFill(shape: ConcentricRectangle(corners: .concentric(minimum: .fixed(minRadius)),
                                                                isUniform: true)))
        } else {
            background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: minRadius))
        }
    }
}

struct TileButtonStyle: ButtonStyle {
    let prominent: Bool
    @Environment(\.colorScheme) private var scheme
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        let light = scheme == .light
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        let fill: AnyShapeStyle = prominent ? AnyShapeStyle(Color.accentColor)
            : AnyShapeStyle(light ? Color.white : Color.white.opacity(0.12))
        configuration.label
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .foregroundStyle(prominent ? AnyShapeStyle(.white)
                             : isEnabled ? AnyShapeStyle(.primary) : AnyShapeStyle(.tertiary))
            .background {
                shape.fill(fill)
                    .overlay(shape.strokeBorder(light ? Color.black.opacity(0.05) : Color.white.opacity(0.08),
                                                lineWidth: 0.5))
                    .shadow(color: prominent ? Color.accentColor.opacity(0.35) : .black.opacity(light ? 0.12 : 0.3),
                            radius: prominent ? 4 : 2, y: 1)
            }
            .brightness(configuration.isPressed ? (light ? -0.06 : 0.08) : 0)
            .contentShape(shape)
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(.smooth(duration: 0.12), value: configuration.isPressed)
    }
}

private struct ContentCardFill<S: Shape>: ViewModifier {
    let shape: S
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        content.background(scheme == .light ? AnyShapeStyle(Color.black.opacity(0.07))
                                            : AnyShapeStyle(.quaternary.opacity(0.5)), in: shape)
    }
}

/// GlassEffectContainer on macOS 26 (so neighbouring glass blends and morphs), a plain group before.
struct GlassGroup<Content: View>: View {
    var spacing: CGFloat? = nil
    @ViewBuilder var content: Content

    var body: some View {
        if #available(macOS 26.0, *) {
            GlassEffectContainer(spacing: spacing) { content }
        } else {
            content
        }
    }
}

/// A row of mutually exclusive mode buttons (power modes, speaker modes). The selected one is the
/// prominent (tinted) glass button; the others are regular glass. Selection changes animate unless
/// Reduce Motion is on.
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
        Group {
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
                    .tileButtonStyle(prominent: item == selected)
                    .accessibilityAddTraits(item == selected ? .isSelected : [])
                }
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
