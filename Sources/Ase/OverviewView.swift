import SwiftUI

// MARK: Data

/// Everything the Overview screen shows, worked out in one go off the main thread.
struct CatalogueOverview {
    struct KindTotal: Identifiable { let kind: FileKind; let files: Int64; let bytes: Int64; var id: Int { kind.rawValue } }
    struct YearTotal: Identifiable { let year: Int; let files: Int64; let bytes: Int64; var id: Int { year } }
    struct CameraTotal: Identifiable { let name: String; let clips: Int64; let bytes: Int64; var id: String { name } }

    var files: Int64 = 0
    var folders: Int64 = 0
    var bytes: Int64 = 0
    var videoClips: Int64 = 0
    var videoSeconds: Double = 0
    var kinds: [KindTotal] = []
    var years: [YearTotal] = []
    var cameras: [CameraTotal] = []
    /// Files with a fingerprint, and how many of those also exist on another drive.
    var fingerprinted: Int64 = 0
    var onTwoDrives: Int64 = 0
    var onTwoDrivesBytes: Int64 = 0
    var onlyOneCopyBytes: Int64 = 0
    var thumbnailsFailed: Int64 = 0
    var clients: [(client: String, files: Int64, bytes: Int64)] = []
}

extension Catalog {
    func overview() -> CatalogueOverview {
        var o = CatalogueOverview()
        if let row = db.query("""
            SELECT SUM(is_dir = 0) AS files, SUM(is_dir = 1) AS folders,
                   SUM(CASE WHEN is_dir = 0 THEN size ELSE 0 END) AS bytes,
                   SUM(kind = 2 AND is_dir = 0) AS clips, SUM(CASE WHEN kind = 2 THEN duration ELSE 0 END) AS secs,
                   SUM(is_dir = 0 AND fingerprint IS NOT NULL) AS fp, SUM(thumb = 2) AS failed
            FROM files
            """).first {
            o.files = row.int("files"); o.folders = row.int("folders"); o.bytes = row.int("bytes")
            o.videoClips = row.int("clips"); o.videoSeconds = row.double("secs")
            o.fingerprinted = row.int("fp"); o.thumbnailsFailed = row.int("failed")
        }
        o.kinds = db.query("""
            SELECT kind, COUNT(*) AS n, SUM(size) AS bytes FROM files WHERE is_dir = 0 GROUP BY kind ORDER BY bytes DESC
            """).compactMap { row in
            FileKind(rawValue: Int(row.int("kind"))).map { CatalogueOverview.KindTotal(kind: $0, files: row.int("n"), bytes: row.int("bytes")) }
        }
        o.years = db.query("""
            SELECT CAST(strftime('%Y', COALESCE(taken, modified), 'unixepoch') AS INTEGER) AS year,
                   COUNT(*) AS n, SUM(size) AS bytes
            FROM files WHERE is_dir = 0 AND COALESCE(taken, modified) > 0
            GROUP BY year ORDER BY year
            """).map { CatalogueOverview.YearTotal(year: Int($0.int("year")), files: $0.int("n"), bytes: $0.int("bytes")) }
            .filter { $0.year >= 1990 && $0.year <= Calendar.current.component(.year, from: Date()) }
        o.cameras = db.query("""
            SELECT camera, COUNT(*) AS n, SUM(size) AS bytes FROM files
            WHERE is_dir = 0 AND camera IS NOT NULL AND camera != '' GROUP BY camera ORDER BY bytes DESC LIMIT 6
            """).map { CatalogueOverview.CameraTotal(name: $0.string("camera"), clips: $0.int("n"), bytes: $0.int("bytes")) }
        // A file counts as "on two drives" when the same fingerprint is on a different drive.
        if let row = db.query("""
            SELECT COUNT(*) AS n, SUM(size) AS bytes FROM files f
            WHERE f.is_dir = 0 AND f.fingerprint IS NOT NULL AND EXISTS
                  (SELECT 1 FROM files g WHERE g.fingerprint = f.fingerprint AND g.drive_id != f.drive_id)
            """).first {
            o.onTwoDrives = row.int("n"); o.onTwoDrivesBytes = row.int("bytes")
        }
        if let row = db.query("""
            SELECT SUM(size) AS bytes FROM files WHERE is_dir = 0 AND fingerprint IS NOT NULL
            """).first {
            o.onlyOneCopyBytes = max(0, row.int("bytes") - o.onTwoDrivesBytes)
        }
        o.clients = clientTotals()
        return o
    }
}

