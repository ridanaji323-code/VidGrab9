import Foundation

/// What a sniffed URL probably is.
enum MediaKind {
    case video, audio, stream, unknown

    var title: String {
        switch self {
        case .video: return "Video"
        case .audio: return "Audio"
        case .stream: return "Stream (HLS)"
        case .unknown: return "File"
        }
    }

    var icon: String {
        switch self {
        case .video: return "film"
        case .audio: return "music.note"
        case .stream: return "dot.radiowaves.left.and.right"
        case .unknown: return "doc"
        }
    }
}

/// A media URL found in the browser, with type and size once the server answered.
struct MediaInfo: Identifiable, Equatable {
    let url: URL
    var kind: MediaKind
    var size: Int64?

    var id: URL { url }

    init(url: URL) {
        self.url = url
        self.kind = MediaInfo.guessKind(url)
        self.size = nil
    }

    static func guessKind(_ url: URL) -> MediaKind {
        let ext = url.pathExtension.lowercased()
        if ["mp4", "m4v", "mov", "webm", "mkv"].contains(ext) { return .video }
        if ["mp3", "m4a", "aac", "ogg", "oga", "opus", "wav", "flac"].contains(ext) { return .audio }
        if ext == "m3u8" { return .stream }
        return .unknown
    }

    var summary: String {
        var parts = [kind.title]
        let ext = url.pathExtension.uppercased()
        if !ext.isEmpty && kind != .stream {
            parts.append(ext)
        }
        if let size = size {
            parts.append(ByteCountFormatter.string(fromByteCount: size, countStyle: .file))
        }
        return parts.joined(separator: " • ")
    }
}

/// Helpers for files already saved on the device.
enum MediaFiles {
    /// Formats AVPlayer can open.
    static let playable: Set<String> = ["mp4", "m4v", "mov", "m4a", "mp3", "aac", "wav", "caf"]
    static let audio: Set<String> = ["m4a", "mp3", "aac", "wav", "caf", "ogg", "opus", "flac"]
    /// Containers AVFoundation can pull the audio track out of.
    static let convertible: Set<String> = ["mp4", "m4v", "mov"]

    static func fileExtension(_ url: URL) -> String {
        return url.pathExtension.lowercased()
    }

    static func isPlayable(_ url: URL) -> Bool {
        return playable.contains(fileExtension(url))
    }

    static func isAudio(_ url: URL) -> Bool {
        return audio.contains(fileExtension(url))
    }

    static func canExtractAudio(_ url: URL) -> Bool {
        return convertible.contains(fileExtension(url))
    }
}
