import Foundation
import UniformTypeIdentifiers

/// Where Ase keeps its catalogue. Set ASE_DATA_DIR to use another folder (testing, screenshots).
enum AppPaths {
    static let dataFolder: URL = {
        let url: URL
        if let custom = ProcessInfo.processInfo.environment["ASE_DATA_DIR"], !custom.isEmpty {
            url = URL(fileURLWithPath: custom, isDirectory: true)
        } else {
            url = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("Ase", isDirectory: true)
        }
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }()

    static var database: URL { dataFolder.appendingPathComponent("catalogue.sqlite") }
    static var thumbnails: URL { dataFolder.appendingPathComponent("Thumbnails", isDirectory: true) }

    static func thumbnail(drive: Int64, file: Int64) -> URL {
        thumbnails.appendingPathComponent("\(drive)/\(String(format: "%02x", file % 256))/\(file).jpg")
    }
}

/// What sort of file this is. Stored as an integer in the catalogue.
enum FileKind: Int, CaseIterable, Identifiable {
    case other = 0, image = 1, video = 2, audio = 3, document = 4, folder = 6

    var id: Int { rawValue }

    var title: String {
        switch self {
        case .other: return "Other"
        case .image: return "Images"
        case .video: return "Video"
        case .audio: return "Audio"
        case .document: return "Documents"
        case .folder: return "Folders"
        }
    }

    var symbol: String {
        switch self {
        case .other: return "doc"
        case .image: return "photo"
        case .video: return "film"
        case .audio: return "waveform"
        case .document: return "doc.richtext"
        case .folder: return "folder.fill"
        }
    }

    /// Camera and cinema formats macOS doesn't list as movies.
    static let extraVideo: Set<String> = ["braw", "r3d", "crm", "mxf", "mts", "m2ts", "mkv", "webm", "insv",
                                          "lrv", "avi", "wmv", "flv", "mpg", "mpeg", "vob", "ts", "3gp", "dv"]
    /// Video formats macOS plays by itself (no ffmpeg needed).
    static let appleVideo: Set<String> = ["mov", "mp4", "m4v", "mxf", "mts", "m2ts", "3gp", "braw", "lrv", "insv"]
    static let extraImage: Set<String> = ["cr3", "cr2", "arw", "nef", "raf", "orf", "rw2", "dng", "heic",
                                          "psd", "psb", "exr", "dpx", "tga", "webp", "avif", "jxl"]
    static let documentTypes: Set<String> = ["pdf", "ai", "eps", "indd", "idml", "doc", "docx", "pages", "key",
                                             "ppt", "pptx", "xls", "xlsx", "numbers", "txt", "rtf", "md", "csv",
                                             "prproj", "aep", "drp", "fcpxml", "fcpbundle", "sketch", "fig", "xd"]

    static func of(extension ext: String) -> FileKind {
        let ext = ext.lowercased()
        if ext.isEmpty { return .other }
        if extraVideo.contains(ext) { return .video }
        if extraImage.contains(ext) { return .image }
        if documentTypes.contains(ext) { return .document }
        guard let type = UTType(filenameExtension: ext) else { return .other }
        if type.conforms(to: .image) { return .image }
        if type.conforms(to: .movie) || type.conforms(to: .video) { return .video }
        if type.conforms(to: .audio) { return .audio }
        if type.conforms(to: .pdf) || type.conforms(to: .presentation) || type.conforms(to: .spreadsheet)
            || type.conforms(to: .text) { return .document }
        return .other
    }
}

struct Drive: Identifiable, Hashable {
    let id: Int64
    var volumeID: String
    var name: String
    var label: String
    var location: String
    var notes: String
    var capacity: Int64
    var freeSpace: Int64
    var format: String
    var addedAt: Date
    var lastScanned: Date?
    var lastSeen: Date?
    var fileCount: Int64 = 0
    var totalBytes: Int64 = 0

    /// The name people know it by: the label if set, else the volume name.
    var displayName: String { label.isEmpty ? name : label }
}

