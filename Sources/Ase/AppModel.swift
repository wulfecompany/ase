import AppKit
import Combine
import Foundation

enum SidebarItem: Hashable {
    case overview
    case search
    case cardCheck
    case drive(Int64)
    case newVolume(String)
}

/// Everything the windows show: drives, what's plugged in, search results and the running scan.
@MainActor
final class AppModel: ObservableObject {
    let catalog: Catalog
    @Published var drives: [Drive] = []
    @Published var mounted: [MountedVolume] = []
    @Published var selection: SidebarItem? = .search

    // Search
    @Published var filter = SearchFilter()
    @Published var results: [FileRecord] = []
    @Published var resultTotal = 0
    var resultTotalText: String {
        resultTotal > Catalog.countCap ? "\(Catalog.countCap.formatted())+" : resultTotal.formatted()
    }
    @Published var selectedFileID: FileRecord.ID?
    @Published var showGrid = true

    // Scanning
    @Published var scans: [ActiveScan] = []
    @Published var scanQueue: [(MountedVolume, ScanOptions)] = []
    @Published var lastScanMessage: String?

    /// Catalogued drives that were just plugged in, offered a rescan.
    @Published var reconnected: Set<Int64> = []

    private var watcher: VolumeWatcher?
    private var searchTask: Task<Void, Never>?
    private var cancellables: Set<AnyCancellable> = []

    init() {
        do {
            catalog = try Catalog()
        } catch {
            let alert = NSAlert()
            alert.messageText = "Ase couldn't open its catalogue"
            alert.informativeText = "\(error.localizedDescription)\n\nCatalogue location: \(AppPaths.database.path)"
            alert.runModal()
            exit(1)
        }
        reload()
        mounted = MountedVolume.all()
        refreshSeen(initial: true)
        watcher = VolumeWatcher { [weak self] in
            Task { @MainActor in self?.volumesChanged() }
        }
        applyDemoState()
        $filter.removeDuplicates().debounce(for: .milliseconds(180), scheduler: RunLoop.main)
            .sink { [weak self] _ in self?.runSearch() }
            .store(in: &cancellables)
    }

    // MARK: Drives

    /// Export/import in progress (the step being done), and the result to show afterwards.
    @Published var transferStep: String?
    @Published var transferMessage: String?

