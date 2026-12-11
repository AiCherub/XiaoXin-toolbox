import SwiftUI
import AppKit
import Carbon.HIToolbox
import UniformTypeIdentifiers
import ThinkBookKit

// The app's Settings window (⌘, / "Settings…"). Per Apple's HIG, general and rarely changed
// options live here; the menu bar panel keeps the controls people use day to day.

struct SettingsView: View {
    @EnvironmentObject var model: ToolboxModel

    var body: some View {
        TabView {
            GeneralSettings().tabItem { Label("General", systemImage: "gearshape") }
            StatusBarSettings().tabItem { Label("Status Bar", systemImage: "menubar.dock.rectangle") }
            ShortcutsSettings().tabItem { Label("Shortcuts", systemImage: "command") }
            PowerSettings().tabItem { Label("Battery", systemImage: "battery.75percent") }
        }
        .frame(width: 540)
        .environmentObject(model)
    }
}

private struct GeneralSettings: View {
    @EnvironmentObject var model: ToolboxModel
    @AppStorage(PanelAppearance.key) private var panelAppearance = PanelAppearance.auto.rawValue

    var body: some View {
        Form {
            Section {
                Toggle("Launch at login", isOn: Binding(get: { model.launchAtLogin }, set: model.setLaunchAtLogin))
                Toggle("Re-apply power mode at launch", isOn: $model.reapplyPerformanceAtLaunch)
                Picker("Panel appearance", selection: $panelAppearance) {
                    ForEach(PanelAppearance.allCases) { Text($0.title).tag($0.rawValue) }
                }
                .pickerStyle(.segmented)
            }
            Section {
                LabeledContent("Version") {
                    Text(verbatim: Updater.currentVersion).monospacedDigit()
                }
                HStack {
                    Spacer()
                    Button("Check for Updates…") { model.checkForUpdates(userInitiated: true) }
                        .glassButtonStyle()
                        .disabled(model.updating)
                }
            } header: {
                Text("Updates")
            }
        }
        .formStyle(.grouped)
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// What the menu bar item shows next to its icon: an interactive Preview tray on top and an
/// Available pool below. Users drag chips between the two sections to show/hide readings, or
/// drag within Preview to reorder them.
private struct StatusBarSettings: View {
    @EnvironmentObject var model: ToolboxModel
    @State private var draggingItem: StatusBarItem?
    @State private var dragSessionToken = UUID()
    @State private var isPreviewTargeted = false
    @State private var isAvailableTargeted = false
    @State private var insertionIndex: Int?
    @State private var previewFrames: [StatusBarItem: CGRect] = [:]

    private var availableItems: [StatusBarItem] {
        StatusBarItem.allCases.filter { !model.statusBarItems.contains($0) }
    }

    /// Suppresses the insertion bar when dropping onto the dragged item's own no-op slot.
    private var visibleInsertionIndex: Int? {
        guard isPreviewTargeted, let idx = insertionIndex else { return nil }
        if let dragging = draggingItem, let existing = model.statusBarItems.firstIndex(of: dragging),
           idx == existing || idx == existing + 1 {
            return nil
        }
        return idx
    }

    var body: some View {
        Form {
            Section {
                previewTray
            } header: {
                Text("Preview")
            }

            Section {
                availablePool
            } header: {
                Text("Available")
            } footer: {
                Text("Drag items between Preview and Available to show or hide them. Drag within Preview to reorder.")
            }
        }
        .formStyle(.grouped)
        .fixedSize(horizontal: false, vertical: true)
        .onChange(of: draggingItem) { newValue in
            guard newValue != nil else { return }
            let token = UUID()
            dragSessionToken = token
            // If a drag is cancelled (Esc or dropped outside), performDrop is never called.
            // Watch until the left mouse button is released and reset any stale drag visuals.
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 200_000_000)
                while dragSessionToken == token && draggingItem != nil {
                    if NSEvent.pressedMouseButtons & 1 == 0 {
                        try? await Task.sleep(nanoseconds: 120_000_000)
                        if dragSessionToken == token && NSEvent.pressedMouseButtons & 1 == 0 {
                            draggingItem = nil
                            isPreviewTargeted = false
                            isAvailableTargeted = false
                            insertionIndex = nil
                        }
                        break
                    }
                    try? await Task.sleep(nanoseconds: 100_000_000)
                }
            }
        }
    }

