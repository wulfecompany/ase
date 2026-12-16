import SwiftUI
import Foundation

/// A client (from ClickUp or typed in by hand) that folders can be tagged with.
/// Tags live on folders by path, so they survive rescans and apply to everything inside the folder.
struct Client: Identifiable, Hashable {
    let id: Int64
    var name: String
    /// Id in the system the client came from (e.g. a ClickUp task or list id), if any.
    var externalID: String?
    var source: String
    var folders: Int64 = 0
}

/// A client tag as it applies to one file: which client, and which folder carries the tag.
struct ClientTag: Hashable {
    let client: Client
    let folder: String
}

extension Catalog {
    func migrateClients() {
        db.script("""
        CREATE TABLE IF NOT EXISTS clients(
            id INTEGER PRIMARY KEY,
            name TEXT NOT NULL UNIQUE COLLATE NOCASE,
            external_id TEXT,
            source TEXT NOT NULL DEFAULT 'manual'
        );
        CREATE TABLE IF NOT EXISTS folder_clients(
            drive_id INTEGER NOT NULL REFERENCES drives(id) ON DELETE CASCADE,
            path TEXT NOT NULL,          -- folder path on the drive; '' tags the whole drive
            client_id INTEGER NOT NULL REFERENCES clients(id) ON DELETE CASCADE,
            source TEXT NOT NULL DEFAULT 'manual',
            PRIMARY KEY(drive_id, path, client_id)
        );
        CREATE INDEX IF NOT EXISTS folder_clients_client ON folder_clients(client_id);
        """)
    }

    // MARK: Clients

    func clients() -> [Client] {
        db.query("""
            SELECT c.*, (SELECT COUNT(*) FROM folder_clients fc WHERE fc.client_id = c.id) AS folders
            FROM clients c ORDER BY c.name COLLATE NOCASE
            """).map(Self.client)
    }

    private static func client(_ row: Row) -> Client {
        Client(id: row.int("id"), name: row.string("name"), externalID: row.optString("external_id"),
               source: row.string("source"), folders: row.int("folders"))
    }

