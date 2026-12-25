import SwiftUI

struct ContentView: View {
    @StateObject private var manager = BridgeManager()
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                Image(systemName: "point.3.connected.trianglepath.dotted")
                    .font(.system(size: 32))
                VStack(alignment: .leading) {
                    Text("EditorBridge").font(.largeTitle.bold())
                    Text("UEFN · CrossOver integration manager").foregroundStyle(.secondary)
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
            GroupBox("Integrations") {
                VStack(alignment: .leading, spacing: 12) {
                    Toggle("Show in File Explorer → macOS Finder", isOn: $manager.finder)
                    Toggle("Import → native macOS file picker", isOn: $manager.picker)
                    Toggle("Automatic helper startup", isOn: $manager.startup)
                    Text("Startup is required for reliable Finder integration. The file picker can launch the helper on demand.")
                        .font(.caption).foregroundStyle(.secondary)
                }.padding(8)
            }
            HStack {
                Button("Apply Patches") { manager.perform("install") }
                    .buttonStyle(.borderedProminent)
                    .disabled(manager.busy || manager.bottle == nil)
                Button("Uninstall / Roll Back") { manager.perform("uninstall") }
                    .disabled(manager.busy || manager.bottle == nil || !manager.installed)
                Spacer()
            }
            Text("Close UEFN before applying changes. A per-bottle backup is created before modifying COM registrations.")
                .font(.caption).foregroundStyle(.secondary)
            Text("Installation log").font(.headline)
            ScrollView {
                Text(manager.status).font(.system(.caption, design: .monospaced))
                    .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10)
            }.frame(maxHeight: .infinity).background(.quaternary.opacity(0.25))
                .clipShape(RoundedRectangle(cornerRadius: 8))
        }.padding(24)
    }
}
