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
                             reconnected: model.reconnected.contains(drive.id),
                             progress: model.scan(for: drive.id)?.status.overall)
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
        .safeAreaInset(edge: .bottom) {
            VStack(spacing: 0) {
                ScanProgressCard()
                CatalogueTotals()
            }
        }
    }
}

struct DriveRow: View {
    let drive: Drive
    let connected: Bool
    let reconnected: Bool
    var progress: Double? = nil

    var body: some View {
        Label {
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 4) {
                    Text(drive.displayName).lineLimit(1)
                    if let progress {
                        Spacer(minLength: 2)
                        ProgressView(value: max(0.02, progress)).progressViewStyle(.circular).controlSize(.mini)
                            .help("Scanning: \(progress.formatted(.percent.precision(.fractionLength(0))))")
                    } else if reconnected {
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

// MARK: Scan progress

/// Bottom of the window: what the last scan did (progress itself is in the sidebar and the Dock).
struct ScanBar: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        if !model.isScanning, let message = model.lastScanMessage {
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
}

/// Bottom of the sidebar while scanning: overall progress, then one row per drive.
struct ScanProgressCard: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        if model.isScanning {
            VStack(alignment: .leading, spacing: 10) {
                if model.scans.count > 1 || !model.scanQueue.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text("Scanning \(model.scans.count) drive\(model.scans.count == 1 ? "" : "s")")
                                .fontWeight(.semibold)
                            Spacer()
                            Text((model.overallProgress ?? 0).formatted(.percent.precision(.fractionLength(0))))
                                .monospacedDigit().foregroundStyle(.secondary)
                        }
                        ProgressView(value: model.overallProgress ?? 0).tint(.indigo)
                        if !model.scanQueue.isEmpty {
                            Text("\(model.scanQueue.count) more waiting").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    Divider()
                }
                ForEach(model.scans) { scan in
                    ScanRow(scan: scan)
                }
            }
            .font(.callout)
            .padding(12)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.quaternary))
            .padding(.horizontal, 10)
            .padding(.bottom, 4)
        }
    }
}

private struct ScanRow: View {
    @EnvironmentObject var model: AppModel
    let scan: AppModel.ActiveScan

    var body: some View {
        let s = scan.status
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Button { model.selection = .drive(scan.driveID) } label: {
                    Text(scan.name).fontWeight(.medium).lineLimit(1)
                }
                .buttonStyle(.plain)
                Spacer()
                Text(s.overall.formatted(.percent.precision(.fractionLength(0))))
                    .monospacedDigit().foregroundStyle(.secondary)
                Button { model.cancelScan(driveID: scan.driveID) } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("Stop scanning \(scan.name). What's done so far is kept.")
            }
            if s.fraction == nil {
                ProgressView().progressViewStyle(.linear)
            } else {
                ProgressView(value: s.overall)
            }
            Text(s.steps > 1 && s.step > 0 ? "\(s.phase) · step \(s.step) of \(s.steps)" : s.phase)
                .font(.caption).lineLimit(1)
            let numbers = counts(s)
            if !numbers.isEmpty {
                Text(numbers).font(.caption).foregroundStyle(.secondary).monospacedDigit().lineLimit(1)
            }
        }
        .help(s.detail)
    }

    private func counts(_ s: ScanStatus) -> String {
        var parts: [String] = []
        if s.bytesTotal > 0 {
            parts.append("\(Format.bytes(s.bytesDone)) of \(Format.bytes(s.bytesTotal))")
        } else if s.total > 0 {
            parts.append("\(s.done.formatted()) of \(s.total.formatted())")
        } else if s.done > 0 {
            parts.append("\(s.done.formatted()) found")
        }
        if let left = s.remaining { parts.append(left) }
        return parts.joined(separator: " · ")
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
