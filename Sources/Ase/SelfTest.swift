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
        let driveID = catalog.addOrUpdateDrive(volume: volume)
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
            let id = catalog.addOrUpdateDrive(volume: volume)
            catalog.updateDriveDetails(id: id, label: item.label, location: item.location, notes: item.notes)
            try await Scanner(volume: volume, driveID: id, options: item.options) { _ in }.run()
            let when = Date().addingTimeInterval(-item.daysAgo * 86400)
            catalog.db.execute("UPDATE drives SET last_seen = ?, last_scanned = ?, added_at = ? WHERE id = ?",
                               when, when, when.addingTimeInterval(-90 * 86400), id)
            print("Catalogued \(item.label)")
        }
    }
}
