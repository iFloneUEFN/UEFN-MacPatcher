import SwiftUI
import AppKit

private struct WindowAppearance: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView {
        let view = NSView(frame: .zero)
        DispatchQueue.main.async { configure(view.window) }
        return view
    }
    func updateNSView(_ view: NSView, context: Context) {
        DispatchQueue.main.async { configure(view.window) }
    }
    private func configure(_ window: NSWindow?) {
        guard let window else { return }
        window.styleMask.remove(.resizable)
        window.isOpaque = false
        window.backgroundColor = .clear
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.isMovableByWindowBackground = true
        window.minSize = NSSize(width: 720, height: 420)
        window.maxSize = NSSize(width: 720, height: 420)
    }
}

@MainActor private final class ConsoleWindow {
    static let shared = ConsoleWindow()
    private var window: NSWindow?
    private let output = NSTextView()

    func show(_ text: String) {
        if window == nil {
            let win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 760, height: 450),
                               styleMask: [.titled, .closable, .miniaturizable, .resizable],
                               backing: .buffered, defer: false)
            // Retain the window across close/reopen; its NSTextView is reused.
            // AppKit otherwise releases NSWindow on close, leaving a dangling reference.
            win.isReleasedWhenClosed = false
            win.title = "UEFN Mac Patcher — Console"
            win.minSize = NSSize(width: 480, height: 260)
            let scroll = NSScrollView(frame: win.contentView!.bounds)
            scroll.autoresizingMask = [.width, .height]
            scroll.hasVerticalScroller = true
            output.isEditable = false
            output.isSelectable = true
            output.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
            output.textContainerInset = NSSize(width: 12, height: 12)
            scroll.documentView = output
            win.contentView = scroll
            win.center()
            window = win
        }
        output.string = text
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
}

struct ContentView: View {
    @StateObject private var manager = BridgeManager()
    @State private var showGithubNotice = false

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 14) {
                Image(systemName: "point.3.connected.trianglepath.dotted")
                    .font(.system(size: 32))
                VStack(alignment: .leading, spacing: 4) {
                    Text("UEFN Mac Patcher").font(.title.bold())
                    Text("Enhance your UEFN experience on macOS.")
                        .foregroundStyle(.secondary)
                    Text("By iFlone · Version 1.0.0")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button { ConsoleWindow.shared.show(manager.status) } label: {
                    Image(systemName: "terminal")
                }
                .help("Open installation console")
                Button { showGithubNotice = true } label: {
                    Image(systemName: "chevron.left.forwardslash.chevron.right")
                }
                .help("GitHub repository (coming soon)")
            }
            HStack {
                Picker("CrossOver bottle", selection: $manager.selected) {
                    ForEach(manager.bottles) { bottle in
                        Text(bottle.name).tag(bottle.id)
                    }
                }
                Button("Refresh") { manager.refresh() }
                Spacer()
                Text(manager.installationLabel)
                    .font(.caption)
                    .foregroundStyle(manager.managedInstallation ? .green : .secondary)
            }
            .onChange(of: manager.selected) { _ in manager.updateInstalled() }
            GroupBox {
                VStack(alignment: .leading, spacing: 10) {
                    Toggle("Enable EditorBridge", isOn: $manager.editorBridgeEnabled)
                        .fontWeight(.semibold)
                    Text("Opens macOS Finder instead of Wine Explorer and uses the native macOS file picker when importing assets into UEFN. The helper starts automatically with UEFN.")
                        .font(.callout).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(8)
            }
            HStack {
                Button("Apply Patches") { manager.perform(manager.editorBridgeEnabled ? "install" : "uninstall") }
                    .buttonStyle(.borderedProminent)
                    .disabled(manager.busy || manager.bottle == nil || (!manager.editorBridgeEnabled && !manager.managedInstallation))
                Button("Uninstall / Roll Back") { manager.perform("uninstall") }
                    .disabled(manager.busy || manager.bottle == nil || !manager.managedInstallation)
                Spacer()
            }
            Text("Close UEFN before applying changes. Existing manual installations cannot be safely rolled back without their original registry backup.")
                .font(.caption).foregroundStyle(.secondary)
            Spacer(minLength: 4)
            VStack(spacing: 6) {
                Text("Not affiliated with or endorsed by Epic Games.")
                HStack(spacing: 3) {
                    Text("Made with ♥ by iFlone ·")
                    Button("Open source") { showGithubNotice = true }
                        .buttonStyle(.link)
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity)
        }
        .padding(24)
        .frame(width: 720, height: 420)
        .background(.ultraThinMaterial)
        .background(WindowAppearance())
        .alert("GitHub repository", isPresented: $showGithubNotice) {
            Button("OK", role: .cancel) { }
        } message: {
            Text("The public repository URL hasn't been configured yet.")
        }
    }
}
