/**
 EPUB unpacking and package parsing.

 An EPUB is a ZIP of XHTML documents plus a package file describing their order.
 There is no system API for either half, so both are here: a small ZIP reader
 built on the Compression framework (EPUB entries are stored or DEFLATE-ed,
 nothing exotic), and just enough OPF/NCX parsing to get a title, a cover and an
 ordered chapter list.

 Books are expanded to a temporary directory rather than read into memory, so
 the reader can hand each chapter's file URL to WebKit and let relative links to
 stylesheets, fonts and images resolve on their own.
 */

import Compression
import Foundation

// MARK: - ZIP

enum ZipError: LocalizedError {
    case notAnArchive
    case unsupportedCompression(UInt16)
    case corrupt(String)

    var errorDescription: String? {
        switch self {
        case .notAnArchive: return "This file is not a valid archive"
        case .unsupportedCompression(let method): return "Unsupported compression method (\(method))"
        case .corrupt(let detail): return "Damaged archive: \(detail)"
        }
    }
}

/**
 Read-only ZIP reader.

 Walks the central directory (the authoritative index; local headers can carry
 zeroed sizes when an archive was written as a stream) and inflates entries on
 demand.
 */
struct ZipArchive {
    struct Entry {
        let path: String
        let compressionMethod: UInt16
        let compressedSize: Int
        let uncompressedSize: Int
        let localHeaderOffset: Int
    }

    private let data: Data
    let entries: [Entry]

    init(data: Data) throws {
        self.data = data
        self.entries = try Self.readCentralDirectory(data)
    }

    init(url: URL) throws {
        try self.init(data: try Data(contentsOf: url, options: .mappedIfSafe))
    }

    // MARK: Directory

    private static let endOfCentralDirectorySignature: UInt32 = 0x0605_4B50
    private static let centralFileHeaderSignature: UInt32 = 0x0201_4B50

    private static func readCentralDirectory(_ data: Data) throws -> [Entry] {
        // The end-of-central-directory record sits at the tail, after an
        // optional comment of up to 64 KB, so scan backwards for its signature.
        let maximumCommentLength = 64 * 1024 + 22
        let searchStart = max(0, data.count - maximumCommentLength)
        var endOffset: Int?
        var index = data.count - 22
        while index >= searchStart {
            if data.readUInt32(at: index) == endOfCentralDirectorySignature {
                endOffset = index
                break
            }
            index -= 1
        }
        guard let endOffset else { throw ZipError.notAnArchive }

        let entryCount = Int(data.readUInt16(at: endOffset + 10))
        var offset = Int(data.readUInt32(at: endOffset + 16))
        var entries: [Entry] = []
        entries.reserveCapacity(entryCount)

        for _ in 0..<entryCount {
            guard offset + 46 <= data.count,
                  data.readUInt32(at: offset) == centralFileHeaderSignature else {
                throw ZipError.corrupt("central directory entry at \(offset)")
            }
            let method = data.readUInt16(at: offset + 10)
            let compressedSize = Int(data.readUInt32(at: offset + 20))
            let uncompressedSize = Int(data.readUInt32(at: offset + 24))
            let nameLength = Int(data.readUInt16(at: offset + 28))
            let extraLength = Int(data.readUInt16(at: offset + 30))
            let commentLength = Int(data.readUInt16(at: offset + 32))
            let localOffset = Int(data.readUInt32(at: offset + 42))

            let nameRange = (offset + 46)..<(offset + 46 + nameLength)
            guard nameRange.upperBound <= data.count else { throw ZipError.corrupt("file name") }
            let name = String(decoding: data[nameRange], as: UTF8.self)

            entries.append(Entry(path: name,
                                 compressionMethod: method,
                                 compressedSize: compressedSize,
                                 uncompressedSize: uncompressedSize,
                                 localHeaderOffset: localOffset))
            offset += 46 + nameLength + extraLength + commentLength
        }
        return entries
    }

    // MARK: Extraction

    func contents(of entry: Entry) throws -> Data {
        // The local header repeats the name and extra fields with its own
        // lengths; the payload starts after them.
        let headerOffset = entry.localHeaderOffset
        guard headerOffset + 30 <= data.count else { throw ZipError.corrupt("local header") }
        let nameLength = Int(data.readUInt16(at: headerOffset + 26))
        let extraLength = Int(data.readUInt16(at: headerOffset + 28))
        let start = headerOffset + 30 + nameLength + extraLength
        let end = start + entry.compressedSize
        guard end <= data.count else { throw ZipError.corrupt("entry payload") }
        let payload = data.subdata(in: start..<end)

        switch entry.compressionMethod {
        case 0:
            return payload
        case 8:
            return try Self.inflate(payload, expectedSize: entry.uncompressedSize)
        default:
            throw ZipError.unsupportedCompression(entry.compressionMethod)
        }
    }

