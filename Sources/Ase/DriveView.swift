import AppKit
import SwiftUI

struct DriveView: View {
    @EnvironmentObject var model: AppModel
    let drive: Drive
    @State private var tab = ProcessInfo.processInfo.environment["ASE_DEMO_SCREEN"] == "browse" ? 1 : 0
    @State private var coverage = DriveCoverage()
    @State private var showScanSheet = false
    @State private var confirmRemove = false

    var body: some View {
        let volume = model.mountedVolume(for: drive)
        VStack(spacing: 0) {
            Picker("", selection: $tab) {
                Text("Overview").tag(0)
                Text("Browse").tag(1)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 220)
            .padding(10)
            Divider()
            if tab == 0 {
                overview(volume: volume)
            } else {
                BrowseView(drive: drive)
            }
        }
        .navigationTitle(drive.displayName)
        .navigationSubtitle(volume != nil ? "Plugged in" : "Last seen \(Format.relative(drive.lastSeen))")
        .toolbar {
            ToolbarItem {
                Button { showScanSheet = true } label: { Label("Scan", systemImage: "arrow.triangle.2.circlepath") }
                    .disabled(volume == nil)
                    .help(volume == nil ? "Plug in this drive to scan it" : "Rescan or add thumbnails and hashes")
            }
        }
        .sheet(isPresented: $showScanSheet) {
            if let volume {
                ScanOptionsSheet(title: "Scan \(drive.displayName)", volume: volume, coverage: coverage,
                                 isNew: false) { options in
                    model.enqueueScan(volume, options: options)
                }
            }
        }
        .task(id: model.scan(for: drive.id) == nil) { await loadCoverage() }
    }

    private func loadCoverage() async {
        let catalog = model.catalog
        let id = drive.id
        coverage = await Task.detached { catalog.coverage(driveID: id) }.value
    }

    @ViewBuilder
    private func overview(volume: MountedVolume?) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if model.reconnected.contains(drive.id), let volume {
                    HStack {
                        Image(systemName: "arrow.triangle.2.circlepath").foregroundStyle(.orange)
                        Text("\(drive.displayName) was just plugged in. Last scanned \(Format.relative(drive.lastScanned)).")
                        Spacer()
                        Button("Rescan for Changes") {
                            model.enqueueScan(volume, options: ScanOptions(mediaInfo: true))
                        }
                        Button("Not Now") { model.reconnected.remove(drive.id) }
                    }
                    .padding(10)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Color.orange.opacity(0.12)))
                }

                HStack(alignment: .top, spacing: 18) {
                    DriveDetailsForm(drive: drive)
                        .frame(maxWidth: 420)
                    VStack(alignment: .leading, spacing: 8) {
                        stat("Volume name", drive.name)
                        stat("Format", drive.format.isEmpty ? "—" : drive.format)
                        stat("Capacity", Format.bytes(drive.capacity))
                        stat("Free", Format.bytes(drive.freeSpace))
                        stat("Last scanned", Format.date(drive.lastScanned))
                        stat("Added", Format.date(drive.addedAt))
                    }
                    .font(.callout)
                }

                if drive.capacity > 0 {
                    let used = Double(drive.capacity - drive.freeSpace) / Double(drive.capacity)
                    VStack(alignment: .leading, spacing: 4) {
                        ProgressView(value: max(0, min(1, used)))
                        Text("\(Format.bytes(drive.capacity - drive.freeSpace)) used of \(Format.bytes(drive.capacity))")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }

                GroupBox("What's in the catalogue") {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("\(coverage.files.formatted()) files in \(coverage.folders.formatted()) folders · \(Format.bytes(coverage.bytes))")
                            .fontWeight(.medium)
                        CoverageRow(title: "Media details", detail: "size, length, codec, camera",
                                    done: coverage.mediaInfoDone, of: coverage.media)
                        CoverageRow(title: "Thumbnails", detail: "images, video grids, documents",
                                    done: coverage.thumbnailsTried, of: coverage.thumbnailable)
                        if coverage.thumbnailsFailed > 0 {
                            HStack(spacing: 8) {
                                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                                Text(coverage.thumbnailsFailed == 1 ? "1 file couldn't get a thumbnail."
                                     : "\(coverage.thumbnailsFailed.formatted()) files couldn't get a thumbnail.")
                                Button("Show Them") { model.showFailedThumbnails(driveID: drive.id) }
                                    .buttonStyle(.link)
                            }
                            .font(.callout)
                            .padding(.leading, 200)
                        }
                        CoverageRow(title: "Fingerprints", detail: "quick check for copies",
                                    done: coverage.fingerprinted, of: coverage.files)
                        CoverageRow(title: "Full hashes", detail: "byte-for-byte proof",
                                    done: coverage.fullHashed, of: coverage.files)
                    }
                    .padding(6)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }

                if volume == nil {
                    Label("Plug in \(drive.displayName) to rescan it or add thumbnails and hashes.",
                          systemImage: "cable.connector")
                        .foregroundStyle(.secondary)
                }

                HStack {
                    if let volume, coverage.thumbnailsTried < coverage.thumbnailable || coverage.thumbnailsFailed > 0 {
                        Button("Add Missing Thumbnails") {
                            model.enqueueScan(volume, options: ScanOptions(updateList: false, mediaInfo: true, thumbnails: true))
                        }
                        .help("Makes thumbnails only for files that don't have one. Existing thumbnails are kept.")
                    }
                    Button("Search This Drive") {
                        model.filter.driveID = drive.id
                        model.selection = .search
                    }
                    Spacer()
                    Button("Remove from Catalogue…", role: .destructive) { confirmRemove = true }
                }
            }
            .padding(20)
        }
        .confirmationDialog("Remove \(drive.displayName) from the catalogue?", isPresented: $confirmRemove) {
            Button("Remove", role: .destructive) { model.removeDrive(drive) }
        } message: {
            Text("Ase forgets this drive's file list, thumbnails and hashes. Nothing on the drive itself is touched. You can scan it again later.")
        }
    }

    private func stat(_ label: String, _ value: String) -> some View {
        HStack {
            Text(label).foregroundStyle(.secondary).frame(width: 100, alignment: .leading)
            Text(value)
        }
    }
}

