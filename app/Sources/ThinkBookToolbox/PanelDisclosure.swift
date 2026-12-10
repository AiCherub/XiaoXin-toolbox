import SwiftUI
import AppKit
import QuartzCore

/// Coordinates smooth, top-anchored expand/collapse transitions for inline panel disclosures
/// (temperature and fan trend charts) inside `MenuBarExtra`'s `.window` panel.
///
/// Why this exists instead of SwiftUI `withAnimation`:
/// 1. In macOS 13–15, `MenuBarExtra` `.window` updates `NSWindow.frame` immediately to the
///    target height while SwiftUI animates the `VStack` centered inside it, causing the header
///    and upper edge to jump and slide vertically.
/// 2. AppKit/SwiftUI window resizing on a borderless menu-bar panel can also shift `frame.maxY`
///    away from the status bar.
///
/// By stepping a critically damped spring per display frame, rounding slot height to whole
/// points, and updating SwiftUI layout + `NSWindow.setFrame` inside one `CATransaction` with
/// `maxY` locked to the status-bar-anchored top edge, the top edge stays motionless while only
/// the bottom edge glides smoothly with the chart.
@MainActor
final class PanelExpansionController: ObservableObject {
    enum Slot: Hashable, CaseIterable {
        case temperature
        case fans
        case battery
        case network
    }

    private struct SlotState {
        var expanded = false
        var fullHeight: CGFloat = 0
        var position: CGFloat = 0       // continuous spring height (0...fullHeight)
        var velocity: CGFloat = 0       // pt/s
        var renderedHeight: CGFloat = 0 // whole-point height currently laid out in SwiftUI
    }

    @Published private var slots: [Slot: SlotState] = [
        .temperature: SlotState(),
        .fans: SlotState(),
        .battery: SlotState(),
        .network: SlotState(),
    ]

    private weak var window: NSWindow?
    private var pinnedMaxY: CGFloat?
    private var isApplyingFrame = false
    private var windowObservers: [NSObjectProtocol] = []
    private var appObserver: NSObjectProtocol?

    // Frame-synced animation driver (CADisplayLink on macOS 14+, Timer on macOS 13).
    private var displayLink: AnyObject?
    private var fallbackTimer: Timer?
    private var displayLinkProxy: DisplayLinkProxy?
    private var lastTickTime: CFTimeInterval = 0

    // Critically damped spring (zeta = 1, zero overshoot): crisp ~0.25 s settle matching macOS panels.
    private static let springOmega: CGFloat = 30.0
    private static let settlePositionEps: CGFloat = 0.45
    private static let settleVelocityEps: CGFloat = 12.0

    // MARK: - Queries

    func isExpanded(_ slot: Slot) -> Bool {
        slots[slot]?.expanded ?? false
    }

    func renderedHeight(for slot: Slot) -> CGFloat {
        slots[slot]?.renderedHeight ?? 0
    }

    /// Continuous 0...1 reveal progress used for chevron rotation, opacity, and subtle slide.
    func progress(for slot: Slot) -> CGFloat {
        guard let s = slots[slot] else { return 0 }
        if s.fullHeight <= 0 { return s.expanded ? 1 : 0 }
        return min(max(s.position / s.fullHeight, 0), 1)
    }

    // MARK: - Actions

    func toggle(_ slot: Slot, fullHeight: CGFloat, reduceMotion: Bool) {
        ensurePinnedTopIfVisible()
        let roundedFull = max(0, fullHeight.rounded())
        var nextSlots = slots
        var state = nextSlots[slot] ?? SlotState()
        state.fullHeight = roundedFull
        state.expanded.toggle()
        let target: CGFloat = state.expanded ? roundedFull : 0

        let instant = reduceMotion || window == nil || window?.isVisible != true
        if instant {
            let delta = target - state.renderedHeight
            state.position = target
            state.velocity = 0
            state.renderedHeight = target
            nextSlots[slot] = state
            applyRenderedUpdate(nextSlots: nextSlots, heightDelta: delta)
            if !hasPendingAnimations(in: nextSlots) { stopTicking() }
            return
        }

        nextSlots[slot] = state
        var tx = Transaction()
        tx.disablesAnimations = true
        withTransaction(tx) {
            slots = nextSlots
        }
        startTicking()
    }

