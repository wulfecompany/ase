import Foundation

/// What a scan should do beyond listing files. Listing (the quick scan) always runs.
struct ScanOptions: Equatable {
    /// Update the file list first (finds new, changed and deleted files). Off = only fill in what's missing.
    var updateList = true
    var mediaInfo = true
    var thumbnails = false
    var fingerprints = false
    var fullHashes = false
    /// Try thumbnails again for files that failed before (e.g. after installing ffmpeg).
    var retryFailedThumbnails = false
    /// Only this folder (path relative to the drive's top level); nil = the whole drive.
    var folder: String?

    var summary: String {
        var parts = updateList ? ["file list"] : []
        if mediaInfo { parts.append("media details") }
        if thumbnails { parts.append("thumbnails") }
        if fullHashes { parts.append("full hashes") } else if fingerprints { parts.append("fingerprints") }
        return parts.joined(separator: ", ")
    }
}

/// Live progress of a scan, shown in the window's bottom bar.
struct ScanStatus: Equatable {
    var driveName = ""
    var phase = ""
    var detail = ""
    var done: Int64 = 0
    var total: Int64 = 0
    var bytesDone: Int64 = 0
    var bytesTotal: Int64 = 0
    var started = Date()
    var phaseStarted = Date()
    /// Which stage of the scan this is (1-based) out of how many, for the overall progress.
    var step = 0
    var steps = 1

    var fraction: Double? {
        if bytesTotal > 0 { return min(1, Double(bytesDone) / Double(bytesTotal)) }
        if total > 0 { return min(1, Double(done) / Double(total)) }
        return nil
    }

    /// Progress through the whole scan, all stages together. The file-listing stage has no known total,
    /// so it counts as zero until it's done.
    var overall: Double {
        guard step > 0 else { return 0 }
        return min(1, (Double(step - 1) + (fraction ?? 0)) / Double(max(steps, 1)))
    }

    /// Rough time left in this phase, once there's enough to go on.
    var remaining: String? {
        guard let fraction, fraction > 0.02, fraction < 1 else { return nil }
        let elapsed = Date().timeIntervalSince(phaseStarted)
        guard elapsed > 5 else { return nil }
        let left = elapsed / fraction - elapsed
        let formatter = DateComponentsFormatter()
        formatter.allowedUnits = left > 3600 ? [.hour, .minute] : [.minute, .second]
        formatter.unitsStyle = .abbreviated
        formatter.maximumUnitCount = 2
        return formatter.string(from: left).map { "about \($0) left" }
    }
}

struct ScanError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

/// Scans one mounted drive into the catalogue. Runs off the main thread with its own database connection.
final class Scanner {
    let volume: MountedVolume
    let driveID: Int64
    let options: ScanOptions
    private let catalog: Catalog
    private let report: (ScanStatus) -> Void
    private var status = ScanStatus()
    private var lastReport = Date.distantPast
    private let lock = NSLock()
    private var _cancelled = false

    var isCancelled: Bool {
        lock.lock(); defer { lock.unlock() }
        return _cancelled
    }

    func cancel() {
        lock.lock(); _cancelled = true; lock.unlock()
    }

    init(volume: MountedVolume, driveID: Int64, options: ScanOptions, report: @escaping (ScanStatus) -> Void) throws {
        self.volume = volume
        self.driveID = driveID
        self.options = options
        self.report = report
        catalog = try Catalog()
        status.driveName = volume.name
        // Safety: the drive record must be this drive, or the scan could tidy away another drive's files.
        guard catalog.db.query("SELECT volume_id FROM drives WHERE id = ?", driveID).first?.string("volume_id")
                == volume.volumeID else {
            throw ScanError(message: "Couldn't match \(volume.name) to its catalogue entry. Nothing was changed.")
        }
    }

