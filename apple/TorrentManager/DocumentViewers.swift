/**
 Viewers for the non-playable files that ship inside torrents.

 PDFs go through PDFKit (with the page position remembered), images get a
 zoomable view, and plain text — NFO files, cue sheets, subtitles — is shown as
 monospaced text. Everything is fetched to a temporary file first: PDFKit wants
 a document on disk, and the alternative is holding a scanned book in memory.
 */

import PDFKit
import SwiftUI

// MARK: - Entry point

struct DocumentViewerView: View {
    @Environment(\.dismiss) private var dismiss

    let item: MediaItem
    var displayTitle: String?

    @State private var state: LoadState = .loading

    private enum LoadState {
        case loading
        case ready(URL)
        case failed(String)
    }

    var body: some View {
        NavigationStack {
            Group {
                switch state {
                case .loading:
                    ProgressView("Downloading…")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                case .failed(let message):
                    ContentUnavailableView("Can't Open File", systemImage: "doc.questionmark",
                                           description: Text(message))
                case .ready(let url):
                    content(url)
                }
            }
            .navigationTitle(displayTitle ?? item.filename)
            .inlineTitle()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "xmark")
                    }
                }
            }
        }
        .task { await load() }
    }

    @ViewBuilder
    private func content(_ url: URL) -> some View {
        switch item.kind {
        case .pdf:
            PDFDocumentView(url: url, resumeKey: item.resumeKey)
                .ignoresSafeArea(edges: .bottom)
        case .image:
            ZoomableImageView(url: url)
        default:
            TextDocumentView(url: url)
        }
    }

    private func load() async {
        guard case .loading = state else { return }
        guard let path = item.downloadPath else {
            state = .failed("This file cannot be downloaded from the server.")
            return
        }
        do {
            let url = try await APIClient.shared.downloadToTemporaryFile(path: path, filename: item.filename)
            state = .ready(url)
        } catch {
            state = .failed(error.localizedDescription)
        }
    }
}

// MARK: - PDF

/// PDFKit view that reopens on the page where it was left.
private struct PDFDocumentView {
    let url: URL
    let resumeKey: String

    @MainActor
    final class Coordinator {
        weak var view: PDFView?
        var storageKey = ""

        /// Called when the viewer goes away — the page index only matters then.
        func recordPage() {
            guard let view, let document = view.document, let current = view.currentPage else { return }
            UserDefaults.standard.set(document.index(for: current), forKey: storageKey)
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    @MainActor
    fileprivate func makePDFView(coordinator: Coordinator) -> PDFView {
        let view = PDFView()
        view.autoScales = true
        view.displayMode = .singlePageContinuous
        view.displayDirection = .vertical
        coordinator.view = view
        coordinator.storageKey = "pdfPage-" + resumeKey

        if let document = PDFDocument(url: url) {
            view.document = document
            let page = UserDefaults.standard.integer(forKey: coordinator.storageKey)
            if page > 0, page < document.pageCount, let target = document.page(at: page) {
                view.go(to: target)
            }
        }
        return view
    }
}

#if os(iOS)
extension PDFDocumentView: UIViewRepresentable {
    func makeUIView(context: Context) -> PDFView { makePDFView(coordinator: context.coordinator) }
    func updateUIView(_ view: PDFView, context: Context) {}
    static func dismantleUIView(_ view: PDFView, coordinator: Coordinator) { coordinator.recordPage() }
}
#else
extension PDFDocumentView: NSViewRepresentable {
    func makeNSView(context: Context) -> PDFView { makePDFView(coordinator: context.coordinator) }
    func updateNSView(_ view: PDFView, context: Context) {}
    static func dismantleNSView(_ view: PDFView, coordinator: Coordinator) { coordinator.recordPage() }
}
#endif

// MARK: - Images

/// Pinch- and double-tap-zoomable image, for cover art and screenshots.
private struct ZoomableImageView: View {
    let url: URL

    @State private var scale: CGFloat = 1
    @State private var lastScale: CGFloat = 1

    var body: some View {
        GeometryReader { geometry in
            ScrollView([.horizontal, .vertical]) {
                imageView
                    .scaleEffect(scale)
                    .frame(width: geometry.size.width * max(scale, 1),
                           height: geometry.size.height * max(scale, 1))
            }
            .gesture(
                MagnifyGesture()
                    .onChanged { value in scale = min(max(lastScale * value.magnification, 1), 6) }
                    .onEnded { _ in lastScale = scale }
            )
            .onTapGesture(count: 2) {
                withAnimation(.easeInOut(duration: 0.2)) {
                    scale = scale > 1 ? 1 : 2.5
                    lastScale = scale
                }
            }
        }
        .background(Color.black.opacity(0.9))
    }

    @ViewBuilder
    private var imageView: some View {
        if let data = try? Data(contentsOf: url), let image = PlatformImage(data: data) {
            #if os(iOS)
            Image(uiImage: image).resizable().aspectRatio(contentMode: .fit)
            #else
            Image(nsImage: image).resizable().aspectRatio(contentMode: .fit)
            #endif
        } else {
            ContentUnavailableView("Can't Show Image", systemImage: "photo")
        }
    }
}

// MARK: - Text

/// Monospaced dump for NFO files, cue sheets, subtitles and the like.
private struct TextDocumentView: View {
    let url: URL

    @State private var text: String?

    var body: some View {
        ScrollView([.horizontal, .vertical]) {
            Text(text ?? "")
                .font(.caption.monospaced())
                .textSelection(.enabled)
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .task {
            // NFO files are traditionally codepage-437 art; fall back through
            // the encodings most likely to render something legible.
            let data = (try? Data(contentsOf: url)) ?? Data()
            let decoded = String(data: data, encoding: .utf8)
                ?? String(data: data, encoding: .isoLatin1)
                ?? String(data: data, encoding: .macOSRoman)
            text = decoded ?? "This file is not readable as text."
        }
    }
}
