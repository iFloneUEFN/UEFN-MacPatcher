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
        window.minSize = NSSize(width: 720, height: 610)
        window.maxSize = NSSize(width: 720, height: 610)
    }
}

struct ContentView: View {
    @StateObject private var manager = BridgeManager()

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
                Text(manager.installed ? "Installed" : "Not installed")
                    .foregroundStyle(manager.installed ? .green : .secondary)
            }
            HStack {
                Picker("CrossOver bottle", selection: $manager.selected) {
                    ForEach(manager.bottles) { bottle in
                        Text(bottle.name).tag(bottle.id)
                    }
                }
                Button("Refresh") { manager.refresh() }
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
                    .disabled(manager.busy || manager.bottle == nil || (!manager.editorBridgeEnabled && !manager.installed))
                Button("Uninstall / Roll Back") { manager.perform("uninstall") }
                    .disabled(manager.busy || manager.bottle == nil || !manager.installed)
                Spacer()
            }
            Text("Close UEFN before applying changes. A per-bottle backup is created before modifying COM registrations.")
                .font(.caption).foregroundStyle(.secondary)
            Text("Installation log").font(.headline)
            ScrollView {
                Text(manager.status)
                    .font(.system(.caption, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10)
            }
            .frame(maxHeight: .infinity)
            .background(.quaternary.opacity(0.25))
            .clipShape(RoundedRectangle(cornerRadius: 8))
        }
        .padding(24)
        .frame(width: 720, height: 610)
        .background(.ultraThinMaterial)
        .background(WindowAppearance())
    }
}