struct FileRecord: Identifiable, Hashable {
    let id: Int64
    let driveID: Int64
    let path: String
    let name: String
    let ext: String
    let kind: FileKind
    let isFolder: Bool
    let size: Int64
    let created: Date?
    let modified: Date?
    let width: Int?
    let height: Int?
    let duration: Double?
    let fps: Double?
    let codec: String?
    let camera: String?
    let taken: Date?
    let hasThumbnail: Bool
    /// Ase tried and couldn't make a thumbnail; `thumbnailError` says why.
    let thumbnailFailed: Bool
    let thumbnailError: String?
    let fingerprint: String?
    let fullHash: String?

    var folder: String {
        let parent = (path as NSString).deletingLastPathComponent
        return parent.isEmpty ? "/" : parent
    }

    var thumbnailURL: URL? { hasThumbnail ? AppPaths.thumbnail(drive: driveID, file: id) : nil }

    init(row: Row) {
        id = row.int("id")
        driveID = row.int("drive_id")
        path = row.string("path")
        name = row.string("name")
        ext = row.string("ext")
        kind = FileKind(rawValue: Int(row.int("kind"))) ?? .other
        isFolder = row.bool("is_dir")
        size = row.int("size")
        created = row.optDate("created")
        modified = row.optDate("modified")
        width = row["width"].flatMap { ($0 as? Int64).map(Int.init) }
        height = row["height"].flatMap { ($0 as? Int64).map(Int.init) }
        duration = row.optDouble("duration")
        fps = row.optDouble("fps")
        codec = row.optString("codec")
        camera = row.optString("camera")
        taken = row.optDate("taken")
        hasThumbnail = row.int("thumb") == 1
        thumbnailFailed = row.int("thumb") == 2
        thumbnailError = row.optString("thumb_error")
        fingerprint = row.optString("fingerprint")
        fullHash = row.optString("full_hash")
    }
}

/// Counts of how far each kind of scan has got on a drive.
struct DriveCoverage {
    var files: Int64 = 0
    var folders: Int64 = 0
    var bytes: Int64 = 0
    var media: Int64 = 0          // images + video + audio
    var mediaInfoDone: Int64 = 0
    var thumbnailable: Int64 = 0  // images + video + documents
    var thumbnailsTried: Int64 = 0
    var thumbnailsMade: Int64 = 0
    var thumbnailsFailed: Int64 = 0
    var fingerprinted: Int64 = 0
    var fullHashed: Int64 = 0
}

enum SortOrder: String, CaseIterable, Identifiable {
    case name, size, modified, drive
    var id: String { rawValue }
    var title: String {
        switch self {
        case .name: return "Name"
        case .size: return "Size"
        case .modified: return "Date modified"
        case .drive: return "Drive"
        }
    }
}

enum ThumbnailFilter: String, CaseIterable, Identifiable {
    case any, failed, missing
    var id: String { rawValue }
    var title: String {
        switch self {
        case .any: return "Any thumbnail"
        case .failed: return "Couldn't make thumbnail"
        case .missing: return "No thumbnail yet"
        }
    }
}

struct SearchFilter: Equatable {
    var text = ""
    var thumbnail: ThumbnailFilter = .any
    var kind: FileKind?
    var driveID: Int64?
    var clientID: Int64?
    var minSize: Int64 = 0
    var includeFolders = true
    var sort: SortOrder = .name
    var limit = 3000
}

/// The catalogue: drives and every file on them, in one SQLite database.
final class Catalog {
    let db: Database

    init(url: URL = AppPaths.database) throws {
        db = try Database(url: url)
        migrate()
    }

