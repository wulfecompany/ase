import AppKit
import Foundation

/// A drive, card or network share that is plugged in right now.
struct MountedVolume: Identifiable, Hashable {
    /// Stable identity: the volume UUID where macOS has one, else name + capacity.
    let volumeID: String
    let url: URL
    let name: String
    let capacity: Int64
    let freeSpace: Int64
    let format: String
    let isInternal: Bool
    let isNetwork: Bool

    var id: String { volumeID }

    static let keys: [URLResourceKey] = [
        .volumeUUIDStringKey, .volumeNameKey, .volumeTotalCapacityKey, .volumeAvailableCapacityKey,
        .volumeLocalizedFormatDescriptionKey, .volumeIsInternalKey, .volumeIsLocalKey,
        .volumeIsRootFileSystemKey, .volumeIsBrowsableKey,
    ]

    init?(url: URL) {
        guard let values = try? url.resourceValues(forKeys: Set(Self.keys)) else { return nil }
        if values.volumeIsRootFileSystem == true || values.volumeIsBrowsable == false { return nil }
        // Skip macOS's own hidden system volumes.
        if url.path.hasPrefix("/System/Volumes") || url.path == "/" { return nil }
        let name = values.volumeName ?? url.lastPathComponent
        let capacity = Int64(values.volumeTotalCapacity ?? 0)
        self.url = url
        self.name = name
        self.capacity = capacity
        self.freeSpace = Int64(values.volumeAvailableCapacity ?? 0)
        self.format = values.volumeLocalizedFormatDescription ?? ""
        self.isInternal = values.volumeIsInternal ?? false
        self.isNetwork = !(values.volumeIsLocal ?? true)
        if let uuid = values.volumeUUIDString, !uuid.isEmpty {
            volumeID = uuid
        } else {
            volumeID = "name:\(name)|\(capacity)"
        }
    }

    /// Treats a plain folder as if it were a drive (self-test and screenshots only).
    init(testFolder url: URL, id: String) {
        self.url = url
        name = url.lastPathComponent
        capacity = 2_000_000_000_000
        freeSpace = 750_000_000_000
        format = "ExFAT"
        isInternal = false
        isNetwork = false
        volumeID = id
    }

    static func all() -> [MountedVolume] {
        (FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: keys, options: [.skipHiddenVolumes]) ?? [])
            .compactMap(MountedVolume.init(url:))
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// The mounted volume that holds this file or folder.
    static func containing(_ url: URL) -> MountedVolume? {
        guard let volumeURL = try? url.resourceValues(forKeys: [.volumeURLKey]).volume else { return nil }
        return MountedVolume(url: volumeURL)
    }
}

/// Calls back whenever a volume is mounted or unmounted.
final class VolumeWatcher {
    private var observers: [NSObjectProtocol] = []

    init(onChange: @escaping () -> Void) {
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification,
                     NSWorkspace.didRenameVolumeNotification] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { _ in onChange() })
        }
    }

    deinit {
        observers.forEach { NSWorkspace.shared.notificationCenter.removeObserver($0) }
    }
}
