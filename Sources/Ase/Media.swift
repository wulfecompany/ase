import AVFoundation
import CBRAW
import CoreGraphics
import Foundation
import ImageIO
import MediaToolbox
import QuickLookThumbnailing
import UniformTypeIdentifiers
import VideoToolbox

/// Details read from an image, video or audio file.
struct MediaInfo {
    var width: Int?
    var height: Int?
    var duration: Double?
    var fps: Double?
    var codec: String?
    var camera: String?
    var taken: Date?
}

enum Media {
    /// Lets AVFoundation use Apple's pro decoders (MXF, ProRes RAW and any installed pro formats).
    static func registerProDecoders() {
        VTRegisterProfessionalVideoWorkflowVideoDecoders()
        MTRegisterProfessionalVideoWorkflowFormatReaders()
    }

    // MARK: Details

    static func info(for url: URL, kind: FileKind) async -> MediaInfo? {
        let ext = url.pathExtension.lowercased()
        switch kind {
        case .image: return imageInfo(url)
        case .video:
            if ext == "braw" { return brawInfo(url) }
            if let info = await avInfo(url), info.duration != nil { return info }
            return ffprobeInfo(url)
        case .audio:
            if let info = await avInfo(url) { return info }
            return ffprobeInfo(url)
        default: return nil
        }
    }