    private func migrate() {
        db.script("""
        CREATE TABLE IF NOT EXISTS drives(
            id INTEGER PRIMARY KEY,
            volume_id TEXT NOT NULL UNIQUE,
            name TEXT NOT NULL,
            label TEXT NOT NULL DEFAULT '',
            location TEXT NOT NULL DEFAULT '',
            notes TEXT NOT NULL DEFAULT '',
            capacity INTEGER NOT NULL DEFAULT 0,
            free_space INTEGER NOT NULL DEFAULT 0,
            format TEXT NOT NULL DEFAULT '',
            added_at REAL NOT NULL,
            last_scanned REAL,
            last_seen REAL
        );
        CREATE TABLE IF NOT EXISTS files(
            id INTEGER PRIMARY KEY,
            drive_id INTEGER NOT NULL REFERENCES drives(id) ON DELETE CASCADE,
            path TEXT NOT NULL,
            parent TEXT NOT NULL,
            name TEXT NOT NULL,
            ext TEXT NOT NULL,
            kind INTEGER NOT NULL,
            is_dir INTEGER NOT NULL DEFAULT 0,
            size INTEGER NOT NULL DEFAULT 0,
            created REAL,
            modified REAL,
            width INTEGER, height INTEGER, duration REAL, fps REAL,
            codec TEXT, camera TEXT, taken REAL,
            info_done INTEGER NOT NULL DEFAULT 0,
            thumb INTEGER NOT NULL DEFAULT 0, -- 0 not tried, 1 made, 2 failed (image/video), 3 no preview (document)
            fingerprint TEXT,
            full_hash TEXT,
            hashed_at REAL,
            seen INTEGER NOT NULL DEFAULT 0,
            UNIQUE(drive_id, path)
        );
        CREATE INDEX IF NOT EXISTS files_parent ON files(drive_id, parent);
        CREATE INDEX IF NOT EXISTS files_size ON files(size);
        CREATE INDEX IF NOT EXISTS files_fingerprint ON files(fingerprint) WHERE fingerprint IS NOT NULL;
        CREATE INDEX IF NOT EXISTS files_hash ON files(full_hash) WHERE full_hash IS NOT NULL;
        CREATE VIRTUAL TABLE IF NOT EXISTS files_fts USING fts5(
            name, path, content='files', content_rowid='id', tokenize='trigram');
        CREATE TRIGGER IF NOT EXISTS files_ai AFTER INSERT ON files BEGIN
            INSERT INTO files_fts(rowid, name, path) VALUES (new.id, new.name, new.path);
        END;
        CREATE TRIGGER IF NOT EXISTS files_ad AFTER DELETE ON files BEGIN
            INSERT INTO files_fts(files_fts, rowid, name, path) VALUES ('delete', old.id, old.name, old.path);
        END;
        CREATE TRIGGER IF NOT EXISTS files_au AFTER UPDATE OF name, path ON files BEGIN
            INSERT INTO files_fts(files_fts, rowid, name, path) VALUES ('delete', old.id, old.name, old.path);
            INSERT INTO files_fts(rowid, name, path) VALUES (new.id, new.name, new.path);
        END;
        """)
        // 0.1.1: why a thumbnail couldn't be made.
        if !db.query("PRAGMA table_info(files)").contains(where: { $0.string("name") == "thumb_error" }) {
            db.script("ALTER TABLE files ADD COLUMN thumb_error TEXT")
        }
        db.script("CREATE INDEX IF NOT EXISTS files_thumb_failed ON files(drive_id) WHERE thumb = 2")
        migrateClients()
        // Documents without a preview were counted as failures before 0.1.1.
        db.script("UPDATE files SET thumb = 3, thumb_error = NULL WHERE thumb = 2 AND kind = 4")
    }

    // MARK: Drives

    func drives() -> [Drive] {
        let totals = Dictionary(uniqueKeysWithValues: db.query("""
            SELECT drive_id, SUM(is_dir = 0) AS n, SUM(CASE WHEN is_dir = 0 THEN size ELSE 0 END) AS bytes
            FROM files GROUP BY drive_id
            """).map { ($0.int("drive_id"), ($0.int("n"), $0.int("bytes"))) })
        return db.query("SELECT * FROM drives ORDER BY CASE WHEN label = '' THEN name ELSE label END COLLATE NOCASE")
            .map { row in
                var drive = Drive(id: row.int("id"), volumeID: row.string("volume_id"), name: row.string("name"),
                                  label: row.string("label"), location: row.string("location"),
                                  notes: row.string("notes"), capacity: row.int("capacity"),
                                  freeSpace: row.int("free_space"), format: row.string("format"),
                                  addedAt: row.date("added_at"), lastScanned: row.optDate("last_scanned"),
                                  lastSeen: row.optDate("last_seen"))
                if let t = totals[drive.id] { drive.fileCount = t.0; drive.totalBytes = t.1 }
                return drive
            }
    }