    /// Raw DEFLATE, which is what COMPRESSION_ZLIB means here (no zlib wrapper).
    private static func inflate(_ data: Data, expectedSize: Int) throws -> Data {
        guard !data.isEmpty else { return Data() }

        // Archives written as a stream can carry a zero size in the directory
        // (the real one lives in a trailing data descriptor), so start from a
        // generous guess and grow whenever the buffer comes back full.
        var capacity = expectedSize > 0 ? expectedSize : max(data.count * 8, 64 * 1024)
        let ceiling = max(expectedSize, data.count * 1064, 64 * 1024 * 1024)

        while true {
            var output = Data(count: capacity)
            let written: Int = output.withUnsafeMutableBytes { destination in
                data.withUnsafeBytes { source in
                    guard let destinationBase = destination.bindMemory(to: UInt8.self).baseAddress,
                          let sourceBase = source.bindMemory(to: UInt8.self).baseAddress else { return 0 }
                    return compression_decode_buffer(destinationBase, capacity,
                                                     sourceBase, data.count,
                                                     nil, COMPRESSION_ZLIB)
                }
            }
            if written == 0 { throw ZipError.corrupt("inflate failed") }
            // A full buffer means the output was probably truncated; only retry
            // when the size was a guess in the first place.
            if written == capacity && expectedSize <= 0 && capacity < ceiling {
                capacity = min(capacity * 4, ceiling)
                continue
            }
            return Data(output.prefix(written))
        }
    }

    /// Expand every entry into `directory`, preserving the archive's layout.
    @discardableResult
    func extractAll(to directory: URL) throws -> URL {
        let manager = FileManager.default
        try manager.createDirectory(at: directory, withIntermediateDirectories: true)

        for entry in entries {
            // Reject paths that would escape the destination ("zip slip").
            let components = entry.path.split(separator: "/").map(String.init)
            guard !components.contains("..") else { continue }
            let destination = components.reduce(directory) { $0.appendingPathComponent($1) }

            if entry.path.hasSuffix("/") {
                try manager.createDirectory(at: destination, withIntermediateDirectories: true)
                continue
            }
            try manager.createDirectory(at: destination.deletingLastPathComponent(),
                                        withIntermediateDirectories: true)
            let contents = try self.contents(of: entry)
            try contents.write(to: destination)
        }
        return directory
    }
}

private extension Data {
    func readUInt16(at offset: Int) -> UInt16 {
        guard offset >= 0, offset + 2 <= count else { return 0 }
        return UInt16(self[offset]) | (UInt16(self[offset + 1]) << 8)
    }

    func readUInt32(at offset: Int) -> UInt32 {
        guard offset >= 0, offset + 4 <= count else { return 0 }
        return UInt32(self[offset]) | (UInt32(self[offset + 1]) << 8)
            | (UInt32(self[offset + 2]) << 16) | (UInt32(self[offset + 3]) << 24)
    }
}

// MARK: - EPUB document

struct EPUBChapter: Identifiable, Hashable {
    let index: Int
    let title: String
    let url: URL
    /// Fragment from the table of contents, so a chapter that shares a document
    /// with its neighbours still lands in the right place.
    let fragment: String?

    var id: Int { index }
}

/**
 A parsed book: metadata, cover and reading order.

 Chapter titles come from the navigation document when there is one (EPUB 3
 `nav` or EPUB 2 `toc.ncx`); the spine supplies the order and is the fallback
 when a book ships no usable table of contents.
 */
struct EPUBDocument {
    let root: URL
    let title: String
    let author: String?
    let coverURL: URL?
    let chapters: [EPUBChapter]

    /// Unpack and parse a book. Runs off the main actor — a large EPUB is a few
    /// hundred files to inflate and write.
    static func open(fileURL: URL) throws -> EPUBDocument {
        let archive = try ZipArchive(url: fileURL)
        let directory = fileURL.deletingLastPathComponent()
            .appendingPathComponent("book-" + UUID().uuidString, isDirectory: true)
        try archive.extractAll(to: directory)
        return try parse(root: directory, fallbackTitle: fileURL.deletingPathExtension().lastPathComponent)
    }

