import AppKit
import Foundation

/// Headless checks, run with: Ase --selftest <folder>  (set ASE_DATA_DIR to a throwaway folder).
/// Catalogues the folder as a pretend drive with every scan option, prints what it found, then
/// card-checks the same folder against the catalogue under a second pretend drive id.
enum SelfTest {
    static func runIfRequested() {
        let args = CommandLine.arguments
        if let i = args.firstIndex(of: "--make-demo-catalogue"), i + 1 < args.count {
            runBlocking { try await makeDemo(URL(fileURLWithPath: args[i + 1])) }
        }
        guard let i = args.firstIndex(of: "--selftest"), i + 1 < args.count else { return }
        let folder = URL(fileURLWithPath: args[i + 1])
        runBlocking { try await run(folder) }
    }

    private static func runBlocking(_ body: @escaping () async throws -> Void) {
        Media.registerProDecoders()
        print("BRAW SDK loaded: \(BRAW.isAvailable); ffmpeg: \(ExternalTools.ffmpeg?.path ?? "none")")
        let semaphore = DispatchSemaphore(value: 0)
        Task.detached {
            do {
                try await body()
            } catch {
                print("FAILED: \(error)")
            }
            semaphore.signal()
        }
        semaphore.wait()
        exit(0)
    }

    static func run(_ folder: URL) async throws {
        let catalog = try Catalog()
        let volume = MountedVolume(testFolder: folder, id: "selftest-\(folder.path)")
        let driveID = catalog.addOrUpdateDrive(volume: volume)!
        let options = ScanOptions(mediaInfo: true, thumbnails: true, fingerprints: true, fullHashes: true)
        let started = Date()
        var phases: [String] = []
        let scanner = try Scanner(volume: volume, driveID: driveID, options: options) { status in
            if phases.last != status.phase { phases.append(status.phase) }
        }
        try await scanner.run()
        print(String(format: "Scan took %.1fs; phases: %@", Date().timeIntervalSince(started), phases.joined(separator: " → ")))
        let cov = catalog.coverage(driveID: driveID)
        print("files \(cov.files) folders \(cov.folders) bytes \(cov.bytes) info \(cov.mediaInfoDone)/\(cov.media) thumbs \(cov.thumbnailsMade)/\(cov.thumbnailable) fp \(cov.fingerprinted) full \(cov.fullHashed)")
        for row in catalog.db.query("SELECT * FROM files WHERE drive_id = ? ORDER BY path", driveID) {
            let f = FileRecord(row: row)
            let dims = f.width.map { "\($0)x\(f.height ?? 0)" } ?? "-"
            print("  \(f.isFolder ? "[dir]" : "     ") \(f.path)  \(f.kind.title) \(f.size)B \(dims) dur=\(f.duration.map { String(format: "%.1f", $0) } ?? "-") fps=\(f.fps.map { String(format: "%.2f", $0) } ?? "-") codec=\(f.codec ?? "-") cam=\(f.camera ?? "-") thumb=\(f.hasThumbnail) hash=\(f.fullHash?.prefix(8) ?? "-")")
        }
        let search = catalog.search(SearchFilter(text: "sam"))
        print("search 'sam': \(search.total) → \(search.results.map(\.name))")
        let search2 = catalog.search(SearchFilter(text: "clip braw"))
        print("search 'clip braw': \(search2.total)")

        // Rescan: nothing changed, so nothing should be redone.
        let rescanStart = Date()
        try await Scanner(volume: volume, driveID: driveID, options: options) { _ in }.run()
        print(String(format: "Rescan took %.2fs", Date().timeIntervalSince(rescanStart)))

        // Thumbnails-only scan: forget one thumbnail, then only that one should be redone.
        for row in catalog.db.query("SELECT name, thumb_error FROM files WHERE drive_id = ? AND thumb = 2", driveID) {
            print("no thumbnail: \(row.string("name")) — \(row.string("thumb_error"))")
        }
        catalog.db.execute("UPDATE files SET thumb = 0 WHERE id = (SELECT id FROM files WHERE drive_id = ? AND thumb = 1 LIMIT 1)", driveID)
        var totals: [Int64] = []
        let thumbsOnly = ScanOptions(updateList: false, mediaInfo: true, thumbnails: true)
        try await Scanner(volume: volume, driveID: driveID, options: thumbsOnly) { status in
            if status.phase == "Making thumbnails" { totals.append(status.total) }
        }.run()
        print("thumbnails-only scan redid \(totals.last ?? 0) file(s)")
        var retryTotals: [Int64] = []
        var retry = thumbsOnly
        retry.retryFailedThumbnails = true
        try await Scanner(volume: volume, driveID: driveID, options: retry) { status in
            if status.phase == "Making thumbnails" { retryTotals.append(status.total) }
        }.run()
        print("retry scan redid \(retryTotals.last ?? 0) file(s)")
        let failed = catalog.search(SearchFilter(thumbnail: .failed))
        print("filter 'couldn't make thumbnail': \(failed.results.map(\.name))")

        let items = try CardChecker(folder: folder, fullVerify: true).run { _, _, _ in }
        let summary = CardChecker.summary(items)
        print("card check: " + MatchLevel.allCases.map { "\($0.title)=\(summary.counts[$0] ?? 0)" }.joined(separator: " "))
    }