    private var previewTray: some View {
        FlowLayout(horizontalSpacing: 12, verticalSpacing: 6) {
            Image(systemName: model.state.performanceMode?.symbol ?? "laptopcomputer")
                .font(.system(size: 13))
                .foregroundStyle(.primary)
                .frame(height: 22)
                .accessibilityLabel(model.state.performanceMode.map { "XiaoXin Toolbox, " + $0.title }
                                    ?? "XiaoXin Toolbox")

            if model.statusBarItems.isEmpty {
                Text("Drag items here to show in the status bar")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .frame(height: 22)
            } else {
                ForEach(model.statusBarItems) { item in
                    let index = model.statusBarItems.firstIndex(of: item)
                    StatusBarPreviewChip(
                        item: item,
                        text: item.text(in: model),
                        isDragging: draggingItem == item,
                        canMoveLeft: (index ?? 0) > 0,
                        canMoveRight: index.map { $0 < model.statusBarItems.count - 1 } ?? false,
                        onMoveLeft: {
                            withAnimation(.spring(response: 0.25, dampingFraction: 0.86)) {
                                model.moveStatusBarItem(item, by: -1)
                            }
                        },
                        onMoveRight: {
                            withAnimation(.spring(response: 0.25, dampingFraction: 0.86)) {
                                model.moveStatusBarItem(item, by: 1)
                            }
                        },
                        onRemove: {
                            withAnimation(.spring(response: 0.25, dampingFraction: 0.86)) {
                                model.setStatusBarItem(item, enabled: false)
                            }
                        },
                        onDragStart: { beginDrag(item) }
                    )
                    .background(
                        GeometryReader { geo in
                            Color.clear.preference(
                                key: PreviewChipFramesKey.self,
                                value: [item: geo.frame(in: .named("statusBarPreview"))]
                            )
                        }
                    )
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, minHeight: 40, alignment: .leading)
        .coordinateSpace(name: "statusBarPreview")
        .background(
            ZStack {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(.ultraThinMaterial)
                if isPreviewTargeted {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Color.accentColor.opacity(0.08))
                }
            }
        )
        .overlay(previewSeparatorsAndIndicator)
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(
                    isPreviewTargeted ? Color.accentColor : Color(nsColor: .separatorColor),
                    lineWidth: isPreviewTargeted ? 1.5 : 0.5
                )
        )
        .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .onPreferenceChange(PreviewChipFramesKey.self) { previewFrames = $0 }
        .onDrop(
            of: [.plainText],
            delegate: PreviewDropDelegate(
                model: model,
                previewFrames: previewFrames,
                draggingItem: $draggingItem,
                isTargeted: $isPreviewTargeted,
                insertionIndex: $insertionIndex
            )
        )
        .accessibilityLabel(Text("Preview"))
    }

