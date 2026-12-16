import AppKit
import SwiftUI

enum Links {
    static let repo = URL(string: "https://github.com/wulfecompany/ase")!
    static let help = URL(string: "https://wulfecompany.github.io/ase/")!
    static let changelog = URL(string: "https://wulfecompany.github.io/ase/changelog.html")!
    static let issues = URL(string: "https://github.com/wulfecompany/ase/issues")!
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        Media.registerProDecoders()
        // Load the Blackmagic RAW SDK in the background so the first .braw isn't slow.
        DispatchQueue.global(qos: .utility).async { _ = BRAW.isAvailable }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    /// Double-clicking an .asecatalog file imports it.
    func application(_ application: NSApplication, open urls: [URL]) {
        guard let url = urls.first(where: { $0.pathExtension == CatalogTransfer.fileExtension }) else { return }
        NotificationCenter.default.post(name: .importCatalogue, object: url)
    }
}

extension Notification.Name {
    static let importCatalogue = Notification.Name("AseImportCatalogue")
}

@main
struct AseApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @StateObject private var model = AppModel()
    @StateObject private var updater = Updater()

    init() {
        SelfTest.runIfRequested()
        Bench.runIfRequested()
        TransferCLI.runIfRequested()
        DockPreview.runIfRequested()
    }

    var body: some Scene {
        WindowGroup("Ase", id: "main") {
            ContentView()
                .environmentObject(model)
                .environmentObject(updater)
                .frame(minWidth: 960, minHeight: 600)
                .onReceive(NotificationCenter.default.publisher(for: .importCatalogue)) { note in
                    if let url = note.object as? URL { model.importCatalogue(from: url) }
                }
                .sheet(item: $model.clientTarget) { target in
                    ClientPicker(target: target).environmentObject(model)
                }
                .sheet(isPresented: .constant(model.transferStep != nil)) {
                    VStack(spacing: 14) {
                        ProgressView()
                        Text(model.transferStep ?? "").foregroundStyle(.secondary)
                    }
                    .padding(30).frame(minWidth: 320)
                    .interactiveDismissDisabled()
                }
                .alert("Catalogue", isPresented: Binding(get: { model.transferMessage != nil },
                                                          set: { if !$0 { model.transferMessage = nil } })) {
                    Button("OK") { model.transferMessage = nil }
                } message: {
                    Text(model.transferMessage ?? "")
                }
        }
        .defaultSize(width: 1360, height: 840)
        .commands {
            CommandGroup(after: .appInfo) {
                Button("Check for Updates…") { updater.checkForUpdates() }
                    .disabled(!updater.canCheckForUpdates)
            }
            CommandGroup(replacing: .newItem) {}
            CommandGroup(replacing: .importExport) {
                Button("Import Catalogue…") { model.importCatalogue() }
                Button("Export Catalogue…") { model.exportCatalogue() }
                Divider()
                Button("Import Client Tags (CSV)…") { model.importClientTags() }
                Button("Export Client Tags (CSV)…") { model.exportClientTags() }
                Button("Export Folder List (CSV)…") { model.exportFolderList() }
            }
            CommandMenu("Catalogue") {
                Button("Overview") { model.selection = .overview }
                    .keyboardShortcut("1", modifiers: [.command])
                Button("Search") { model.selection = .search }
                    .keyboardShortcut("f", modifiers: [.command, .shift])
                Button("Card Check…") { model.selection = .cardCheck }
                    .keyboardShortcut("k", modifiers: [.command])
                Divider()
                Button(model.scans.count > 1 ? "Stop All Scans" : "Stop Scan") { model.cancelScan() }
                    .disabled(!model.isScanning)
                    .keyboardShortcut(".", modifiers: [.command])
            }
            CommandGroup(replacing: .help) {
                Button("Ase Help") { NSWorkspace.shared.open(Links.help) }
                    .keyboardShortcut("?", modifiers: [.command])
                Button("What's New") { NSWorkspace.shared.open(Links.changelog) }
                Divider()
                Button("Open Activity Log") { NSWorkspace.shared.open(Log.url) }
                Button("Show Catalogue in Finder") {
                    NSWorkspace.shared.activateFileViewerSelecting([AppPaths.database])
                }
                Button("Report a Problem…") { NSWorkspace.shared.open(Links.issues) }
            }
        }

        Settings {
            SettingsView()
                .environmentObject(model)
                .environmentObject(updater)
        }
    }
}