// MARK: Screen

struct OverviewView: View {
    @EnvironmentObject var model: AppModel
    @State private var data: CatalogueOverview?

    var body: some View {
        ScrollView {
            if let data {
                content(data)
                    .padding(28)
                    .frame(maxWidth: 1100)
                    .frame(maxWidth: .infinity)
            } else {
                ProgressView().padding(80)
            }
        }
        .navigationTitle("Overview")
        .task(id: model.catalogueVersion) {
            let catalog = model.catalog
            data = await Task.detached { catalog.overview() }.value
        }
    }

    @ViewBuilder
    private func content(_ o: CatalogueOverview) -> some View {
        VStack(alignment: .leading, spacing: 22) {
            // Headline numbers.
            HStack(spacing: 14) {
                BigStat(value: Format.bytes(o.bytes), label: "catalogued", symbol: "internaldrive", tint: .indigo)
                BigStat(value: o.files.formatted(), label: o.files == 1 ? "file" : "files", symbol: "doc.on.doc", tint: .cyan)
                BigStat(value: model.drives.count.formatted(), label: model.drives.count == 1 ? "drive" : "drives",
                        symbol: "externaldrive", tint: .purple)
                if o.videoSeconds >= 60 {
                    BigStat(value: Format.hours(o.videoSeconds), label: "of footage · \(o.videoClips.formatted()) clips",
                            symbol: "film", tint: .pink)
                } else {
                    BigStat(value: o.videoClips.formatted(), label: o.videoClips == 1 ? "video clip" : "video clips",
                            symbol: "film", tint: .pink)
                }
            }

            HStack(alignment: .top, spacing: 14) {
                Panel("By type") {
                    let biggest = o.kinds.map(\.bytes).max() ?? 1
                    ForEach(o.kinds) { k in
                        BarRow(symbol: k.kind.symbol, title: k.kind.title,
                               detail: "\(k.files.formatted()) · \(Format.bytes(k.bytes))",
                               fraction: Double(k.bytes) / Double(max(biggest, 1)), tint: .cyan)
                    }
                }
                Panel("Backed up on two drives") {
                    if o.fingerprinted == 0 {
                        Text("Add fingerprints to your drives (Scan ▸ Hashes) and Ase will show how much is stored on more than one drive.")
                            .font(.callout).foregroundStyle(.secondary)
                    } else {
                        let safe = Double(o.onTwoDrivesBytes) / Double(max(o.onTwoDrivesBytes + o.onlyOneCopyBytes, 1))
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text(safe > 0 && safe < 0.01 ? "<1%" : safe.formatted(.percent.precision(.fractionLength(0))))
                                .font(.system(size: 40, weight: .semibold, design: .rounded))
                            Text("of fingerprinted data").foregroundStyle(.secondary)
                        }
                        ProgressView(value: safe).tint(.green)
                        Label("\(Format.bytes(o.onTwoDrivesBytes)) on two or more drives", systemImage: "checkmark.shield")
                            .foregroundStyle(.green)
                        Label("\(Format.bytes(o.onlyOneCopyBytes)) on one drive only", systemImage: "exclamationmark.shield")
                            .foregroundStyle(o.onlyOneCopyBytes > 0 ? .orange : .secondary)
                        if o.fingerprinted < o.files {
                            Text("\((o.files - o.fingerprinted).formatted()) files have no fingerprint yet, so aren't counted.")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }

            Panel("Drives") {
                let biggest = model.drives.map(\.totalBytes).max() ?? 1
                ForEach(model.drives.sorted { $0.totalBytes > $1.totalBytes }) { drive in
                    Button { model.selection = .drive(drive.id) } label: {
                        BarRow(symbol: model.isConnected(drive) ? "externaldrive.fill.badge.checkmark" : "externaldrive",
                               title: drive.displayName,
                               detail: [Format.bytes(drive.totalBytes), "\(drive.fileCount.formatted()) files",
                                        drive.location.isEmpty ? nil : drive.location].compactMap { $0 }.joined(separator: " · "),
                               fraction: Double(drive.totalBytes) / Double(max(biggest, 1)),
                               tint: model.isConnected(drive) ? .green : .purple)
                    }
                    .buttonStyle(.plain)
                }
            }

            HStack(alignment: .top, spacing: 14) {
                if !o.years.isEmpty {
                    Panel("By year") {
                        YearChart(years: o.years)
                    }
                }
                if !o.cameras.isEmpty {
                    Panel("Cameras") {
                        let biggest = o.cameras.map(\.bytes).max() ?? 1
                        ForEach(o.cameras) { c in
                            BarRow(symbol: "camera", title: c.name,
                                   detail: "\(c.clips.formatted()) files · \(Format.bytes(c.bytes))",
                                   fraction: Double(c.bytes) / Double(max(biggest, 1)), tint: .pink)
                        }
                    }
                }
            }

            if !o.clients.isEmpty {
                Panel("By client") {
                    let biggest = o.clients.map(\.bytes).max() ?? 1
                    ForEach(o.clients.prefix(12), id: \.client) { c in
                        Button {
                            if let id = model.clients.first(where: { $0.name == c.client })?.id {
                                model.filter = SearchFilter(clientID: id, sort: .drive)
                                model.selection = .search
                            }
                        } label: {
                            BarRow(symbol: "person.crop.square", title: c.client,
                                   detail: "\(c.files.formatted()) files · \(Format.bytes(c.bytes))",
                                   fraction: Double(c.bytes) / Double(max(biggest, 1)), tint: .purple)
                        }
                        .buttonStyle(.plain)
                    }
                    if o.clients.count > 12 {
                        Text("and \(o.clients.count - 12) more").font(.caption).foregroundStyle(.secondary)
                    }
                }
            }

            if o.thumbnailsFailed > 0 {
                Button {
                    model.filter = SearchFilter(thumbnail: .failed, sort: .drive)
                    model.showGrid = false
                    model.selection = .search
                } label: {
                    Label("\(o.thumbnailsFailed.formatted()) files couldn't get a thumbnail. Show them",
                          systemImage: "exclamationmark.triangle.fill")
                }
                .buttonStyle(.link)
            }
        }
    }
}

private struct BigStat: View {
    let value: String
    let label: String
    let symbol: String
    let tint: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Image(systemName: symbol).font(.title2).foregroundStyle(tint)
            Text(value)
                .font(.system(size: 34, weight: .semibold, design: .rounded))
                .lineLimit(1).minimumScaleFactor(0.6)
            Text(label).foregroundStyle(.secondary).lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(18)
        .background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: 14))
    }
}

