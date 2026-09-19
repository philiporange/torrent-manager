/**
 EPUB reader.

 The book is downloaded, expanded to a temporary directory and rendered a
 chapter at a time in WebKit, loading each XHTML file straight from disk so the
 book's own stylesheets, fonts and images resolve relatively — exactly as the
 publisher laid them out. On top of that goes a small stylesheet for the things
 a reader controls: text size, theme and comfortable margins.

 Position is remembered per book (chapter plus scroll offset), so reopening a
 500-page novel returns to the same paragraph.
 */

import SwiftUI
import WebKit

// MARK: - Reader settings

enum ReaderTheme: String, CaseIterable, Identifiable {
    case system, light, sepia, dark

    var id: String { rawValue }
    var label: String { rawValue.capitalized }

    /// Page and ink colours as CSS, resolved against the device appearance for `.system`.
    func colors(dark: Bool) -> (background: String, text: String) {
        switch self {
        case .system: return dark ? ("#111111", "#e8e8e8") : ("#ffffff", "#1a1a1a")
        case .light: return ("#ffffff", "#1a1a1a")
        case .sepia: return ("#f6ecd9", "#4a3c2c")
        case .dark: return ("#111111", "#e8e8e8")
        }
    }

    var isDarkPage: Bool {
        self == .dark
    }
}

// MARK: - Reader

struct EPUBReaderView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme

    let item: MediaItem
    var displayTitle: String?

    @AppStorage("readerFontScale") private var fontScale = 1.0
    @AppStorage("readerTheme") private var themeRaw = ReaderTheme.system.rawValue

    @State private var state: LoadState = .loading
    @State private var chapterIndex = 0
    @State private var restoreOffset: Double?
    @State private var currentOffset: Double = 0
    @State private var showChapters = false

    private var theme: ReaderTheme { ReaderTheme(rawValue: themeRaw) ?? .system }

    private enum LoadState {
        case loading
        case ready(EPUBDocument)
        case failed(String)
    }

    var body: some View {
        NavigationStack {
            Group {
                switch state {
                case .loading:
                    ProgressView("Opening book…")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                case .failed(let message):
                    ContentUnavailableView("Can't Open Book", systemImage: "book.closed", description: Text(message))
                case .ready(let document):
                    reader(document)
                }
            }
            .navigationTitle(title)
            .inlineTitle()
            .toolbar { toolbar }
            .sheet(isPresented: $showChapters) {
                if case .ready(let document) = state {
                    EPUBChapterList(chapters: document.chapters, current: chapterIndex) { index in
                        chapterIndex = index
                        restoreOffset = 0
                        showChapters = false
                    }
                }
            }
        }
        .task { await load() }
        .onDisappear { saveProgress() }
    }

    private var title: String {
        if case .ready(let document) = state { return document.title }
        return displayTitle ?? item.filename
    }

    // MARK: Reader body

    @ViewBuilder
    private func reader(_ document: EPUBDocument) -> some View {
        let chapter = document.chapters[min(chapterIndex, document.chapters.count - 1)]
        VStack(spacing: 0) {
            EPUBWebView(chapter: chapter,
                        root: document.root,
                        fontScale: fontScale,
                        theme: theme,
                        prefersDarkAppearance: colorScheme == .dark,
                        restoreOffset: $restoreOffset,
                        currentOffset: $currentOffset)
            chapterBar(document)
        }
        .onChange(of: chapterIndex) { saveProgress() }
    }

    private func chapterBar(_ document: EPUBDocument) -> some View {
        HStack {
            Button {
                move(by: -1, in: document)
            } label: {
                Image(systemName: "chevron.left")
            }
            .disabled(chapterIndex == 0)

            Spacer()

            VStack(spacing: 2) {
                Text(document.chapters[min(chapterIndex, document.chapters.count - 1)].title)
                    .font(.caption.weight(.medium))
                    .lineLimit(1)
                Text("\(chapterIndex + 1) of \(document.chapters.count)")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            .onTapGesture { showChapters = true }

            Spacer()

            Button {
                move(by: 1, in: document)
            } label: {
                Image(systemName: "chevron.right")
            }
            .disabled(chapterIndex >= document.chapters.count - 1)
        }
        .buttonStyle(.plain)
        .foregroundStyle(Color.appAccent)
        .padding(.horizontal, 20)
        .padding(.vertical, 10)
        .background(.ultraThinMaterial)
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .cancellationAction) {
            Button {
                dismiss()
            } label: {
                Image(systemName: "xmark")
            }
        }
        ToolbarItem(placement: .primaryAction) {
            Menu {
                Picker("Theme", selection: $themeRaw) {
                    ForEach(ReaderTheme.allCases) { theme in
                        Text(theme.label).tag(theme.rawValue)
                    }
                }
                Section("Text size") {
                    Button {
                        fontScale = max(0.7, fontScale - 0.1)
                    } label: {
                        Label("Smaller", systemImage: "textformat.size.smaller")
                    }
                    Button {
                        fontScale = min(2.2, fontScale + 0.1)
                    } label: {
                        Label("Larger", systemImage: "textformat.size.larger")
                    }
                }
                Button {
                    showChapters = true
                } label: {
                    Label("Contents", systemImage: "list.bullet")
                }
            } label: {
                Image(systemName: "textformat")
            }
        }
    }

    // MARK: Loading

    private func load() async {
        guard case .loading = state, let path = item.downloadPath else {
            if item.downloadPath == nil { state = .failed("This file cannot be downloaded from the server.") }
            return
        }
        do {
            let file = try await APIClient.shared.downloadToTemporaryFile(path: path, filename: item.filename)
            // Unzipping a few hundred entries is real work; keep it off the main actor.
            let document = try await Task.detached(priority: .userInitiated) {
                try EPUBDocument.open(fileURL: file)
            }.value

            let progress = EPUBProgressStore.progress(for: item.resumeKey)
            chapterIndex = min(progress?.chapter ?? 0, document.chapters.count - 1)
            restoreOffset = progress?.offset
            state = .ready(document)
        } catch {
            state = .failed(error.localizedDescription)
        }
    }

    private func move(by delta: Int, in document: EPUBDocument) {
        let target = chapterIndex + delta
        guard document.chapters.indices.contains(target) else { return }
        saveProgress()
        chapterIndex = target
        restoreOffset = 0
    }

    private func saveProgress() {
        guard case .ready = state else { return }
        EPUBProgressStore.record(key: item.resumeKey, chapter: chapterIndex, offset: currentOffset)
    }
}