    /// Updates a slot's full height if its content changes dynamically (e.g. "Collecting history…"
    /// transitioning to the full chart once samples arrive).
    func syncFullHeight(_ slot: Slot, fullHeight: CGFloat, reduceMotion: Bool) {
        let roundedFull = max(0, fullHeight.rounded())
        guard var state = slots[slot], state.fullHeight != roundedFull else { return }
        state.fullHeight = roundedFull

        var nextSlots = slots
        if state.expanded {
            ensurePinnedTopIfVisible()
            let instant = reduceMotion || window == nil || window?.isVisible != true
            if instant {
                let delta = roundedFull - state.renderedHeight
                state.position = roundedFull
                state.velocity = 0
                state.renderedHeight = roundedFull
                nextSlots[slot] = state
                applyRenderedUpdate(nextSlots: nextSlots, heightDelta: delta)
            } else {
                nextSlots[slot] = state
                var tx = Transaction()
                tx.disablesAnimations = true
                withTransaction(tx) {
                    slots = nextSlots
                }
                startTicking()
            }
        } else {
            nextSlots[slot] = state
            var tx = Transaction()
            tx.disablesAnimations = true
            withTransaction(tx) {
                slots = nextSlots
            }
        }
    }

    // MARK: - Window Attachment & Top-Edge Pinning

    func attach(to newWindow: NSWindow?) {
        // Only pin borderless/menu-bar panel windows, never titled windows (e.g. `--snapshot-menu`).
        let targetWindow = (newWindow?.styleMask.contains(.titled) == false) ? newWindow : nil
        if targetWindow === window {
            if let w = window, pinnedMaxY == nil {
                capturePinnedTopIfNearStatusBar(w)
            }
            return
        }

        detachObservers()
        window = targetWindow
        pinnedMaxY = nil
        guard let w = targetWindow else {
            stopTicking()
            return
        }

        installObservers(for: w)
        capturePinnedTopIfNearStatusBar(w)
        if w.isVisible && w.isKeyWindow && pinnedMaxY == nil {
            schedulePostOpenAnchorCheck(for: w)
        }
    }

    func detach() {
        stopTicking()
        detachObservers()
        window = nil
        pinnedMaxY = nil
    }

    private func installObservers(for w: NSWindow) {
        let nc = NotificationCenter.default

        func observe(_ name: Notification.Name, object: Any?, _ action: @escaping @MainActor (PanelExpansionController) -> Void) {
            let token = nc.addObserver(forName: name, object: object, queue: nil) { [weak self] _ in
                if Thread.isMainThread {
                    MainActor.assumeIsolated {
                        guard let self else { return }
                        action(self)
                    }
                } else {
                    Task { @MainActor [weak self] in
                        guard let self else { return }
                        action(self)
                    }
                }
            }
            if object != nil {
                windowObservers.append(token)
            } else {
                appObserver = token
            }
        }

        observe(NSWindow.didBecomeKeyNotification, object: w) { $0.handleWindowBecameKey() }
        observe(NSWindow.didResignKeyNotification, object: w) { $0.handleWindowResignedKey() }
        observe(NSWindow.willCloseNotification, object: w) { $0.handleWindowResignedKey() }
        observe(NSWindow.didChangeScreenNotification, object: w) { $0.handleScreenChanged() }
        observe(NSWindow.didResizeNotification, object: w) { $0.enforcePinnedTop() }
        observe(NSWindow.didMoveNotification, object: w) { $0.enforcePinnedTop() }
        observe(NSApplication.didChangeScreenParametersNotification, object: nil) { $0.handleScreenChanged() }
    }