    /// Draws subtle `·` dots between consecutive chips on the same row and the vertical blue
    /// insertion bar when dragging over Preview.
    private var previewSeparatorsAndIndicator: some View {
        ZStack {
            let items = model.statusBarItems
            let activeInsert = visibleInsertionIndex
            ForEach(Array(items.indices.dropFirst()), id: \.self) { i in
                if activeInsert != i,
                   let prev = previewFrames[items[i - 1]],
                   let curr = previewFrames[items[i]],
                   abs(prev.midY - curr.midY) < 10 {
                    Text("·")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(.secondary)
                        .position(x: (prev.maxX + curr.minX) / 2, y: (prev.midY + curr.midY) / 2)
                }
            }

            if let idx = activeInsert, let bar = insertionBarPosition(for: idx) {
                Capsule()
                    .fill(Color.accentColor)
                    .frame(width: 2.5, height: bar.height)
                    .position(x: bar.x, y: bar.y)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .allowsHitTesting(false)
    }

    private func insertionBarPosition(for index: Int) -> (x: CGFloat, y: CGFloat, height: CGFloat)? {
        let items = model.statusBarItems
        guard !items.isEmpty else { return nil }
        if index < items.count, let next = previewFrames[items[index]] {
            if index > 0, let prev = previewFrames[items[index - 1]], abs(prev.midY - next.midY) < 10 {
                return ((prev.maxX + next.minX) / 2, (prev.midY + next.midY) / 2, max(prev.height, next.height))
            }
            return (next.minX - 5, next.midY, next.height)
        }
        if let last = previewFrames[items[items.count - 1]] {
            return (last.maxX + 6, last.midY, last.height)
        }
        return nil
    }

    private var availablePool: some View {
        Group {
            if availableItems.isEmpty {
                Text("All items are shown in the status bar")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 40, alignment: .center)
            } else {
                FlowLayout(horizontalSpacing: 8, verticalSpacing: 8) {
                    ForEach(availableItems) { item in
                        StatusBarAvailableChip(
                            item: item,
                            text: item.text(in: model),
                            isDragging: draggingItem == item,
                            onAdd: {
                                withAnimation(.spring(response: 0.25, dampingFraction: 0.86)) {
                                    model.setStatusBarItem(item, enabled: true)
                                }
                            },
                            onDragStart: { beginDrag(item) }
                        )
                    }
                }
                .frame(maxWidth: .infinity, minHeight: 40, alignment: .topLeading)
            }
        }
        .padding(4)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(isAvailableTargeted ? Color.accentColor.opacity(0.07) : Color.clear)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(
                    isAvailableTargeted ? Color.accentColor : Color.clear,
                    style: StrokeStyle(lineWidth: 1.5, dash: [5, 3])
                )
        )
        .contentShape(Rectangle())
        .onDrop(
            of: [.plainText],
            delegate: AvailableDropDelegate(
                model: model,
                draggingItem: $draggingItem,
                isTargeted: $isAvailableTargeted
            )
        )
    }

    private func beginDrag(_ item: StatusBarItem) -> NSItemProvider {
        draggingItem = item
        return NSItemProvider(object: item.rawValue as NSString)
    }
}

/// Shared pill appearance used in both Preview and Available sections.
private struct StatusBarChipSurface: View {
    let item: StatusBarItem
    let text: String?
    let hovered: Bool

    static let cornerRadius: CGFloat = 5.5

    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous)
    }

    var body: some View {
        Text(verbatim: text ?? item.title)
            .font(.system(size: 12.5))
            .monospacedDigit()
            .foregroundStyle(text == nil ? .secondary : .primary)
            .lineLimit(1)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(
                shape.fill(Color(nsColor: .controlBackgroundColor).opacity(hovered ? 0.95 : 0.72))
            )
            .overlay(
                shape.strokeBorder(
                    hovered ? Color.accentColor.opacity(0.6) : Color(nsColor: .separatorColor).opacity(0.75),
                    lineWidth: hovered ? 1 : 0.5
                )
            )
    }
}

/// One live-reading pill inside the Preview status bar tray.
private struct StatusBarPreviewChip: View {
    let item: StatusBarItem
    let text: String?
    let isDragging: Bool
    let canMoveLeft: Bool
    let canMoveRight: Bool
    let onMoveLeft: () -> Void
    let onMoveRight: () -> Void
    let onRemove: () -> Void
    let onDragStart: () -> NSItemProvider
    @State private var hovered = false

    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: StatusBarChipSurface.cornerRadius, style: .continuous)
    }

    var body: some View {
        StatusBarChipSurface(item: item, text: text, hovered: hovered)
            .opacity(isDragging ? 0.35 : 1)
            .contentShape(.dragPreview, shape)
            .onDrag(onDragStart) {
                StatusBarChipSurface(item: item, text: text, hovered: true)
            }
            .onHover { hovered = $0 }
            .onTapGesture(count: 2, perform: onRemove)
            .contextMenu {
                Button("Move left", action: onMoveLeft).disabled(!canMoveLeft)
                Button("Move right", action: onMoveRight).disabled(!canMoveRight)
                Divider()
                Button("Remove from status bar", action: onRemove)
            }
            .help(item.title)
            .accessibilityLabel(Text(item.title))
            .accessibilityValue(Text(verbatim: text ?? L("Not available")))
    }
}