struct CoverageRow: View {
    let title: String
    let detail: String
    let done: Int64
    let of: Int64

    var body: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
            .frame(width: 190, alignment: .leading)
            ProgressView(value: of > 0 ? Double(done) / Double(of) : 0)
                .frame(maxWidth: 260)
            Text(of > 0 ? "\(Format.percent(done, of: of)) (\(done.formatted()) of \(of.formatted()))" : "none to do")
                .font(.caption).foregroundStyle(.secondary).monospacedDigit()
        }
    }
}

struct DriveDetailsForm: View {
    @EnvironmentObject var model: AppModel
    let drive: Drive
    @State private var label = ""
    @State private var location = ""
    @State private var notes = ""
    /// Nothing is focused when the page opens, so stray typing can't rename the drive.
    @FocusState private var focused: Bool

    var body: some View {
        Form {
            TextField("Label", text: $label, prompt: Text(drive.name))
                .focused($focused)
                .help("The name written on the drive, if it's different from its volume name")
            TextField("Kept at", text: $location, prompt: Text("e.g. Office shelf B, top row"))
            TextField("Notes", text: $notes, prompt: Text("Clients, projects, anything useful"), axis: .vertical)
                .lineLimit(3...6)
        }
        .defaultFocus($focused, false)
        .onAppear {
            focused = false
            // macOS puts the cursor in the first text box of a new page; take it back out so stray
            // typing can't rename the drive.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                if let window = NSApp.keyWindow, window.firstResponder is NSTextView {
                    window.makeFirstResponder(nil)
                }
            }
            label = drive.label
            location = drive.location
            notes = drive.notes
        }
        .onSubmit(save)
        .onDisappear(perform: save)
        .onChange(of: notes) { _, _ in saveSoon() }
    }

    @State private var saveTask: Task<Void, Never>?

    private func saveSoon() {
        saveTask?.cancel()
        saveTask = Task { try? await Task.sleep(for: .seconds(1)); if !Task.isCancelled { save() } }
    }

    private func save() {
        guard label != drive.label || location != drive.location || notes != drive.notes else { return }
        var updated = drive
        updated.label = label.trimmingCharacters(in: .whitespaces)
        updated.location = location.trimmingCharacters(in: .whitespaces)
        updated.notes = notes
        model.saveDetails(updated)
    }
}

// MARK: Browse

