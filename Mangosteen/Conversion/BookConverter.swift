import Foundation

enum BookError: LocalizedError {
    case unreadable(URL)

    var errorDescription: String? {
        switch self {
        case .unreadable(let url): String(localized: "«\(url.lastPathComponent)» не читается как электронная книга.")
        }
    }
}

/// Electronic books: EPUB (a ZIP of XHTML chapters) and FictionBook 2 (one XML file, often zipped). A book is read
/// into chapters of XHTML with its pictures, then written as EPUB or FB2, or as one HTML page that the document
/// converter turns into PDF, Word, RTF, text or Markdown. Documents become one-chapter books the same way.
enum BookConverter {
    struct Chapter: Equatable {
        var title: String
        /// The inside of an XHTML <body>; pictures are referred to by their name in `Book.images`.
        var body: String
    }

    struct Image: Equatable {
        var data: Data
        var mediaType: String
    }

    struct Book: Equatable {
        var title: String
        var author = ""
        var language = "ru"
        var chapters: [Chapter] = []
        var images: [String: Image] = [:]
        var cover: String?
    }

    static func involves(_ source: FileFormat, _ target: FileFormat) -> Bool {
        [.epub, .fb2].contains(source) || [.epub, .fb2].contains(target)
    }

    static func convert(_ input: URL, from source: FileFormat, to target: FileFormat, output: URL) throws {
        let book = try read(input, as: source)
        switch target {
        case .epub: try epub(book).write(to: output)
        case .fb2: try Data(fb2(book).utf8).write(to: output)
        default:
            // Everything else goes through one HTML page with the pictures beside it.
            let workspace = FileManager.default.temporaryDirectory.appendingPathComponent("mangosteen-book-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: workspace) }
            for (name, image) in book.images {
                try image.data.write(to: workspace.appendingPathComponent(name))
            }
            let page = workspace.appendingPathComponent("book.html")
            try Data(html(book).utf8).write(to: page)
            if target == .html {
                // A single HTML file carries its pictures inside, so it still shows them when moved.
                try Data(html(book, inlineImages: true).utf8).write(to: output)
            } else {
                try DocumentConverter.convert(page, from: .html, to: target, output: output)
            }
        }
    }

    // MARK: - Reading

    static func read(_ url: URL, as format: FileFormat) throws -> Book {
        switch format {
        case .epub: return try readEPUB(Data(contentsOf: url), name: url)
        case .fb2:
            var data = try Data(contentsOf: url)
            if data.starts(with: [0x50, 0x4B]) {
                // .fb2.zip: the book is the archive's FictionBook file.
                let entries = try ZipArchive.read(data)
                guard let book = entries.first(where: { $0.key.lowercased().hasSuffix(".fb2") })?.value ?? entries.values.first else {
                    throw BookError.unreadable(url)
                }
                data = book
            }
            return try readFB2(data, name: url)
        default:
            return try readDocument(url, as: format)
        }
    }

    /// A document as a book of one chapter titled after the file.
    private static func readDocument(_ url: URL, as format: FileFormat) throws -> Book {
        let text = try DocumentConverter.read(url, as: format)
        let workspace = FileManager.default.temporaryDirectory.appendingPathComponent("mangosteen-book-\(UUID().uuidString).html")
        defer { try? FileManager.default.removeItem(at: workspace) }
        try DocumentConverter.write(text, as: .html, to: workspace)
        let document = try xml(Data(contentsOf: workspace), html: true)
        let title = OutputNaming.baseName(of: url)
        let body = bodyContents(document) ?? escape(text.string).replacingOccurrences(of: "\n", with: "<br/>")
        return Book(title: title, chapters: [Chapter(title: title, body: body)])
    }

    // MARK: EPUB

    static func readEPUB(_ data: Data, name url: URL) throws -> Book {
        let entries = try ZipArchive.read(data)
        guard let container = entries["META-INF/container.xml"],
              let rootPath = try first(xml(container), "//*[local-name()='rootfile']")?.attribute(forName: "full-path")?.stringValue,
              let opfData = entries[rootPath] else {
            throw BookError.unreadable(url)
        }
        let opf = try xml(opfData)
        let base = (rootPath as NSString).deletingLastPathComponent
        var book = Book(title: text(opf, "//*[local-name()='metadata']/*[local-name()='title']") ?? OutputNaming.baseName(of: url))
        book.author = text(opf, "//*[local-name()='metadata']/*[local-name()='creator']") ?? ""
        book.language = text(opf, "//*[local-name()='metadata']/*[local-name()='language']") ?? book.language

        // Manifest: id → path inside the archive and type.
        var manifest: [String: (path: String, type: String)] = [:]
        for item in (try? opf.nodes(forXPath: "//*[local-name()='manifest']/*[local-name()='item']")) ?? [] {
            guard let element = item as? XMLElement, let id = element.attribute(forName: "id")?.stringValue,
                  let href = element.attribute(forName: "href")?.stringValue else { continue }
            manifest[id] = (resolve(href, from: base), element.attribute(forName: "media-type")?.stringValue ?? "")
        }
        // Pictures get short unique names.
        var imageNames: [String: String] = [:]
        for (_, item) in manifest where item.type.hasPrefix("image/") {
            guard let data = entries[item.path] else { continue }
            let name = uniqueName((item.path as NSString).lastPathComponent, taken: Set(book.images.keys))
            book.images[name] = Image(data: data, mediaType: item.type)
            imageNames[item.path] = name
        }
        if let coverID = (try? opf.nodes(forXPath: "//*[local-name()='meta'][@name='cover']").first as? XMLElement)?
            .attribute(forName: "content")?.stringValue, let path = manifest[coverID]?.path {
            book.cover = imageNames[path]
        }
        // Chapters in reading order.
        for itemref in (try? opf.nodes(forXPath: "//*[local-name()='spine']/*[local-name()='itemref']")) ?? [] {
            guard let id = (itemref as? XMLElement)?.attribute(forName: "idref")?.stringValue, let item = manifest[id],
                  let data = entries[item.path], let page = try? xml(data, html: !item.type.contains("xml")) else { continue }
            let folder = (item.path as NSString).deletingLastPathComponent
            // Pictures are pointed at by their new names.
            for node in (try? page.nodes(forXPath: "//*[local-name()='img' or local-name()='image']")) ?? [] {
                guard let element = node as? XMLElement else { continue }
                for attribute in ["src", "href", "xlink:href"] {
                    if let value = element.attribute(forName: attribute)?.stringValue,
                       let name = imageNames[resolve(value, from: folder)] {
                        element.attribute(forName: attribute)?.stringValue = name
                    }
                }
            }
            for script in (try? page.nodes(forXPath: "//*[local-name()='script']")) ?? [] { script.detach() }
            guard let body = bodyContents(page), !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
            let title = text(page, "//*[local-name()='h1' or local-name()='h2' or local-name()='h3'][1]")
                ?? text(page, "//*[local-name()='title']") ?? ""
            book.chapters.append(Chapter(title: title, body: body))
        }
        guard !book.chapters.isEmpty else { throw BookError.unreadable(url) }
        return book
    }

    /// The EPUB 3 file, with an EPUB 2 table of contents too for older readers.
    static func epub(_ book: Book) throws -> Data {
        let id = "urn:uuid:\(UUID().uuidString.lowercased())"
        let modified = ISO8601DateFormatter().string(from: Date())
        var entries: [(path: String, data: Data)] = [("mimetype", Data("application/epub+zip".utf8))]
        entries.append(("META-INF/container.xml", Data("""
        <?xml version="1.0" encoding="UTF-8"?>
        <container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
          <rootfiles><rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/></rootfiles>
        </container>
        """.utf8)))
        var manifest = [
            #"<item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>"#,
            #"<item id="ncx" href="toc.ncx" media-type="application/x-dtbncx+xml"/>"#,
        ]
        var spine: [String] = []
        var navPoints: [String] = []
        var navItems: [String] = []
        for (index, chapter) in book.chapters.enumerated() {
            let file = String(format: "chapter%03d.xhtml", index + 1)
            let title = chapter.title.isEmpty ? String(localized: "Глава \(index + 1)") : chapter.title
            let body = chapter.body.replacingOccurrences(of: #"(src|href)="(?!https?:|#|images/)([^"/]+\.(?:jpe?g|png|gif|svg|webp))""#,
                                                         with: "$1=\"images/$2\"", options: .regularExpression)
            entries.append(("OEBPS/\(file)", Data(xhtml(title: title, body: body, language: book.language).utf8)))
            manifest.append(#"<item id="c\#(index + 1)" href="\#(file)" media-type="application/xhtml+xml"/>"#)
            spine.append(#"<itemref idref="c\#(index + 1)"/>"#)
            navItems.append(#"<li><a href="\#(file)">\#(escape(title))</a></li>"#)
            navPoints.append(#"<navPoint id="p\#(index + 1)" playOrder="\#(index + 1)"><navLabel><text>\#(escape(title))</text></navLabel><content src="\#(file)"/></navPoint>"#)
        }
        for (index, name) in book.images.keys.sorted().enumerated() {
            let image = book.images[name]!
            entries.append(("OEBPS/images/\(name)", image.data))
            let cover = name == book.cover ? #" properties="cover-image""# : ""
            manifest.append(#"<item id="img\#(index + 1)" href="images/\#(escape(name))" media-type="\#(image.mediaType)"\#(cover)/>"#)
        }
        let coverMeta = book.cover.flatMap { cover in book.images.keys.sorted().firstIndex(of: cover) }
            .map { #"<meta name="cover" content="img\#($0 + 1)"/>"# } ?? ""
        entries.append(("OEBPS/content.opf", Data("""
        <?xml version="1.0" encoding="UTF-8"?>
        <package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="id" xml:lang="\(escape(book.language))">
          <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
            <dc:identifier id="id">\(id)</dc:identifier>
            <dc:title>\(escape(book.title))</dc:title>
            \(book.author.isEmpty ? "" : "<dc:creator>\(escape(book.author))</dc:creator>")
            <dc:language>\(escape(book.language))</dc:language>
            <meta property="dcterms:modified">\(modified.prefix(19))Z</meta>
            \(coverMeta)
          </metadata>
          <manifest>
            \(manifest.joined(separator: "\n    "))
          </manifest>
          <spine toc="ncx">
            \(spine.joined(separator: "\n    "))
          </spine>
        </package>
        """.utf8)))
        entries.append(("OEBPS/nav.xhtml", Data("""
        <?xml version="1.0" encoding="UTF-8"?>
        <html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops" xml:lang="\(escape(book.language))">
        <head><title>\(escape(book.title))</title></head>
        <body><nav epub:type="toc"><h1>\(escape(book.title))</h1><ol>
        \(navItems.joined(separator: "\n"))
        </ol></nav></body></html>
        """.utf8)))
        entries.append(("OEBPS/toc.ncx", Data("""
        <?xml version="1.0" encoding="UTF-8"?>
        <ncx xmlns="http://www.daisy.org/z3986/2005/ncx/" version="2005-1">
        <head><meta name="dtb:uid" content="\(id)"/></head>
        <docTitle><text>\(escape(book.title))</text></docTitle>
        <navMap>
        \(navPoints.joined(separator: "\n"))
        </navMap></ncx>
        """.utf8)))
        return ZipArchive.write(entries, stored: ["mimetype"])
    }

    private static func xhtml(title: String, body: String, language: String) -> String {
        """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE html>
        <html xmlns="http://www.w3.org/1999/xhtml" xml:lang="\(escape(language))">
        <head><meta charset="utf-8"/><title>\(escape(title))</title></head>
        <body>
        \(body)
        </body></html>
        """
    }

    // MARK: FictionBook 2

    static func readFB2(_ data: Data, name url: URL) throws -> Book {
        let document = try xml(data)
        var book = Book(title: text(document, "//*[local-name()='title-info']/*[local-name()='book-title']") ?? OutputNaming.baseName(of: url))
        if let author = (try? document.nodes(forXPath: "//*[local-name()='title-info']/*[local-name()='author']"))?.first as? XMLElement {
            book.author = ["first-name", "middle-name", "last-name"]
                .compactMap { child(author, $0)?.stringValue?.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }.joined(separator: " ")
        }
        book.language = text(document, "//*[local-name()='title-info']/*[local-name()='lang']") ?? book.language
        for node in (try? document.nodes(forXPath: "//*[local-name()='binary']")) ?? [] {
            guard let element = node as? XMLElement, let id = element.attribute(forName: "id")?.stringValue,
                  let data = Data(base64Encoded: element.stringValue ?? "", options: .ignoreUnknownCharacters) else { continue }
            book.images[safeName(id)] = Image(data: data, mediaType: element.attribute(forName: "content-type")?.stringValue ?? "image/jpeg")
        }
        if let cover = (try? document.nodes(forXPath: "//*[local-name()='coverpage']/*[local-name()='image']"))?.first as? XMLElement {
            book.cover = imageReference(cover).map(safeName)
        }
        for node in (try? document.nodes(forXPath: "//*[local-name()='FictionBook']/*[local-name()='body']")) ?? [] {
            guard let body = node as? XMLElement else { continue }
            let isNotes = body.attribute(forName: "name")?.stringValue == "notes"
            let sections = (body.children ?? []).compactMap { $0 as? XMLElement }.filter { $0.localName == "section" }
            if sections.isEmpty {
                book.chapters.append(Chapter(title: isNotes ? String(localized: "Примечания") : book.title,
                                             body: fb2Blocks(body, depth: 1)))
            } else {
                // The body's own title and epigraph before the first section open the book.
                let lead = (body.children ?? []).compactMap { $0 as? XMLElement }.filter { $0.localName != "section" }
                if !lead.isEmpty, !isNotes {
                    book.chapters.append(Chapter(title: book.title, body: lead.map { fb2Block($0, depth: 1) }.joined()))
                }
                for section in sections {
                    let title = child(section, "title")?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines)
                        .replacingOccurrences(of: "\n", with: " ") ?? ""
                    book.chapters.append(Chapter(title: title.isEmpty && isNotes ? String(localized: "Примечания") : title,
                                                 body: fb2Blocks(section, depth: 2)))
                }
            }
        }
        guard !book.chapters.isEmpty else { throw BookError.unreadable(url) }
        return book
    }

    private static func fb2Blocks(_ element: XMLElement, depth: Int) -> String {
        (element.children ?? []).map { node in
            if let child = node as? XMLElement { return fb2Block(child, depth: depth) }
            let text = node.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return text.isEmpty ? "" : "<p>\(escape(text))</p>"
        }.joined(separator: "\n")
    }

    /// One FictionBook block as XHTML.
    private static func fb2Block(_ element: XMLElement, depth: Int) -> String {
        let heading = min(depth, 6)
        switch element.localName ?? "" {
        case "title":
            let lines = (element.children ?? []).compactMap { $0 as? XMLElement }.map { fb2Inline($0) }
            return "<h\(heading)>\(lines.joined(separator: "<br/>"))</h\(heading)>"
        case "subtitle": return "<h\(min(heading + 1, 6))>\(fb2Inline(element))</h\(min(heading + 1, 6))>"
        case "p": return "<p>\(fb2Inline(element))</p>"
        case "empty-line": return "<br/>"
        case "image":
            guard let name = imageReference(element).map(safeName) else { return "" }
            return #"<p><img src="\#(escape(name))" alt=""/></p>"#
        case "section": return fb2Blocks(element, depth: depth + 1)
        case "epigraph", "cite": return "<blockquote>\(fb2Blocks(element, depth: depth))</blockquote>"
        case "poem", "stanza": return "<div class=\"poem\">\(fb2Blocks(element, depth: depth))</div>"
        case "v": return "<p class=\"verse\">\(fb2Inline(element))</p>"
        case "text-author": return "<p class=\"author\"><em>\(fb2Inline(element))</em></p>"
        case "table":
            let rows = (element.children ?? []).compactMap { $0 as? XMLElement }.map { row in
                "<tr>" + (row.children ?? []).compactMap { $0 as? XMLElement }.map { cell in
                    let tag = cell.localName == "th" ? "th" : "td"
                    return "<\(tag)>\(fb2Inline(cell))</\(tag)>"
                }.joined() + "</tr>"
            }
            return "<table>\(rows.joined())</table>"
        default: return fb2Blocks(element, depth: depth)
        }
    }

    /// Text with emphasis, strong, links and the like, as XHTML.
    private static func fb2Inline(_ element: XMLElement) -> String {
        (element.children ?? []).map { node -> String in
            guard let child = node as? XMLElement else { return escape(node.stringValue ?? "") }
            let inner = fb2Inline(child)
            switch child.localName ?? "" {
            case "emphasis": return "<em>\(inner)</em>"
            case "strong": return "<strong>\(inner)</strong>"
            case "strikethrough": return "<s>\(inner)</s>"
            case "sup": return "<sup>\(inner)</sup>"
            case "sub": return "<sub>\(inner)</sub>"
            case "code": return "<code>\(inner)</code>"
            case "image": return imageReference(child).map { #"<img src="\#(escape(safeName($0)))" alt=""/>"# } ?? ""
            default: return inner
            }
        }.joined()
    }

    private static func imageReference(_ element: XMLElement) -> String? {
        let link = element.attributes?.first { $0.localName == "href" }?.stringValue
        return link.map { $0.hasPrefix("#") ? String($0.dropFirst()) : $0 }
    }

    /// The FictionBook file: description, one body with a section per chapter, and the pictures as base64.
    static func fb2(_ book: Book) throws -> String {
        var sections: [String] = []
        for (index, chapter) in book.chapters.enumerated() {
            let title = chapter.title.isEmpty ? String(localized: "Глава \(index + 1)") : chapter.title
            let page = try? xml(Data(xhtml(title: title, body: chapter.body, language: book.language).utf8))
            let blocks: [String]
            if let body = page.flatMap({ try? $0.nodes(forXPath: "//*[local-name()='body']").first as? XMLElement }) {
                blocks = fb2From(body, skipTitle: title)
            } else {
                blocks = ["<p>\(escape(chapter.body))</p>"]
            }
            sections.append("<section><title><p>\(escape(title))</p></title>\n\(blocks.joined(separator: "\n"))\n</section>")
        }
        let names = book.author.split(separator: " ").map(String.init)
        let author = names.isEmpty ? "<author><nickname>\(escape(String(localized: "Неизвестный автор")))</nickname></author>"
            : "<author><first-name>\(escape(names.first!))</first-name>"
                + (names.count > 1 ? "<last-name>\(escape(names.dropFirst().joined(separator: " ")))</last-name>" : "") + "</author>"
        let cover = book.cover.map { ##"<coverpage><image l:href="#\##(escape(safeName($0)))"/></coverpage>"## } ?? ""
        let binaries = book.images.keys.sorted().map { name in
            #"<binary id="\#(escape(safeName(name)))" content-type="\#(book.images[name]!.mediaType)">\#(book.images[name]!.data.base64EncodedString(options: .lineLength76Characters))</binary>"#
        }
        return """
        <?xml version="1.0" encoding="UTF-8"?>
        <FictionBook xmlns="http://www.gribuser.ru/xml/fictionbook/2.0" xmlns:l="http://www.w3.org/1999/xlink">
        <description>
          <title-info><genre>prose</genre>\(author)<book-title>\(escape(book.title))</book-title>\(cover)<lang>\(escape(book.language))</lang></title-info>
          <document-info><author><nickname>Mangosteen</nickname></author><program-used>Mangosteen</program-used><date>\(ISO8601DateFormatter().string(from: Date()).prefix(10))</date><id>\(UUID().uuidString)</id><version>1.0</version></document-info>
        </description>
        <body>
        \(sections.joined(separator: "\n"))
        </body>
        \(binaries.joined(separator: "\n"))
        </FictionBook>
        """
    }

    /// XHTML blocks to FictionBook ones: paragraphs keep emphasis and strong, headings become subtitles, pictures
    /// stand on their own. The chapter's own heading is already its section title.
    private static func fb2From(_ element: XMLElement, skipTitle title: String) -> [String] {
        var blocks: [String] = []
        var skipped = false
        func inline(_ node: XMLNode) -> String {
            guard let element = node as? XMLElement else { return escape(node.stringValue ?? "") }
            let inner = (element.children ?? []).map(inline).joined()
            switch element.localName?.lowercased() ?? "" {
            case "em", "i": return "<emphasis>\(inner)</emphasis>"
            case "strong", "b": return "<strong>\(inner)</strong>"
            case "s", "strike", "del": return "<strikethrough>\(inner)</strikethrough>"
            case "sup": return "<sup>\(inner)</sup>"
            case "sub": return "<sub>\(inner)</sub>"
            case "code": return "<code>\(inner)</code>"
            case "br": return " "
            case "img": return ""
            default: return inner
            }
        }
        func walk(_ node: XMLNode) {
            guard let element = node as? XMLElement else {
                let text = node.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                if !text.isEmpty { blocks.append("<p>\(escape(text))</p>") }
                return
            }
            switch element.localName?.lowercased() ?? "" {
            case "h1", "h2", "h3", "h4", "h5", "h6":
                let text = element.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                if !skipped, text == title { skipped = true; return }
                if !text.isEmpty { blocks.append("<subtitle>\(escape(text))</subtitle>") }
            case "p", "li", "dt", "dd", "pre", "td", "th", "caption", "figcaption":
                for image in images(in: element) { blocks.append(##"<image l:href="#\##(escape(safeName(image)))"/>"##) }
                let text = (element.children ?? []).map(inline).joined().trimmingCharacters(in: .whitespacesAndNewlines)
                if !text.isEmpty { blocks.append("<p>\(text)</p>") }
            case "br", "hr": blocks.append("<empty-line/>")
            case "img", "image":
                if let source = element.attribute(forName: "src")?.stringValue
                    ?? element.attributes?.first(where: { $0.localName == "href" })?.stringValue {
                    blocks.append(##"<image l:href="#\##(escape(safeName((source as NSString).lastPathComponent)))"/>"##)
                }
            case "script", "style": return
            default: (element.children ?? []).forEach(walk)
            }
        }
        (element.children ?? []).forEach(walk)
        return blocks
    }

    private static func images(in element: XMLElement) -> [String] {
        ((try? element.nodes(forXPath: ".//*[local-name()='img']")) ?? []).compactMap {
            ($0 as? XMLElement)?.attribute(forName: "src")?.stringValue.map { ($0 as NSString).lastPathComponent }
        }
    }

    // MARK: - One HTML page

    static func html(_ book: Book, inlineImages: Bool = false) -> String {
        var body = "<h1>\(escape(book.title))</h1>\n"
        if !book.author.isEmpty { body += "<p><em>\(escape(book.author))</em></p>\n" }
        if let cover = book.cover { body += #"<p><img src="\#(escape(cover))" alt=""/></p>"# + "\n" }
        for chapter in book.chapters {
            let hasHeading = chapter.body.range(of: "<h[1-6]", options: .regularExpression) != nil
            if !hasHeading, !chapter.title.isEmpty { body += "<h2>\(escape(chapter.title))</h2>\n" }
            body += chapter.body + "\n"
        }
        if inlineImages {
            for (name, image) in book.images {
                body = body.replacingOccurrences(of: #"src="\#(escape(name))""#,
                                                 with: #"src="data:\#(image.mediaType);base64,\#(image.data.base64EncodedString())""#)
            }
        }
        return """
        <!DOCTYPE html>
        <html lang="\(escape(book.language))"><head><meta charset="utf-8"><title>\(escape(book.title))</title>
        <style>body{max-width:42em;margin:2em auto;padding:0 1em;font:1.05em/1.55 Georgia,serif}img{max-width:100%}blockquote{margin-left:2em;font-style:italic}.verse{margin:0 0 0 2em}</style>
        </head><body>
        \(body)
        </body></html>
        """
    }

    // MARK: - Helpers

    static func xml(_ data: Data, html: Bool = false) throws -> XMLDocument {
        // Never load external entities: a book could otherwise pull any file on this Mac into the result.
        if !html, let document = try? XMLDocument(data: data, options: [.nodeLoadExternalEntitiesNever]) { return document }
        return try XMLDocument(data: data, options: [.documentTidyHTML, .nodeLoadExternalEntitiesNever])
    }

    private static func first(_ document: XMLDocument, _ xpath: String) throws -> XMLElement? {
        try document.nodes(forXPath: xpath).first as? XMLElement
    }

    private static func text(_ document: XMLDocument, _ xpath: String) -> String? {
        let value = (try? document.nodes(forXPath: xpath).first)?.stringValue?
            .trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "\n", with: " ")
        return value?.isEmpty == false ? value : nil
    }

    private static func child(_ element: XMLElement, _ name: String) -> XMLElement? {
        (element.children ?? []).compactMap { $0 as? XMLElement }.first { $0.localName == name }
    }

    /// The inside of <body>, as XHTML without namespace declarations.
    private static func bodyContents(_ document: XMLDocument) -> String? {
        guard let body = try? document.nodes(forXPath: "//*[local-name()='body']").first as? XMLElement else { return nil }
        return (body.children ?? []).map { $0.xmlString }.joined()
            .replacingOccurrences(of: #" xmlns(:\w+)?="[^"]*""#, with: "", options: .regularExpression)
    }

    /// A path inside the archive from a link in a file in `folder` ("../images/a%20b.png").
    static func resolve(_ href: String, from folder: String) -> String {
        let clean = (href.components(separatedBy: "#").first ?? href).removingPercentEncoding ?? href
        var parts = folder.isEmpty ? [] : folder.split(separator: "/").map(String.init)
        for part in clean.split(separator: "/").map(String.init) {
            if part == ".." { _ = parts.popLast() } else if part != "." { parts.append(part) }
        }
        return parts.joined(separator: "/")
    }

    private static func uniqueName(_ name: String, taken: Set<String>) -> String {
        var candidate = safeName(name), number = 2
        while taken.contains(candidate) {
            candidate = "\(number)-\(safeName(name))"
            number += 1
        }
        return candidate
    }

    /// A name that works as a file name, an XML id and a link: letters, digits, dot, dash, underscore.
    static func safeName(_ name: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: ".-_"))
        let cleaned = String(name.unicodeScalars.map { allowed.contains($0) && $0.isASCII ? Character($0) : "_" })
        return cleaned.first?.isLetter == true ? cleaned : "i" + cleaned
    }

    static func escape(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
    }
}
