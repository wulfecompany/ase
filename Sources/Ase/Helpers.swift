import AppKit
import CBRAW
import Foundation

/// Optional outside tools Ase can use for formats macOS can't read by itself.
enum ExternalTools {
    /// ffmpeg is optional: Ase uses it only for files macOS can't open (MKV, WebM, some MXF/AVI).
    static var ffmpeg: URL? { find("ffmpeg") }
    static var ffprobe: URL? { find("ffprobe") }

    private static func find(_ name: String) -> URL? {
        var folders = ["/opt/homebrew/bin", "/usr/local/bin", "/opt/local/bin"]
        if let custom = UserDefaults.standard.string(forKey: "ffmpegFolder"), !custom.isEmpty {
            folders.insert(custom, at: 0)
        }
        folders.append(AppPaths.dataFolder.appendingPathComponent("bin").path)
        for folder in folders {
            let url = URL(fileURLWithPath: folder).appendingPathComponent(name)
            if FileManager.default.isExecutableFile(atPath: url.path) { return url }
        }
        return nil
    }

    /// Runs a tool and returns its standard output, or nil if it failed or took too long.
    static func run(_ tool: URL, _ arguments: [String], timeout: TimeInterval = 60) -> Data? {
        let process = Process()
        process.executableURL = tool
        process.arguments = arguments
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        do { try process.run() } catch { return nil }
        let deadline = DispatchTime.now() + timeout
        let timer = DispatchWorkItem { if process.isRunning { process.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: deadline, execute: timer)
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        timer.cancel()
        return process.terminationStatus == 0 ? data : nil
    }

    /// Runs a tool for its effect and returns its exit status (-1 if it couldn't start or timed out).
    static func runStatus(_ tool: URL, _ arguments: [String], timeout: TimeInterval) -> Int32 {
        let process = Process()
        process.executableURL = tool
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        do { try process.run() } catch { return -1 }
        let timer = DispatchWorkItem { if process.isRunning { process.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: timer)
        process.waitUntilExit()
        timer.cancel()
        return process.terminationReason == .exit ? process.terminationStatus : -1
    }
}

/// Loads the Blackmagic RAW SDK: the copy inside Ase.app first, then any installed copy.
enum BRAW {
    static let isAvailable: Bool = {
        var folders: [String] = []
        if let own = Bundle.main.privateFrameworksPath { folders.append(own) }
        // Only copies matching the headers Ase was built with: other versions (e.g. DaVinci Resolve's)
        // can lay out the SDK differently and crash.
        folders.append("/Applications/Blackmagic RAW/Blackmagic RAW SDK/Mac/Libraries")
        for folder in folders where ase_braw_load(folder) == 1 { return true }
        return false
    }()
}

enum Format {
    static func bytes(_ count: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: count, countStyle: .file)
    }

    static func duration(_ seconds: Double) -> String {
        let s = Int(seconds.rounded())
        if s >= 3600 { return String(format: "%d:%02d:%02d", s / 3600, (s / 60) % 60, s % 60) }
        return String(format: "%d:%02d", s / 60, s % 60)
    }

    /// "312 hours", "45 min".
    static func hours(_ seconds: Double) -> String {
        if seconds >= 3600 { return "\(Int((seconds / 3600).rounded()).formatted()) hours" }
        return "\(Int((seconds / 60).rounded())) min"
    }

    static func date(_ date: Date?) -> String {
        guard let date else { return "—" }
        return date.formatted(date: .abbreviated, time: .shortened)
    }

    static func relative(_ date: Date?) -> String {
        guard let date else { return "never" }
        return date.formatted(.relative(presentation: .named))
    }

    static func percent(_ part: Int64, of whole: Int64) -> String {
        guard whole > 0 else { return "—" }
        return "\(Int((Double(part) / Double(whole) * 100).rounded(.down)))%"
    }
}

/// Plain-text activity log at ~/Library/Logs/Ase/Ase.log (Help ▸ Open Activity Log).
enum Log {
    static let url: URL = {
        let folder = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Logs/Ase", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder.appendingPathComponent("Ase.log")
    }()
    private static let queue = DispatchQueue(label: "ase.log")

    static func write(_ message: String) {
        let line = "\(ISO8601DateFormatter().string(from: Date()))  \(message)\n"
        queue.async {
            if let handle = try? FileHandle(forWritingTo: url) {
                handle.seekToEndOfFile()
                handle.write(Data(line.utf8))
                try? handle.close()
            } else {
                try? Data(line.utf8).write(to: url)
            }
        }
    }
}
