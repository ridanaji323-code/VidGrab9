import Foundation
import SwiftUI
import AVFoundation

/// One download shown in the "In progress" list (plain file or HLS stream).
final class ActiveDownload: ObservableObject, Identifiable {
    enum Kind { case file, hls }
    enum State { case running, paused, failed }

    let id = UUID()
    let url: URL
    let referer: URL?
    let kind: Kind

    @Published var progress: Double = 0
    @Published var bytes: Int64 = 0
    @Published var state: State = .running
    @Published var error: String?
    @Published var detail: String = ""

    // Plain file downloads
    var task: URLSessionDownloadTask?
    var resumeData: Data?

    // HLS downloads
    var hlsTask: Task<Void, Never>?
    var hls: HLSJob?

    init(url: URL, referer: URL?, kind: Kind) {
        self.url = url
        self.referer = referer
        self.kind = kind
    }

    var displayName: String {
        if kind == .hls {
            return "Stream from " + (url.host ?? url.absoluteString)
        }
        let name = url.lastPathComponent
        return name.isEmpty ? (url.host ?? url.absoluteString) : name
    }
}

final class DownloadManager: NSObject, ObservableObject, URLSessionDownloadDelegate {
    static let shared = DownloadManager()

    static let userAgent =
        "Mozilla/5.0 (iPhone; CPU iPhone OS 15_8 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/15.6 Mobile/15E148 Safari/604.1"

    @Published var active: [ActiveDownload] = []
    @Published var files: [URL] = []
    @Published var extracting: Set<URL> = []
    @Published var notice: String?

    let folder: URL
    private var session: URLSession!

    private override init() {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        folder = docs.appendingPathComponent("Downloads", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        super.init()
        session = URLSession(configuration: .default, delegate: self, delegateQueue: nil)
        refresh()
    }

    // MARK: - Helpers

    static func parse(_ text: String) -> URL? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              url.host != nil else { return nil }
        return url
    }

    static func request(for url: URL, referer: URL?) -> URLRequest {
        var request = URLRequest(url: url)
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        if let referer = referer {
            request.setValue(referer.absoluteString, forHTTPHeaderField: "Referer")
        }
        return request
    }