    private func detachObservers() {
        let nc = NotificationCenter.default
        for o in windowObservers { nc.removeObserver(o) }
        windowObservers.removeAll()
        if let o = appObserver {
            nc.removeObserver(o)
            appObserver = nil
        }
    }

    private func handleWindowBecameKey() {
        guard let w = window else { return }
        if hasPendingAnimations(in: slots) {
            settleSilently()
        }
        // Only lock `pinnedMaxY` once MenuBarExtra has actually placed the window under the status
        // bar; capturing an earlier pre-placement frame (e.g. y = 0) would trap the window mid-screen.
        pinnedMaxY = nil
        capturePinnedTopIfNearStatusBar(w)
        if pinnedMaxY == nil {
            schedulePostOpenAnchorCheck(for: w)
        }
    }

    private func schedulePostOpenAnchorCheck(for w: NSWindow) {
        // Safety net: after MenuBarExtra finishes its synchronous open placement, lock to its
        // status-bar position (or snap below the menu bar if it was ever left stranded).
        DispatchQueue.main.async { [weak self, weak w] in
            guard let self, let w, w === self.window, w.isVisible, w.isKeyWindow else { return }
            if self.pinnedMaxY == nil {
                self.ensurePinnedTopIfVisible()
            }
        }
    }

    private func handleWindowResignedKey() {
        pinnedMaxY = nil
        if displayLink != nil || fallbackTimer != nil {
            settleSilently()
        }
    }

    private func handleScreenChanged() {
        pinnedMaxY = nil
        if let w = window {
            capturePinnedTopIfNearStatusBar(w)
        }
    }

    /// Bottom Y coordinate of the menu bar on the window's screen.
    private static func statusBarBottomY(for window: NSWindow) -> CGFloat? {
        guard let screen = window.screen else { return nil }
        let vfMaxY = screen.visibleFrame.maxY
        if vfMaxY < screen.frame.maxY - 1 {
            return vfMaxY
        }
        if let statusWin = NSApp.windows.first(where: {
            $0.className.contains("NSStatusBarWindow") && $0.screen == screen && $0.frame.height > 0
        }) {
            return statusWin.frame.minY
        }
        return screen.frame.maxY - max(NSStatusBar.system.thickness, 24)
    }

    /// True once `MenuBarExtra` has actually placed the window below the status bar (or for
    /// off-screen test windows with `screen == nil`).
    private static func isPositionedNearStatusBar(_ window: NSWindow) -> Bool {
        guard window.isVisible, window.frame.height >= 100 else { return false }
        guard let barBottom = statusBarBottomY(for: window) else { return true }
        let gap = barBottom - window.frame.maxY
        return gap >= -2 && gap <= 16
    }

    private func capturePinnedTopIfNearStatusBar(_ window: NSWindow) {
        if Self.isPositionedNearStatusBar(window) {
            pinnedMaxY = window.frame.maxY
        }
    }

    private func ensurePinnedTopIfVisible() {
        guard pinnedMaxY == nil, let w = window, w.isVisible, w.frame.height >= 100 else { return }
        if Self.isPositionedNearStatusBar(w) {
            pinnedMaxY = w.frame.maxY
        } else if let barBottom = Self.statusBarBottomY(for: w) {
            let targetTop = barBottom - 5
            pinnedMaxY = targetTop
            var f = w.frame
            f.origin.y = targetTop - f.size.height
            applyFrame(f, to: w)
        }
    }

