import AppKit
import SwiftUI

struct SearchView: View {
    @EnvironmentObject var model: AppModel
    @State private var showInspector = true

    private var selectedFile: FileRecord? {
        model.results.first { $0.id == model.selectedFileID }
    }

    var body: some View {
        HSplitView {
            results
                .frame(minWidth: 420, maxWidth: .infinity)
            if showInspector {
                Group {
                    if let file = selectedFile {
                        FileDetail(file: file)
                    } else {
                        EmptyState(symbol: "info.circle", title: "No file selected",
                                   message: "Pick a result to see where it is, its details and any copies on other drives.")
                    }
                }
                .frame(minWidth: 260, idealWidth: 300, maxWidth: 420)
            }
        }
        .navigationTitle("Search")
        .navigationSubtitle(model.results.isEmpty ? "" : "\(model.resultTotalText) matches")
        .searchable(text: $model.filter.text, placement: .toolbar, prompt: "Find files and folders")
        .toolbar {
            ToolbarItem {
                Picker("View", selection: $model.showGrid) {
                    Image(systemName: "square.grid.2x2").tag(true).help("Thumbnails")
                    Image(systemName: "list.bullet").tag(false).help("List")
                }
                .pickerStyle(.segmented)
            }
            ToolbarItem {
                Button { showInspector.toggle() } label: { Image(systemName: "sidebar.right") }
                    .help("Show or hide details")
            }
        }
        .onAppear { model.runSearch() }
    }

    private var results: some View {
        VStack(spacing: 0) {
            FilterBar()
            Divider()
            if model.drives.isEmpty {
                EmptyState(symbol: "eye", title: "Nothing catalogued yet",
                           message: "Plug in a drive and pick it under \"Plugged In, Not Catalogued\" in the sidebar. Ase lists everything on it so you can search it later, even when it's unplugged.")
            } else if model.results.isEmpty {
                EmptyState(symbol: "magnifyingglass", title: model.filter.text.isEmpty ? "Search your drives" : "No matches",
                           message: model.filter.text.isEmpty
                               ? "Type part of a file or folder name. Every word you type must appear in the name or the folder path."
                               : "Nothing matches \"\(model.filter.text)\". Try fewer words or another type.")
            } else if model.showGrid {
                ResultsGrid()
            } else {
                ResultsTable()
            }
            if model.resultTotal > model.results.count {
                Text("Showing \(model.results.count.formatted()) of \(model.resultTotalText) matches. Type more to narrow it down.")
                    .font(.caption).foregroundStyle(.secondary).padding(6)
            }
        }
    }
}

struct FilterBar: View {
    @EnvironmentObject var model: AppModel

    private static let sizes: [(String, Int64)] = [
        ("Any size", 0), ("Over 10 MB", 10_000_000), ("Over 100 MB", 100_000_000),
        ("Over 1 GB", 1_000_000_000), ("Over 10 GB", 10_000_000_000),
    ]

    var body: some View {
        // Scrolls sideways instead of clipping when the window is narrow.
        ScrollView(.horizontal, showsIndicators: false) { bar }
            .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
    }

    private var bar: some View {
        HStack(spacing: 10) {
            Picker("Type", selection: $model.filter.kind) {
                Text("All types").tag(FileKind?.none)
                Divider()
                ForEach([FileKind.image, .video, .audio, .document, .folder, .other]) { kind in
                    Label(kind.title, systemImage: kind.symbol).tag(FileKind?.some(kind))
                }
            }
            .fixedSize()

            Picker("Drive", selection: $model.filter.driveID) {
                Text("All drives").tag(Int64?.none)
                Divider()
                ForEach(model.drives) { drive in Text(drive.displayName).tag(Int64?.some(drive.id)) }
            }
            .fixedSize()

            Picker("Size", selection: $model.filter.minSize) {
                ForEach(Self.sizes, id: \.1) { Text($0.0).tag($0.1) }
            }
            .fixedSize()

            if !model.clients.isEmpty {
                Picker("Client", selection: $model.filter.clientID) {
                    Text("All clients").tag(Int64?.none)
                    Divider()
                    ForEach(model.clients) { client in Text(client.name).tag(Int64?.some(client.id)) }
                }
                .fixedSize()
            }

            Picker("Sort by", selection: $model.filter.sort) {
                ForEach(SortOrder.allCases) { Text($0.title).tag($0) }
            }
            .fixedSize()

            // Less-used filter, kept as an icon so the bar fits.
            Menu {
                Picker("Thumbnails", selection: $model.filter.thumbnail) {
                    ForEach(ThumbnailFilter.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.inline)
            } label: {
                Image(systemName: model.filter.thumbnail == .any ? "photo" : "photo.fill")
            }
            .menuIndicator(.hidden)
            .fixedSize()
            .foregroundStyle(model.filter.thumbnail == .any ? Color.secondary : Color.orange)
            .help(model.filter.thumbnail == .any ? "Filter by thumbnail: find files that couldn't get one"
                                                   : "Showing: \(model.filter.thumbnail.title)")
            Spacer()
        }
        .labelsHidden()
        .padding(.horizontal, 12).padding(.vertical, 8)
    }
}

struct ResultsGrid: View {
    @EnvironmentObject var model: AppModel
    private let columns = [GridItem(.adaptive(minimum: 170, maximum: 240), spacing: 14)]

