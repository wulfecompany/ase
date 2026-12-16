import CXXHash
import Darwin
import Foundation

/// File fingerprints and full hashes, using xxHash (XXH3-128): the same family offload tools use.
enum Hasher {
    /// Bytes read from the start, middle and end of a file for its quick fingerprint.
    static let sampleSize = 1 << 20 // 1 MB

    /// A quick fingerprint: XXH3 of the file size plus three 1 MB samples. Files of 3 MB or less are
    /// hashed whole, so their fingerprint is also their full hash.
    static func fingerprint(of url: URL, size: Int64) -> (fingerprint: String, fullHash: String?)? {
        guard let file = OpenFile(url) else { return nil }
        guard let state = XXH3_createState() else { return nil }
        defer { XXH3_freeState(state) }
        XXH3_128bits_reset(state)
        var buffer = [UInt8](repeating: 0, count: sampleSize)
        if size <= Int64(sampleSize * 3) {
            guard let full = hashWhole(file: file, state: state, buffer: &buffer) else { return nil }
            return ("q" + full, full)
        }
        var sizeLE = size.littleEndian
        _ = withUnsafeBytes(of: &sizeLE) { XXH3_128bits_update(state, $0.baseAddress, 8) }
        for offset in [Int64(0), size / 2 - Int64(sampleSize / 2), size - Int64(sampleSize)] {
            let n = buffer.withUnsafeMutableBytes { pread(file.fd, $0.baseAddress, sampleSize, off_t(offset)) }
            guard n == sampleSize else { return nil }
            _ = buffer.withUnsafeBytes { XXH3_128bits_update(state, $0.baseAddress, sampleSize) }
        }
        return ("q" + hex(XXH3_128bits_digest(state)), nil)
    }

    /// The full XXH3-128 hash of every byte. `progress` gets bytes read so far; return false to stop.
    static func fullHash(of url: URL, progress: ((Int64) -> Bool)? = nil) -> String? {
        guard let file = OpenFile(url) else { return nil }
        guard let state = XXH3_createState() else { return nil }
        defer { XXH3_freeState(state) }
        XXH3_128bits_reset(state)
        var buffer = [UInt8](repeating: 0, count: 8 << 20)
        return hashWhole(file: file, state: state, buffer: &buffer, progress: progress)
    }

    private static func hashWhole(file: OpenFile, state: OpaquePointer, buffer: inout [UInt8],
                                  progress: ((Int64) -> Bool)? = nil) -> String? {
        var total: Int64 = 0
        let capacity = buffer.count
        while true {
            let n = buffer.withUnsafeMutableBytes { read(file.fd, $0.baseAddress, capacity) }
            if n < 0 { return nil }
            if n == 0 { break }
            _ = buffer.withUnsafeBytes { XXH3_128bits_update(state, $0.baseAddress, n) }
            total += Int64(n)
            if let progress, !progress(total) { return nil }
        }
        return hex(XXH3_128bits_digest(state))
    }

    static func hex(_ hash: XXH128_hash_t) -> String {
        String(format: "%016llx%016llx", hash.high64, hash.low64)
    }

    /// An open file descriptor that skips the disk cache (we read each file once).
    private final class OpenFile {
        let fd: Int32
        init?(_ url: URL) {
            fd = open(url.path, O_RDONLY)
            if fd < 0 { return nil }
            _ = fcntl(fd, F_NOCACHE, 1)
        }
        deinit { close(fd) }
    }
}