/// One draggable pill inside the Available pool below Preview, styled identically to Preview chips.
private struct StatusBarAvailableChip: View {
    let item: StatusBarItem
    let text: String?
    let isDragging: Bool
    let onAdd: () -> Void
    let onDragStart: () -> NSItemProvider
    @State private var hovered = false

    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: StatusBarChipSurface.cornerRadius, style: .continuous)
    }

    var body: some View {
        StatusBarChipSurface(item: item, text: text, hovered: hovered)
            .opacity(isDragging ? 0.35 : 1)
            .contentShape(.dragPreview, shape)
            .onDrag(onDragStart) {
                StatusBarChipSurface(item: item, text: text, hovered: true)
            }
            .onHover { hovered = $0 }
            .onTapGesture(count: 2, perform: onAdd)
            .contextMenu {
                Button("Add to status bar", action: onAdd)
            }
            .help(item.title)
            .accessibilityLabel(Text(item.title))
            .accessibilityValue(Text(verbatim: text ?? L("Not available")))
    }
}

private struct PreviewChipFramesKey: PreferenceKey {
    static var defaultValue: [StatusBarItem: CGRect] = [:]
    static func reduce(value: inout [StatusBarItem: CGRect], nextValue: () -> [StatusBarItem: CGRect]) {
        value.merge(nextValue(), uniquingKeysWith: { _, new in new })
    }
}

/// Drop handler for the Preview bar: supports both adding from Available and reordering within Preview.
private struct PreviewDropDelegate: DropDelegate {
    let model: ToolboxModel
    let previewFrames: [StatusBarItem: CGRect]
    @Binding var draggingItem: StatusBarItem?
    @Binding var isTargeted: Bool
    @Binding var insertionIndex: Int?

    func validateDrop(info: DropInfo) -> Bool {
        draggingItem != nil || info.hasItemsConforming(to: [.plainText])
    }

    func dropEntered(info: DropInfo) {
        isTargeted = true
        insertionIndex = Self.insertionIndex(
            for: info.location,
            items: model.statusBarItems,
            frames: previewFrames
        )
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        isTargeted = true
        insertionIndex = Self.insertionIndex(
            for: info.location,
            items: model.statusBarItems,
            frames: previewFrames
        )
        return DropProposal(operation: .move)
    }

    func dropExited(info: DropInfo) {
        isTargeted = false
        insertionIndex = nil
    }

    func performDrop(info: DropInfo) -> Bool {
        let targetIndex = Self.insertionIndex(
            for: info.location,
            items: model.statusBarItems,
            frames: previewFrames
        )
        let knownItem = draggingItem
        isTargeted = false
        insertionIndex = nil
        draggingItem = nil

        if let item = knownItem {
            withAnimation(.spring(response: 0.25, dampingFraction: 0.86)) {
                model.insertOrMoveStatusBarItem(item, to: targetIndex)
            }
            return true
        }

        guard let provider = info.itemProviders(for: [.plainText]).first else { return false }
        _ = provider.loadObject(ofClass: NSString.self) { object, _ in
            guard let raw = object as? String, let item = StatusBarItem(rawValue: raw) else { return }
            Task { @MainActor in
                withAnimation(.spring(response: 0.25, dampingFraction: 0.86)) {
                    model.insertOrMoveStatusBarItem(item, to: targetIndex)
                }
            }
        }
        return true
    }

    /// Maps a drop point in `"statusBarPreview"` coordinates to the closest insertion slot `0...items.count`.
    static func insertionIndex(for location: CGPoint, items: [StatusBarItem], frames: [StatusBarItem: CGRect]) -> Int {
        guard !items.isEmpty else { return 0 }
        let entries: [(index: Int, frame: CGRect)] = items.enumerated().compactMap { idx, item in
            guard let frame = frames[item] else { return nil }
            return (idx, frame)
        }
        guard !entries.isEmpty else { return items.count }

        // Group measured chips into visual rows.
        var rows: [[(index: Int, frame: CGRect)]] = []
        for entry in entries {
            if let lastRow = rows.last, let sample = lastRow.first, abs(entry.frame.midY - sample.frame.midY) < 10 {
                rows[rows.count - 1].append(entry)
            } else {
                rows.append([entry])
            }
        }

        // Choose the row vertically closest to the pointer.
        let targetRow = rows.min { a, b in
            verticalDistance(from: location.y, to: a) < verticalDistance(from: location.y, to: b)
        } ?? rows[0]

        for entry in targetRow {
            if location.x < entry.frame.midX {
                return entry.index
            }
        }
        return (targetRow.last?.index ?? (items.count - 1)) + 1
    }