    var body: some View {
        ScrollView {
            LazyVGrid(columns: columns, spacing: 14) {
                ForEach(model.results) { file in
                    ResultCard(file: file, drive: model.drive(file.driveID),
                               selected: model.selectedFileID == file.id)
                        .onTapGesture { model.selectedFileID = file.id }
                        .onTapGesture(count: 2) { _ = model.open(file) }
                        .contextMenu { FileMenu(file: file) }
                }
            }
            .padding(14)
        }
    }
}

struct ResultCard: View {
    let file: FileRecord
    let drive: Drive?
    let selected: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Thumbnail(file: file)
                .frame(height: 120)
                .frame(maxWidth: .infinity)
                .overlay(alignment: .topTrailing) {
                    if file.thumbnailFailed {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.caption).foregroundStyle(.orange).padding(5)
                            .help(file.thumbnailError ?? "Couldn't make a thumbnail")
                    }
                }
            Text(file.name).font(.callout).fontWeight(.medium).lineLimit(1).truncationMode(.middle)
            HStack(spacing: 4) {
                Image(systemName: "externaldrive").font(.caption2)
                Text(drive?.displayName ?? "?").lineLimit(1)
                Spacer(minLength: 4)
                Text(Format.bytes(file.size)).monospacedDigit()
            }
            .font(.caption).foregroundStyle(.secondary)
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 10).fill(selected ? Color.accentColor.opacity(0.18) : Color.clear))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(selected ? Color.accentColor : Color.primary.opacity(0.08)))
        .contentShape(Rectangle())
    }
}

struct ResultsTable: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        Table(model.results, selection: $model.selectedFileID) {
            TableColumn("Name") { file in
                HStack(spacing: 6) {
                    Image(systemName: file.kind.symbol).foregroundStyle(.secondary).frame(width: 16)
                    Text(file.name).lineLimit(1).truncationMode(.middle)
                }
            }
            .width(min: 180, ideal: 280)
            TableColumn("Drive") { file in Text(model.drive(file.driveID)?.displayName ?? "?") }
                .width(min: 80, ideal: 120)
            TableColumn("Folder") { file in
                Text(file.folder).foregroundStyle(.secondary).lineLimit(1).truncationMode(.head)
            }
            .width(min: 120, ideal: 260)
            TableColumn("Size") { file in Text(Format.bytes(file.size)).monospacedDigit() }
                .width(min: 60, ideal: 80)
            TableColumn("Modified") { file in Text(file.modified.map { $0.formatted(date: .abbreviated, time: .omitted) } ?? "—") }
                .width(min: 80, ideal: 110)
        }
        .contextMenu(forSelectionType: FileRecord.ID.self) { ids in
            if let id = ids.first, let file = model.results.first(where: { $0.id == id }) { FileMenu(file: file) }
        } primaryAction: { ids in
            if let id = ids.first, let file = model.results.first(where: { $0.id == id }) { _ = model.open(file) }
        }
    }
}

struct FileMenu: View {
    @EnvironmentObject var model: AppModel
    let file: FileRecord

    var body: some View {
        let connected = model.drive(file.driveID).map(model.isConnected) ?? false
        Button("Open") { _ = model.open(file) }.disabled(!connected)
        Button("Show in Finder") { _ = model.reveal(file) }.disabled(!connected)
        Divider()
        Button("Copy Path") { copy(file.path) }
        Button("Copy Name") { copy(file.name) }
        Button("Show Drive") { model.selection = .drive(file.driveID) }
        if file.isFolder {
            Divider()
            Button("Clients…") { model.editClients(file) }
        }
    }