struct BrowseView: View {
    @EnvironmentObject var model: AppModel
    let drive: Drive
    @State private var folder = ProcessInfo.processInfo.environment["ASE_DEMO_FOLDER"] ?? ""
    @State private var items: [FileRecord] = []
    @State private var selected: FileRecord.ID?
    @State private var tags: [String: Set<Int64>] = [:]

    /// Client names for a row: tags on it or on any folder above it.
    private func clientNames(_ file: FileRecord) -> String {
        let ids = tags.filter { $0.key == "" || $0.key == file.path || file.path.hasPrefix($0.key + "/") }
            .values.flatMap { $0 }
        return Set(ids).compactMap { id in model.clients.first { $0.id == id }?.name }.sorted().joined(separator: ", ")
    }

    var body: some View {
        HSplitView {
            VStack(spacing: 0) {
                breadcrumbs
                Divider()
                Table(items, selection: $selected) {
                    TableColumn("Name") { file in
                        HStack(spacing: 6) {
                            Image(systemName: file.kind.symbol)
                                .foregroundStyle(file.isFolder ? Color.accentColor : Color.secondary).frame(width: 16)
                            Text(file.name).lineLimit(1)
                        }
                    }
                    .width(min: 200, ideal: 320)
                    TableColumn("Client") { file in
                        Text(clientNames(file)).foregroundStyle(.secondary).lineLimit(1)
                    }
                    .width(min: 60, ideal: 140)
                    TableColumn("Size") { file in Text(Format.bytes(file.size)).monospacedDigit() }
                        .width(min: 60, ideal: 90)
                    TableColumn("Modified") { file in
                        Text(file.modified.map { $0.formatted(date: .abbreviated, time: .omitted) } ?? "—")
                    }
                    .width(min: 80, ideal: 110)
                }
                .contextMenu(forSelectionType: FileRecord.ID.self) { ids in
                    if let id = ids.first, let file = items.first(where: { $0.id == id }) { FileMenu(file: file) }
                } primaryAction: { ids in
                    guard let id = ids.first, let file = items.first(where: { $0.id == id }) else { return }
                    if file.isFolder { folder = file.path } else { _ = model.open(file) }
                }
            }
            .frame(minWidth: 400)
            Group {
                if let file = items.first(where: { $0.id == selected }) {
                    FileDetail(file: file)
                } else {
                    EmptyState(symbol: "folder", title: "Browse \(drive.displayName)",
                               message: "Double-click a folder to open it. This shows the drive as it was when last scanned.")
                }
            }
            .frame(minWidth: 260, idealWidth: 300, maxWidth: 420)
        }
        .onChange(of: model.catalogueVersion) { tags = model.catalog.folderTags(driveID: drive.id) }
        .task(id: folder) {
            let catalog = model.catalog
            let id = drive.id
            let folder = self.folder
            items = await Task.detached { catalog.children(driveID: id, folder: folder) }.value
            tags = catalog.folderTags(driveID: id)
            selected = ProcessInfo.processInfo.environment["ASE_DEMO_SCREEN"] == "browse" ? items.first?.id : nil
        }
    }

    private var breadcrumbs: some View {
        let parts = folder.isEmpty ? [] : folder.split(separator: "/").map(String.init)
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 4) {
                Button(drive.displayName) { folder = "" }.buttonStyle(.link)
                ForEach(parts.indices, id: \.self) { i in
                    Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.tertiary)
                    Button(parts[i]) { folder = parts[0...i].joined(separator: "/") }.buttonStyle(.link)
                }
            }
            .padding(.horizontal, 12).padding(.vertical, 7)
        }
    }
}

// MARK: Adding and scanning

struct NewVolumeView: View {
    @EnvironmentObject var model: AppModel
    let volume: MountedVolume
    @State private var showSheet = false

    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: "externaldrive.badge.plus").font(.system(size: 48)).foregroundStyle(.secondary)
            Text(volume.name).font(.title2).fontWeight(.semibold)
            Text("\(volume.format) · \(Format.bytes(volume.capacity)) · \(Format.bytes(volume.capacity - volume.freeSpace)) used")
                .foregroundStyle(.secondary)
            Text("Add this drive to the catalogue to search it later without plugging it in. If it's a camera card you want to check before wiping, use Card Check instead.")
                .multilineTextAlignment(.center).frame(maxWidth: 460).foregroundStyle(.secondary)
            HStack {
                Button("Card Check Instead") { model.selection = .cardCheck }
                Button("Add to Catalogue…") { showSheet = true }.keyboardShortcut(.defaultAction)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .navigationTitle(volume.name)
        .sheet(isPresented: $showSheet) {
            ScanOptionsSheet(title: "Add \(volume.name)", volume: volume, coverage: nil, isNew: true) { options in
                model.addDrive(volume, options: options)
            }
        }
    }
}