    func uniqueURL(base: String, ext: String) -> URL {
        var candidate = folder.appendingPathComponent(base + "." + ext)
        var i = 1
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = folder.appendingPathComponent("\(base) (\(i)).\(ext)")
            i += 1
        }
        return candidate
    }

    // MARK: - Starting downloads

    func start(_ url: URL, referer: URL? = nil) {
        if url.absoluteString.lowercased().contains(".m3u8") {
            startHLS(url, referer: referer)
        } else {
            startFile(url, referer: referer)
        }
    }

    private func startFile(_ url: URL, referer: URL?) {
        let item = ActiveDownload(url: url, referer: referer, kind: .file)
        let task = session.downloadTask(with: DownloadManager.request(for: url, referer: referer))
        item.task = task
        DispatchQueue.main.async { self.active.append(item) }
        task.resume()
    }

    private func startHLS(_ url: URL, referer: URL?) {
        let item = ActiveDownload(url: url, referer: referer, kind: .hls)
        item.detail = "Reading playlist…"
        DispatchQueue.main.async { self.active.append(item) }
        runHLS(item)
    }

    // MARK: - Pause / resume / cancel

    func pause(_ item: ActiveDownload) {
        guard item.state == .running else { return }
        switch item.kind {
        case .file:
            item.task?.cancel(byProducingResumeData: { data in
                DispatchQueue.main.async { item.resumeData = data }
            })
        case .hls:
            item.hlsTask?.cancel()
        }
        item.state = .paused
    }

    func resume(_ item: ActiveDownload) {
        guard item.state == .paused || item.state == .failed else { return }
        item.error = nil
        item.state = .running
        switch item.kind {
        case .file:
            let task: URLSessionDownloadTask
            if let data = item.resumeData {
                task = session.downloadTask(withResumeData: data)
            } else {
                item.progress = 0
                task = session.downloadTask(with: DownloadManager.request(for: item.url, referer: item.referer))
            }
            item.resumeData = nil
            item.task = task
            task.resume()
        case .hls:
            runHLS(item)
        }
    }

    func cancel(_ item: ActiveDownload) {
        item.task?.cancel()
        item.hlsTask?.cancel()
        item.hls?.discard()
        active.removeAll { $0.id == item.id }
    }

    // MARK: - Files

    func delete(_ file: URL) {
        try? FileManager.default.removeItem(at: file)
        refresh()
    }

    func refresh() {
        let list = (try? FileManager.default.contentsOfDirectory(
            at: folder,
            includingPropertiesForKeys: [.creationDateKey],
            options: [.skipsHiddenFiles])) ?? []
        files = list.sorted { a, b in
            let da = (try? a.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? Date.distantPast
            let db = (try? b.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? Date.distantPast
            return da > db
        }
    }

    // MARK: - Audio extraction

    /// Saves the audio track of a video as an .m4a file next to it.
    func extractAudio(from file: URL) {
        guard !extracting.contains(file) else { return }
        extracting.insert(file)

        DispatchQueue.global(qos: .userInitiated).async {
            let asset = AVURLAsset(url: file)
            guard !asset.tracks(withMediaType: .audio).isEmpty,
                  let exporter = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetAppleM4A) else {
                DispatchQueue.main.async {
                    self.extracting.remove(file)
                    self.notice = "No audio track that iOS can read was found in this file."
                }
                return
            }

            let base = file.deletingPathExtension().lastPathComponent
            let output = self.uniqueURL(base: base, ext: "m4a")
            exporter.outputURL = output
            exporter.outputFileType = .m4a

            exporter.exportAsynchronously {
                DispatchQueue.main.async {
                    self.extracting.remove(file)
                    if exporter.status == .completed {
                        self.refresh()
                    } else {
                        try? FileManager.default.removeItem(at: output)
                        self.notice = "Audio extraction failed: " + (exporter.error?.localizedDescription ?? "unknown error")
                    }
                }
            }
        }
    }

    // MARK: - HLS

    private func runHLS(_ item: ActiveDownload) {
        item.hlsTask = Task { [weak self, weak item] in
            guard let self = self, let item = item else { return }
            do {
                try await self.performHLS(item)
            } catch {
                if Task.isCancelled { return }
                let message = error.localizedDescription
                DispatchQueue.main.async {
                    item.error = message
                    item.state = .failed
                }
            }
        }
    }

    private func performHLS(_ item: ActiveDownload) async throws {
        if item.hls == nil {
            item.hls = try await HLSJob.prepare(url: item.url, referer: item.referer)
        }
        guard let job = item.hls else { return }
        let total = job.segments.count

        while job.nextIndex < total {
            try Task.checkCancellation()
            let segment = job.segments[job.nextIndex]
            var data = try await hlsFetch(segment.url, referer: item.referer)

            if let keyURL = segment.keyURL {
                let key = try await job.key(for: keyURL, referer: item.referer)
                guard let plain = HLSJob.decrypt(data, key: key, iv: segment.iv) else {
                    throw HLSError.decryptFailed
                }
                data = plain
            }

            try Task.checkCancellation()
            try job.append(data)
            job.nextIndex += 1
            job.bytes += Int64(data.count)

            let done = job.nextIndex
            let bytes = job.bytes
            DispatchQueue.main.async {
                item.progress = Double(done) / Double(total)
                item.bytes = bytes
                item.detail = "Segment \(done)/\(total)"
            }
        }

        try job.closeFile()
        let destination = uniqueURL(base: job.baseName, ext: job.fileExtension)
        try FileManager.default.moveItem(at: job.tempURL, to: destination)
        DispatchQueue.main.async {
            self.active.removeAll { $0.id == item.id }
            self.refresh()
        }
    }

    // MARK: - URLSessionDownloadDelegate

    func urlSession(_ session: URLSession,
                    downloadTask: URLSessionDownloadTask,
                    didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64,
                    totalBytesExpectedToWrite: Int64) {
        let id = downloadTask.taskIdentifier
        DispatchQueue.main.async {
            guard let item = self.active.first(where: { $0.task?.taskIdentifier == id }) else { return }
            item.bytes = totalBytesWritten
            if totalBytesExpectedToWrite > 0 {
                item.progress = Double(totalBytesWritten) / Double(totalBytesExpectedToWrite)
            }
        }
    }

    func urlSession(_ session: URLSession,
                    downloadTask: URLSessionDownloadTask,
                    didFinishDownloadingTo location: URL) {
        let id = downloadTask.taskIdentifier

        if let http = downloadTask.response as? HTTPURLResponse,
           !(200..<300).contains(http.statusCode) {
            fail(id, "Server answered HTTP \(http.statusCode)")
            return
        }

        let destination = uniqueDestination(for: downloadTask)
        do {
            try FileManager.default.moveItem(at: location, to: destination)
            DispatchQueue.main.async {
                self.active.removeAll { $0.task?.taskIdentifier == id }
                self.refresh()
            }
        } catch {
            fail(id, error.localizedDescription)
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let error = error as NSError? else { return }
        if error.code == NSURLErrorCancelled { return }
        let resume = error.userInfo[NSURLSessionDownloadTaskResumeData] as? Data
        let id = task.taskIdentifier
        DispatchQueue.main.async {
            guard let item = self.active.first(where: { $0.task?.taskIdentifier == id }) else { return }
            item.resumeData = resume
            item.error = error.localizedDescription
            item.state = .failed
        }
    }

    private func fail(_ id: Int, _ message: String) {
        DispatchQueue.main.async {
            guard let item = self.active.first(where: { $0.task?.taskIdentifier == id }) else { return }
            item.error = message
            item.state = .failed
        }
    }

    private func uniqueDestination(for task: URLSessionDownloadTask) -> URL {
        var name = task.response?.suggestedFilename
            ?? task.originalRequest?.url?.lastPathComponent
            ?? "video"
        name = name.components(separatedBy: CharacterSet(charactersIn: "/\\:?*\"<>|")).joined(separator: "_")
        if name.isEmpty { name = "video" }

        var ext = (name as NSString).pathExtension
        if ext.isEmpty {
            let mime = task.response?.mimeType ?? ""
            if mime.contains("webm") {
                ext = "webm"
            } else if mime.contains("quicktime") {
                ext = "mov"
            } else if mime.hasPrefix("audio/") {
                ext = mime.contains("mpeg") ? "mp3" : "m4a"
            } else {
                ext = "mp4"
            }
            name += "." + ext
        }

        let base = (name as NSString).deletingPathExtension
        return uniqueURL(base: base, ext: ext)
    }
}