    /// Catalogues each subfolder of `drives` (made by scripts/make-demo.sh) as a pretend drive.
    static func makeDemo(_ drives: URL) async throws {
        let catalog = try Catalog()
        let demo: [(folder: String, label: String, location: String, notes: String, options: ScanOptions, daysAgo: Double)] = [
            ("ARCHIVE_01", "Archive 01 · Clients", "Office, shelf B (top)", "Client projects 2025. Harbour Coffee, Kestrel Brewing, Northside Physio.",
             ScanOptions(mediaInfo: true, thumbnails: true, fingerprints: true), 3),
            ("SHOOT_SSD_2", "Shoot SSD 2", "Camera bag", "Samsung T7 2 TB. Offload drive for shoots.",
             ScanOptions(mediaInfo: true, thumbnails: true, fingerprints: true, fullHashes: true), 0.2),
            ("WULFE_OLD_PROJECTS", "Old Projects 2023–24", "Storage cupboard", "",
             ScanOptions(mediaInfo: true, thumbnails: true), 41),
        ]
        for item in demo {
            let volume = MountedVolume(testFolder: drives.appendingPathComponent(item.folder), id: "demo-\(item.folder)")
            let id = catalog.addOrUpdateDrive(volume: volume)!
            catalog.updateDriveDetails(id: id, label: item.label, location: item.location, notes: item.notes)
            try await Scanner(volume: volume, driveID: id, options: item.options) { _ in }.run()
            let when = Date().addingTimeInterval(-item.daysAgo * 86400)
            catalog.db.execute("UPDATE drives SET last_seen = ?, last_scanned = ?, added_at = ? WHERE id = ?",
                               when, when, when.addingTimeInterval(-90 * 86400), id)
            print("Catalogued \(item.label)")
        }
        // A few client tags, as if imported from ClickUp.
        let tags = """
        client,drive,folder,client_id,source
        Harbour Coffee,Archive 01 · Clients,Clients/Harbour Coffee,,clickup
        Harbour Coffee,Shoot SSD 2,2025-06-12 Harbour Coffee,,clickup
        Kestrel Brewing,Archive 01 · Clients,Clients/Kestrel Brewing,,clickup
        Kestrel Brewing,Old Projects 2023–24,2024/Kestrel Brewing,,clickup
        Northside Physio,Archive 01 · Clients,Clients/Northside Physio,,clickup
        Riverbend Dental,Old Projects 2023–24,2023/Riverbend Dental,,clickup
        Summit Church,Shoot SSD 2,2025-11-03 Summit Church Christmas,,clickup
        """
        print(try catalog.importClientTagsCSV(tags, replace: true).summary)
    }
}

/// Search timing on a large made-up catalogue: Ase --bench <files>  (set ASE_DATA_DIR to a throwaway folder).
enum Bench {
    static func runIfRequested() {
        let args = CommandLine.arguments
        guard let i = args.firstIndex(of: "--bench"), i + 1 < args.count, let count = Int(args[i + 1]) else { return }
        let catalog = try! Catalog()
        if catalog.totals().files < Int64(count) {
            let start = Date()
            let words = ["Harbour", "Kestrel", "Summit", "Riverbend", "Northside", "Coffee", "Brewing", "Church",
                         "Interview", "Broll", "Drone", "Social", "Final", "Edit", "Export", "Selects", "Audio", "Stills"]
            let exts = ["mov", "mp4", "braw", "jpg", "cr3", "wav", "pdf", "psd", "mxf", "drp"]
            catalog.db.script("BEGIN")
            for d in 0..<20 {
                catalog.db.execute("INSERT INTO drives(volume_id, name, added_at) VALUES (?, ?, ?)", "bench-\(d)", "Bench \(d)", Date())
            }
            let insert = catalog.db.statement("""
                INSERT INTO files(drive_id, path, parent, name, ext, kind, size, modified) VALUES (?, ?, ?, ?, ?, ?, ?, ?)
                """)!
            var rng = SystemRandomNumberGenerator()
            for n in 0..<count {
                let ext = exts[n % exts.count]
                let folder = "Clients/\(words[Int.random(in: 0..<6, using: &rng)]) \(words[Int.random(in: 5..<12, using: &rng)])/\(2019 + n % 7)/\(words[Int.random(in: 8..<18, using: &rng)])"
                let name = "\(["A", "B", "C"][n % 3])\(String(format: "%03d", n % 997))_C\(String(format: "%04d", n % 9973))_\(words[n % words.count]).\(ext)"
                insert.run(Int64(n % 20) + 1, "\(folder)/\(n)/\(name)", "\(folder)/\(n)", name, ext,
                           FileKind.of(extension: ext).rawValue, Int64.random(in: 1_000...50_000_000_000, using: &rng), Date())
            }
            catalog.db.script("COMMIT")
            print(String(format: "Inserted %d files in %.1fs", count, Date().timeIntervalSince(start)))
        }
        for text in ["harbour", "kestrel interview", "C0042", "A001_C0042", "summit drone 2023", "mov", "zz", "nothingmatches"] {
            for kind in [FileKind?.none, .video] {
                let start = Date()
                let r = catalog.search(SearchFilter(text: text, kind: kind))
                print(String(format: "%-22@ %-6@ %8d matches  %6.0f ms", text as NSString, (kind?.title ?? "all") as NSString,
                             r.total, Date().timeIntervalSince(start) * 1000))
            }
        }
        exit(0)
    }
}