    func drive(volumeID: String) -> Drive? { drives().first { $0.volumeID == volumeID } }

    @discardableResult
    /// The drive's id, adding it if it's new. Nil if the catalogue couldn't be written (e.g. it stayed busy).
    func addOrUpdateDrive(volume: MountedVolume) -> Int64? {
        db.locked { addOrUpdateDriveLocked(volume: volume) }
    }

    private func addOrUpdateDriveLocked(volume: MountedVolume) -> Int64? {
        let now = Date()
        if let existing = db.query("SELECT id FROM drives WHERE volume_id = ?", volume.volumeID).first {
            let id = existing.int("id")
            db.execute("UPDATE drives SET name = ?, capacity = ?, free_space = ?, format = ?, last_seen = ? WHERE id = ?",
                       volume.name, volume.capacity, volume.freeSpace, volume.format, now, id)
            return id
        }
        let inserted = db.execute("""
            INSERT INTO drives(volume_id, name, capacity, free_space, format, added_at, last_seen)
            VALUES (?, ?, ?, ?, ?, ?, ?)
            """, volume.volumeID, volume.name, volume.capacity, volume.freeSpace, volume.format, now, now)
        // Never trust lastInsertId after a failed insert: it still holds an earlier row's id (another drive's).
        // Look the drive up by its identity instead.
        guard inserted else {
            Log.write("Couldn't add drive \(volume.name): \(db.lastError)")
            return nil
        }
        return db.query("SELECT id FROM drives WHERE volume_id = ?", volume.volumeID).first?.int("id")
    }

    func updateDriveDetails(id: Int64, label: String, location: String, notes: String) {
        db.execute("UPDATE drives SET label = ?, location = ?, notes = ? WHERE id = ?", label, location, notes, id)
    }

    func markSeen(driveID: Int64, volume: MountedVolume) {
        db.execute("UPDATE drives SET last_seen = ?, free_space = ?, name = ? WHERE id = ?",
                   Date(), volume.freeSpace, volume.name, driveID)
    }

    func removeDrive(id: Int64) {
        db.execute("DELETE FROM drives WHERE id = ?", id)
        try? FileManager.default.removeItem(at: AppPaths.thumbnails.appendingPathComponent("\(id)"))
    }

    func coverage(driveID: Int64) -> DriveCoverage {
        guard let row = db.query("""
            SELECT SUM(is_dir = 0) AS files, SUM(is_dir = 1) AS folders,
                   SUM(CASE WHEN is_dir = 0 THEN size ELSE 0 END) AS bytes,
                   SUM(kind IN (1,2,3)) AS media, SUM(kind IN (1,2,3) AND info_done = 1) AS info,
                   SUM(kind IN (1,2,4)) AS thumbable, SUM(kind IN (1,2,4) AND thumb > 0) AS tried,
                   SUM(thumb = 1) AS made, SUM(thumb = 2) AS failed,
                   SUM(is_dir = 0 AND fingerprint IS NOT NULL) AS fp,
                   SUM(is_dir = 0 AND full_hash IS NOT NULL) AS full
            FROM files WHERE drive_id = ?
            """, driveID).first else { return DriveCoverage() }
        return DriveCoverage(files: row.int("files"), folders: row.int("folders"), bytes: row.int("bytes"),
                             media: row.int("media"), mediaInfoDone: row.int("info"),
                             thumbnailable: row.int("thumbable"), thumbnailsTried: row.int("tried"),
                             thumbnailsMade: row.int("made"), thumbnailsFailed: row.int("failed"),
                             fingerprinted: row.int("fp"),
                             fullHashed: row.int("full"))
    }

    // MARK: Files

    func file(id: Int64) -> FileRecord? {
        db.query("SELECT * FROM files WHERE id = ?", id).first.map(FileRecord.init)
    }

    func children(driveID: Int64, folder: String) -> [FileRecord] {
        db.query("SELECT * FROM files WHERE drive_id = ? AND parent = ? ORDER BY is_dir DESC, name COLLATE NOCASE",
                 driveID, folder).map(FileRecord.init)
    }