    private static func verticalDistance(from y: CGFloat, to row: [(index: Int, frame: CGRect)]) -> CGFloat {
        let minY = row.map(\.frame.minY).min() ?? 0
        let maxY = row.map(\.frame.maxY).max() ?? 0
        if y < minY { return minY - y }
        if y > maxY { return y - maxY }
        return 0
    }
}

/// Drop handler for the Available pool: dropping a Preview chip here hides it from the status bar.
private struct AvailableDropDelegate: DropDelegate {
    let model: ToolboxModel
    @Binding var draggingItem: StatusBarItem?
    @Binding var isTargeted: Bool

    func validateDrop(info: DropInfo) -> Bool {
        if let item = draggingItem {
            return model.statusBarItems.contains(item)
        }
        return info.hasItemsConforming(to: [.plainText])
    }

    func dropEntered(info: DropInfo) {
        if let item = draggingItem, model.statusBarItems.contains(item) {
            isTargeted = true
        }
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        if let item = draggingItem, !model.statusBarItems.contains(item) {
            isTargeted = false
            return DropProposal(operation: .forbidden)
        }
        isTargeted = true
        return DropProposal(operation: .move)
    }

    func dropExited(info: DropInfo) {
        isTargeted = false
    }

    func performDrop(info: DropInfo) -> Bool {
        let knownItem = draggingItem
        isTargeted = false
        draggingItem = nil

        if let item = knownItem {
            guard model.statusBarItems.contains(item) else { return false }
            withAnimation(.spring(response: 0.25, dampingFraction: 0.86)) {
                model.setStatusBarItem(item, enabled: false)
            }
            return true
        }

        guard let provider = info.itemProviders(for: [.plainText]).first else { return false }
        _ = provider.loadObject(ofClass: NSString.self) { object, _ in
            guard let raw = object as? String, let item = StatusBarItem(rawValue: raw) else { return }
            Task { @MainActor in
                withAnimation(.spring(response: 0.25, dampingFraction: 0.86)) {
                    model.setStatusBarItem(item, enabled: false)
                }
            }
        }
        return true
    }
}

/// A left-to-right wrapping layout that vertically centers items on each row.
private struct FlowLayout: Layout {
    var horizontalSpacing: CGFloat = 8
    var verticalSpacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        let rows = computeRows(maxWidth: maxWidth, subviews: subviews)
        let height = rows.reduce(CGFloat(0)) { $0 + $1.height }
            + CGFloat(max(0, rows.count - 1)) * verticalSpacing
        let width: CGFloat
        if let proposedWidth = proposal.width, proposedWidth.isFinite {
            width = proposedWidth
        } else {
            width = rows.map(\.width).max() ?? 0
        }
        return CGSize(width: width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let rows = computeRows(maxWidth: bounds.width, subviews: subviews)
        var y = bounds.minY
        for row in rows {
            var x = bounds.minX
            for element in row.elements {
                let itemY = y + (row.height - element.size.height) / 2
                subviews[element.index].place(
                    at: CGPoint(x: x, y: itemY),
                    anchor: .topLeading,
                    proposal: ProposedViewSize(element.size)
                )
                x += element.size.width + horizontalSpacing
            }
            y += row.height + verticalSpacing
        }
    }

    private struct Row {
        var elements: [(index: Int, size: CGSize)] = []
        var width: CGFloat = 0
        var height: CGFloat = 0
    }

    private func computeRows(maxWidth: CGFloat, subviews: Subviews) -> [Row] {
        var rows: [Row] = []
        var current = Row()
        for (index, subview) in subviews.enumerated() {
            let size = subview.sizeThatFits(ProposedViewSize(width: maxWidth.isFinite ? maxWidth : nil, height: nil))
            let needed = current.elements.isEmpty ? size.width : current.width + horizontalSpacing + size.width
            if !current.elements.isEmpty && needed > maxWidth {
                rows.append(current)
                current = Row()
            }
            current.elements.append((index, size))
            current.width = current.elements.count == 1 ? size.width : current.width + horizontalSpacing + size.width
            current.height = max(current.height, size.height)
        }
        if !current.elements.isEmpty {
            rows.append(current)
        }
        return rows
    }
}

