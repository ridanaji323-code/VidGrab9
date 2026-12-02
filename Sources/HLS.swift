import Foundation
import CommonCrypto

enum HLSError: LocalizedError {
    case http(Int)
    case unsupported(String)
    case emptyPlaylist
    case badPlaylist
    case decryptFailed

    var errorDescription: String? {
        switch self {
        case .http(let code): return "Server answered HTTP \(code)"
        case .unsupported(let reason): return reason
        case .emptyPlaylist: return "The playlist has no segments"
        case .badPlaylist: return "Could not read the playlist"
        case .decryptFailed: return "Could not decrypt a segment"
        }
    }
}

func hlsFetch(_ url: URL, referer: URL?) async throws -> Data {
    let request = DownloadManager.request(for: url, referer: referer)
    let (data, response) = try await URLSession.shared.data(for: request)
    if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
        throw HLSError.http(http.statusCode)
    }
    return data
}

struct HLSSegment {
    let url: URL
    let keyURL: URL?
    let iv: Data
}

/// State of one HLS download. It keeps its position, so it can be paused and resumed.
final class HLSJob {
    let segments: [HLSSegment]
    let tempURL: URL
    let baseName: String
    let fileExtension: String

    var nextIndex = 0
    var bytes: Int64

    private var handle: FileHandle?
    private var keys: [URL: Data] = [:]

    init(segments: [HLSSegment], tempURL: URL, baseName: String, fileExtension: String, bytes: Int64) {
        self.segments = segments
        self.tempURL = tempURL
        self.baseName = baseName
        self.fileExtension = fileExtension
        self.bytes = bytes
    }

    // MARK: File output

    func append(_ data: Data) throws {
        if handle == nil {
            handle = try FileHandle(forWritingTo: tempURL)
            _ = try handle?.seekToEnd()
        }
        try handle?.write(contentsOf: data)
    }

    func closeFile() throws {
        try handle?.close()
        handle = nil
    }

    func discard() {
        try? handle?.close()
        handle = nil
        try? FileManager.default.removeItem(at: tempURL)
    }

    // MARK: Keys

    func key(for url: URL, referer: URL?) async throws -> Data {
        if let cached = keys[url] { return cached }
        let data = try await hlsFetch(url, referer: referer)
        keys[url] = data
        return data
    }

    static func decrypt(_ data: Data, key: Data, iv: Data) -> Data? {
        guard key.count == kCCKeySizeAES128, iv.count == kCCBlockSizeAES128 else { return nil }
        let input = [UInt8](data)
        let keyBytes = [UInt8](key)
        let ivBytes = [UInt8](iv)
        let capacity = input.count + kCCBlockSizeAES128
        var output = [UInt8](repeating: 0, count: capacity)
        var moved = 0
        let status = CCCrypt(CCOperation(kCCDecrypt),
                             CCAlgorithm(kCCAlgorithmAES),
                             CCOptions(kCCOptionPKCS7Padding),
                             keyBytes, keyBytes.count,
                             ivBytes,
                             input, input.count,
                             &output, capacity,
                             &moved)
        guard status == Int32(kCCSuccess) else { return nil }
        return Data(output[0..<moved])
    }

    // MARK: Playlist parsing

    static func prepare(url: URL, referer: URL?) async throws -> HLSJob {
        var playlistURL = url
        var text = try await playlistText(playlistURL, referer: referer)

        // Master playlist: take the variant with the highest bandwidth.
        if text.contains("#EXT-X-STREAM-INF") {
            guard let variant = bestVariant(in: text, base: playlistURL) else {
                throw HLSError.badPlaylist
            }
            playlistURL = variant
            text = try await playlistText(playlistURL, referer: referer)
        }
        return try await build(text: text, playlistURL: playlistURL, referer: referer)
    }