    /// Finds a client by name (any case), creating it if needed.
    @discardableResult
    func client(named name: String, externalID: String? = nil, source: String = "manual") -> Int64? {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return nil }
        return db.locked {
            db.execute("INSERT OR IGNORE INTO clients(name, external_id, source) VALUES (?, ?, ?)", name, externalID, source)
            if let externalID, !externalID.isEmpty {
                db.execute("UPDATE clients SET external_id = ? WHERE name = ? AND external_id IS NULL", externalID, name)
            }
            return db.query("SELECT id FROM clients WHERE name = ?", name).first?.int("id")
        }
    }

    func deleteClient(id: Int64) {
        db.execute("DELETE FROM clients WHERE id = ?", id)
    }

    // MARK: Tags

    /// Every tag on one drive: folder path → client ids.
    func folderTags(driveID: Int64) -> [String: Set<Int64>] {
        var tags: [String: Set<Int64>] = [:]
        for row in db.query("SELECT path, client_id FROM folder_clients WHERE drive_id = ?", driveID) {
            tags[row.string("path"), default: []].insert(row.int("client_id"))
        }
        return tags
    }

    /// The clients that apply to a file or folder: tags on it and on any folder above it.
    func clientTags(driveID: Int64, path: String) -> [ClientTag] {
        db.query("""
            SELECT c.*, 0 AS folders, fc.path AS tagged FROM folder_clients fc JOIN clients c ON c.id = fc.client_id
            WHERE fc.drive_id = ? AND (fc.path = '' OR fc.path = ? OR substr(?, 1, length(fc.path) + 1) = fc.path || '/')
            ORDER BY length(fc.path) DESC, c.name COLLATE NOCASE
            """, driveID, path, path).map { ClientTag(client: Self.client($0), folder: $0.string("tagged")) }
    }

    /// Replaces the clients tagged directly on one folder.
    func setClients(_ clientIDs: Set<Int64>, driveID: Int64, path: String, source: String = "manual") {
        db.locked {
            db.script("BEGIN")
            db.execute("DELETE FROM folder_clients WHERE drive_id = ? AND path = ?", driveID, path)
            for id in clientIDs {
                db.execute("INSERT OR IGNORE INTO folder_clients(drive_id, path, client_id, source) VALUES (?, ?, ?, ?)",
                           driveID, path, id, source)
            }
            db.script("COMMIT")
        }
    }

    /// SQL matching files.id against everything inside the folders tagged with a client.
    static let clientCondition = """
        files.id IN (
            SELECT f.id FROM folder_clients fc JOIN files f ON f.drive_id = fc.drive_id AND f.path = fc.path
            WHERE fc.client_id = ?
            UNION ALL
            SELECT f.id FROM folder_clients fc JOIN files f
                ON f.drive_id = fc.drive_id AND f.path >= fc.path || '/' AND f.path < fc.path || '0'
            WHERE fc.client_id = ? AND fc.path != ''
            UNION ALL
            SELECT f.id FROM folder_clients fc JOIN files f ON f.drive_id = fc.drive_id
            WHERE fc.client_id = ? AND fc.path = '')
        """

    /// Space and file count per client (files counted once per client even if nested folders are tagged).
    func clientTotals() -> [(client: String, files: Int64, bytes: Int64)] {
        db.query("""
            SELECT c.name AS name, COUNT(*) AS n, SUM(f.size) AS bytes FROM (
                SELECT DISTINCT fc.client_id AS cid, f.id AS fid FROM folder_clients fc JOIN files f
                  ON f.drive_id = fc.drive_id AND f.is_dir = 0
                 AND (fc.path = '' OR (f.path >= fc.path || '/' AND f.path < fc.path || '0'))
            ) t JOIN clients c ON c.id = t.cid JOIN files f ON f.id = t.fid
            GROUP BY c.id ORDER BY bytes DESC
            """).map { ($0.string("name"), $0.int("n"), $0.int("bytes")) }
    }

    // MARK: CSV

    /// client, client_id, drive, drive_volume_id, folder, source — one row per tag.
    func exportClientTagsCSV() -> String {
        var lines = [CSV.row(["client", "client_id", "drive", "drive_volume_id", "folder", "source"])]
        for row in db.query("""
            SELECT c.name, c.external_id, CASE WHEN d.label != '' THEN d.label ELSE d.name END AS drive,
                   d.volume_id, fc.path, fc.source
            FROM folder_clients fc JOIN clients c ON c.id = fc.client_id JOIN drives d ON d.id = fc.drive_id
            ORDER BY c.name COLLATE NOCASE, drive, fc.path
            """) {
            lines.append(CSV.row([row.string("name"), row.string("external_id"), row.string("drive"),
                                  row.string("volume_id"), row.string("path"), row.string("source")]))
        }
        return lines.joined(separator: "\n") + "\n"
    }

    /// Folders down to `depth` levels: drive, drive_volume_id, folder, depth, size, size_bytes, clients.
    /// Meant for matching folders to clients (by a person, or by Claude against ClickUp).
    func exportFolderListCSV(depth: Int = 4) -> String {
        var lines = [CSV.row(["drive", "drive_volume_id", "folder", "depth", "size", "size_bytes", "clients"])]
        let names = Dictionary(uniqueKeysWithValues: clients().map { ($0.id, $0.name) })
        for drive in drives() {
            let tags = folderTags(driveID: drive.id)
            for row in db.query("""
                SELECT path, size, length(path) - length(replace(path, '/', '')) + 1 AS depth FROM files
                WHERE drive_id = ? AND is_dir = 1 AND length(path) - length(replace(path, '/', '')) + 1 <= ?
                ORDER BY path
                """, drive.id, depth) {
                let path = row.string("path")
                let ids = tags.filter { $0.key == "" || $0.key == path || path.hasPrefix($0.key + "/") }.values
                let clientNames = Set(ids.flatMap { $0 }).compactMap { names[$0] }.sorted()
                lines.append(CSV.row([drive.displayName, drive.volumeID, path, String(row.int("depth")),
                                      Format.bytes(row.int("size")), String(row.int("size")),
                                      clientNames.joined(separator: "; ")]))
            }
        }
        return lines.joined(separator: "\n") + "\n"
    }

    struct TagImportResult {
        var added = 0
        var clientsCreated = 0
        var skipped: [String] = []
        var summary: String {
            var text = "Tagged \(added.formatted()) folder\(added == 1 ? "" : "s")"
            if clientsCreated > 0 { text += ", added \(clientsCreated) new client\(clientsCreated == 1 ? "" : "s")" }
            text += "."
            if !skipped.isEmpty {
                text += " Skipped \(skipped.count) row\(skipped.count == 1 ? "" : "s"): "
                    + skipped.prefix(5).joined(separator: "; ") + (skipped.count > 5 ? "; …" : "")
            }
            return text
        }
    }

    /// Reads a CSV with columns client, drive and folder (client_id and source optional; any order, header row
    /// required). The drive can be its label, volume name or volume id. With `replace`, all existing tags are
    /// cleared first, so the file becomes the full list.
    func importClientTagsCSV(_ text: String, replace: Bool) throws -> TagImportResult {
        let rows = CSV.parse(text)
        guard let header = rows.first?.map({ $0.lowercased().trimmingCharacters(in: .whitespaces) }),
              let ci = header.firstIndex(of: "client"), let di = header.firstIndex(of: "drive"),
              let fi = header.firstIndex(of: "folder")
        else { throw CatalogTransfer.TransferError.failed("The CSV needs a header row with client, drive and folder columns.") }
        let idi = header.firstIndex(of: "client_id")
        let vi = header.firstIndex(of: "drive_volume_id")
        let si = header.firstIndex(of: "source")

        let drives = drives()
        func findDrive(_ name: String, _ volumeID: String?) -> Drive? {
            if let volumeID, !volumeID.isEmpty, let d = drives.first(where: { $0.volumeID == volumeID }) { return d }
            let n = name.lowercased()
            return drives.first { $0.volumeID.lowercased() == n || $0.label.lowercased() == n || $0.name.lowercased() == n }
        }
        let before = Set(clients().map(\.id))
        var result = TagImportResult()
        try db.locked {
            db.script("BEGIN")
            if replace { db.script("DELETE FROM folder_clients") }
            for (n, row) in rows.dropFirst().enumerated() {
                func cell(_ i: Int?) -> String {
                    guard let i, i < row.count else { return "" }
                    return row[i].trimmingCharacters(in: .whitespaces)
                }
                let clientName = cell(ci), driveName = cell(di)
                var folder = cell(fi)
                while folder.hasPrefix("/") { folder.removeFirst() }
                while folder.hasSuffix("/") { folder.removeLast() }
                if clientName.isEmpty && driveName.isEmpty { continue }
                let line = "line \(n + 2)"
                guard !clientName.isEmpty else { result.skipped.append("\(line): no client"); continue }
                guard let drive = findDrive(driveName, vi.map { cell($0) }) else {
                    result.skipped.append("\(line): no drive called “\(driveName)”"); continue
                }
                if !folder.isEmpty,
                   db.query("SELECT 1 FROM files WHERE drive_id = ? AND path = ? AND is_dir = 1", drive.id, folder).isEmpty {
                    result.skipped.append("\(line): no folder “\(folder)” on \(drive.displayName)"); continue
                }
                let source = cell(si).isEmpty ? "csv" : cell(si)
                let externalID = cell(idi)
                guard let clientID = client(named: clientName, externalID: externalID.isEmpty ? nil : externalID,
                                            source: source) else { continue }
                db.execute("INSERT OR IGNORE INTO folder_clients(drive_id, path, client_id, source) VALUES (?, ?, ?, ?)",
                           drive.id, folder, clientID, source)
                if db.changes > 0 { result.added += 1 }
            }
            db.script("COMMIT")
        }
        result.clientsCreated = Set(clients().map(\.id)).subtracting(before).count
        return result
    }
}

