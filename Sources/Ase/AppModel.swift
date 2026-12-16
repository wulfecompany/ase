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
    @Published var scanStatus: ScanStatus?
    @Published var scanQueue: [(MountedVolume, ScanOptions)] = []
    @Published var lastScanMessage: String?
    private var scanner: Scanner?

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

    /// Bumped whenever the catalogue changes, so the Overview recalculates.
    @Published var catalogueVersion = 0

    func reload() {
        drives = catalog.drives()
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
        let id = catalog.addOrUpdateDrive(volume: volume)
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

    var isScanning: Bool { scanStatus != nil }

    func enqueueScan(_ volume: MountedVolume, options: ScanOptions) {
        if let id = drives.first(where: { $0.volumeID == volume.volumeID })?.id { reconnected.remove(id) }
        scanQueue.append((volume, options))
        if scanner == nil { startNextScan() }
    }

    private func startNextScan() {
        guard !scanQueue.isEmpty else { return }
        let (volume, options) = scanQueue.removeFirst()
        let driveID = catalog.addOrUpdateDrive(volume: volume)
        reload()
        do {
            let scanner = try Scanner(volume: volume, driveID: driveID, options: options) { status in
                Task { @MainActor [weak self] in
                    if self?.scanner != nil { self?.scanStatus = status }
                }
            }
            self.scanner = scanner
            scanStatus = ScanStatus(driveName: volume.name, phase: "Starting")
            lastScanMessage = nil
            Task.detached(priority: .utility) {
                let message: String
                do {
                    try await scanner.run()
                    message = "Finished scanning \(volume.name)."
                } catch is CancellationError {
                    message = "Stopped scanning \(volume.name). What was done so far is saved."
                } catch {
                    message = error.localizedDescription
                    Log.write("Scan error on \(volume.name): \(error.localizedDescription)")
                }
                await MainActor.run { [weak self] in self?.scanEnded(message) }
            }
        } catch {
            lastScanMessage = "Couldn't start the scan: \(error.localizedDescription)"
            startNextScan()
        }
    }

    private func scanEnded(_ message: String) {
        scanner = nil
        scanStatus = nil
        lastScanMessage = message
        reload()
        runSearch()
        startNextScan()
    }

    func cancelScan() {
        scanQueue.removeAll()
        scanner?.cancel()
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
