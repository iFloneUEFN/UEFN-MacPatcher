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
        window.minSize = NSSize(width: 720, height: 674)
        window.maxSize = NSSize(width: 720, height: 674)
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

    @State private var showSettings = false
    @State private var showPerformanceOptions = false
    @State private var confirmOverride = false
    @State private var confirmRollback = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 14) {
                Image(nsImage: NSImage(named: "Logo") ?? NSApp.applicationIconImage)
                    .renderingMode(.template)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
                    .frame(width: 48, height: 48)
                    .foregroundStyle(.primary)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text("UEFN Mac Patcher").font(.title.bold())
                    Text("Enhance your UEFN experience on macOS.")
                        .foregroundStyle(.secondary)
                    Text("By iFlone · Version 1.0.0")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button { showSettings = true } label: {
                    Image(systemName: "gearshape")
                }
                .help("Patch settings")
                .disabled(manager.busy || manager.bottle == nil)
                .popover(isPresented: $showSettings) {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("CrossOver \(manager.runtimeVersion)").font(.headline)
                        Toggle("Allow EditorURCFix on newer versions", isOn: Binding(
                            get: { manager.forceURC },
                            set: { enabled in
                                if enabled { confirmOverride = true }
                                else {
                                    manager.forceURC = false
                                    if !manager.urcInstalled { manager.urcEnabled = false }
                                }
                            }
                        ))
                        .disabled(manager.urcSupported)
                        Text("Applies to this bottle until you refresh or switch bottles.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    .padding()
                    .alert("Allow EditorURCFix?", isPresented: $confirmOverride) {
                        Button("Cancel", role: .cancel) {}
                        Button("Allow Override", role: .destructive) { manager.forceURC = true }
                    } message: {
                        Text("This setting was only necessary on CrossOver 26.3.0 or earlier. Use it only if you know what you’re doing. I’m not responsible if you break anything.")
                    }
                }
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
            }
            .disabled(manager.busy)
            .onChange(of: manager.selected) { _ in manager.updateInstalled() }
            GroupBox {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Toggle("Enable EditorBridge", isOn: $manager.editorBridgeEnabled)
                            .disabled(manager.installed && !manager.managedInstallation)
                        Spacer()
                        Text(manager.installationLabel).font(.caption).foregroundStyle(.secondary)
                        if manager.installed {
                            Button("Reinstall") { manager.perform(.reinstallBridge) }
                                .disabled(manager.hasChanges)
                                .controlSize(.small)
                        }
                    }
                    Text("Integrates UEFN with macOS, providing native Finder access, Visual Studio Code with Verse support, and native file selection dialogs.")
                        .font(.callout).foregroundStyle(.secondary)
                    Divider().padding(.vertical, 3)
                    HStack {
                        Toggle("Enable EditorUIFixes", isOn: $manager.uiFixesEnabled)
                            .disabled(manager.uiFixesConflict)
                        Spacer()
                        Text(manager.fixesAvailability)
                            .font(.caption).foregroundStyle(.secondary)
                        if manager.uiFixesInstalled {
                            Button("Reinstall") { manager.perform(.reinstallUIFixes) }
                                .disabled(manager.hasChanges)
                                .controlSize(.small)
                        }
                    }
                    Text("Resolves graphical artifacts, tooltip corruption, menu flickering and submenu interaction issues, while improving window sizing and interface compatibility.")
                        .font(.callout).foregroundStyle(.secondary)
                    Divider().padding(.vertical, 3)
                    HStack {
                        Toggle("Enable EditorPerformance", isOn: $manager.performanceEnabled)
                            .disabled(manager.uiFixesConflict)
                        Spacer()
                        Text(manager.performanceChanged
                             ? (manager.performanceEnabled ? (manager.performanceInstalled ? "Will update" : "Will install") : "Will remove")
                             : (manager.performanceInstalled ? "Installed" : "Off"))
                            .font(.caption).foregroundStyle(.secondary)
                        if manager.performanceInstalled {
                            Button("Options") { showPerformanceOptions = true }
                                .controlSize(.small)
                                .disabled(!manager.performanceEnabled || manager.uiFixesConflict)
                                .popover(isPresented: $showPerformanceOptions) {
                                    performanceOptions
                                }
                            Button("Reinstall") { manager.perform(.reinstallPerformance) }
                                .disabled(manager.hasChanges)
                                .controlSize(.small)
                        }
                    }
                    Text("Optimizes rendering latency and memory management for a more responsive editor. Includes optional rendering settings to improve viewport performance.")
                        .font(.callout).foregroundStyle(.secondary)
                    Divider().padding(.vertical, 3)
                    HStack {
                        Toggle("Enable EditorURCFix", isOn: $manager.urcEnabled)
                            .disabled(!manager.canSelectURC)
                        Spacer()
                        Text(manager.urcAvailability)
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Text("Restores Unreal Revision Control functionality on older CrossOver versions by resolving network and socket compatibility issues.")
                        .font(.callout).foregroundStyle(.secondary)
                }
                .toggleStyle(.switch)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(8)
            }
            .disabled(manager.busy || manager.bottle == nil)
            HStack {
                Button(manager.applyTitle) { manager.perform(.apply) }
                    .buttonStyle(.borderedProminent)
                    .disabled(!manager.hasChanges)
                Button("Roll Back All…") { confirmRollback = true }
                    .disabled(!manager.managedInstallation && !manager.uiFixesInstalled && !manager.urcInstalled && !manager.performanceInstalled)
                Spacer()
                if manager.busy { ProgressView().controlSize(.small) }
                Button(String(manager.status.prefix { !$0.isNewline })) {
                    ConsoleWindow.shared.show(manager.status)
                }
                .buttonStyle(.link)
                .lineLimit(1)
            }
            .disabled(manager.busy || manager.bottle == nil)
            .alert("Remove all managed patches?", isPresented: $confirmRollback) {
                Button("Cancel", role: .cancel) {}
                Button("Roll Back", role: .destructive) { manager.perform(.rollback) }
            } message: {
                Text("This removes all managed patches from \(manager.bottle?.name ?? "this bottle"). To remove just one patch, turn off its switch and apply the change.")
            }
            Text("Close UEFN before using any patch")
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
        .frame(width: 720, height: 674)
        .background(.ultraThinMaterial)
        .background(WindowAppearance())
        .alert("GitHub repository", isPresented: $showGithubNotice) {
            Button("OK", role: .cancel) { }
        } message: {
            Text("The public repository URL hasn't been configured yet.")
        }
    }

    private var performanceOptions: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("EditorPerformance Options").font(.headline)
            Picker("Anti-aliasing", selection: $manager.taaEnabled) {
                Text("UEFN Default").tag(false)
                Text("TAA").tag(true)
            }
            .pickerStyle(.segmented)
            Text("TAA can improve viewport FPS, but fine details may look softer or shimmer in motion.")
                .fixedSize(horizontal: false, vertical: true)
            Divider()
            HStack {
                Text("Click \(manager.applyTitle) to save changes for the next UEFN launch.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer()
                Button("Done") { showPerformanceOptions = false }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .frame(width: 320)
        .padding()
    }
}