    /// Synchronously keeps `window.frame.maxY` locked to the status-bar-anchored top edge on any
    /// resize or spurious repositioning while the panel is visible (including non-chart height
    /// changes such as toggling Speaker Tuning or showing error banners).
    private func enforcePinnedTop() {
        guard !isApplyingFrame, let w = window, w.isVisible else { return }
        guard let topY = pinnedMaxY else {
            // While `pinnedMaxY` is still nil, let MenuBarExtra finish moving the window into
            // place under the status bar, then lock as soon as it arrives there.
            capturePinnedTopIfNearStatusBar(w)
            return
        }
        var f = w.frame
        if abs(f.maxY - topY) > 0.25 {
            f.origin.y = topY - f.size.height
            applyFrame(f, to: w)
        }
    }

    private func applyFrame(_ frame: NSRect, to window: NSWindow) {
        isApplyingFrame = true
        defer { isApplyingFrame = false }
        window.setFrame(frame, display: true)
    }

    // MARK: - Per-Frame Spring Step

    private func hasPendingAnimations(in map: [Slot: SlotState]) -> Bool {
        for s in map.values {
            let target: CGFloat = s.expanded ? s.fullHeight : 0
            if abs(s.position - target) >= Self.settlePositionEps
                || abs(s.velocity) >= Self.settleVelocityEps
                || s.renderedHeight != target {
                return true
            }
        }
        return false
    }

    private func startTicking() {
        if displayLink != nil || fallbackTimer != nil { return }
        lastTickTime = CACurrentMediaTime()
        let proxy = DisplayLinkProxy(owner: self)
        displayLinkProxy = proxy

        if #available(macOS 14.0, *), let screen = window?.screen {
            let link = screen.displayLink(target: proxy, selector: #selector(DisplayLinkProxy.tick))
            link.add(to: .main, forMode: .common)
            displayLink = link
        } else {
            let timer = Timer(timeInterval: 1.0 / 60.0, target: proxy, selector: #selector(DisplayLinkProxy.tick), userInfo: nil, repeats: true)
            timer.tolerance = 0
            RunLoop.main.add(timer, forMode: .common)
            fallbackTimer = timer
        }
    }

    private func stopTicking() {
        if #available(macOS 14.0, *), let link = displayLink as? CADisplayLink {
            link.invalidate()
        }
        displayLink = nil
        fallbackTimer?.invalidate()
        fallbackTimer = nil
        displayLinkProxy = nil
    }

    private func settleSilently() {
        stopTicking()
        var nextSlots = slots
        var changed = false
        for slot in Slot.allCases {
            guard var s = nextSlots[slot] else { continue }
            let target: CGFloat = s.expanded ? s.fullHeight : 0
            if s.position != target || s.velocity != 0 || s.renderedHeight != target {
                s.position = target
                s.velocity = 0
                s.renderedHeight = target
                nextSlots[slot] = s
                changed = true
            }
        }
        if changed {
            var tx = Transaction()
            tx.disablesAnimations = true
            withTransaction(tx) {
                slots = nextSlots
            }
        }
    }

    fileprivate func stepAnimation() {
        guard let w = window, w.isVisible else {
            settleSilently()
            return
        }

        let now = CACurrentMediaTime()
        let dt = CGFloat(min(max(now - lastTickTime, 1.0 / 240.0), 1.0 / 20.0))
        lastTickTime = now

        let omega = Self.springOmega
        let decay = exp(-omega * dt)

        var nextSlots = slots
        var totalDelta: CGFloat = 0
        var stillAnimating = false

        for slot in Slot.allCases {
            guard var s = nextSlots[slot] else { continue }
            let target: CGFloat = s.expanded ? s.fullHeight : 0
            let dist = s.position - target

            if abs(dist) < Self.settlePositionEps && abs(s.velocity) < Self.settleVelocityEps {
                if s.position != target || s.velocity != 0 || s.renderedHeight != target {
                    totalDelta += (target - s.renderedHeight)
                    s.position = target
                    s.velocity = 0
                    s.renderedHeight = target
                    nextSlots[slot] = s
                }
                continue
            }

            // Analytical step of a critically damped spring: smooth, C1 continuous on mid-flight reversal, no overshoot.
            let b = s.velocity + omega * dist
            let newDist = (dist + b * dt) * decay
            let newVel = (s.velocity - omega * b * dt) * decay
            let upper = max(s.fullHeight, target)
            let newPos = min(max(target + newDist, 0), upper)

            if abs(newPos - target) < Self.settlePositionEps && abs(newVel) < Self.settleVelocityEps {
                totalDelta += (target - s.renderedHeight)
                s.position = target
                s.velocity = 0
                s.renderedHeight = target
            } else {
                let newRendered = newPos.rounded()
                totalDelta += (newRendered - s.renderedHeight)
                s.position = newPos
                s.velocity = newVel
                s.renderedHeight = newRendered
                stillAnimating = true
            }
            nextSlots[slot] = s
        }

        applyRenderedUpdate(nextSlots: nextSlots, heightDelta: totalDelta)

        if !stillAnimating {
            stopTicking()
            w.invalidateShadow()
        }
    }