    private static func parse(root: URL, fallbackTitle: String) throws -> EPUBDocument {
        let containerURL = root.appendingPathComponent("META-INF/container.xml")
        let container = (try? String(contentsOf: containerURL, encoding: .utf8)) ?? ""
        guard let opfRelative = XMLScan.attribute("full-path", inFirstTagNamed: "rootfile", of: container) else {
            throw ZipError.corrupt("no package document")
        }

        let opfURL = root.appendingPathComponent(opfRelative)
        let opfDirectory = opfURL.deletingLastPathComponent()
        let opf = (try? String(contentsOf: opfURL, encoding: .utf8)) ?? ""

        let title = XMLScan.text(ofFirstTagNamed: "dc:title", in: opf)
            ?? XMLScan.text(ofFirstTagNamed: "title", in: opf)
            ?? fallbackTitle
        let author = XMLScan.text(ofFirstTagNamed: "dc:creator", in: opf)

        // manifest id -> (href, properties)
        var manifest: [String: (href: String, properties: String)] = [:]
        for tag in XMLScan.tags(named: "item", in: opf) {
            guard let id = tag.attributes["id"], let href = tag.attributes["href"] else { continue }
            manifest[id] = (href, tag.attributes["properties"] ?? "")
        }

        let spineIDs = XMLScan.tags(named: "itemref", in: opf).compactMap { $0.attributes["idref"] }
        let spineHrefs = spineIDs.compactMap { manifest[$0]?.href }

        // Titles: prefer the navigation document, fall back to the spine order.
        var titlesByHref: [String: String] = [:]
        var navOrder: [(href: String, title: String, fragment: String?)] = []

        if let navHref = manifest.values.first(where: { $0.properties.contains("nav") })?.href,
           let nav = try? String(contentsOf: opfDirectory.appendingPathComponent(navHref), encoding: .utf8) {
            navOrder = XMLScan.navLinks(in: nav)
        } else if let ncxHref = manifest.values.first(where: { $0.href.hasSuffix(".ncx") })?.href,
                  let ncx = try? String(contentsOf: opfDirectory.appendingPathComponent(ncxHref), encoding: .utf8) {
            navOrder = XMLScan.ncxLinks(in: ncx)
        }
        // Index titles under both spellings: navigation documents percent-encode
        // hrefs ("chapter%201.xhtml") where the spine usually does not.
        for entry in navOrder {
            for key in Set([entry.href, entry.href.removingPercentEncoding ?? entry.href]) {
                if titlesByHref[key] == nil { titlesByHref[key] = entry.title }
            }
        }

        var chapters: [EPUBChapter] = []
        if !spineHrefs.isEmpty {
            // Spine order is the reading order; the nav only names things.
            for (index, href) in spineHrefs.enumerated() {
                let decoded = href.removingPercentEncoding ?? href
                let url = opfDirectory.appendingPathComponent(decoded)
                let title = titlesByHref[href] ?? titlesByHref[decoded] ?? "Section \(index + 1)"
                chapters.append(EPUBChapter(index: index, title: title, url: url, fragment: nil))
            }
        } else {
            for (index, entry) in navOrder.enumerated() {
                let decoded = entry.href.removingPercentEncoding ?? entry.href
                chapters.append(EPUBChapter(index: index, title: entry.title,
                                            url: opfDirectory.appendingPathComponent(decoded),
                                            fragment: entry.fragment))
            }
        }
        guard !chapters.isEmpty else { throw ZipError.corrupt("no readable sections") }

        var coverURL: URL?
        if let coverHref = manifest.values.first(where: { $0.properties.contains("cover-image") })?.href {
            coverURL = opfDirectory.appendingPathComponent(coverHref)
        } else if let coverID = XMLScan.tags(named: "meta", in: opf)
            .first(where: { $0.attributes["name"] == "cover" })?.attributes["content"] {
            // EPUB 2 points at a manifest id, but some tools write the href.
            coverURL = (manifest[coverID]?.href).map { opfDirectory.appendingPathComponent($0) }
                ?? opfDirectory.appendingPathComponent(coverID)
        }

        return EPUBDocument(root: root, title: title, author: author, coverURL: coverURL, chapters: chapters)
    }
}

// MARK: - Minimal XML scanning

/**
 Tag and attribute scanning for the handful of things a reader needs.

 EPUB packages are small, well-formed XML documents and only a few values are
 wanted from each, so scanning beats standing up an XMLParser delegate for every
 document shape (`nav`, `ncx`, `opf`).
 */
private enum XMLScan {
    struct Tag {
        let name: String
        let attributes: [String: String]
        let range: Range<String.Index>
    }

