import SwiftUI
import WebKit

/// Owns the WKWebView and collects media URLs that pages load.
final class BrowserModel: NSObject, ObservableObject, WKNavigationDelegate, WKScriptMessageHandler {
    @Published var address = "https://www.google.com"
    @Published var found: [MediaInfo] = []
    @Published var canGoBack = false
    @Published var isLoading = false

    let webView: WKWebView

    override init() {
        let config = WKWebViewConfiguration()
        config.allowsInlineMediaPlayback = true

        let controller = WKUserContentController()
        controller.addUserScript(
            WKUserScript(source: BrowserModel.sniffer,
                         injectionTime: .atDocumentStart,
                         forMainFrameOnly: false))
        config.userContentController = controller

        webView = WKWebView(frame: .zero, configuration: config)
        super.init()

        controller.add(self, name: "media")
        webView.navigationDelegate = self
        webView.allowsBackForwardNavigationGestures = true
        load(address)
    }

    func load(_ text: String) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }

        var url: URL?
        if t.hasPrefix("http://") || t.hasPrefix("https://") {
            url = URL(string: t)
        } else if t.contains(".") && !t.contains(" ") {
            url = URL(string: "https://" + t)
        }
        if url == nil {
            var comps = URLComponents(string: "https://www.google.com/search")!
            comps.queryItems = [URLQueryItem(name: "q", value: t)]
            url = comps.url
        }
        if let url = url {
            webView.load(URLRequest(url: url))
        }
    }

    // MARK: WKNavigationDelegate

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        isLoading = true
        found.removeAll()
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        sync()
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        isLoading = false
        sync()
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        isLoading = false
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        isLoading = false
    }

    private func sync() {
        canGoBack = webView.canGoBack
        if let url = webView.url {
            address = url.absoluteString
        }
    }

    // MARK: WKScriptMessageHandler

    func userContentController(_ userContentController: WKUserContentController,
                               didReceive message: WKScriptMessage) {
        guard let string = message.body as? String, let url = URL(string: string) else { return }
        if found.contains(where: { $0.url == url }) { return }
        if found.count >= 60 { return }
        found.append(MediaInfo(url: url))
        probe(url)
    }

    /// Asks the server for the type and size of a found URL (HEAD request).
    private func probe(_ url: URL) {
        var request = DownloadManager.request(for: url, referer: webView.url)
        request.httpMethod = "HEAD"
        request.timeoutInterval = 15

        URLSession.shared.dataTask(with: request) { [weak self] _, response, _ in
            guard let http = response as? HTTPURLResponse else { return }
            let mime = http.mimeType?.lowercased()
            let length = http.expectedContentLength

            DispatchQueue.main.async {
                guard let self = self,
                      let index = self.found.firstIndex(where: { $0.url == url }) else { return }
                if length > 0 {
                    self.found[index].size = length
                }
                if let mime = mime {
                    if mime.hasPrefix("audio/") {
                        self.found[index].kind = .audio
                    } else if mime.hasPrefix("video/") {
                        self.found[index].kind = .video
                    } else if mime.contains("mpegurl") {
                        self.found[index].kind = .stream
                    }
                }
            }
        }.resume()
    }

    // JavaScript injected into every page/frame: reports <video>/<audio>/<source> URLs
    // and requests (XHR, fetch, resource timing) that point to media files or HLS playlists.
    static let sniffer = #"""
    (function () {
      if (window.__vgInstalled) return;
      window.__vgInstalled = true;

      function post(u) {
        try {
          if (!u || typeof u !== 'string') return;
          var abs = new URL(u, location.href).href;
          if (/^https?:/i.test(abs)) {
            window.webkit.messageHandlers.media.postMessage(abs);
          }
        } catch (e) {}
      }

      var FILE = /\.(mp4|m4v|mov|webm|mkv|mp3|m4a|aac|ogg|opus|wav|flac|m3u8)(\?|#|$)/i;
      function check(u) {
        try { if (typeof u === 'string' && FILE.test(u)) post(u); } catch (e) {}
      }

      function scan() {
        document.querySelectorAll('video, audio, source').forEach(function (el) {
          post(el.currentSrc || el.src);
        });
        try {
          performance.getEntriesByType('resource').forEach(function (e) { check(e.name); });
        } catch (e) {}
      }

      var open = XMLHttpRequest.prototype.open;
      XMLHttpRequest.prototype.open = function (m, u) {
        check(u);
        return open.apply(this, arguments);
      };

      var f = window.fetch;
      if (f) {
        window.fetch = function (input) {
          try { check(typeof input === 'string' ? input : input.url); } catch (e) {}
          return f.apply(this, arguments);
        };
      }

      setInterval(scan, 1500);
    })();
    """#
}

struct WebContainer: UIViewRepresentable {
    let webView: WKWebView

    func makeUIView(context: Context) -> WKWebView { webView }
    func updateUIView(_ uiView: WKWebView, context: Context) {}
}

struct BrowserView: View {
    @StateObject private var model = BrowserModel()
    @State private var showFound = false

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Button {
                    model.webView.goBack()
                } label: {
                    Image(systemName: "chevron.left")
                }
                .disabled(!model.canGoBack)

                TextField("Search or enter address", text: $model.address, onCommit: {
                    model.load(model.address)
                })
                .textFieldStyle(.roundedBorder)
                .keyboardType(.webSearch)
                .textInputAutocapitalization(.never)
                .disableAutocorrection(true)

                Button {
                    if model.isLoading {
                        model.webView.stopLoading()
                    } else {
                        model.webView.reload()
                    }
                } label: {
                    Image(systemName: model.isLoading ? "xmark" : "arrow.clockwise")
                }
            }
            .padding(8)

            WebContainer(webView: model.webView)
        }
        .overlay(alignment: .bottomTrailing) {
            if !model.found.isEmpty {
                Button {
                    showFound = true
                } label: {
                    Label("\(model.found.count)", systemImage: "arrow.down.circle.fill")
                        .font(.headline)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 12)
                        .background(Color.accentColor)
                        .foregroundColor(.white)
                        .clipShape(Capsule())
                }
                .padding(16)
            }
        }
        .sheet(isPresented: $showFound) {
            FoundSheet(model: model)
        }
    }
}

struct FoundSheet: View {
    enum Filter: String, CaseIterable, Identifiable {
        case all = "All"
        case video = "Video"
        case audio = "Audio"

        var id: String { rawValue }
    }

    @ObservedObject var model: BrowserModel
    @Environment(\.dismiss) private var dismiss
    @State private var started = Set<URL>()
    @State private var filter: Filter = .all

    private var items: [MediaInfo] {
        model.found.filter { info in
            switch filter {
            case .all: return true
            case .video: return info.kind == .video || info.kind == .stream
            case .audio: return info.kind == .audio
            }
        }
    }

    var body: some View {
        NavigationView {
            VStack(spacing: 0) {
                Picker("Type", selection: $filter) {
                    ForEach(Filter.allCases) { option in
                        Text(option.rawValue).tag(option)
                    }
                }
                .pickerStyle(.segmented)
                .padding()

                List(items) { info in
                    row(info)
                }
            }
            .navigationTitle("Media found")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("Download all") { downloadAll() }
                        .disabled(items.isEmpty)
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }

    private func row(_ info: MediaInfo) -> some View {
        HStack(spacing: 12) {
            Image(systemName: info.kind.icon)
                .frame(width: 24)
                .foregroundColor(.accentColor)
            VStack(alignment: .leading, spacing: 2) {
                Text(displayName(info))
                    .lineLimit(1)
                Text(info.summary)
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
            Spacer()
            Button(started.contains(info.url) ? "Added" : "Download") {
                download(info)
            }
            .buttonStyle(.borderless)
            .disabled(started.contains(info.url))
        }
    }

    private func displayName(_ info: MediaInfo) -> String {
        let name = info.url.lastPathComponent
        return name.isEmpty ? (info.url.host ?? "media") : name
    }

    private func download(_ info: MediaInfo) {
        guard !started.contains(info.url) else { return }
        DownloadManager.shared.start(info.url, referer: model.webView.url)
        started.insert(info.url)
    }

    private func downloadAll() {
        for info in items {
            download(info)
        }
    }
}