/// Minimal RFC 4180 CSV: quoted fields, doubled quotes, commas and newlines inside quotes.
enum CSV {
    static func row(_ fields: [String]) -> String {
        fields.map { f in
            f.contains(where: { $0 == "," || $0 == "\"" || $0 == "\n" || $0 == "\r" })
                ? "\"" + f.replacingOccurrences(of: "\"", with: "\"\"") + "\"" : f
        }.joined(separator: ",")
    }

    static func parse(_ text: String) -> [[String]] {
        var rows: [[String]] = [], row: [String] = [], field = ""
        var quoted = false
        var chars = text.makeIterator()
        var pending: Character? = nil
        func next() -> Character? { if let p = pending { pending = nil; return p }; return chars.next() }
        if text.hasPrefix("\u{FEFF}") { _ = next() }
        while let c = next() {
            if quoted {
                if c == "\"" {
                    if let n = next() {
                        if n == "\"" { field.append("\"") } else { quoted = false; pending = n }
                    } else { quoted = false }
                } else { field.append(c) }
            } else if c == "\"" && field.isEmpty {
                quoted = true
            } else if c == "," {
                row.append(field); field = ""
            } else if c == "\n" || c == "\r\n" || c == "\r" {
                row.append(field); field = ""
                rows.append(row); row = []
            } else {
                field.append(c)
            }
        }
        if !field.isEmpty || !row.isEmpty { row.append(field); rows.append(row) }
        return rows
    }
}