    func exportCatalogue() {
        guard transferStep == nil else { return }
        let panel = NSSavePanel()
        panel.title = "Export Catalogue"
        panel.nameFieldStringValue = "Ase Catalogue \(Date().formatted(.iso8601.year().month().day())).\(CatalogTransfer.fileExtension)"
        panel.allowedContentTypes = [.init(filenameExtension: CatalogTransfer.fileExtension) ?? .zip]
        let include = NSButton(checkboxWithTitle: "Include thumbnails (bigger file)", target: nil, action: nil)
        include.state = .on
        panel.accessoryView = include
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let thumbs = include.state == .on
        let catalog = self.catalog
        transferStep = "Exporting…"
        Task.detached {
            let message: String
            do {
                let r = try CatalogTransfer.export(catalog, to: url, includeThumbnails: thumbs) { step in
                    Task { @MainActor in self.transferStep = step }
                }
                let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize).map { Format.bytes(Int64($0)) } ?? ""
                message = "Exported \(r.drives) drives and \(r.files.formatted()) files to \(url.lastPathComponent) (\(size)). Open it with Import Catalogue on the other Mac."
            } catch {
                message = "Export failed: \(error.localizedDescription)"
            }
            await MainActor.run { self.transferStep = nil; self.transferMessage = message }
        }
    }

    func importCatalogue(from url: URL? = nil) {
        guard transferStep == nil else { return }
        if isScanning {
            transferMessage = "Wait for the scan to finish (or stop it) before importing."
            return
        }
        var source = url
        if source == nil {
            let panel = NSOpenPanel()
            panel.title = "Import Catalogue"
            panel.message = "Drives you don't have yet are added. For drives you already have, whichever copy was scanned more recently is kept."
            panel.allowedContentTypes = [.init(filenameExtension: CatalogTransfer.fileExtension) ?? .zip, .zip]
            guard panel.runModal() == .OK else { return }
            source = panel.url
        }
        guard let source else { return }
        let catalog = self.catalog
        transferStep = "Importing…"
        Task.detached {
            let message: String
            do {
                let r = try CatalogTransfer.importCatalogue(from: source, into: catalog) { step in
                    Task { @MainActor in self.transferStep = step }
                }
                message = r.summary
            } catch {
                message = "Import failed: \(error.localizedDescription)"
            }
            await MainActor.run {
                self.transferStep = nil
                self.transferMessage = message
                self.reload()
                self.runSearch()
            }
        }
    }

    /// Bumped whenever the catalogue changes, so the Overview recalculates.
    @Published var catalogueVersion = 0

    // MARK: Clients

    struct ClientTarget: Identifiable {
        let driveID: Int64
        let path: String
        let name: String
        var id: String { "\(driveID):\(path)" }
    }

    @Published var clients: [Client] = []
    /// The folder whose clients are being edited.
    @Published var clientTarget: ClientTarget?

    func editClients(_ file: FileRecord) {
        clientTarget = ClientTarget(driveID: file.driveID, path: file.path, name: file.name)
    }

    func saveClients(_ ids: Set<Int64>, newNames: [String], for target: ClientTarget) {
        var all = ids
        for name in newNames { if let id = catalog.client(named: name) { all.insert(id) } }
        catalog.setClients(all, driveID: target.driveID, path: target.path)
        reload()
        runSearch()
    }

    func exportClientTags() {
        saveText(catalog.exportClientTagsCSV(), title: "Export Client Tags", name: "Ase client tags.csv")
    }

    func exportFolderList() {
        saveText(catalog.exportFolderListCSV(), title: "Export Folder List", name: "Ase folders.csv")
    }

    func importClientTags() {
        let panel = NSOpenPanel()
        panel.title = "Import Client Tags"
        panel.message = "A CSV with client, drive and folder columns. Tags are added to the ones you already have."
        panel.allowedContentTypes = [.commaSeparatedText, .plainText]
        let replace = NSButton(checkboxWithTitle: "Replace all existing client tags with this file", target: nil, action: nil)
        panel.accessoryView = replace
        panel.isAccessoryViewDisclosed = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            guard let text = try? String(contentsOf: url, encoding: .utf8) ?? String(contentsOf: url, encoding: .isoLatin1)
            else { throw CatalogTransfer.TransferError.failed("Couldn't read \(url.lastPathComponent).") }
            let result = try catalog.importClientTagsCSV(text, replace: replace.state == .on)
            transferMessage = result.summary
        } catch {
            transferMessage = "Import failed: \(error.localizedDescription)"
        }
        reload()
        runSearch()
    }

    private func saveText(_ text: String, title: String, name: String) {
        let panel = NSSavePanel()
        panel.title = title
        panel.nameFieldStringValue = name
        panel.allowedContentTypes = [.commaSeparatedText]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try text.write(to: url, atomically: true, encoding: .utf8) } catch {
            transferMessage = "Couldn't save: \(error.localizedDescription)"
        }
    }

    func reload() {
        drives = catalog.drives()
        clients = catalog.clients()
        catalogueVersion += 1
    }

    func drive(_ id: Int64) -> Drive? { drives.first { $0.id == id } }

    var drivesByID: [Int64: Drive] { Dictionary(uniqueKeysWithValues: drives.map { ($0.id, $0) }) }

    func mountedVolume(for drive: Drive) -> MountedVolume? {
        mounted.first { $0.volumeID == drive.volumeID }
    }

    func isConnected(_ drive: Drive) -> Bool { mountedVolume(for: drive) != nil }

    /// Plugged-in volumes that aren't in the catalogue yet.
    var newVolumes: [MountedVolume] {
        let known = Set(drives.map(\.volumeID))
        return mounted.filter { !known.contains($0.volumeID) && !$0.isInternal }
    }

    /// Plugged-in volumes, including the Mac's own, for picking something to check.
    var checkableVolumes: [MountedVolume] { mounted }

    private func volumesChanged() {
        let before = Set(mounted.map(\.volumeID))
        mounted = MountedVolume.all()
        let arrived = mounted.filter { !before.contains($0.volumeID) }
        for volume in arrived {
            if let drive = drives.first(where: { $0.volumeID == volume.volumeID }) {
                reconnected.insert(drive.id)
                if UserDefaults.standard.bool(forKey: "autoRescan") {
                    enqueueScan(volume, options: ScanOptions(mediaInfo: true))
                }
            }
        }
        refreshSeen(initial: false)
        objectWillChange.send()
    }

    private func refreshSeen(initial: Bool) {
        for volume in mounted {
            if let drive = drives.first(where: { $0.volumeID == volume.volumeID }) {
                catalog.markSeen(driveID: drive.id, volume: volume)
            }
        }
        reload()
    }

    func addDrive(_ volume: MountedVolume, options: ScanOptions) {
        guard let id = catalog.addOrUpdateDrive(volume: volume) else {
            lastScanMessage = "Couldn't add \(volume.name) to the catalogue right now. Try again in a moment."
            return
        }
        reload()
        selection = .drive(id)
        enqueueScan(volume, options: options)
    }

    /// Search for the files on a drive that Ase couldn't make a thumbnail for.
    func showFailedThumbnails(driveID: Int64) {
        filter = SearchFilter(thumbnail: .failed, driveID: driveID, sort: .drive)
        showGrid = false
        selection = .search
    }

    func saveDetails(_ drive: Drive) {
        catalog.updateDriveDetails(id: drive.id, label: drive.label, location: drive.location, notes: drive.notes)
        reload()
    }

    func removeDrive(_ drive: Drive) {
        catalog.removeDrive(id: drive.id)
        selection = .search
        reload()
        runSearch()
    }

    // MARK: Scanning

    /// A scan in progress. Different drives scan at the same time; scans of the same drive wait their turn.
    struct ActiveScan: Identifiable {
        let driveID: Int64
        let volume: MountedVolume
        let scanner: Scanner
        var status: ScanStatus
        var id: Int64 { driveID }
        var name: String
    }

    var isScanning: Bool { !scans.isEmpty }

    func scan(for driveID: Int64) -> ActiveScan? { scans.first { $0.driveID == driveID } }

    /// Progress across every running and queued scan (queued ones count as not started).
    var overallProgress: Double? {
        guard isScanning else { return nil }
        let total = scans.reduce(0) { $0 + $1.status.overall }
        return total / Double(scans.count + scanQueue.count)
    }

    func enqueueScan(_ volume: MountedVolume, options: ScanOptions) {
        if let id = drives.first(where: { $0.volumeID == volume.volumeID })?.id { reconnected.remove(id) }
        scanQueue.append((volume, options))
        startScans()
    }

    /// Starts every queued scan whose drive isn't already being scanned.
    private func startScans() {
        var index = 0
        while index < scanQueue.count {
            let (volume, options) = scanQueue[index]
            if scans.contains(where: { $0.volume.volumeID == volume.volumeID }) { index += 1; continue }
            scanQueue.remove(at: index)
            start(volume, options)
        }
        updateDock()
    }

    private func start(_ volume: MountedVolume, _ options: ScanOptions) {
        guard let driveID = catalog.addOrUpdateDrive(volume: volume) else {
            lastScanMessage = "Couldn't start scanning \(volume.name): the catalogue was busy. Try again in a moment."
            return
        }
        reload()
        let name = drive(driveID)?.displayName ?? volume.name
        do {
            let scanner = try Scanner(volume: volume, driveID: driveID, options: options) { status in
                Task { @MainActor [weak self] in
                    guard let self, let i = self.scans.firstIndex(where: { $0.driveID == driveID }) else { return }
                    self.scans[i].status = status
                    self.updateDock()
                    // Keep the sidebar counts and Overview moving during long scans.
                    if Date().timeIntervalSince(self.lastLiveReload) > 10 {
                        self.lastLiveReload = Date()
                        self.reload()
                    }
                }
            }
            scans.append(ActiveScan(driveID: driveID, volume: volume, scanner: scanner,
                                    status: ScanStatus(driveName: name, phase: "Starting"), name: name))
            lastScanMessage = nil
            Task.detached(priority: .utility) {
                let message: String
                do {
                    try await scanner.run()
                    message = "Finished scanning \(name)."
                } catch is CancellationError {
                    message = "Stopped scanning \(name). What was done so far is saved."
                } catch {
                    message = error.localizedDescription
                    Log.write("Scan error on \(volume.name): \(error.localizedDescription)")
                }
                await MainActor.run { [weak self] in self?.scanEnded(driveID: driveID, message: message) }
            }
        } catch {
            lastScanMessage = "Couldn't start the scan: \(error.localizedDescription)"
        }
    }

    private func scanEnded(driveID: Int64, message: String) {
        scans.removeAll { $0.driveID == driveID }
        lastScanMessage = message
        reload()
        runSearch()
        startScans()
        if !isScanning { NSApp.requestUserAttention(.informationalRequest) }
    }

    /// Stops one drive's scan (and anything queued for it), or every scan.
    func cancelScan(driveID: Int64? = nil) {
        if let driveID {
            let volumeID = scan(for: driveID)?.volume.volumeID ?? drive(driveID)?.volumeID
            scanQueue.removeAll { $0.0.volumeID == volumeID }
            scan(for: driveID)?.scanner.cancel()
        } else {
            scanQueue.removeAll()
            scans.forEach { $0.scanner.cancel() }
        }
    }

    // MARK: Dock

    private var lastDockUpdate = Date.distantPast
    private var lastLiveReload = Date()

    /// Shows overall scan progress on the Dock icon, and how many drives are scanning when it's more than one.
    private func updateDock() {
        let tile = NSApp.dockTile
        guard let progress = overallProgress else {
            if tile.contentView != nil { tile.contentView = nil; tile.badgeLabel = nil; tile.display() }
            return
        }
        guard Date().timeIntervalSince(lastDockUpdate) > 0.5 || tile.contentView == nil else { return }
        lastDockUpdate = Date()
        let view = (tile.contentView as? DockProgressView) ?? DockProgressView()
        view.progress = progress
        tile.contentView = view
        tile.badgeLabel = scans.count > 1 ? "\(scans.count)" : nil
        tile.display()
    }

    // MARK: Search

    func runSearch() {
        searchTask?.cancel()
        let filter = self.filter
        searchTask = Task.detached(priority: .userInitiated) { [catalog] in
            let found = catalog.search(filter)
            await MainActor.run { [weak self] in
                guard let self, !Task.isCancelled else { return }
                self.results = found.results
                self.resultTotal = found.total
            }
        }
    }

    func reveal(_ file: FileRecord) -> Bool {
        guard let drive = drive(file.driveID), let volume = mountedVolume(for: drive) else { return false }
        let url = volume.url.appendingPathComponent(file.path)
        guard FileManager.default.fileExists(atPath: url.path) else { return false }
        NSWorkspace.shared.activateFileViewerSelecting([url])
        return true
    }

    func open(_ file: FileRecord) -> Bool {
        guard let drive = drive(file.driveID), let volume = mountedVolume(for: drive) else { return false }
        let url = volume.url.appendingPathComponent(file.path)
        guard FileManager.default.fileExists(atPath: url.path) else { return false }
        return NSWorkspace.shared.open(url)
    }

    // MARK: Screenshots

    /// ASE_DEMO_SCREEN=search|drive|browse|card sets up a screen for the help screenshots.
    private func applyDemoState() {
        let env = ProcessInfo.processInfo.environment
        guard let screen = env["ASE_DEMO_SCREEN"] else { return }
        // Pretend the shoot SSD is plugged in, so the screens show both states.
        if let drives = env["ASE_DEMO_DRIVES"] {
            mounted = [MountedVolume(testFolder: URL(fileURLWithPath: drives).appendingPathComponent("SHOOT_SSD_2"),
                                     id: "demo-SHOOT_SSD_2")]
        }
        switch screen {
        case "drive", "browse":
            selection = drives.first.map { .drive($0.id) }
        case "card":
            selection = .cardCheck
        case "overview":
            selection = .overview
        case "scanning":
            // Scan every demo drive at once (use an empty ASE_DATA_DIR and ASE_SCAN_TEST_DELAY to watch).
            if let folder = env["ASE_DEMO_DRIVES"] {
                let root = URL(fileURLWithPath: folder)
                for name in (try? FileManager.default.contentsOfDirectory(atPath: folder))?.sorted() ?? [] {
                    var isDir: ObjCBool = false
                    guard FileManager.default.fileExists(atPath: root.appendingPathComponent(name).path, isDirectory: &isDir),
                          isDir.boolValue else { continue }
                    enqueueScan(MountedVolume(testFolder: root.appendingPathComponent(name), id: "demo-\(name)"),
                                options: ScanOptions(mediaInfo: true, thumbnails: true, fingerprints: true, fullHashes: true))
                }
            }
            selection = .overview
        default:
            filter.text = env["ASE_DEMO_SEARCH"] ?? ""
            showGrid = env["ASE_DEMO_LIST"] == nil
            selection = .search
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(600))
                selectedFileID = results.first(where: { $0.ext == "braw" })?.id ?? results.first?.id
            }
        }
    }
}