    /// Folder names never worth listing: caches and system folders. Hidden (dot) files are skipped too.
    static var skippedNames: Set<String> {
        let custom = UserDefaults.standard.string(forKey: "skippedFolders")
            ?? "CacheClip, node_modules, .Trashes, $RECYCLE.BIN, System Volume Information"
        return Set(custom.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty })
    }

    func run() async throws {
        Log.write("Scan started: \(volume.name) (\(options.summary)\(options.folder.map { ", folder \($0)" } ?? ""))")
        status.steps = max(1, [options.updateList, options.mediaInfo || options.thumbnails,
                                options.fingerprints || options.fullHashes].filter { $0 }.count)
        if options.updateList { try listFiles() }
        if options.thumbnails && options.retryFailedThumbnails {
            let (scope, scopeArgs) = scopeCondition()
            catalog.db.execute("UPDATE files SET thumb = 0, thumb_error = NULL WHERE drive_id = ? AND thumb = 2" + scope,
                               arguments: [driveID] + scopeArgs)
        }
        if options.mediaInfo || options.thumbnails { try await readMedia() }
        if options.fingerprints || options.fullHashes { try hashFiles() }
        Log.write("Scan finished: \(volume.name)")
    }

    // MARK: Progress

    private func setPhase(_ phase: String, total: Int64 = 0, bytesTotal: Int64 = 0) {
        status.phase = phase
        status.step += 1
        status.detail = ""
        status.done = 0
        status.total = total
        status.bytesDone = 0
        status.bytesTotal = bytesTotal
        status.phaseStarted = Date()
        publish(force: true)
    }

    private func publish(force: Bool = false) {
        let now = Date()
        guard force || now.timeIntervalSince(lastReport) > 0.15 else { return }
        lastReport = now
        report(status)
    }

    /// Test hook: ASE_SCAN_TEST_DELAY=<seconds> slows every file down, to watch progress on small test drives.
    private static let testDelay = Double(ProcessInfo.processInfo.environment["ASE_SCAN_TEST_DELAY"] ?? "") ?? 0
    private func pace() { if Self.testDelay > 0 { Thread.sleep(forTimeInterval: Self.testDelay) } }

    private func checkStillRunning() throws {
        if isCancelled { throw CancellationError() }
        if !FileManager.default.fileExists(atPath: volume.url.path) {
            throw ScanError(message: "\(volume.name) was disconnected. What was scanned so far is saved.")
        }
    }

    // MARK: Paths

    private var rootPath: String { volume.url.standardizedFileURL.path }

    private func relative(_ url: URL) -> String {
        let full = url.standardizedFileURL.path
        guard full.hasPrefix(rootPath) else { return full }
        return String(full.dropFirst(rootPath.count)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    }

    private func absolute(_ path: String) -> URL { volume.url.appendingPathComponent(path) }

    /// SQL condition limiting work to the chosen folder (or nothing for the whole drive).
    private func scopeCondition() -> (String, [Any?]) {
        guard let folder = options.folder, !folder.isEmpty else { return ("", []) }
        let escaped = folder.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "%", with: "\\%")
            .replacingOccurrences(of: "_", with: "\\_")
        return (" AND (path = ? OR path LIKE ? ESCAPE '\\')", [folder, escaped + "/%"])
    }

    // MARK: 1. File list

    private func listFiles() throws {
        setPhase("Listing files")
        let generation = Int64(Date().timeIntervalSince1970 * 1000)
        let start = options.folder.map { absolute($0) } ?? volume.url
        let keys: [URLResourceKey] = [.isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey, .creationDateKey,
                                      .contentModificationDateKey]
        let skipped = Self.skippedNames
        guard let enumerator = FileManager.default.enumerator(
            at: start, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles],
            errorHandler: { url, error in
                Log.write("Couldn't read \(url.path): \(error.localizedDescription)")
                return true
            }) else { throw ScanError(message: "Couldn't open \(volume.name).") }

        let db = catalog.db
        guard let upsert = db.statement("""
            INSERT INTO files(drive_id, path, parent, name, ext, kind, is_dir, size, created, modified, seen)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(drive_id, path) DO UPDATE SET
                info_done = CASE WHEN files.size = excluded.size AND files.modified IS excluded.modified
                                 THEN files.info_done ELSE 0 END,
                thumb = CASE WHEN files.size = excluded.size AND files.modified IS excluded.modified
                             THEN files.thumb ELSE 0 END,
                fingerprint = CASE WHEN files.size = excluded.size AND files.modified IS excluded.modified
                                   THEN files.fingerprint ELSE NULL END,
                full_hash = CASE WHEN files.size = excluded.size AND files.modified IS excluded.modified
                                 THEN files.full_hash ELSE NULL END,
                size = excluded.size, created = excluded.created, modified = excluded.modified,
                kind = excluded.kind, is_dir = excluded.is_dir, seen = excluded.seen
            """) else { throw ScanError(message: "Couldn't write to the catalogue: \(db.lastError)") }

        var folderSizes: [String: Int64] = [:]
        var pending = 0
        db.script("BEGIN IMMEDIATE")
        var inTransaction = true
        // Commit often (by count or time) so other drives scanning at the same time aren't kept waiting.
        var batchStarted = Date()
        defer { if inTransaction { db.script("COMMIT") } }

        while let url = enumerator.nextObject() as? URL {
            let name = url.lastPathComponent
            if skipped.contains(name) {
                enumerator.skipDescendants()
                continue
            }
            guard let values = try? url.resourceValues(forKeys: Set(keys)) else { continue }
            if values.isSymbolicLink == true { continue }
            let isDir = values.isDirectory ?? false
            let path = relative(url)
            if path.isEmpty { continue }
            let parentPath = (path as NSString).deletingLastPathComponent
            let ext = isDir ? "" : url.pathExtension.lowercased()
            let size = isDir ? 0 : Int64(values.fileSize ?? 0)
            let kind: FileKind = isDir ? .folder : FileKind.of(extension: ext)
            upsert.run(driveID, path, parentPath, name, ext, kind.rawValue, isDir, size,
                       values.creationDate, values.contentModificationDate, generation)
            if isDir {
                if folderSizes[path] == nil { folderSizes[path] = 0 }
            } else if size > 0 {
                var ancestor = parentPath
                while !ancestor.isEmpty {
                    folderSizes[ancestor, default: 0] += size
                    ancestor = (ancestor as NSString).deletingLastPathComponent
                }
            }
            status.done += 1
            status.detail = path
            pace()
            pending += 1
            if pending >= 2000 || Date().timeIntervalSince(batchStarted) > 0.5 {
                db.script("COMMIT")
                inTransaction = false
                try checkStillRunning()
                db.script("BEGIN IMMEDIATE")
                inTransaction = true
                pending = 0
                batchStarted = Date()
            }
            publish()
        }
        try checkStillRunning()

        status.detail = "Saving folder sizes"
        publish(force: true)
        if let setSize = db.statement("UPDATE files SET size = ? WHERE drive_id = ? AND path = ? AND is_dir = 1") {
            for (path, size) in folderSizes { setSize.run(size, driveID, path) }
        }

        // Anything not seen this time has been deleted or moved off the drive.
        let (scope, scopeArgs) = scopeCondition()
        let goneArgs: [Any?] = [driveID, generation] + scopeArgs
        let gone = db.query("SELECT id FROM files WHERE drive_id = ? AND seen <> ? AND thumb = 1" + scope,
                            arguments: goneArgs)
        db.execute("DELETE FROM files WHERE drive_id = ? AND seen <> ?" + scope, arguments: goneArgs)
        let removed = db.changes
        db.script("COMMIT")
        inTransaction = false
        for row in gone {
            try? FileManager.default.removeItem(at: AppPaths.thumbnail(drive: driveID, file: row.int("id")))
        }
        db.execute("UPDATE drives SET last_scanned = ?, last_seen = ?, free_space = ?, capacity = ?, name = ? WHERE id = ?",
                   Date(), Date(), volume.freeSpace, volume.capacity, volume.name, driveID)
        Log.write("Listed \(status.done) items on \(volume.name); \(removed) no longer there")
    }

    // MARK: 2. Media details and thumbnails

    private func readMedia() async throws {
        let (scope, scopeArgs) = scopeCondition()
        var needs: [String] = []
        if options.mediaInfo { needs.append("(kind IN (1,2,3) AND info_done = 0)") }
        if options.thumbnails { needs.append("(kind IN (1,2,4) AND thumb = 0)") }
        let rows = catalog.db.query("""
            SELECT id, path, kind, info_done, thumb FROM files
            WHERE drive_id = ? AND is_dir = 0 AND (\(needs.joined(separator: " OR ")))\(scope)
            ORDER BY path
            """, arguments: [driveID] + scopeArgs)
        setPhase(options.thumbnails ? "Making thumbnails" : "Reading media details", total: Int64(rows.count))
        if rows.isEmpty { return }
        if BRAW.isAvailable == false, rows.contains(where: { $0.string("path").lowercased().hasSuffix(".braw") }) {
            Log.write("Blackmagic RAW SDK not found: .braw files will have no thumbnails or details")
        }

        let thumbFolder = AppPaths.thumbnails.appendingPathComponent("\(driveID)")
        try? FileManager.default.createDirectory(at: thumbFolder, withIntermediateDirectories: true)
        let saveInfo = catalog.db.statement("""
            UPDATE files SET width = ?, height = ?, duration = ?, fps = ?, codec = ?, camera = ?, taken = ?,
                info_done = 1 WHERE id = ?
            """)
        let saveThumb = catalog.db.statement("UPDATE files SET thumb = ?, thumb_error = ? WHERE id = ?")

        // A few files at a time: enough to keep the drive busy without thrashing a spinning disk.
        let width = volume.isNetwork ? 2 : 3
        var index = 0
        try await withThrowingTaskGroup(of: (Int64, MediaInfo?, Bool, Int64?, String?).self) { group in
            func addNext() {
                guard index < rows.count else { return }
                let row = rows[index]
                index += 1
                let id = row.int("id")
                let url = absolute(row.string("path"))
                let kind = FileKind(rawValue: Int(row.int("kind"))) ?? .other
                let wantInfo = options.mediaInfo && [.image, .video, .audio].contains(kind) && row.int("info_done") == 0
                let wantThumb = options.thumbnails && [.image, .video, .document].contains(kind) && row.int("thumb") == 0
                let driveID = self.driveID
                group.addTask {
                    // Gone since the last file list: leave it for the next full scan to tidy up.
                    guard FileManager.default.fileExists(atPath: url.path) else { return (id, nil, false, nil, nil) }
                    let info = wantInfo ? await Media.info(for: url, kind: kind) : nil
                    var thumbResult: Int64?
                    var reason: String?
                    if wantThumb {
                        let (jpeg, why) = await Media.thumbnailOrReason(for: url, kind: kind)
                        if let jpeg {
                            let dest = AppPaths.thumbnail(drive: driveID, file: id)
                            try? FileManager.default.createDirectory(at: dest.deletingLastPathComponent(),
                                                                     withIntermediateDirectories: true)
                            if (try? jpeg.write(to: dest)) != nil {
                                thumbResult = 1
                            } else {
                                thumbResult = 2
                                reason = "Couldn't save the thumbnail (is the Mac's disk full?)."
                            }
                        } else if kind == .document {
                            // Plenty of documents (project files, spreadsheets) have no preview: not a problem.
                            thumbResult = 3
                        } else {
                            thumbResult = 2
                            reason = why
                        }
                    }
                    return (id, info, wantInfo, thumbResult, reason)
                }
            }
            for _ in 0..<width { addNext() }
            while let (id, info, wantInfo, thumbResult, reason) = try await group.next() {
                if wantInfo {
                    let i = info ?? MediaInfo()
                    saveInfo?.run(i.width, i.height, i.duration, i.fps, i.codec, i.camera, i.taken, id)
                }
                if let thumbResult { saveThumb?.run(thumbResult, reason, id) }
                status.done += 1
                publish()
                pace()
                try checkStillRunning()
                addNext()
            }
        }
    }

    // MARK: 3. Fingerprints and hashes

    private func hashFiles() throws {
        let (scope, scopeArgs) = scopeCondition()
        let need = options.fullHashes ? "full_hash IS NULL" : "fingerprint IS NULL"
        let rows = catalog.db.query("""
            SELECT id, path, size, fingerprint FROM files
            WHERE drive_id = ? AND is_dir = 0 AND size > 0 AND \(need)\(scope) ORDER BY path
            """, arguments: [driveID] + scopeArgs)
        let bytes = options.fullHashes ? rows.reduce(Int64(0)) { $0 + $1.int("size") } : 0
        setPhase(options.fullHashes ? "Hashing files" : "Fingerprinting files", total: Int64(rows.count), bytesTotal: bytes)
        let save = catalog.db.statement("""
            UPDATE files SET fingerprint = COALESCE(?, fingerprint), full_hash = COALESCE(?, full_hash),
                hashed_at = ? WHERE id = ?
            """)
        for row in rows {
            try checkStillRunning()
            pace()
            let url = absolute(row.string("path"))
            let size = row.int("size")
            let rowStart = status.bytesDone
            status.detail = row.string("path")
            publish()
            var fingerprint: String? = nil
            var full: String? = nil
            if row.optString("fingerprint") == nil, let quick = Hasher.fingerprint(of: url, size: size) {
                fingerprint = quick.fingerprint
                full = quick.fullHash
            }
            if options.fullHashes && full == nil {
                full = Hasher.fullHash(of: url) { [weak self] read in
                    guard let self else { return false }
                    self.status.bytesDone = rowStart + read
                    self.publish()
                    return !self.isCancelled
                }
                if full == nil, isCancelled { throw CancellationError() }
            }
            if fingerprint == nil && full == nil {
                Log.write("Couldn't read \(url.path) to hash it")
            }
            save?.run(fingerprint, full, Date(), row.int("id"))
            status.done += 1
            if options.fullHashes { status.bytesDone = rowStart + size }
            publish()
        }
        if options.fullHashes { status.bytesDone = bytes }
    }
}