private struct Panel<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content
    init(_ title: String, @ViewBuilder content: () -> Content) { self.title = title; self.content = content() }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.headline)
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(18)
        .background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: 14))
    }
}

private struct BarRow: View {
    let symbol: String
    let title: String
    let detail: String
    let fraction: Double
    let tint: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Label(title, systemImage: symbol).lineLimit(1)
                Spacer()
                Text(detail).font(.caption).foregroundStyle(.secondary).monospacedDigit().lineLimit(1)
            }
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(.quaternary)
                    Capsule().fill(tint.gradient).frame(width: max(4, geo.size.width * fraction))
                }
            }
            .frame(height: 6)
        }
        .contentShape(Rectangle())
    }
}

private struct YearChart: View {
    let years: [CatalogueOverview.YearTotal]

    var body: some View {
        let biggest = Double(years.map(\.bytes).max() ?? 1)
        HStack(alignment: .bottom, spacing: 6) {
            ForEach(years.suffix(12)) { y in
                VStack(spacing: 4) {
                    Text(Format.bytes(y.bytes)).font(.system(size: 9)).foregroundStyle(.secondary).lineLimit(1)
                        .fixedSize()
                    RoundedRectangle(cornerRadius: 4)
                        .fill(Color.indigo.gradient)
                        .frame(height: max(3, 110 * Double(y.bytes) / max(biggest, 1)))
                    Text(String(y.year)).font(.caption2).foregroundStyle(.secondary)
                }
                .frame(maxWidth: 60)
                .help("\(y.year): \(y.files.formatted()) files, \(Format.bytes(y.bytes))")
            }
        }
        .frame(height: 150, alignment: .bottom)
    }
}
