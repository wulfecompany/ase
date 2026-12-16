import Foundation

/// Moving a catalogue between Macs: export everything to one `.asecatalog` file (a zip holding a copy of the
/// database, a small manifest and, optionally, the thumbnails), and import one by merging it drive by drive.
enum CatalogTransfer {
    static let fileExtension = "asecatalog"

    struct ExportResult { let drives: Int; let files: Int64; let bytes: Int64 }

    struct ImportResult {
        var added: [String] = []
        var updated: [String] = []
        /// Drives this Mac already had a newer (or equally new) scan of, so they were left alone.
        var kept: [String] = []
        var files: Int64 = 0
        var thumbnails = 0
        var clientTags = 0

        var summary: String {
            var parts: [String] = []
            if !added.isEmpty { parts.append("Added \(added.count) drive\(added.count == 1 ? "" : "s")") }
            if !updated.isEmpty { parts.append("updated \(updated.count)") }
            if !kept.isEmpty {
                parts.append("kept this Mac's newer copy of \(kept.count) (\(kept.joined(separator: ", ")))")
            }
            if parts.isEmpty { return clientTags > 0 ? "\(clientTags.formatted()) new client tags." : "Nothing to import." }
            var text = parts.joined(separator: ", ")
            text = text.prefix(1).uppercased() + text.dropFirst()
            text += ". \(files.formatted()) files, \(thumbnails.formatted()) thumbnails."
            if clientTags > 0 { text += " \(clientTags.formatted()) new client tags." }
            return text
        }
    }

    enum TransferError: LocalizedError {
        case failed(String)
        var errorDescription: String? { if case .failed(let m) = self { return m }; return nil }
    }

    // MARK: Export

    static func export(_ catalog: Catalog, to destination: URL, includeThumbnails: Bool,
                       progress: @escaping (String) -> Void) throws -> ExportResult {
        let fm = FileManager.default
        let work = fm.temporaryDirectory.appendingPathComponent("ase-export-\(UUID().uuidString)", isDirectory: true)
        let bundle = work.appendingPathComponent("Ase Catalogue", isDirectory: true)
        try fm.createDirectory(at: bundle, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: work) }

        progress("Copying the catalogue…")
        // VACUUM INTO makes a clean, self-contained copy even while the app is using the database.
        let dbCopy = bundle.appendingPathComponent("catalogue.sqlite")
        guard catalog.db.execute("VACUUM INTO ?", dbCopy.path) else {
            throw TransferError.failed("Couldn't copy the catalogue database.")
        }
        let drives = catalog.drives()
        let totals = catalog.totals()
        let manifest: [String: Any] = [
            "format": 1,
            "app": Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "dev",
            "exported": ISO8601DateFormatter().string(from: Date()),
            "drives": drives.map(\.displayName),
            "files": totals.files,
            "thumbnails": includeThumbnails,
        ]
        try JSONSerialization.data(withJSONObject: manifest, options: [.prettyPrinted, .sortedKeys])
            .write(to: bundle.appendingPathComponent("manifest.json"))

        if includeThumbnails, fm.fileExists(atPath: AppPaths.thumbnails.path) {
            progress("Copying thumbnails…")
            try fm.copyItem(at: AppPaths.thumbnails, to: bundle.appendingPathComponent("Thumbnails"))
        }

