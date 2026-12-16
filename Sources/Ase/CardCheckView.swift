import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct CardCheckView: View {
    @EnvironmentObject var model: AppModel
    @State private var folder: URL?
    @AppStorage("cardCheckFullVerify") private var fullVerify = true
    @State private var running = false
    @State private var progress: (done: Int, total: Int, current: String) = (0, 0, "")
    @State private var items: [CardCheckItem] = []
    @State private var showLevel: MatchLevel?
    @State private var selected: CardCheckItem.ID?
    @State private var checker: CardChecker?
    @State private var error: String?

    private var shown: [CardCheckItem] {
        let filtered = showLevel.map { level in items.filter { $0.level == level } } ?? items
        return filtered.sorted { ($0.level, $0.relativePath) < ($1.level, $1.relativePath) }
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            if running {
                VStack(spacing: 10) {
                    ProgressView(value: progress.total > 0 ? Double(progress.done) / Double(progress.total) : nil)
                        .frame(maxWidth: 420)
                    Text(progress.total > 0 ? "Checking \(progress.done.formatted()) of \(progress.total.formatted())" : "Listing files…")
                    Text(progress.current).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                        .frame(maxWidth: 520)
                    Button("Stop") { checker?.cancel() }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if items.isEmpty {
                EmptyState(symbol: "sdcard",
                           title: "Is this card already backed up?",
                           message: "Choose a card, drive or folder that's plugged in. Ase checks every file against the catalogue and tells you which ones are already on another drive, and how sure it is.")
            } else {
                summary
                Divider()
                results
            }
        }
        .navigationTitle("Card Check")
        .onAppear {
            if let demo = ProcessInfo.processInfo.environment["ASE_DEMO_CARD"], items.isEmpty, !running {
                folder = URL(fileURLWithPath: demo)
                start()
            }
        }
    }

    private var header: some View {
        HStack(spacing: 10) {
            Menu {
                ForEach(model.checkableVolumes) { volume in
                    Button("\(volume.name) (\(Format.bytes(volume.capacity)))") { folder = volume.url }
                }
                Divider()
                Button("Choose a Folder…", action: chooseFolder)
            } label: {
                Label(folder?.lastPathComponent ?? "Choose What to Check", systemImage: "sdcard")
            }
            .fixedSize()
            Toggle("Verify every byte where the drive has full hashes", isOn: $fullVerify)
                .help("Slower: reads each matching file on the card in full. Fingerprint matches are shown as \"Very likely\" either way.")
            Spacer()
            if !items.isEmpty && !running {
                Button("Export CSV…", action: exportCSV)
            }
            Button("Check") { start() }
                .keyboardShortcut(.defaultAction)
                .disabled(folder == nil || running)
        }
        .padding(12)
    }

    private var summary: some View {
        let s = CardChecker.summary(items)
        let missing = s.counts[.missing] ?? 0
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: missing == 0 ? "checkmark.seal.fill" : "exclamationmark.triangle.fill")
                    .font(.title2).foregroundStyle(missing == 0 ? .green : .orange)
                Text(headline(s)).font(.title3).fontWeight(.semibold)
            }
            if let error { Text(error).foregroundStyle(.red) }
            HStack(spacing: 8) {
                LevelTile(level: nil, count: s.total, bytes: s.bytes.values.reduce(0, +), selected: showLevel == nil) {
                    showLevel = nil
                }
                ForEach(MatchLevel.allCases.reversed()) { level in
                    LevelTile(level: level, count: s.counts[level] ?? 0, bytes: s.bytes[level] ?? 0,
                              selected: showLevel == level) { showLevel = level }
                }
            }
            Text(showLevel?.explanation ?? "Ase never deletes anything. Use this list to decide what's safe to wipe.")
                .font(.callout).foregroundStyle(.secondary)
        }
        .padding(14)
    }

    private func headline(_ s: CardCheckSummary) -> String {
        let missing = s.counts[.missing] ?? 0
        if missing == 0 && s.safe == s.total {
            return "Everything is on another drive (\(s.total.formatted()) files)."
        }
        if missing == 0 {
            return "Every file has a match, but \((s.total - s.safe).formatted()) weren't compared by contents."
        }
        return "\(missing.formatted()) of \(s.total.formatted()) files aren't on any catalogued drive."
    }

    private var results: some View {
        Table(shown, selection: $selected) {
            TableColumn("Result") { item in
                Label(item.level.title, systemImage: item.level.symbol)
                    .foregroundStyle(color(item.level))
            }
            .width(min: 110, ideal: 130)
            TableColumn("File") { item in Text(item.relativePath).lineLimit(1).truncationMode(.middle) }
                .width(min: 200, ideal: 340)
            TableColumn("Size") { item in Text(Format.bytes(item.size)).monospacedDigit() }
                .width(min: 60, ideal: 80)
            TableColumn("Found on") { item in
                if let match = item.matches.first {
                    let more = item.matches.count > 1 ? " +\(item.matches.count - 1)" : ""
                    Text((model.drive(match.driveID)?.displayName ?? "?") + more)
                        .help(item.matches.map { "\(model.drive($0.driveID)?.displayName ?? "?"): \($0.path)" }
                            .joined(separator: "\n"))
                } else {
                    Text("—").foregroundStyle(.secondary)
                }
            }
            .width(min: 100, ideal: 150)
            TableColumn("Path on that drive") { item in
                Text(item.matches.first?.path ?? "").foregroundStyle(.secondary).lineLimit(1).truncationMode(.head)
            }
        }
        .contextMenu(forSelectionType: CardCheckItem.ID.self) { ids in
            if let id = ids.first, let item = items.first(where: { $0.id == id }) {
                Button("Show on Card in Finder") { NSWorkspace.shared.activateFileViewerSelecting([item.url]) }
                if let match = item.matches.first {
                    Button("Show Match in Catalogue") { model.selection = .drive(match.driveID) }
                }
            }
        }
    }

    private func color(_ level: MatchLevel) -> Color {
        switch level {
        case .verified: return .green
        case .fingerprint: return .teal
        case .nameAndSize: return .blue
        case .sizeOnly: return .orange
        case .missing: return .red
        }
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.prompt = "Check"
        if panel.runModal() == .OK { folder = panel.url }
    }

    private func start() {
        guard let folder else { return }
        do {
            let checker = try CardChecker(folder: folder, fullVerify: fullVerify)
            self.checker = checker
            running = true
            items = []
            error = nil
            showLevel = nil
            Log.write("Card check started: \(folder.lastPathComponent)")
            Task.detached(priority: .userInitiated) {
                var last = Date.distantPast
                do {
                    let found = try checker.run { done, total, current in
                        let now = Date()
                        guard now.timeIntervalSince(last) > 0.1 || done == total else { return }
                        last = now
                        Task { @MainActor in progress = (done, total, current) }
                    }
                    await MainActor.run {
                        items = found
                        running = false
                        let s = CardChecker.summary(found)
                        Log.write("Card check done: \(s.total) files, \(s.counts[.missing] ?? 0) not found")
                    }
                } catch {
                    await MainActor.run {
                        running = false
                        if !(error is CancellationError) { self.error = error.localizedDescription }
                    }
                }
            }
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func exportCSV() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.commaSeparatedText]
        panel.nameFieldStringValue = "Card check \(folder?.lastPathComponent ?? "") \(Date().formatted(.iso8601.year().month().day())).csv"
        if panel.runModal() == .OK, let url = panel.url {
            try? CardChecker.csv(shown, drives: model.drivesByID).write(to: url, atomically: true, encoding: .utf8)
        }
    }
}

struct LevelTile: View {
    let level: MatchLevel?
    let count: Int
    let bytes: Int64
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 2) {
                Label(level?.title ?? "All files", systemImage: level?.symbol ?? "square.stack")
                    .font(.caption).foregroundStyle(.secondary)
                Text(count.formatted()).font(.title2).fontWeight(.semibold).monospacedDigit()
                Text(Format.bytes(bytes)).font(.caption2).foregroundStyle(.secondary)
            }
            .frame(minWidth: 110, alignment: .leading)
            .padding(10)
            .background(RoundedRectangle(cornerRadius: 8).fill(selected ? Color.accentColor.opacity(0.15) : Color.primary.opacity(0.04)))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(selected ? Color.accentColor : .clear))
        }
        .buttonStyle(.plain)
    }
}