    private static let exifDate: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy:MM:dd HH:mm:ss"
        return f
    }()

    static func imageInfo(_ url: URL) -> MediaInfo? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] else { return nil }
        var info = MediaInfo()
        info.width = props[kCGImagePropertyPixelWidth] as? Int
        info.height = props[kCGImagePropertyPixelHeight] as? Int
        if let orientation = props[kCGImagePropertyOrientation] as? Int, orientation >= 5,
           let w = info.width, let h = info.height {
            info.width = h
            info.height = w
        }
        if let tiff = props[kCGImagePropertyTIFFDictionary] as? [CFString: Any] {
            let make = (tiff[kCGImagePropertyTIFFMake] as? String) ?? ""
            let model = (tiff[kCGImagePropertyTIFFModel] as? String) ?? ""
            let camera = model.lowercased().hasPrefix(make.lowercased().split(separator: " ").first.map(String.init) ?? "~")
                ? model : [make, model].filter { !$0.isEmpty }.joined(separator: " ")
            if !camera.isEmpty { info.camera = camera.trimmingCharacters(in: .whitespaces) }
        }
        if let exif = props[kCGImagePropertyExifDictionary] as? [CFString: Any],
           let taken = exif[kCGImagePropertyExifDateTimeOriginal] as? String {
            info.taken = exifDate.date(from: taken)
        }
        info.codec = (CGImageSourceGetType(source) as String?).flatMap { UTType($0)?.localizedDescription }
        return info
    }

    static func avInfo(_ url: URL) async -> MediaInfo? {
        let asset = AVURLAsset(url: url)
        guard let (duration, tracks, metadata) = try? await asset.load(.duration, .tracks, .commonMetadata) else { return nil }
        var info = MediaInfo()
        if duration.isNumeric, duration.seconds > 0 { info.duration = duration.seconds }
        if let video = tracks.first(where: { $0.mediaType == .video }),
           let (size, transform, fps, formats) = try? await video.load(.naturalSize, .preferredTransform,
                                                                       .nominalFrameRate, .formatDescriptions) {
            let rect = CGRect(origin: .zero, size: size).applying(transform)
            info.width = Int(abs(rect.width).rounded())
            info.height = Int(abs(rect.height).rounded())
            if fps > 0 { info.fps = Double(fps) }
            if let format = formats.first { info.codec = codecName(CMFormatDescriptionGetMediaSubType(format)) }
        } else if let audio = tracks.first(where: { $0.mediaType == .audio }),
                  let formats = try? await audio.load(.formatDescriptions), let format = formats.first {
            info.codec = codecName(CMFormatDescriptionGetMediaSubType(format))
        }
        for item in metadata where item.commonKey == .commonKeyModel || item.commonKey == .commonKeyMake {
            if let value = try? await item.load(.stringValue), !value.isEmpty {
                info.camera = info.camera.map { $0.contains(value) ? $0 : "\($0) \(value)" } ?? value
            }
        }
        if let created = metadata.first(where: { $0.commonKey == .commonKeyCreationDate }),
           let date = try? await created.load(.dateValue) {
            info.taken = date
        }
        return info
    }

    static func codecName(_ code: FourCharCode) -> String {
        let known: [String: String] = [
            "avc1": "H.264", "avc3": "H.264", "hvc1": "HEVC", "hev1": "HEVC", "apcn": "ProRes 422",
            "apch": "ProRes 422 HQ", "apcs": "ProRes 422 LT", "apco": "ProRes 422 Proxy", "ap4h": "ProRes 4444",
            "ap4x": "ProRes 4444 XQ", "aprn": "ProRes RAW", "aprh": "ProRes RAW HQ", "mp4v": "MPEG-4",
            "jpeg": "Motion JPEG", "dvh1": "Dolby Vision", "av01": "AV1", "vp09": "VP9", "mp4a": "AAC",
            "lpcm": "PCM", "sowt": "PCM", "twos": "PCM", "alac": "Apple Lossless", ".mp3": "MP3",
            "AVdh": "DNxHD", "AVdn": "DNxHR", "xd5c": "XDCAM HD422", "ac-3": "AC-3",
        ]
        let chars = [24, 16, 8, 0].map { Character(UnicodeScalar(UInt8((code >> $0) & 0xFF))) }
        let string = String(chars)
        return known[string] ?? string.trimmingCharacters(in: .whitespaces)
    }

    static func brawInfo(_ url: URL) -> MediaInfo? {
        guard BRAW.isAvailable else { return nil }
        var raw = ase_braw_info()
        guard ase_braw_read_info(url.path, &raw) == 1 else { return nil }
        var info = MediaInfo(width: Int(raw.width), height: Int(raw.height), codec: "Blackmagic RAW")
        if raw.frameRate > 0 {
            info.fps = Double(raw.frameRate)
            info.duration = Double(raw.frameCount) / Double(raw.frameRate)
        }
        let camera = withUnsafePointer(to: raw.camera) {
            $0.withMemoryRebound(to: CChar.self, capacity: 128) { String(cString: $0) }
        }
        if !camera.isEmpty { info.camera = camera }
        return info
    }

    static func ffprobeInfo(_ url: URL) -> MediaInfo? {
        guard let probe = ExternalTools.ffprobe,
              let data = ExternalTools.run(probe, ["-v", "error", "-print_format", "json", "-show_format",
                                                   "-show_streams", url.path], timeout: 30),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        var info = MediaInfo()
        if let format = json["format"] as? [String: Any], let d = format["duration"] as? String {
            info.duration = Double(d)
        }
        let streams = (json["streams"] as? [[String: Any]]) ?? []
        if let video = streams.first(where: { $0["codec_type"] as? String == "video" }) {
            info.width = video["width"] as? Int
            info.height = video["height"] as? Int
            info.codec = (video["codec_long_name"] as? String) ?? (video["codec_name"] as? String)
            if let rate = video["avg_frame_rate"] as? String {
                let parts = rate.split(separator: "/").compactMap { Double($0) }
                if parts.count == 2, parts[1] > 0 { info.fps = parts[0] / parts[1] }
            }
        } else if let audio = streams.first(where: { $0["codec_type"] as? String == "audio" }) {
            info.codec = audio["codec_name"] as? String
        }
        return info
    }

    // MARK: Thumbnails

    /// Longest side of an image thumbnail; video grids use cells half this size.
    static var thumbnailSize: CGFloat {
        let stored = UserDefaults.standard.integer(forKey: "thumbnailSize")
        return CGFloat(stored > 0 ? stored : 360)
    }

    /// Makes a JPEG thumbnail, or says why it couldn't.
    static func thumbnailOrReason(for url: URL, kind: FileKind) async -> (Data?, String?) {
        if let data = await thumbnail(for: url, kind: kind) { return (data, nil) }
        let ext = url.pathExtension.lowercased()
        let reason: String
        switch ext {
        case "r3d": reason = "RED RAW (.r3d) thumbnails aren't supported."
        case "ari", "arx": reason = "ARRIRAW thumbnails aren't supported."
        case "crm": reason = "Canon Cinema RAW Light thumbnails aren't supported."
        case "braw" where !BRAW.isAvailable: reason = "The Blackmagic RAW library is missing from Ase."
        default:
            if kind == .video && ExternalTools.ffmpeg == nil && !FileKind.appleVideo.contains(ext) {
                reason = "macOS can't play this format. Installing ffmpeg may fix it (see Settings ▸ Formats)."
            } else {
                reason = "Couldn't get a picture from this file. It may be damaged, empty or still copying."
            }
        }
        return (nil, reason)
    }

    /// Makes a JPEG thumbnail: a still for images/documents, a 2×2 grid of frames for video.
    static func thumbnail(for url: URL, kind: FileKind) async -> Data? {
        let image: CGImage?
        switch kind {
        case .image:
            if let still = imageThumbnail(url) { image = still } else { image = await quickLookThumbnail(url) }
        case .video: image = await videoGrid(url)
        case .document: image = await quickLookThumbnail(url)
        default: image = nil
        }
        return image.flatMap(jpeg)
    }

    static func imageThumbnail(_ url: URL) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary)
        else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageIfAbsent: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: thumbnailSize,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        guard let thumb = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        // Some RAW files embed a tiny preview: fall back to a full decode if it's far too small.
        if max(thumb.width, thumb.height) < Int(thumbnailSize) / 3 {
            var always = options
            always[kCGImageSourceCreateThumbnailFromImageAlways] = true
            return CGImageSourceCreateThumbnailAtIndex(source, 0, always as CFDictionary) ?? thumb
        }
        return thumb
    }

    static func quickLookThumbnail(_ url: URL) async -> CGImage? {
        let request = QLThumbnailGenerator.Request(fileAt: url, size: CGSize(width: thumbnailSize, height: thumbnailSize),
                                                   scale: 1, representationTypes: .thumbnail)
        return try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: request).cgImage
    }

    /// Positions (0...1) of the four frames in a video grid.
    static let gridPositions: [Double] = [0.1, 0.35, 0.6, 0.85]

    static func videoGrid(_ url: URL) async -> CGImage? {
        let ext = url.pathExtension.lowercased()
        var frames: [CGImage] = []
        if ext == "braw" {
            frames = brawFrames(url)
        } else {
            frames = await avFrames(url)
            if frames.isEmpty { frames = ffmpegFrames(url) }
        }
        if frames.isEmpty { return nil }
        return grid(frames)
    }

    static func avFrames(_ url: URL) async -> [CGImage] {
        let asset = AVURLAsset(url: url)
        guard let duration = try? await asset.load(.duration), duration.isNumeric, duration.seconds > 0 else { return [] }
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        let cell = thumbnailSize / 2 * 1.5
        generator.maximumSize = CGSize(width: cell, height: cell)
        // Nearby keyframes are much faster to read than exact frames, especially on spinning drives.
        let tolerance = CMTime(seconds: min(2, duration.seconds / 20), preferredTimescale: 600)
        generator.requestedTimeToleranceBefore = tolerance
        generator.requestedTimeToleranceAfter = tolerance
        var frames: [CGImage] = []
        for position in gridPositions {
            let time = CMTime(seconds: duration.seconds * position, preferredTimescale: 600)
            if let (image, _) = try? await generator.image(at: time) { frames.append(image) }
        }
        return frames
    }

    static func ffmpegFrames(_ url: URL) -> [CGImage] {
        guard let ffmpeg = ExternalTools.ffmpeg, let info = ffprobeInfo(url), let duration = info.duration,
              duration > 0 else { return [] }
        let width = Int(thumbnailSize / 2 * 1.5)
        return gridPositions.compactMap { position in
            let data = ExternalTools.run(ffmpeg, ["-v", "error", "-ss", String(format: "%.2f", duration * position),
                                                  "-i", url.path, "-frames:v", "1", "-vf", "scale=\(width):-2",
                                                  "-f", "image2pipe", "-c:v", "mjpeg", "-"], timeout: 60)
            guard let data, let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
            return CGImageSourceCreateImageAtIndex(source, 0, nil)
        }
    }

    private final class FrameBox {
        var frames: [Int: CGImage] = [:]
        let lock = NSLock()
    }

    static func brawFrames(_ url: URL) -> [CGImage] {
        guard BRAW.isAvailable else { return [] }
        var raw = ase_braw_info()
        guard ase_braw_read_info(url.path, &raw) == 1, raw.frameCount > 0 else { return [] }
        let indices = gridPositions.map { UInt64(Double(raw.frameCount - 1) * $0) }
        // Eighth resolution is plenty for a thumbnail and decodes fastest.
        let scale: Int32 = raw.width >= 3000 ? 3 : 2
        let box = FrameBox()
        let context = Unmanaged.passRetained(box).toOpaque()
        defer { Unmanaged<FrameBox>.fromOpaque(context).release() }
        _ = indices.withUnsafeBufferPointer { buffer in
            ase_braw_extract_frames(url.path, buffer.baseAddress, Int32(buffer.count), scale, { ctx, slot, w, h, rgba, size in
                guard let ctx, let rgba, size >= w * h * 4 else { return }
                let box = Unmanaged<FrameBox>.fromOpaque(ctx).takeUnretainedValue()
                let data = Data(bytes: rgba, count: Int(w * h * 4)) as CFData
                guard let provider = CGDataProvider(data: data),
                      let image = CGImage(width: Int(w), height: Int(h), bitsPerComponent: 8, bitsPerPixel: 32,
                                          bytesPerRow: Int(w) * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                          bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                                          provider: provider, decode: nil, shouldInterpolate: true,
                                          intent: .defaultIntent) else { return }
                box.lock.lock()
                box.frames[Int(slot)] = image
                box.lock.unlock()
            }, context)
        }
        return box.frames.keys.sorted().compactMap { box.frames[$0] }
    }

    /// Lays out up to four frames as a 2×2 grid with a thin dark gutter.
    static func grid(_ frames: [CGImage]) -> CGImage? {
        guard let first = frames.first else { return nil }
        if frames.count == 1 { return first }
        let aspect = max(0.4, min(2.5, Double(first.width) / Double(max(first.height, 1))))
        let cellW = (thumbnailSize / 2).rounded()
        let cellH = (cellW / aspect).rounded()
        let gap: CGFloat = 2
        let size = CGSize(width: cellW * 2 + gap, height: cellH * 2 + gap)
        guard let ctx = CGContext(data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8,
                                  bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        ctx.setFillColor(CGColor(gray: 0.08, alpha: 1))
        ctx.fill(CGRect(origin: .zero, size: size))
        ctx.interpolationQuality = .high
        for (i, frame) in frames.prefix(4).enumerated() {
            let col = CGFloat(i % 2), row = CGFloat(i / 2)
            // Core Graphics draws from the bottom up, so the first row goes at the top.
            let cell = CGRect(x: col * (cellW + gap), y: (1 - row) * (cellH + gap), width: cellW, height: cellH)
            ctx.saveGState()
            ctx.clip(to: cell)
            ctx.draw(frame, in: aspectFill(CGSize(width: frame.width, height: frame.height), into: cell))
            ctx.restoreGState()
        }
        return ctx.makeImage()
    }

    private static func aspectFill(_ image: CGSize, into cell: CGRect) -> CGRect {
        let scale = max(cell.width / image.width, cell.height / image.height)
        let size = CGSize(width: image.width * scale, height: image.height * scale)
        return CGRect(x: cell.midX - size.width / 2, y: cell.midY - size.height / 2, width: size.width, height: size.height)
    }

    static func jpeg(_ image: CGImage) -> Data? {
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: 0.72] as CFDictionary)
        return CGImageDestinationFinalize(dest) ? data as Data : nil
    }
}