        progress("Packing it into one file…")
        try? fm.removeItem(at: destination)
        // Thumbnails are already JPEGs, so compressing again only costs time.
        let result = ExternalTools.runStatus(URL(fileURLWithPath: "/usr/bin/ditto"),
                                             ["-c", "-k", "--zlibCompressionLevel", "1", "--keepParent",
                                              bundle.path, destination.path], timeout: 6 * 3600)
        guard result == 0, fm.fileExists(atPath: destination.path) else {
            throw TransferError.failed("Couldn't write \(destination.lastPathComponent).")
        }
        return ExportResult(drives: drives.count, files: totals.files, bytes: totals.bytes)
    }

    // MARK: Import

    static func importCatalogue(from source: URL, into catalog: Catalog,
                                progress: @escaping (String) -> Void) throws -> ImportResult {
        let fm = FileManager.default
        let work = fm.temporaryDirectory.appendingPathComponent("ase-import-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: work) }

        progress("Unpacking…")
        let status = ExternalTools.runStatus(URL(fileURLWithPath: "/usr/bin/ditto"),
                                             ["-x", "-k", source.path, work.path], timeout: 6 * 3600)
        guard status == 0,
              let bundle = (try? fm.contentsOfDirectory(at: work, includingPropertiesForKeys: nil))?
                .first(where: { fm.fileExists(atPath: $0.appendingPathComponent("catalogue.sqlite").path) })
        else { throw TransferError.failed("This doesn't look like an Ase catalogue file.") }

        // Bring the imported copy up to this version's layout first, so the columns line up.
        let importedURL = bundle.appendingPathComponent("catalogue.sqlite")
        do { _ = try Catalog(url: importedURL) } catch {
            throw TransferError.failed("The catalogue in this file couldn't be opened.")
        }
        let importedThumbs = bundle.appendingPathComponent("Thumbnails", isDirectory: true)

        let db = catalog.db
        var result = ImportResult()
        try db.locked {
            guard db.execute("ATTACH DATABASE ? AS src", importedURL.path) else {
                throw TransferError.failed("The catalogue in this file couldn't be opened.")
            }
            defer { db.script("DETACH DATABASE src") }

            let driveColumns = columns("drives", db).filter { $0 != "id" && $0 != "volume_id" }
            let fileColumns = columns("files", db).filter { $0 != "id" && $0 != "drive_id" }
            let fileList = fileColumns.joined(separator: ", ")

            for drive in db.query("SELECT * FROM src.drives ORDER BY id") {
                let srcID = drive.int("id")
                let volumeID = drive.string("volume_id")
                let name = drive.string("label").isEmpty ? drive.string("name") : drive.string("label")
                progress("Importing \(name)…")

                let local = db.query("SELECT id, last_scanned FROM main.drives WHERE volume_id = ?", volumeID).first
                if let local, (local.optDouble("last_scanned") ?? 0) >= (drive.optDouble("last_scanned") ?? 0) {
                    result.kept.append(name)
                    continue
                }

                db.script("BEGIN")
                let driveID: Int64
                if let local {
                    driveID = local.int("id")
                    db.execute("DELETE FROM main.files WHERE drive_id = ?", driveID)
                    let sets = driveColumns.map { "\($0) = (SELECT \($0) FROM src.drives WHERE id = ?)" }
                        .joined(separator: ", ")
                    guard db.execute("UPDATE main.drives SET \(sets) WHERE id = ?",
                                     arguments: Array(repeating: srcID as Any?, count: driveColumns.count) + [driveID])
                    else {
                        db.script("ROLLBACK")
                        throw TransferError.failed("Couldn't update \(name).")
                    }
                    try? fm.removeItem(at: AppPaths.thumbnails.appendingPathComponent("\(driveID)"))
                    result.updated.append(name)
                } else {
                    let list = driveColumns.joined(separator: ", ")
                    guard db.execute("INSERT INTO main.drives(volume_id, \(list)) SELECT volume_id, \(list) FROM src.drives WHERE id = ?",
                                     srcID),
                          let newID = db.query("SELECT id FROM main.drives WHERE volume_id = ?", volumeID).first?.int("id")
                    else {
                        db.script("ROLLBACK")
                        throw TransferError.failed("Couldn't add \(name).")
                    }
                    driveID = newID
                    // Drive ids can be reused after a drive is removed: never inherit its old thumbnails.
                    try? fm.removeItem(at: AppPaths.thumbnails.appendingPathComponent("\(driveID)"))
                    result.added.append(name)
                }

                // New ids are numbered in the same order as the old ones, so thumbnails can follow them.
                let base = db.query("SELECT COALESCE(MAX(id), 0) AS m FROM main.files").first?.int("m") ?? 0
                let ok = db.execute("""
                    INSERT INTO main.files(id, drive_id, \(fileList))
                    SELECT ? + ROW_NUMBER() OVER (ORDER BY id), ?, \(fileList) FROM src.files WHERE drive_id = ?
                    """, base, driveID, srcID)
                guard ok else {
                    db.script("ROLLBACK")
                    throw TransferError.failed("Couldn't import the files of \(name).")
                }
                result.files += db.query("SELECT COUNT(*) AS n FROM main.files WHERE drive_id = ? AND is_dir = 0",
                                         driveID).first?.int("n") ?? 0

                // Thumbnails: move each one to its new id, or mark it as not made yet if it's missing.
                let withThumbs = db.query("""
                    SELECT id, ROW_NUMBER() OVER (ORDER BY id) AS rank, thumb FROM src.files WHERE drive_id = ?
                    """, srcID).filter { $0.int("thumb") == 1 }
                var missing: [Int64] = []
                for row in withThumbs {
                    let oldID = row.int("id"), newID = base + row.int("rank")
                    let from = importedThumbs.appendingPathComponent(
                        "\(srcID)/\(String(format: "%02x", oldID % 256))/\(oldID).jpg")
                    let to = AppPaths.thumbnail(drive: driveID, file: newID)
                    try? fm.createDirectory(at: to.deletingLastPathComponent(), withIntermediateDirectories: true)
                    if (try? fm.moveItem(at: from, to: to)) != nil {
                        result.thumbnails += 1
                    } else {
                        missing.append(newID)
                    }
                }
                if !missing.isEmpty {
                    let update = db.statement("UPDATE main.files SET thumb = 0 WHERE id = ?")
                    for id in missing { update?.run(id) }
                }
                db.script("COMMIT")
            }

            // Client tags are merged for every drive, even ones whose files were kept: tags may have been added
            // on the other Mac without rescanning. Tags are only ever added here, never removed.
            db.script("BEGIN")
            db.script("""
                INSERT OR IGNORE INTO main.clients(name, external_id, source)
                SELECT name, external_id, source FROM src.clients
                """)
            db.script("""
                UPDATE main.clients SET external_id = (SELECT s.external_id FROM src.clients s WHERE s.name = main.clients.name)
                WHERE external_id IS NULL
                """)
            db.script("""
                INSERT OR IGNORE INTO main.folder_clients(drive_id, path, client_id, source)
                SELECT md.id, fc.path, mc.id, fc.source FROM src.folder_clients fc
                JOIN src.drives sd ON sd.id = fc.drive_id JOIN main.drives md ON md.volume_id = sd.volume_id
                JOIN src.clients sc ON sc.id = fc.client_id JOIN main.clients mc ON mc.name = sc.name
                """)
            result.clientTags = db.changes
            db.script("COMMIT")
        }
        return result
    }

    private static func columns(_ table: String, _ db: Database) -> [String] {
        db.query("PRAGMA main.table_info(\(table))").map { $0.string("name") }
    }
}
