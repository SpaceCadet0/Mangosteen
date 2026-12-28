import PDFKit
import XCTest

/// Electronic books: FictionBook 2 and EPUB read and written, and turned into documents.
final class BookConverterTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("books-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    /// A one-pixel PNG.
    private let pixel = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==")!

    private func fictionBook(encoding: String = "UTF-8") -> String {
        """
        <?xml version="1.0" encoding="\(encoding)"?>
        <FictionBook xmlns="http://www.gribuser.ru/xml/fictionbook/2.0" xmlns:l="http://www.w3.org/1999/xlink">
        <description><title-info><genre>prose</genre><author><first-name>Антон</first-name><last-name>Чехов</last-name></author>
        <book-title>Рассказы</book-title><coverpage><image l:href="#cover.png"/></coverpage><lang>ru</lang></title-info></description>
        <body>
        <section><title><p>Глава первая</p></title><p>Было <emphasis>тихо</emphasis> и <strong>темно</strong>.</p>
        <image l:href="#cover.png"/></section>
        <section><title><p>Глава вторая</p></title><p>Утро &amp; вечер.</p><empty-line/><p>Конец.</p></section>
        </body>
        <binary id="cover.png" content-type="image/png">\(pixel.base64EncodedString())</binary>
        </FictionBook>
        """
    }

    private func write(_ text: String, _ name: String, encoding: String.Encoding = .utf8) throws -> URL {
        let url = folder.appendingPathComponent(name)
        try XCTUnwrap(text.data(using: encoding)).write(to: url)
        return url
    }

    func testFictionBookIsRead() throws {
        let book = try BookConverter.read(write(fictionBook(), "stories.fb2"), as: .fb2)
        XCTAssertEqual(book.title, "Рассказы")
        XCTAssertEqual(book.author, "Антон Чехов")
        XCTAssertEqual(book.chapters.map(\.title), ["Глава первая", "Глава вторая"])
        XCTAssertTrue(book.chapters[0].body.contains("<em>тихо</em>"))
        XCTAssertTrue(book.chapters[0].body.contains(#"<img src="cover.png""#))
        XCTAssertEqual(book.images["cover.png"]?.data, pixel)
        XCTAssertEqual(book.cover, "cover.png")
    }

    /// A book must not pull files from the Mac into the result.
    func testABookCannotReadFilesFromTheDisk() throws {
        let secret = try write("TOP-SECRET-LINE", "secret.txt")
        let doctype = "<!DOCTYPE FictionBook [<!ENTITY x SYSTEM \"\(secret.absoluteString)\">]>\n<FictionBook"
        func attack(_ closing: String) -> String {
            fictionBook().replacingOccurrences(of: "<FictionBook", with: doctype)
                .replacingOccurrences(of: "<p>Конец.</p>", with: "<p>Конец. &x;\(closing)")
        }
        // The second is not well-formed, so it is read by the forgiving parser.
        for (index, text) in [attack("</p>"), attack("<br></p>")].enumerated() {
            let url = try write(text, "trap\(index).fb2")
            guard let book = try? BookConverter.read(url, as: .fb2) else { continue }
            XCTAssertFalse(book.chapters.map(\.body).joined().contains("TOP-SECRET"), "variant \(index)")
        }
    }

    /// Entities a page declares itself and the usual XHTML ones still work.
    func testOrdinaryEntitiesStillWork() throws {
        let own = fictionBook().replacingOccurrences(of: "<FictionBook", with: "<!DOCTYPE FictionBook [<!ENTITY who \"Чехов\">]>\n<FictionBook")
            .replacingOccurrences(of: "<p>Конец.</p>", with: "<p>Писал &who;.</p>")
        let book = try BookConverter.read(write(own, "own.fb2"), as: .fb2)
        XCTAssertTrue(book.chapters[1].body.contains("Писал Чехов."), book.chapters[1].body)

        let page = """
        <?xml version="1.0" encoding="utf-8"?>
        <!DOCTYPE html PUBLIC "-//W3C//DTD XHTML 1.1//EN" "http://www.w3.org/TR/xhtml11/DTD/xhtml11.dtd">
        <html xmlns="http://www.w3.org/1999/xhtml"><head><title>Глава</title></head><body><p>Раз&nbsp;два &mdash; три</p></body></html>
        """
        let epub = folder.appendingPathComponent("nbsp.epub")
        try ZipArchive.write([
            ("mimetype", Data("application/epub+zip".utf8)),
            ("META-INF/container.xml", Data(#"<container xmlns="urn:oasis:names:tc:opendocument:xmlns:container"><rootfiles><rootfile full-path="b.opf"/></rootfiles></container>"#.utf8)),
            ("b.opf", Data(##"<package xmlns="http://www.idpf.org/2007/opf"><metadata/><manifest><item id="c" href="c.xhtml" media-type="application/xhtml+xml"/></manifest><spine><itemref idref="c"/></spine></package>"##.utf8)),
            ("c.xhtml", Data(page.utf8)),
        ]).write(to: epub)
        let text = try BookConverter.read(epub, as: .epub).chapters.map(\.body).joined()
        XCTAssertTrue(text.contains("Раз"), text)
        XCTAssertTrue(text.contains("три"), text)
    }

    func testWindows1251AndZippedFictionBooks() throws {
        let cp1251 = try write(fictionBook(encoding: "windows-1251"), "old.fb2", encoding: .windowsCP1251)
        XCTAssertEqual(try BookConverter.read(cp1251, as: .fb2).title, "Рассказы")
        let zipped = folder.appendingPathComponent("packed.fb2.zip")
        try ZipArchive.write([("packed.fb2", Data(fictionBook().utf8))]).write(to: zipped)
        XCTAssertEqual(FileFormat.detect(zipped), .fb2)
        XCTAssertEqual(try BookConverter.read(zipped, as: .fb2).chapters.count, 2)
        XCTAssertEqual(OutputNaming.baseName(of: zipped), "packed")
    }

    func testFictionBookToEPUBAndBack() throws {
        let source = try write(fictionBook(), "stories.fb2")
        let epub = try XCTUnwrap(Converter.convert(source, to: .epub, options: ConversionOptions()))
        XCTAssertEqual(epub.lastPathComponent, "stories.epub")

        // The EPUB rule: "mimetype" first, stored, saying application/epub+zip.
        let bytes = [UInt8](try Data(contentsOf: epub))
        XCTAssertEqual(Array(bytes[0..<4]), [0x50, 0x4B, 0x03, 0x04])
        XCTAssertEqual(UInt16(bytes[8]) | UInt16(bytes[9]) << 8, 0, "stored, not deflated")
        XCTAssertEqual(String(decoding: bytes[30..<38], as: UTF8.self), "mimetype")
        XCTAssertEqual(String(decoding: bytes[38..<58], as: UTF8.self), "application/epub+zip")

        let book = try BookConverter.read(epub, as: .epub)
        XCTAssertEqual(book.title, "Рассказы")
        XCTAssertEqual(book.author, "Антон Чехов")
        XCTAssertEqual(book.chapters.map(\.title), ["Глава первая", "Глава вторая"])
        XCTAssertTrue(book.chapters[1].body.contains("Утро &amp; вечер."))
        XCTAssertEqual(book.images.values.first?.data, pixel)
        XCTAssertNotNil(book.cover)

        let back = try XCTUnwrap(Converter.convert(epub, to: .fb2, options: ConversionOptions()))
        let again = try BookConverter.read(back, as: .fb2)
        XCTAssertEqual(again.chapters.map(\.title), ["Глава первая", "Глава вторая"])
        XCTAssertTrue(again.chapters[0].body.contains("<em>тихо</em>"), again.chapters[0].body)
        XCTAssertEqual(again.images.values.first?.data, pixel)
    }

    func testBooksBecomeDocuments() throws {
        let source = try write(fictionBook(), "stories.fb2")
        let text = try String(contentsOf: XCTUnwrap(Converter.convert(source, to: .txt, options: ConversionOptions())), encoding: .utf8)
        XCTAssertTrue(text.contains("Глава вторая"))
        XCTAssertTrue(text.contains("Было тихо и темно."))

        let pdf = try XCTUnwrap(PDFDocument(url: XCTUnwrap(Converter.convert(source, to: .pdf, options: ConversionOptions()))))
        XCTAssertGreaterThan(pdf.pageCount, 0)
        XCTAssertTrue(pdf.string?.contains("Утро") == true)

        let html = try String(contentsOf: XCTUnwrap(Converter.convert(source, to: .html, options: ConversionOptions())), encoding: .utf8)
        XCTAssertTrue(html.contains("data:image/png;base64,"), "pictures travel inside the page")
    }

    func testADocumentBecomesABook() throws {
        let note = try write("Первая строка.\nВторая строка.", "note.txt")
        let epub = try XCTUnwrap(Converter.convert(note, to: .epub, options: ConversionOptions()))
        let book = try BookConverter.read(epub, as: .epub)
        XCTAssertEqual(book.title, "note")
        XCTAssertTrue(book.chapters.map(\.body).joined().contains("Вторая строка."))
        XCTAssertTrue(FormatCatalog.targets(for: .docx).contains(.epub))
        XCTAssertTrue(FormatCatalog.targets(for: .epub).contains(.fb2))
    }

    func testEPUBPathsAreResolved() {
        XCTAssertEqual(BookConverter.resolve("../images/a%20b.png#x", from: "OEBPS/text"), "OEBPS/images/a b.png")
        XCTAssertEqual(BookConverter.resolve("chapter.xhtml", from: ""), "chapter.xhtml")
        XCTAssertEqual(BookConverter.safeName("1 обложка.jpg"), "i1________.jpg")
    }
}