struct ScanOptionsSheet: View {
    @Environment(\.dismiss) private var dismiss
    let title: String
    let volume: MountedVolume
    let coverage: DriveCoverage?
    let isNew: Bool
    let start: (ScanOptions) -> Void

    @AppStorage("lastScanThumbnails") private var thumbnails = false
    @AppStorage("lastScanHashing") private var hashing = 0 // 0 none, 1 fingerprints, 2 full
    @State private var mediaInfo = true
    @State private var updateList = true
    @State private var retryFailed = false
    @State private var onlyFolder = false
    @State private var folder: URL?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(title).font(.title3).fontWeight(.semibold)
            Text("Pick what to collect. You can come back for the slow parts later: Ase only does what's missing and keeps everything it already has.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)

            VStack(alignment: .leading, spacing: 10) {
                if !isNew {
                    Toggle(isOn: $updateList) {
                        option("Update the file list", "Finds new, changed and deleted files first. Turn off to only fill in thumbnails or hashes for files already listed.")
                    }
                }
                Toggle(isOn: $mediaInfo) {
                    option("Media details", "Resolution, length, frame rate, codec and camera. Quick.")
                }
                Toggle(isOn: $thumbnails) {
                    option("Thumbnails", "Only for files that don't have one yet: existing thumbnails are kept. A picture of each image and document, and a 2×2 grid of frames for each video.")
                }
                if thumbnails, let coverage, coverage.thumbnailsFailed > 0 {
                    Toggle(isOn: $retryFailed) {
                        option("Try again for the \(coverage.thumbnailsFailed.formatted()) that failed before",
                               "Worth it after installing ffmpeg or if files were still copying last time.")
                    }
                    .padding(.leading, 20)
                }
                Picker(selection: $hashing) {
                    Text("None").tag(0)
                    Text("Fingerprints").tag(1)
                    Text("Full hashes").tag(2)
                } label: {
                    option("Copy checking", hashing == 2
                           ? "Reads every byte of every file: about 2 hours per TB on a spinning drive. Proves copies are identical."
                           : "Fingerprints read 3 MB of each file and are enough to tell copies apart. Full hashes read everything.")
                }
                .pickerStyle(.menu)
            }

            Toggle("Only one folder", isOn: $onlyFolder)
            if onlyFolder {
                HStack {
                    Text(folder.map { relative($0) } ?? "No folder chosen").foregroundStyle(.secondary)
                        .lineLimit(1).truncationMode(.head)
                    Spacer()
                    Button("Choose…", action: chooseFolder)
                }
            }

            if let coverage, coverage.files > 0 {
                Text("Already done: \(Format.percent(coverage.thumbnailsTried, of: coverage.thumbnailable)) thumbnails, \(Format.percent(coverage.fingerprinted, of: coverage.files)) fingerprinted, \(Format.percent(coverage.fullHashed, of: coverage.files)) fully hashed.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(isNew ? "Add and Scan" : "Start Scan") {
                    var options = ScanOptions(updateList: isNew || updateList, mediaInfo: mediaInfo || thumbnails,
                                              thumbnails: thumbnails, fingerprints: hashing >= 1, fullHashes: hashing == 2,
                                              retryFailedThumbnails: retryFailed)
                    if onlyFolder, let folder { options.folder = relative(folder) }
                    start(options)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled((onlyFolder && folder == nil) || (!isNew && !updateList && !mediaInfo && !thumbnails && hashing == 0))
            }
        }
        .padding(22)
        .frame(width: 520)
    }

    private func option(_ title: String, _ detail: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
            Text(detail).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func relative(_ url: URL) -> String {
        let root = volume.url.standardizedFileURL.path
        return String(url.standardizedFileURL.path.dropFirst(root.count)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.directoryURL = volume.url
        panel.prompt = "Choose"
        if panel.runModal() == .OK, let url = panel.url {
            if url.standardizedFileURL.path.hasPrefix(volume.url.standardizedFileURL.path) {
                folder = url
            } else {
                NSSound.beep()
            }
        }
    }
}