    private func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}

// MARK: Details

struct FileDetail: View {
    @EnvironmentObject var model: AppModel
    let file: FileRecord
    @State private var copies: [FileRecord] = []
    @State private var clientTags: [ClientTag] = []

    var body: some View {
        let drive = model.drive(file.driveID)
        let connected = drive.map(model.isConnected) ?? false
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Thumbnail(file: file, cornerRadius: 8)
                    .frame(maxWidth: .infinity, minHeight: 140, maxHeight: 260)
                Text(file.name).font(.headline).textSelection(.enabled)

                // Where it lives, and what to do if the drive isn't plugged in.
                GroupBox {
                    VStack(alignment: .leading, spacing: 6) {
                        Label(drive?.displayName ?? "Unknown drive", systemImage: "externaldrive.fill")
                            .foregroundStyle(connected ? Color.green : Color.primary)
                            .fontWeight(.semibold)
                        if let drive, !drive.location.isEmpty {
                            Label(drive.location, systemImage: "mappin.and.ellipse").font(.callout)
                        }
                        Text(file.folder).font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
                        if connected {
                            HStack {
                                Button("Open") { _ = model.open(file) }
                                Button("Show in Finder") { _ = model.reveal(file) }
                            }
                        } else {
                            Text("Plug in \(drive?.displayName ?? "this drive") to open it.")
                                .font(.callout).foregroundStyle(.orange)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }

                if !clientTags.isEmpty || file.isFolder {
                    ClientChips(tags: clientTags, file: file)
                }

                Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 5) {
                    row("Size", file.isFolder ? "\(Format.bytes(file.size)) in total" : Format.bytes(file.size))
                    if let w = file.width, let h = file.height { row("Dimensions", "\(w) × \(h)") }
                    if let d = file.duration { row("Duration", Format.duration(d)) }
                    if let fps = file.fps { row("Frame rate", String(format: "%.3g fps", fps)) }
                    if let codec = file.codec { row("Format", codec) }
                    if let camera = file.camera { row("Camera", camera) }
                    if let taken = file.taken { row("Shot", Format.date(taken)) }
                    row("Modified", Format.date(file.modified))
                    row("Created", Format.date(file.created))
                    if file.thumbnailFailed {
                        row("Thumbnail", file.thumbnailError ?? "Couldn't make one")
                    }
                    if let hash = file.fullHash {
                        row("Full hash", String(hash.prefix(16)) + "…")
                    } else if let fp = file.fingerprint {
                        row("Fingerprint", String(fp.dropFirst().prefix(16)) + "…")
                    }
                }
                .font(.callout)

                if !file.isFolder {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Copies on other drives").font(.subheadline).fontWeight(.semibold)
                        if file.fingerprint == nil && file.fullHash == nil {
                            Text("Fingerprint this drive to find copies elsewhere.")
                                .font(.callout).foregroundStyle(.secondary)
                        } else if copies.isEmpty {
                            Label("No other copies found. This is the only one Ase knows about.",
                                  systemImage: "exclamationmark.triangle")
                                .font(.callout).foregroundStyle(.orange)
                        } else {
                            ForEach(copies) { copy in
                                Button {
                                    model.selection = .drive(copy.driveID)
                                } label: {
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(model.drive(copy.driveID)?.displayName ?? "?").fontWeight(.medium)
                                        Text(copy.path).font(.caption).foregroundStyle(.secondary)
                                            .lineLimit(2).truncationMode(.middle)
                                    }
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
            }
            .padding(14)
        }
        .task(id: file.id) {
            let catalog = model.catalog
            let file = self.file
            copies = await Task.detached { catalog.copies(of: file) }.value
        }
        .task(id: "\(file.id)-\(model.catalogueVersion)") {
            let catalog = model.catalog
            let file = self.file
            clientTags = await Task.detached { catalog.clientTags(driveID: file.driveID, path: file.path) }.value
        }
    }

    @ViewBuilder
    private func row(_ label: String, _ value: String) -> some View {
        GridRow {
            Text(label).foregroundStyle(.secondary)
            Text(value).textSelection(.enabled)
        }
    }
}