    private func applyRenderedUpdate(nextSlots: [Slot: SlotState], heightDelta: CGFloat) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)

        var tx = Transaction()
        tx.disablesAnimations = true
        withTransaction(tx) {
            slots = nextSlots
        }

        if heightDelta != 0, let w = window, w.isVisible {
            ensurePinnedTopIfVisible()
            if let topY = pinnedMaxY {
                var f = w.frame
                f.size.height = max(1, f.size.height + heightDelta)
                f.origin.y = topY - f.size.height
                applyFrame(f, to: w)
            }
        }

        window?.contentView?.layoutSubtreeIfNeeded()
        CATransaction.commit()
    }
}

/// Weak-referencing Objective-C trampoline for `CADisplayLink` / `Timer` so the controller is never retained in a cycle.
private final class DisplayLinkProxy: NSObject {
    weak var owner: PanelExpansionController?
    init(owner: PanelExpansionController) { self.owner = owner }

    @objc func tick() {
        MainActor.assumeIsolated {
            owner?.stepAnimation()
        }
    }
}

/// Connects `PanelExpansionController` to the hosting `MenuBarExtra` window so its top edge stays pinned below the status bar.
struct PanelWindowTopPin: NSViewRepresentable {
    let controller: PanelExpansionController

    func makeNSView(context: Context) -> Probe {
        Probe(controller: controller)
    }

    func updateNSView(_ view: Probe, context: Context) {
        view.controller = controller
        view.syncWindow()
    }

    static func dismantleNSView(_ view: Probe, coordinator: ()) {
        view.controller?.detach()
    }

    final class Probe: NSView {
        weak var controller: PanelExpansionController?

        init(controller: PanelExpansionController) {
            self.controller = controller
            super.init(frame: .zero)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError() }

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            super.viewWillMove(toWindow: newWindow)
            if newWindow == nil {
                controller?.detach()
            }
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            syncWindow()
        }

        func syncWindow() {
            controller?.attach(to: window)
        }
    }
}

/// Top-anchored clipping container that reveals an inline chart smoothly downward without squashing its content.
struct PanelDisclosureSlot<Content: View>: View {
    let revealedHeight: CGFloat
    let progress: CGFloat
    let topSpacing: CGFloat
    let contentHeight: CGFloat
    @ViewBuilder var content: () -> Content

    var body: some View {
        if revealedHeight > 0 {
            let clamped = min(max(progress, 0), 1)
            let opacity = Double(min(1, clamped * 1.25))
            // Keep slide offset within topSpacing so the chart's top rounded corners never clip.
            let slideY = -(1 - clamped) * min(5, topSpacing)

            VStack(alignment: .leading, spacing: 0) {
                Color.clear.frame(height: topSpacing)
                content()
                    .frame(height: contentHeight, alignment: .top)
            }
            .offset(y: slideY)
            .opacity(opacity)
            .frame(height: revealedHeight, alignment: .top)
            .clipped()
            .allowsHitTesting(clamped > 0.5)
        }
    }
}
