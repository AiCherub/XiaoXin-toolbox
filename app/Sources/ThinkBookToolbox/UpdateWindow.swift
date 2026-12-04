import SwiftUI
import AppKit
import ThinkBookKit

/// The "Software Update" dialog: its own small window (not part of the menu bar panel).
/// Opened automatically when a check finds a newer release, or when the user clicks the version.
@MainActor
final class UpdateWindow {
    static let shared = UpdateWindow()
    private var window: NSWindow?

    func show(_ model: ToolboxModel) {
        if window == nil {
            let w = NSWindow(contentViewController: NSHostingController(rootView: UpdateView().environmentObject(model)))
            w.title = L("Software Update")
            w.styleMask = [.titled, .closable]
            w.isReleasedWhenClosed = false
            w.level = .floating
            w.center()
            window = w
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    func close() { window?.close() }
}

struct UpdateView: View {
    @EnvironmentObject var model: ToolboxModel

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 14) {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 64, height: 64)
                VStack(alignment: .leading, spacing: 4) {
                    if let u = model.update {
                        Text("ThinkBook Toolbox \(u.version) is available").font(.headline)
                        Text("You have \(Updater.currentVersion). The update is downloaded from GitHub and installed in place; the app restarts.")
                            .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    } else {
                        Text("ThinkBook Toolbox").font(.headline)
                        Text(model.updateStatus ?? L("ThinkBook Toolbox is up to date."))
                            .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }

            if let u = model.update, !u.notes.isEmpty {
                Text("What's new").font(.subheadline.weight(.semibold))
                ScrollView {
                    Text((try? AttributedString(markdown: u.notes,
                            options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(u.notes))
                        .font(.callout)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                        .padding(10)
                }
                .frame(height: 200)
                .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
            }

            HStack {
                if model.update != nil, let s = model.updateStatus {
                    if model.updating { ProgressView().controlSize(.small) }
                    Text(s).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                }
                Spacer()
                if model.update != nil {
                    Button("Later") { model.dismissUpdate(); UpdateWindow.shared.close() }
                        .glassButtonStyle()
                        .disabled(model.updating)
                    Button("Update", action: model.installUpdate)
                        .glassButtonStyle(prominent: true)
                        .keyboardShortcut(.defaultAction)
                        .disabled(model.updating)
                } else {
                    Button("OK") { UpdateWindow.shared.close() }.keyboardShortcut(.defaultAction)
                        .glassButtonStyle(prominent: true)
                }
            }
        }
        .padding(20)
        .frame(width: 480)
    }
}