    /// Other copies of a file (same full hash, or else same fingerprint) on any drive.
    func copies(of file: FileRecord) -> [FileRecord] {
        if let hash = file.fullHash {
            return db.query("SELECT * FROM files WHERE full_hash = ? AND id <> ?", hash, file.id).map(FileRecord.init)
        }
        if let fp = file.fingerprint {
            return db.query("SELECT * FROM files WHERE fingerprint = ? AND id <> ?", fp, file.id).map(FileRecord.init)
        }
        return []
    }

    func search(_ filter: SearchFilter) -> (results: [FileRecord], total: Int) {
        var conditions: [String] = []
        var args: [Any?] = []
        var from = "files"

        let words = filter.text.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        let longWords = words.filter { $0.count >= 3 }
        if !longWords.isEmpty {
            from = "files JOIN files_fts ON files_fts.rowid = files.id"
            // Each word must appear somewhere in the name or path (trigram index = substring match).
            conditions.append("files_fts MATCH ?")
            args.append(longWords.map { "\"" + $0.replacingOccurrences(of: "\"", with: "\"\"") + "\"" }
                .joined(separator: " AND "))
        }
        for word in words where word.count < 3 {
            conditions.append("files.path LIKE ? ESCAPE '\\'")
            args.append("%" + Self.escapeLike(word) + "%")
        }
        if let kind = filter.kind {
            conditions.append("files.kind = ?")
            args.append(kind.rawValue)
        } else if !filter.includeFolders {
            conditions.append("files.is_dir = 0")
        }
        if let drive = filter.driveID {
            conditions.append("files.drive_id = ?")
            args.append(drive)
        }
        if let client = filter.clientID {
            conditions.append(Self.clientCondition)
            args += [client, client, client]
        }
        switch filter.thumbnail {
        case .any: break
        case .failed: conditions.append("files.thumb = 2")
        case .missing: conditions.append("files.thumb = 0 AND files.kind IN (1,2,4) AND files.is_dir = 0")
        }
        if filter.minSize > 0 {
            conditions.append("files.size >= ?")
            args.append(filter.minSize)
        }
        let whereClause = conditions.isEmpty ? "" : "WHERE " + conditions.joined(separator: " AND ")
        let order: String
        switch filter.sort {
        case .name: order = "files.name COLLATE NOCASE"
        case .size: order = "files.size DESC"
        case .modified: order = "files.modified DESC"
        case .drive: order = "files.drive_id, files.path COLLATE NOCASE"
        }
        // Counting stops at 10,000: past that the exact number doesn't help and costs time.
        let total = Int(db.query("SELECT COUNT(*) AS n FROM (SELECT 1 FROM \(from) \(whereClause) LIMIT \(Self.countCap + 1))",
                                 arguments: args).first?.int("n") ?? 0)
        // Files whose own name matches come before ones that only match on their folder path.
        var rank = ""
        var rankArgs: [Any?] = []
        if !words.isEmpty {
            rank = "CASE WHEN " + words.map { _ in "files.name LIKE ? ESCAPE '\\'" }.joined(separator: " AND ")
                + " THEN 0 ELSE 1 END, files.is_dir, "
            rankArgs = words.map { "%" + Self.escapeLike($0) + "%" }
        }
        let rows = db.query("SELECT files.* FROM \(from) \(whereClause) ORDER BY \(rank)\(order) LIMIT \(filter.limit)",
                            arguments: args + rankArgs)
        return (rows.map(FileRecord.init), total)
    }

    static let countCap = 10_000

    static func escapeLike(_ s: String) -> String {
        s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "%", with: "\\%")
            .replacingOccurrences(of: "_", with: "\\_")
    }

    /// Catalogued files with exactly this size, for the card check.
    func files(withSize size: Int64) -> [FileRecord] {
        db.query("SELECT * FROM files WHERE size = ? AND is_dir = 0", size).map(FileRecord.init)
    }

    func totals() -> (drives: Int, files: Int64, bytes: Int64) {
        let row = db.query("SELECT COUNT(*) AS n, SUM(size) AS bytes FROM files WHERE is_dir = 0").first
        let drives = db.query("SELECT COUNT(*) AS n FROM drives").first?.int("n") ?? 0
        return (Int(drives), row?.int("n") ?? 0, row?.int("bytes") ?? 0)
    }
}