@MainActor
private final class ShortcutRecorder: ObservableObject {
    @Published private(set) var activeAction: ShortcutAction?
    @Published private(set) var liveModifiers = ""

    private var eventMonitor: Any?
    private var resignObserver: NSObjectProtocol?

    func toggle(action: ShortcutAction, model: ToolboxModel) {
        if activeAction == action {
            stop(model: model)
        } else {
            start(action: action, model: model)
        }
    }

    func start(action: ShortcutAction, model: ToolboxModel) {
        stop(model: model)
        activeAction = action
        liveModifiers = ""
        model.setShortcutRecording(true)

        model.onHardwareEventForRecorder = { [weak self, weak model] binding in
            guard let self, let model, let current = self.activeAction else { return false }
            model.setShortcut(binding, for: current)
            self.stop(model: model)
            return true
        }

        eventMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .flagsChanged, .systemDefined]) { [weak self, weak model] event in
            guard let self, let model, let current = self.activeAction else { return event }
            switch event.type {
            case .flagsChanged:
                self.liveModifiers = ShortcutBinding.modifierSymbols(from: event.modifierFlags)
                return event

            case .keyDown:
                let mods = ShortcutBinding.carbonModifiers(from: event.modifierFlags)
                let code = event.keyCode
                // Bare Esc cancels recording without modifying the current binding.
                if code == UInt16(kVK_Escape) && mods == 0 {
                    self.stop(model: model)
                    return nil
                }
                model.setShortcut(.key(keyCode: code, modifiers: mods), for: current)
                self.stop(model: model)
                return nil

            case .systemDefined:
                if let parsed = ShortcutBinding.parseSystemDefined(event), parsed.isDown {
                    model.setShortcut(.mediaKey(keyType: parsed.keyType), for: current)
                    self.stop(model: model)
                    return nil
                }
                return event

            default:
                return event
            }
        }

        resignObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didResignKeyNotification, object: NSApp.keyWindow, queue: .main
        ) { [weak self, weak model] _ in
            Task { @MainActor in
                guard let self, let model, self.activeAction != nil else { return }
                self.stop(model: model)
            }
        }
    }

    func stop(model: ToolboxModel) {
        if let m = eventMonitor { NSEvent.removeMonitor(m); eventMonitor = nil }
        if let o = resignObserver { NotificationCenter.default.removeObserver(o); resignObserver = nil }
        model.onHardwareEventForRecorder = nil
        if activeAction != nil {
            activeAction = nil
            liveModifiers = ""
            model.setShortcutRecording(false)
        }
    }
}

private struct ShortcutsSettings: View {
    @EnvironmentObject var model: ToolboxModel
    @StateObject private var recorder = ShortcutRecorder()
    @State private var accessibilityGranted = SystemActions.hasAccessibilityPermission