// MARK: Views

/// The clients on a file or folder, with an edit button for folders.
struct ClientChips: View {
    @EnvironmentObject var model: AppModel
    let tags: [ClientTag]
    let file: FileRecord

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Client").font(.subheadline).fontWeight(.semibold)
                Spacer()
                if file.isFolder {
                    Button(tags.contains { $0.folder == file.path } ? "Edit…" : "Add…") { model.editClients(file) }
                        .buttonStyle(.link).font(.callout)
                }
            }
            if tags.isEmpty {
                Text("None yet.").font(.callout).foregroundStyle(.secondary)
            }
            ForEach(tags, id: \.self) { tag in
                VStack(alignment: .leading, spacing: 1) {
                    Label(tag.client.name, systemImage: "person.crop.square")
                        .padding(.horizontal, 8).padding(.vertical, 3)
                        .background(Color.purple.opacity(0.15), in: Capsule())
                    if tag.folder != file.path {
                        Text(tag.folder.isEmpty ? "from the whole drive" : "from \(tag.folder)")
                            .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.head)
                    }
                }
            }
        }
    }
}

/// Pick which clients a folder belongs to, or type a new one.
struct ClientPicker: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let target: AppModel.ClientTarget
    @State private var chosen: Set<Int64> = []
    @State private var newName = ""
    @State private var filter = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Clients for “\(target.name)”").font(.headline)
            Text("Everything inside this folder counts as theirs.").font(.callout).foregroundStyle(.secondary)
            if model.clients.count > 8 {
                TextField("Filter", text: $filter).textFieldStyle(.roundedBorder)
            }
            List {
                ForEach(model.clients.filter { filter.isEmpty || $0.name.localizedCaseInsensitiveContains(filter) }) { client in
                    Toggle(client.name, isOn: Binding(
                        get: { chosen.contains(client.id) },
                        set: { if $0 { chosen.insert(client.id) } else { chosen.remove(client.id) } }))
                }
                if model.clients.isEmpty {
                    Text("No clients yet. Type one below.").foregroundStyle(.secondary)
                }
            }
            .frame(minHeight: 160)
            HStack {
                TextField("New client", text: $newName).textFieldStyle(.roundedBorder)
                    .onSubmit(save)
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save", action: save).keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 380, height: 420)
        .onAppear {
            chosen = model.catalog.folderTags(driveID: target.driveID)[target.path] ?? []
        }
    }

    private func save() {
        model.saveClients(chosen, newNames: [newName], for: target)
        dismiss()
    }
}