    static func tags(named name: String, in xml: String) -> [Tag] {
        var results: [Tag] = []
        var searchStart = xml.startIndex
        while let open = xml.range(of: "<\(name)", range: searchStart..<xml.endIndex),
              let close = xml.range(of: ">", range: open.upperBound..<xml.endIndex) {
            // Guard against matching a longer tag name ("<items" for "item").
            let following = xml[open.upperBound]
            if following == " " || following == ">" || following == "/" || following == "\n" || following == "\r" || following == "\t" {
                let body = String(xml[open.upperBound..<close.lowerBound])
                results.append(Tag(name: name, attributes: attributes(in: body), range: open.lowerBound..<close.upperBound))
            }
            searchStart = close.upperBound
        }
        return results
    }

    static func attribute(_ attribute: String, inFirstTagNamed name: String, of xml: String) -> String? {
        tags(named: name, in: xml).first?.attributes[attribute]
    }

    static func text(ofFirstTagNamed name: String, in xml: String) -> String? {
        guard let open = xml.range(of: "<\(name)"),
              let contentStart = xml.range(of: ">", range: open.upperBound..<xml.endIndex),
              let contentEnd = xml.range(of: "</\(name)>", range: contentStart.upperBound..<xml.endIndex) else { return nil }
        let raw = String(xml[contentStart.upperBound..<contentEnd.lowerBound])
        let text = decodeEntities(raw).trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }

    /// `<a href="…">Title</a>` pairs from an EPUB 3 navigation document.
    static func navLinks(in xml: String) -> [(href: String, title: String, fragment: String?)] {
        var results: [(String, String, String?)] = []
        for tag in tags(named: "a", in: xml) {
            guard let href = tag.attributes["href"] else { continue }
            guard let closing = xml.range(of: "</a>", range: tag.range.upperBound..<xml.endIndex) else { continue }
            let label = stripTags(String(xml[tag.range.upperBound..<closing.lowerBound]))
            let parts = href.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false)
            let path = String(parts.first ?? "")
            let fragment = parts.count > 1 ? String(parts[1]) : nil
            if !path.isEmpty && !label.isEmpty { results.append((path, label, fragment)) }
        }
        return results.map { (href: $0.0, title: $0.1, fragment: $0.2) }
    }

    /// `<navPoint><navLabel><text>…</text></navLabel><content src="…"/>` from an NCX.
    static func ncxLinks(in xml: String) -> [(href: String, title: String, fragment: String?)] {
        var results: [(String, String, String?)] = []
        var searchStart = xml.startIndex
        while let point = xml.range(of: "<navPoint", range: searchStart..<xml.endIndex) {
            let end = xml.range(of: "</navPoint>", range: point.upperBound..<xml.endIndex)?.lowerBound ?? xml.endIndex
            let body = String(xml[point.upperBound..<end])
            if let src = attribute("src", inFirstTagNamed: "content", of: body) {
                let label = text(ofFirstTagNamed: "text", in: body) ?? ""
                let parts = src.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false)
                let path = String(parts.first ?? "")
                let fragment = parts.count > 1 ? String(parts[1]) : nil
                if !path.isEmpty { results.append((path, label, fragment)) }
            }
            searchStart = end
        }
        return results.map { (href: $0.0, title: $0.1, fragment: $0.2) }
    }

    // MARK: Helpers

    private static func attributes(in body: String) -> [String: String] {
        var result: [String: String] = [:]
        var index = body.startIndex
        while let equals = body.range(of: "=", range: index..<body.endIndex) {
            let rawName = body[index..<equals.lowerBound]
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            guard let quote = body[equals.upperBound...].first(where: { $0 == "\"" || $0 == "'" }),
                  let valueStart = body.range(of: String(quote), range: equals.upperBound..<body.endIndex),
                  let valueEnd = body.range(of: String(quote), range: valueStart.upperBound..<body.endIndex) else { break }
            let value = String(body[valueStart.upperBound..<valueEnd.lowerBound])
            if !rawName.isEmpty { result[rawName] = decodeEntities(value) }
            index = valueEnd.upperBound
        }
        return result
    }

    private static func stripTags(_ html: String) -> String {
        var output = ""
        var insideTag = false
        for character in html {
            if character == "<" { insideTag = true }
            else if character == ">" { insideTag = false }
            else if !insideTag { output.append(character) }
        }
        return decodeEntities(output).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func decodeEntities(_ text: String) -> String {
        guard text.contains("&") else { return text }
        return text
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&apos;", with: "'")
            .replacingOccurrences(of: "&nbsp;", with: " ")
    }
}
