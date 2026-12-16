import AppKit
import SwiftUI

struct ContentView: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        NavigationSplitView {
            Sidebar()
                .navigationSplitViewColumnWidth(min: 220, ideal: 250, max: 340)
        } detail: {
            Group {
                switch model.selection ?? .search {
                case .overview: OverviewView()
                case .search: SearchView()
                case .cardCheck: CardCheckView()
                case .drive(let id):
                    if let drive = model.drive(id) { DriveView(drive: drive).id(id) } else { SearchView() }
                case .newVolume(let volumeID):
                    if let volume = model.mounted.first(where: { $0.volumeID == volumeID }) {
                        NewVolumeView(volume: volume).id(volumeID)
                    } else {
                        SearchView()
                    }
                }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) { ScanBar() }
        }
    }
}

// MARK: Sidebar

struct Sidebar: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        List(selection: $model.selection) {
            Section {
                Label("Overview", systemImage: "chart.bar.xaxis").tag(SidebarItem.overview)
                Label("Search", systemImage: "magnifyingglass").tag(SidebarItem.search)
                Label("Card Check", systemImage: "sdcard").tag(SidebarItem.cardCheck)
            }
            Section("Drives") {
                if model.drives.isEmpty {
                    Text("Plug in a drive to start your catalogue.")
                        .font(.callout).foregroundStyle(.secondary)
                }
                ForEach(model.drives) { drive in
                    DriveRow(drive: drive, connected: model.isConnected(drive),
                             reconnected: model.reconnected.contains(drive.id))
                        .tag(SidebarItem.drive(drive.id))
                }
            }
            if !model.newVolumes.isEmpty {
                Section("Plugged In, Not Catalogued") {
                    ForEach(model.newVolumes) { volume in
                        Label {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(volume.name)
                                Text(Format.bytes(volume.capacity)).font(.caption).foregroundStyle(.secondary)
                            }
                        } icon: {
                            Image(systemName: volume.isNetwork ? "network" : "externaldrive.badge.plus")
                        }
                        .tag(SidebarItem.newVolume(volume.volumeID))
                    }
                }
            }
        }
        .listStyle(.sidebar)
        .safeAreaInset(edge: .bottom) { CatalogueTotals() }
    }
}

struct DriveRow: View {
    let drive: Drive
    let connected: Bool
    let reconnected: Bool

    var body: some View {
        Label {
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 4) {
                    Text(drive.displayName).lineLimit(1)
                    if reconnected {
                        Image(systemName: "arrow.triangle.2.circlepath")
                            .font(.caption2).foregroundStyle(.orange)
                            .help("Just plugged in. Rescan to pick up changes.")
                    }
                }
                Text("\(drive.fileCount.formatted()) files · \(Format.bytes(drive.totalBytes))")
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
        } icon: {
            Image(systemName: "externaldrive.fill")
                .foregroundStyle(connected ? Color.green : Color.secondary)
                .help(connected ? "Plugged in" : "Not plugged in")
        }
    }
}

struct CatalogueTotals: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        let files = model.drives.reduce(Int64(0)) { $0 + $1.fileCount }
        let bytes = model.drives.reduce(Int64(0)) { $0 + $1.totalBytes }
        Text("\(model.drives.count) drives · \(files.formatted()) files · \(Format.bytes(bytes))")
            .font(.caption).foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 16).padding(.vertical, 8)
    }
}

// MARK: Scan progress bar

struct ScanBar: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        if let status = model.scanStatus {
            VStack(spacing: 0) {
                Divider()
                HStack(spacing: 12) {
                    ProgressView().controlSize(.small)
                    VStack(alignment: .leading, spacing: 3) {
                        HStack {
                            Text("\(status.driveName): \(status.phase)").fontWeight(.medium)
                            Text(progressText(status)).foregroundStyle(.secondary).monospacedDigit()
                            if let left = status.remaining { Text("· \(left)").foregroundStyle(.secondary) }
                            if !model.scanQueue.isEmpty {
                                Text("· \(model.scanQueue.count) more queued").foregroundStyle(.secondary)
                            }
                        }
                        if let fraction = status.fraction {
                            ProgressView(value: fraction).progressViewStyle(.linear)
                        }
                        Text(status.detail).font(.caption).foregroundStyle(.secondary)
                            .lineLimit(1).truncationMode(.middle)
                    }
                    Spacer()
                    Button("Stop") { model.cancelScan() }
                }
                .padding(.horizontal, 16).padding(.vertical, 10)
            }
            .background(.bar)
        } else if let message = model.lastScanMessage {
            VStack(spacing: 0) {
                Divider()
                HStack {
                    Image(systemName: "info.circle").foregroundStyle(.secondary)
                    Text(message)
                    Spacer()
                    Button("Dismiss") { model.lastScanMessage = nil }.buttonStyle(.borderless)
                }
                .padding(.horizontal, 16).padding(.vertical, 8)
            }
            .background(.bar)
        }
    }

    private func progressText(_ s: ScanStatus) -> String {
        if s.bytesTotal > 0 { return "\(Format.bytes(s.bytesDone)) of \(Format.bytes(s.bytesTotal))" }
        if s.total > 0 { return "\(s.done.formatted()) of \(s.total.formatted())" }
        return s.done > 0 ? "\(s.done.formatted()) found" : ""
    }
}

// MARK: Shared bits

/// Loads a catalogue thumbnail off the main thread, with a small memory cache.
struct Thumbnail: View {
    let file: FileRecord
    var cornerRadius: CGFloat = 6

    @State private var image: NSImage?
    private static let cache = NSCache<NSNumber, NSImage>()

    var body: some View {
        ZStack {
            if let image {
                Image(nsImage: image).resizable().aspectRatio(contentMode: .fit)
            } else {
                RoundedRectangle(cornerRadius: cornerRadius).fill(.quaternary)
                    .overlay(Image(systemName: file.thumbnailFailed ? "eye.slash" : file.kind.symbol)
                        .font(.title).foregroundStyle(.secondary))
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius))
        .task(id: file.id) {
            if let cached = Self.cache.object(forKey: NSNumber(value: file.id)) { image = cached; return }
            guard let url = file.thumbnailURL else { image = nil; return }
            let loaded = await Task.detached(priority: .userInitiated) { NSImage(contentsOf: url) }.value
            if let loaded { Self.cache.setObject(loaded, forKey: NSNumber(value: file.id)) }
            image = loaded
        }
    }
}

struct EmptyState: View {
    let symbol: String
    let title: String
    let message: String

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: symbol).font(.system(size: 42)).foregroundStyle(.tertiary)
            Text(title).font(.title3).fontWeight(.semibold)
            Text(message).foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 420)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding()
    }
}
