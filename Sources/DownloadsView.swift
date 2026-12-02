import SwiftUI
import AVKit
import AVFoundation

struct FileItem: Identifiable {
    let id = UUID()
    let url: URL
}

struct DownloadsView: View {
    @ObservedObject private var manager = DownloadManager.shared
    @State private var urlText = ""
    @State private var message: String?
    @State private var playing: FileItem?
    @State private var sharing: FileItem?

    var body: some View {
        NavigationView {
            List {
                Section(header: Text("Direct link (mp4, mp3, m3u8…)")) {
                    TextField("https://example.com/video.mp4", text: $urlText)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .disableAutocorrection(true)
                    HStack {
                        Button("Paste") { urlText = UIPasteboard.general.string ?? "" }
                        Spacer()
                        Button("Download") { addURL() }
                    }
                    .buttonStyle(.borderless)
                    if let message = message {
                        Text(message).font(.footnote).foregroundColor(.red)
                    }
                }

                if !manager.active.isEmpty {
                    Section(header: Text("In progress (\(manager.active.count))")) {
                        ForEach(manager.active) { item in
                            ActiveRow(item: item)
                        }
                    }
                }

                Section(header: Text("Files (\(manager.files.count))")) {
                    if manager.files.isEmpty {
                        Text("Nothing downloaded yet").foregroundColor(.secondary)
                    }
                    ForEach(manager.files, id: \.self) { url in
                        Button {
                            open(url)
                        } label: {
                            FileRow(url: url, busy: manager.extracting.contains(url))
                        }
                        .swipeActions(edge: .leading) {
                            Button {
                                sharing = FileItem(url: url)
                            } label: {
                                Label("Share", systemImage: "square.and.arrow.up")
                            }
                            .tint(.blue)
                        }
                        .swipeActions(edge: .trailing) {
                            Button(role: .destructive) {
                                manager.delete(url)
                            } label: {
                                Label("Delete", systemImage: "trash")
                            }
                            if MediaFiles.canExtractAudio(url) {
                                Button {
                                    manager.extractAudio(from: url)
                                } label: {
                                    Label("Audio", systemImage: "music.note")
                                }
                                .tint(.orange)
                            }
                        }
                        .contextMenu {
                            Button {
                                sharing = FileItem(url: url)
                            } label: {
                                Label("Share / Save", systemImage: "square.and.arrow.up")
                            }
                            if MediaFiles.canExtractAudio(url) {
                                Button {
                                    manager.extractAudio(from: url)
                                } label: {
                                    Label("Extract audio (M4A)", systemImage: "music.note")
                                }
                            }
                            Button(role: .destructive) {
                                manager.delete(url)
                            } label: {
                                Label("Delete", systemImage: "trash")
                            }
                        }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("VidGrab")
            .sheet(item: $playing) { item in
                PlayerView(url: item.url)
            }
            .alert("VidGrab", isPresented: Binding(
                get: { manager.notice != nil },
                set: { if !$0 { manager.notice = nil } }
            )) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(manager.notice ?? "")
            }
        }
        .navigationViewStyle(.stack)
        .sheet(item: $sharing) { item in
            ShareSheet(items: [item.url])
        }
    }

    private func open(_ url: URL) {
        if MediaFiles.isPlayable(url) {
            playing = FileItem(url: url)
        } else {
            // webm / ts / mkv / ogg: iOS cannot play them, so hand them to another app (e.g. VLC).
            sharing = FileItem(url: url)
        }
    }

    private func addURL() {
        guard let url = DownloadManager.parse(urlText) else {
            message = "Invalid link. It must start with http:// or https://"
            return
        }
        message = nil
        manager.start(url)
        urlText = ""
    }
}

struct ActiveRow: View {
    @ObservedObject var item: ActiveDownload
    @ObservedObject private var manager = DownloadManager.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Image(systemName: item.kind == .hls ? "dot.radiowaves.left.and.right" : "arrow.down.circle")
                    .foregroundColor(.accentColor)
                Text(item.displayName).lineLimit(1)
            }

            if let error = item.error {
                Text(error).font(.footnote).foregroundColor(.red)
            } else {
                ProgressView(value: item.progress)
                Text(statusText).font(.caption).foregroundColor(.secondary)
            }

            HStack(spacing: 20) {
                if item.state == .running {
                    Button("Pause") { manager.pause(item) }
                } else {
                    Button(item.state == .failed ? "Retry" : "Resume") { manager.resume(item) }
                }
                Button("Cancel", role: .destructive) { manager.cancel(item) }
            }
            .font(.footnote)
            .buttonStyle(.borderless)
        }
        .padding(.vertical, 2)
    }

    private var statusText: String {
        var parts: [String] = []
        if item.state == .paused { parts.append("Paused") }
        parts.append(ByteCountFormatter.string(fromByteCount: item.bytes, countStyle: .file))
        if item.progress > 0 { parts.append("\(Int(item.progress * 100))%") }
        if item.kind == .hls && !item.detail.isEmpty { parts.append(item.detail) }
        return parts.joined(separator: " • ")
    }
}

struct FileRow: View {
    let url: URL
    let busy: Bool

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: iconName)
                .font(.title2)
                .foregroundColor(.accentColor)
                .frame(width: 30)
            VStack(alignment: .leading, spacing: 2) {
                Text(url.lastPathComponent)
                    .lineLimit(2)
                    .foregroundColor(.primary)
                Text(subtitle)
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
            if busy {
                Spacer()
                ProgressView()
            }
        }
    }

    private var iconName: String {
        if MediaFiles.isAudio(url) { return "music.note" }
        if MediaFiles.isPlayable(url) { return "play.rectangle.fill" }
        return "doc.fill"
    }

    private var subtitle: String {
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        var text = ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file)
        if busy {
            text += " • extracting audio…"
        } else if !MediaFiles.isPlayable(url) {
            text += " • open with another app (VLC)"
        }
        return text
    }
}

struct PlayerView: View {
    let url: URL
    @State private var player: AVPlayer

    init(url: URL) {
        self.url = url
        _player = State(initialValue: AVPlayer(url: url))
    }

    var body: some View {
        VideoPlayer(player: player)
            .ignoresSafeArea()
            .onAppear {
                try? AVAudioSession.sharedInstance().setCategory(.playback)
                player.play()
            }
            .onDisappear { player.pause() }
    }
}

struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