/// Ase --export-catalogue <file> [--no-thumbnails] / --import-catalogue <file>  (for testing; uses ASE_DATA_DIR).
enum TransferCLI {
    static func runIfRequested() {
        let args = CommandLine.arguments
        if let i = args.firstIndex(of: "--export-catalogue"), i + 1 < args.count {
            let catalog = try! Catalog()
            do {
                let r = try CatalogTransfer.export(catalog, to: URL(fileURLWithPath: args[i + 1]),
                                                   includeThumbnails: !args.contains("--no-thumbnails")) { print($0) }
                print("Exported \(r.drives) drives, \(r.files) files")
            } catch { print("Export failed: \(error.localizedDescription)") }
            exit(0)
        }
        if let i = args.firstIndex(of: "--import-client-tags"), i + 1 < args.count {
            let catalog = try! Catalog()
            do {
                let text = try String(contentsOf: URL(fileURLWithPath: args[i + 1]), encoding: .utf8)
                print(try catalog.importClientTagsCSV(text, replace: args.contains("--replace")).summary)
            } catch { print("Import failed: \(error.localizedDescription)") }
            for c in catalog.clients() {
                let n = catalog.search(SearchFilter(clientID: c.id, includeFolders: false)).total
                print("client \(c.name): \(c.folders) folders tagged, \(n) files found by filter")
            }
            for t in catalog.clientTotals() { print("total \(t.client): \(t.files) files \(Format.bytes(t.bytes))") }
            print("--- tags csv\n" + catalog.exportClientTagsCSV())
            print("--- folders csv (first lines)\n" + catalog.exportFolderListCSV(depth: 2).split(separator: "\n").prefix(6).joined(separator: "\n"))
            exit(0)
        }
        if let i = args.firstIndex(of: "--import-catalogue"), i + 1 < args.count {
            let catalog = try! Catalog()
            do {
                let r = try CatalogTransfer.importCatalogue(from: URL(fileURLWithPath: args[i + 1]), into: catalog) { print($0) }
                print(r.summary)
                let thumbs = catalog.db.query("SELECT drive_id, id FROM files WHERE thumb = 1")
                let present = thumbs.filter {
                    FileManager.default.fileExists(atPath: AppPaths.thumbnail(drive: $0.int("drive_id"), file: $0.int("id")).path)
                }.count
                print("thumbnails on disk for thumb=1 rows: \(present)/\(thumbs.count)")
                for t in ["harbour", "clip braw", "kestrel"] {
                    print("search '\(t)': \(catalog.search(SearchFilter(text: t)).total)")
                }
            } catch { print("Import failed: \(error.localizedDescription)") }
            exit(0)
        }
    }
}


/// Ase --dock-preview <png> <progress>: draws the Dock icon with a progress bar, for checking how it looks.
enum DockPreview {
    static func runIfRequested() {
        let args = CommandLine.arguments
        guard let i = args.firstIndex(of: "--dock-preview"), i + 2 < args.count else { return }
        _ = NSApplication.shared
        NSApp.applicationIconImage = NSImage(contentsOf: Bundle.main.url(forResource: "AppIcon", withExtension: "icns")
                                             ?? URL(fileURLWithPath: "Resources/AppIcon.icns"))
        let view = DockProgressView(frame: NSRect(x: 0, y: 0, width: 256, height: 256))
        view.progress = Double(args[i + 2]) ?? 0.4
        let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
        view.cacheDisplay(in: view.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: args[i + 1]))
        exit(0)
    }
}