// MARK: - Chapter list

private struct EPUBChapterList: View {
    @Environment(\.dismiss) private var dismiss

    let chapters: [EPUBChapter]
    let current: Int
    let onSelect: (Int) -> Void

    var body: some View {
        NavigationStack {
            List(chapters) { chapter in
                Button {
                    onSelect(chapter.index)
                } label: {
                    HStack {
                        Text(chapter.title)
                            .lineLimit(2)
                        Spacer()
                        if chapter.index == current {
                            Image(systemName: "book.fill")
                                .foregroundStyle(Color.appAccent)
                        }
                    }
                }
                .buttonStyle(.plain)
            }
            .navigationTitle("Contents")
            .inlineTitle()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}

// MARK: - Web view

/**
 One chapter in WebKit.

 The book's own markup is left untouched; the injected stylesheet only sets page
 colours, text scale and margins, and it uses `!important` because publisher
 stylesheets routinely hard-code both colours and font sizes.
 */
private struct EPUBWebView {
    let chapter: EPUBChapter
    let root: URL
    let fontScale: Double
    let theme: ReaderTheme
    let prefersDarkAppearance: Bool
    @Binding var restoreOffset: Double?
    @Binding var currentOffset: Double

    @MainActor
    func makeCoordinator() -> Coordinator { Coordinator(self) }

    @MainActor
    fileprivate func makeWebView(coordinator: Coordinator) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.suppressesIncrementalRendering = false
        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.navigationDelegate = coordinator
        #if os(iOS)
        webView.scrollView.contentInsetAdjustmentBehavior = .always
        webView.backgroundColor = .clear
        webView.isOpaque = false
        #endif
        coordinator.webView = webView
        coordinator.load(chapter: chapter, root: root)
        return webView
    }

    @MainActor
    fileprivate func update(coordinator: Coordinator) {
        coordinator.parent = self
        coordinator.load(chapter: chapter, root: root)
        coordinator.applyStyle()
    }

    /// CSS applied on top of the publisher's own stylesheet.
    fileprivate var styleSheet: String {
        let colors = theme.colors(dark: prefersDarkAppearance)
        let scale = Int(fontScale * 100)
        return """
        :root { color-scheme: \(theme.isDarkPage || (theme == .system && prefersDarkAppearance) ? "dark" : "light"); }
        html { -webkit-text-size-adjust: \(scale)%; }
        body {
            background: \(colors.background) !important;
            color: \(colors.text) !important;
            margin: 0 auto !important;
            padding: 16px 20px 40px !important;
            max-width: 44em;
            line-height: 1.55;
            font-family: -apple-system, Georgia, serif;
        }
        p, div, span, li, td { color: \(colors.text) !important; }
        h1, h2, h3, h4, h5, h6 { color: \(colors.text) !important; line-height: 1.25; }
        a { color: #4aa3ff !important; }
        img, svg, image { max-width: 100% !important; height: auto !important; }
        pre, code { white-space: pre-wrap; word-wrap: break-word; }
        """
    }

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate {
        var parent: EPUBWebView
        weak var webView: WKWebView?
        private var loadedChapter: URL?
        private var scrollTask: Task<Void, Never>?

        init(_ parent: EPUBWebView) {
            self.parent = parent
        }

        deinit { scrollTask?.cancel() }

        func load(chapter: EPUBChapter, root: URL) {
            guard loadedChapter != chapter.url, let webView else { return }
            loadedChapter = chapter.url
            webView.loadFileURL(chapter.url, allowingReadAccessTo: root)
        }

        func applyStyle() {
            let css = parent.styleSheet.replacingOccurrences(of: "\n", with: " ")
            let script = """
            (function() {
                var style = document.getElementById('tm-reader-style');
                if (!style) {
                    style = document.createElement('style');
                    style.id = 'tm-reader-style';
                    document.documentElement.appendChild(style);
                }
                style.textContent = "\(css.replacingOccurrences(of: "\"", with: "\\\""))";
            })();
            """
            webView?.evaluateJavaScript(script)
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            applyStyle()
            restoreScrollPosition()
            trackScrolling()
        }

        private func restoreScrollPosition() {
            guard let offset = parent.restoreOffset, offset > 0 else {
                parent.restoreOffset = nil
                return
            }
            parent.restoreOffset = nil
            // Layout settles a beat after didFinish, so scroll on the next runloop.
            let script = """
            setTimeout(function() {
                var height = document.body.scrollHeight - window.innerHeight;
                window.scrollTo(0, height * \(offset));
            }, 50);
            """
            webView?.evaluateJavaScript(script)
        }

        /// Report scroll position back so it can be persisted on dismissal.
        private func trackScrolling() {
            let script = """
            (function() {
                if (window.__tmScrollHooked) return;
                window.__tmScrollHooked = true;
                window.addEventListener('scroll', function() {
                    window.__tmOffset = window.scrollY / Math.max(1, document.body.scrollHeight - window.innerHeight);
                }, { passive: true });
            })();
            """
            webView?.evaluateJavaScript(script)
            // One poller at a time: didFinish runs again on every chapter change.
            scrollTask?.cancel()
            scrollTask = Task { [weak self] in
                while !Task.isCancelled, let self, let webView = self.webView {
                    try? await Task.sleep(for: .seconds(2))
                    guard !Task.isCancelled else { return }
                    let value = try? await webView.evaluateJavaScript("window.__tmOffset || 0")
                    if let offset = value as? Double, offset.isFinite {
                        self.parent.currentOffset = min(max(offset, 0), 1)
                    }
                }
            }
        }

        /// Keep internal links inside the book; send external ones to the browser.
        func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                     decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void) {
            guard let url = navigationAction.request.url else { return decisionHandler(.allow) }
            if url.isFileURL { return decisionHandler(.allow) }
            #if os(iOS)
            UIApplication.shared.open(url)
            #else
            NSWorkspace.shared.open(url)
            #endif
            decisionHandler(.cancel)
        }
    }
}

