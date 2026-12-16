import Foundation

/// How sure Ase is that a file on the card already exists on a catalogued drive.
enum MatchLevel: Int, Comparable, CaseIterable, Identifiable {
    case missing = 0
    case sizeOnly = 1      // a file of exactly the same size, different name
    case nameAndSize = 2   // same name and size, contents not compared
    case fingerprint = 3   // same quick fingerprint (start, middle and end of the file)
    case verified = 4      // same full hash: every byte matches

    var id: Int { rawValue }
    static func < (a: MatchLevel, b: MatchLevel) -> Bool { a.rawValue < b.rawValue }

    var title: String {
        switch self {
        case .missing: return "Not found"
        case .sizeOnly: return "Possible match"
        case .nameAndSize: return "Likely"
        case .fingerprint: return "Very likely"
        case .verified: return "Verified"
        }
    }

    var explanation: String {
        switch self {
        case .missing: return "No catalogued file has this size. Copy it before you delete anything."
        case .sizeOnly: return "Same size but a different name. Could be a renamed copy; hash the drive to be sure."
        case .nameAndSize: return "Same name and size. The contents weren't compared because that drive has no fingerprints yet."
        case .fingerprint: return "Same name/size and the start, middle and end of the file match."
        case .verified: return "Every byte matches (full hash). Safe to delete from the card."
        }
    }

    var symbol: String {
        switch self {
        case .missing: return "xmark.octagon.fill"
        case .sizeOnly: return "questionmark.circle.fill"
        case .nameAndSize: return "circle.lefthalf.filled"
        case .fingerprint: return "checkmark.circle"
        case .verified: return "checkmark.seal.fill"
        }
    }
}

struct CardCheckItem: Identifiable, Hashable {
    let id = UUID()
    let url: URL
    let relativePath: String
    let size: Int64
    var level: MatchLevel
    var matches: [FileRecord]
}

struct CardCheckSummary {
    var counts: [MatchLevel: Int] = [:]
    var bytes: [MatchLevel: Int64] = [:]
    var total: Int { counts.values.reduce(0, +) }
    var safe: Int { (counts[.verified] ?? 0) + (counts[.fingerprint] ?? 0) }
}

/// Compares a plugged-in folder or card against the catalogue.
final class CardChecker {
    let folder: URL
    let fullVerify: Bool
    private let catalog: Catalog
    private let lock = NSLock()
    private var _cancelled = false

    init(folder: URL, fullVerify: Bool) throws {
        self.folder = folder
        self.fullVerify = fullVerify
        catalog = try Catalog()
    }

    func cancel() { lock.lock(); _cancelled = true; lock.unlock() }
    private var cancelled: Bool { lock.lock(); defer { lock.unlock() }; return _cancelled }

    /// Junk cameras and macOS leave on cards; not worth reporting.
    static let ignoredNames: Set<String> = [".DS_Store", "Thumbs.db", "desktop.ini"]

    func run(progress: @escaping (Int, Int, String) -> Void) throws -> [CardCheckItem] {
        // Don't count the card's own catalogue entry (if it was ever catalogued) as a backup.
        let ownDrive = MountedVolume.containing(folder).flatMap { catalog.drive(volumeID: $0.volumeID) }?.id

        var files: [(URL, String, Int64)] = []
        let keys: [URLResourceKey] = [.isRegularFileKey, .fileSizeKey]
        let root = folder.standardizedFileURL.path
        let enumerator = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: keys,
                                                        options: [.skipsHiddenFiles])
        while let url = enumerator?.nextObject() as? URL {
            if cancelled { throw CancellationError() }
            guard let values = try? url.resourceValues(forKeys: Set(keys)), values.isRegularFile == true,
                  !Self.ignoredNames.contains(url.lastPathComponent) else { continue }
            let size = Int64(values.fileSize ?? 0)
            guard size > 0 else { continue }
            let rel = String(url.standardizedFileURL.path.dropFirst(root.count))
                .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            files.append((url, rel, size))
            if files.count % 200 == 0 { progress(0, files.count, "Listing \(rel)") }
        }

        var items: [CardCheckItem] = []
        for (index, (url, rel, size)) in files.enumerated() {
            if cancelled { throw CancellationError() }
            progress(index, files.count, rel)
            let candidates = catalog.files(withSize: size).filter { $0.driveID != ownDrive }
            var item = CardCheckItem(url: url, relativePath: rel, size: size, level: .missing, matches: [])
            guard !candidates.isEmpty else { items.append(item); continue }

            let name = url.lastPathComponent.lowercased()
            let sameName = candidates.filter { $0.name.lowercased() == name }
            item.level = sameName.isEmpty ? .sizeOnly : .nameAndSize
            item.matches = sameName.isEmpty ? candidates : sameName

            // Compare contents wherever the catalogue has fingerprints or hashes.
            let withPrints = candidates.filter { $0.fingerprint != nil || $0.fullHash != nil }
            if !withPrints.isEmpty, let local = Hasher.fingerprint(of: url, size: size) {
                let printMatches = withPrints.filter { $0.fingerprint == local.fingerprint }
                if !printMatches.isEmpty {
                    item.level = .fingerprint
                    item.matches = printMatches
                    let hashed = printMatches.filter { $0.fullHash != nil }
                    if !hashed.isEmpty {
                        let localFull = local.fullHash ?? (fullVerify ? Hasher.fullHash(of: url) { [weak self] _ in
                            !(self?.cancelled ?? true)
                        } : nil)
                        if let localFull {
                            let verified = hashed.filter { $0.fullHash == localFull }
                            if !verified.isEmpty {
                                item.level = .verified
                                item.matches = verified
                            } else {
                                // Fingerprints matched but the full contents differ: treat as not backed up.
                                item.level = .missing
                                item.matches = []
                            }
                        }
                    }
                } else if item.level == .nameAndSize,
                          sameName.allSatisfy({ $0.fingerprint != nil || $0.fullHash != nil }) {
                    // Same name and size, but the contents are known and different (cameras reuse names).
                    item.level = .missing
                    item.matches = []
                }
            }
            items.append(item)
        }
        progress(files.count, files.count, "")
        return items
    }

    static func summary(_ items: [CardCheckItem]) -> CardCheckSummary {
        var summary = CardCheckSummary()
        for item in items {
            summary.counts[item.level, default: 0] += 1
            summary.bytes[item.level, default: 0] += item.size
        }
        return summary
    }

    static func csv(_ items: [CardCheckItem], drives: [Int64: Drive]) -> String {
        func quote(_ s: String) -> String { "\"" + s.replacingOccurrences(of: "\"", with: "\"\"") + "\"" }
        var lines = ["File,Size (bytes),Result,Found on drive,Path on drive"]
        for item in items {
            let match = item.matches.first
            lines.append([quote(item.relativePath), String(item.size), quote(item.level.title),
                          quote(match.flatMap { drives[$0.driveID]?.displayName } ?? ""),
                          quote(match?.path ?? "")].joined(separator: ","))
        }
        return lines.joined(separator: "\n") + "\n"
    }
}