    private static func playlistText(_ url: URL, referer: URL?) async throws -> String {
        let data = try await hlsFetch(url, referer: referer)
        guard let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1),
              text.contains("#EXTM3U") else {
            throw HLSError.badPlaylist
        }
        return text
    }

    private static func bestVariant(in text: String, base: URL) -> URL? {
        let lines = text.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }
        var best: (bandwidth: Int, url: URL)?
        var i = 0
        while i < lines.count {
            let line = lines[i]
            if line.hasPrefix("#EXT-X-STREAM-INF:") {
                let attrs = attributes(String(line.dropFirst("#EXT-X-STREAM-INF:".count)))
                let bandwidth = Int(attrs["BANDWIDTH"] ?? "") ?? 0
                var j = i + 1
                while j < lines.count && (lines[j].isEmpty || lines[j].hasPrefix("#")) {
                    j += 1
                }
                if j < lines.count, let candidate = URL(string: lines[j], relativeTo: base)?.absoluteURL {
                    if best == nil || bandwidth > best!.bandwidth {
                        best = (bandwidth, candidate)
                    }
                }
                i = j
            }
            i += 1
        }
        return best?.url
    }

    private static func build(text: String, playlistURL: URL, referer: URL?) async throws -> HLSJob {
        var segments: [HLSSegment] = []
        var firstSequence = 0
        var keyURL: URL?
        var keyIV: Data?
        var mapURL: URL?

        for raw in text.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty { continue }

            if line.hasPrefix("#EXT-X-MEDIA-SEQUENCE:") {
                firstSequence = Int(line.dropFirst("#EXT-X-MEDIA-SEQUENCE:".count)) ?? 0
            } else if line.hasPrefix("#EXT-X-KEY:") {
                let attrs = attributes(String(line.dropFirst("#EXT-X-KEY:".count)))
                let method = attrs["METHOD"] ?? "NONE"
                if method == "NONE" {
                    keyURL = nil
                    keyIV = nil
                } else if method == "AES-128" {
                    guard let uri = attrs["URI"],
                          let resolved = URL(string: uri, relativeTo: playlistURL)?.absoluteURL else {
                        throw HLSError.badPlaylist
                    }
                    keyURL = resolved
                    if let ivText = attrs["IV"] {
                        keyIV = hexData(ivText)
                    } else {
                        keyIV = nil
                    }
                } else {
                    throw HLSError.unsupported("This stream is protected (\(method)) and cannot be downloaded.")
                }
            } else if line.hasPrefix("#EXT-X-MAP:") {
                let attrs = attributes(String(line.dropFirst("#EXT-X-MAP:".count)))
                if let uri = attrs["URI"] {
                    mapURL = URL(string: uri, relativeTo: playlistURL)?.absoluteURL
                }
            } else if line.hasPrefix("#EXT-X-BYTERANGE") {
                throw HLSError.unsupported("Byte-range HLS streams are not supported.")
            } else if line.hasPrefix("#") {
                continue
            } else if let resolved = URL(string: line, relativeTo: playlistURL)?.absoluteURL {
                let number = firstSequence + segments.count
                let iv = keyURL == nil ? Data() : ivData(keyIV, sequence: number)
                segments.append(HLSSegment(url: resolved, keyURL: keyURL, iv: iv))
            }
        }

        guard !segments.isEmpty else { throw HLSError.emptyPlaylist }

        var initData = Data()
        if let map = mapURL {
            initData = try await hlsFetch(map, referer: referer)
        }

        let firstExtension = segments[0].url.pathExtension.lowercased()
        let fragmented = mapURL != nil || ["m4s", "mp4", "m4v", "cmfv"].contains(firstExtension)
        let fileExtension = fragmented ? "mp4" : "ts"

        let temp = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString + ".part")
        guard FileManager.default.createFile(atPath: temp.path, contents: initData) else {
            throw HLSError.badPlaylist
        }

        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let name = "stream-" + formatter.string(from: Date())

        return HLSJob(segments: segments,
                      tempURL: temp,
                      baseName: name,
                      fileExtension: fileExtension,
                      bytes: Int64(initData.count))
    }

    /// Parses `KEY=VALUE,KEY="VALUE"` attribute lists.
    static func attributes(_ text: String) -> [String: String] {
        var result: [String: String] = [:]
        var key = ""
        var value = ""
        var readingKey = true
        var inQuotes = false

        for ch in text {
            if readingKey {
                if ch == "=" {
                    readingKey = false
                } else {
                    key.append(ch)
                }
            } else if ch == "\"" {
                inQuotes.toggle()
            } else if ch == "," && !inQuotes {
                result[key.trimmingCharacters(in: .whitespaces)] = value
                key = ""
                value = ""
                readingKey = true
            } else {
                value.append(ch)
            }
        }
        if !key.isEmpty {
            result[key.trimmingCharacters(in: .whitespaces)] = value
        }
        return result
    }

    private static func hexData(_ text: String) -> Data? {
        var hex = text
        if hex.hasPrefix("0x") || hex.hasPrefix("0X") {
            hex = String(hex.dropFirst(2))
        }
        if hex.count % 2 != 0 { hex = "0" + hex }
        var data = Data()
        var index = hex.startIndex
        while index < hex.endIndex {
            let next = hex.index(index, offsetBy: 2)
            guard let byte = UInt8(hex[index..<next], radix: 16) else { return nil }
            data.append(byte)
            index = next
        }
        return data
    }

    private static func ivData(_ iv: Data?, sequence: Int) -> Data {
        if let iv = iv {
            if iv.count < 16 {
                return Data(repeating: 0, count: 16 - iv.count) + iv
            }
            return iv
        }
        // No IV in the playlist: the spec says to use the segment number.
        var bytes = [UInt8](repeating: 0, count: 16)
        var value = UInt64(sequence)
        for i in 0..<8 {
            bytes[15 - i] = UInt8(value & 0xff)
            value >>= 8
        }
        return Data(bytes)
    }
}