    var body: some View {
        Form {
            Section {
                ForEach(ShortcutAction.allCases) { action in
                    ShortcutRow(
                        action: action,
                        binding: model.shortcuts[action],
                        isRecording: recorder.activeAction == action,
                        liveModifiers: recorder.liveModifiers,
                        hasRegistrationError: model.failedShortcuts.contains(action),
                        onRecordTap: { recorder.toggle(action: action, model: model) },
                        onClear: {
                            if recorder.activeAction == action {
                                recorder.stop(model: model)
                            } else {
                                model.setShortcut(nil, for: action)
                            }
                        }
                    )
                }
            } header: {
                Text("Custom shortcuts")
            } footer: {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Click a button and press any single key or key combination. Press Esc to cancel.")
                    if let notice = model.shortcutNotice {
                        Text(notice).foregroundStyle(Color.accentColor)
                    }
                }
            }

            Section {
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Hardware hotkey driver")
                        Text(model.hardwareHotkeyDriverLoaded
                             ? L("XiaoXinVPC event driver loaded (Fn+Q & hardware top-row keys ready)")
                             : L("Update XiaoXinVPC.kext in EFI and restart to capture Fn+Q & hardware keys"))
                            .font(.caption)
                            .foregroundStyle(model.hardwareHotkeyDriverLoaded ? Color.secondary : Color.orange)
                    }
                    Spacer()
                    Image(systemName: model.hardwareHotkeyDriverLoaded ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                        .foregroundStyle(model.hardwareHotkeyDriverLoaded ? .green : .orange)
                }

                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Accessibility (Screen mirroring & Refresh)")
                        Text(accessibilityGranted ? L("Granted") : L("Required to open Control Center's Screen Mirroring menu and to send Command + R"))
                            .font(.caption)
                            .foregroundStyle(accessibilityGranted ? Color.secondary : Color.orange)
                    }
                    Spacer()
                    if !accessibilityGranted {
                        Button("Grant…") {
                            _ = SystemActions.requestAccessibilityPermission()
                            accessibilityGranted = SystemActions.hasAccessibilityPermission
                        }
                        .glassButtonStyle()
                        Button("Open Settings") {
                            SystemActions.openAccessibilitySettings()
                        }
                        .glassButtonStyle()
                    } else {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                    }
                }

                HStack {
                    Button("Load XiaoXin Defaults") {
                        recorder.stop(model: model)
                        model.loadLenovoHardwareDefaults()
                    }
                    .glassButtonStyle()
                    Spacer()
                    Button("Clear All Shortcuts", role: .destructive) {
                        recorder.stop(model: model)
                        model.clearAllShortcuts()
                    }
                    .glassButtonStyle()
                    .disabled(model.shortcuts.isEmpty)
                }
            }
        }
        .formStyle(.grouped)
        .frame(height: 520)
        .onAppear {
            accessibilityGranted = SystemActions.hasAccessibilityPermission
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            accessibilityGranted = SystemActions.hasAccessibilityPermission
        }
        .onDisappear {
            recorder.stop(model: model)
        }
    }
}

private struct ShortcutRow: View {
    let action: ShortcutAction
    let binding: ShortcutBinding?
    let isRecording: Bool
    let liveModifiers: String
    let hasRegistrationError: Bool
    let onRecordTap: () -> Void
    let onClear: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            IconBadge(symbol: action.symbol, color: badgeColor(for: action))
            VStack(alignment: .leading, spacing: 1) {
                Text(action.title)
                Text(hasRegistrationError
                     ? L("Could not register this shortcut (may be reserved by macOS)")
                     : action.subtitle)
                    .font(.caption)
                    .foregroundStyle(hasRegistrationError ? Color.orange : Color.secondary)
                    .lineLimit(2)
            }
            Spacer(minLength: 8)
            HStack(spacing: 6) {
                Button(action: onRecordTap) {
                    Text(buttonLabel)
                        .font(.system(size: 12, weight: binding != nil || isRecording ? .semibold : .regular))
                        .monospacedDigit()
                        .lineLimit(1)
                        .frame(minWidth: 88)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .fill(isRecording
                                      ? Color.accentColor.opacity(0.18)
                                      : Color(nsColor: .controlBackgroundColor))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .strokeBorder(isRecording
                                              ? Color.accentColor
                                              : Color(nsColor: .separatorColor),
                                              lineWidth: isRecording ? 1.5 : 1)
                        )
                        .foregroundStyle(isRecording
                                         ? Color.accentColor
                                         : (binding != nil ? Color.primary : Color.secondary))
                }
                .buttonStyle(.plain)

                Button(action: onClear) {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 14))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .opacity(binding != nil || isRecording ? 1 : 0)
                .disabled(binding == nil && !isRecording)
                .help(isRecording ? L("Cancel") : L("Clear"))
            }
        }
    }

    private var buttonLabel: String {
        if isRecording {
            return liveModifiers.isEmpty ? L("Press key…") : "\(liveModifiers)…"
        }
        return binding?.displayString ?? L("Record")
    }

    private func badgeColor(for action: ShortcutAction) -> Color {
        switch action {
        case .cyclePowerMode: return .orange
        case .toggleMicMute: return .red
        case .refresh: return .mint
        case .touchpadNotice: return .indigo
        case .airplaneMode: return .cyan
        case .openSettings: return .gray
        case .lockScreen: return .purple
        case .screenMirroring: return .teal
        case .toggleToolboxPanel: return .yellow
        }
    }
}