#if os(iOS)
extension EPUBWebView: UIViewRepresentable {
    func makeUIView(context: Context) -> WKWebView { makeWebView(coordinator: context.coordinator) }
    func updateUIView(_ webView: WKWebView, context: Context) { update(coordinator: context.coordinator) }
}
#else
extension EPUBWebView: NSViewRepresentable {
    func makeNSView(context: Context) -> WKWebView { makeWebView(coordinator: context.coordinator) }
    func updateNSView(_ webView: WKWebView, context: Context) { update(coordinator: context.coordinator) }
}
#endif

// MARK: - Reading position

/// Chapter and scroll offset per book, alongside the audio resume positions.
enum EPUBProgressStore {
    private static let storageKey = "readingPositions"

    struct Position: Codable {
        var chapter: Int
        var offset: Double
    }

    private static func load() -> [String: Position] {
        guard let data = UserDefaults.standard.data(forKey: storageKey),
              let all = try? JSONDecoder().decode([String: Position].self, from: data) else { return [:] }
        return all
    }

    static func progress(for book: String) -> Position? {
        load()[book]
    }

    static func record(key book: String, chapter: Int, offset: Double) {
        var all = load()
        all[book] = Position(chapter: chapter, offset: offset.isFinite ? offset : 0)
        if let data = try? JSONEncoder().encode(all) {
            UserDefaults.standard.set(data, forKey: storageKey)
        }
    }
}