/// Battery readouts and charging options (moved here from the menu bar panel; macOS already
/// shows the charge in the menu bar).
private struct PowerSettings: View {
    @EnvironmentObject var model: ToolboxModel

    var body: some View {
        Form {
            Section {
                if let b = model.battery {
                    LabeledContent("Charge") { Text(b.percent.map { "\($0)%" } ?? "—").monospacedDigit() }
                    if let w = b.watts, w != 0 {
                        LabeledContent(w > 0 ? "Charging" : "Discharging") {
                            Text(String(format: "%.1f W", abs(w))).monospacedDigit()
                        }
                    }
                    LabeledContent("Health") { Text(b.healthPercent.map { "\($0)%" } ?? "—").monospacedDigit() }
                    LabeledContent("Cycles") { Text(b.cycleCount.map(String.init) ?? "—").monospacedDigit() }
                    LabeledContent("Temp") {
                        Text(b.temperatureC.map { String(format: "%.0f°C", $0) } ?? "—").monospacedDigit()
                    }
                    LabeledContent("Manufacturer") { Text(b.manufacturer ?? "—") }
                    LabeledContent("Model") { Text(verbatim: b.model ?? "—").monospacedDigit() }
                    LabeledContent("Chemistry") { Text(verbatim: b.chemistry ?? "—") }
                    LabeledContent("Manufacture date") { Text(verbatim: b.manufactureDate ?? "—").monospacedDigit() }
                    LabeledContent("Voltage") {
                        Text(verbatim: b.voltageMV.map { String(format: "%.2f V", Double($0) / 1000.0) } ?? "—")
                            .monospacedDigit()
                    }
                    LabeledContent("Current") {
                        Text(verbatim: b.amperageMA.map { ($0 > 0 ? "+\($0)" : "\($0)") + " mA" } ?? "—")
                            .monospacedDigit()
                    }
                } else {
                    Text("No AppleSmartBattery data (install SMCBatteryManager).").foregroundStyle(.secondary)
                }
                LabeledContent("Charger IC temp") {
                    Text(verbatim: model.sensors?.chargerTempC.map { "\($0)°C" } ?? "—")
                        .monospacedDigit()
                }
            }
            Section {
                if let v = model.state.conservationMode {
                    Toggle(isOn: Binding(get: { v }, set: model.setConservation)) {
                        Text("Conservation mode")
                        Text("Stops charging at about 60%")
                    }
                    .help(Text("Stops charging at about 60% to extend battery life"))
                }
                if let v = model.state.rapidCharge {
                    Toggle(isOn: Binding(get: { v }, set: model.setRapidCharge)) {
                        Text("Rapid charge")
                        Text("Charges at a higher current")
                    }
                    .help(Text("Faster charging; turns conservation mode off"))
                }
                if let usb = model.state.alwaysOnUSB {
                    Toggle(isOn: Binding(get: { usb }, set: model.setAlwaysOnUSB)) {
                        Text("Always-on USB")
                        Text("Continues charging USB devices during sleep and shutdown")
                    }
                }
            }
        }
        .formStyle(.grouped)
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// The panel's Settings button. Closes the panel (so it doesn't cover the window) and brings
/// this menu-bar-only app forward before the Settings window opens.
struct OpenSettingsButton: View {
    var iconOnly = false

    var body: some View {
        if #available(macOS 14.0, *) {
            SettingsLink { label }
                .simultaneousGesture(TapGesture().onEnded { Self.prepare() })
                .help(L("Settings"))
        } else {
            Button {
                Self.prepare()
                NSApp.sendAction(Selector(("showSettingsWindow:")), to: nil, from: nil)
            } label: { label }
            .help(L("Settings"))
        }
    }

    @ViewBuilder
    private var label: some View {
        if iconOnly {
            Image(systemName: "gearshape").accessibilityLabel(Text("Settings"))
        } else {
            Text("Settings").fixedSize()
        }
    }

    static func prepare() {
        NSApp.windows.first { $0.className.contains("MenuBarExtra") }?.close()
        NSApp.activate(ignoringOtherApps: true)
    }
}
