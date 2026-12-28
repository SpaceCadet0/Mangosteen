import ImageIO
import XCTest

/// The rest of the "formats without new libraries" list: icons and other pictures ImageIO writes, a size limit for
/// presets, 7Z and ISO written by the system tar, and Mac disk images read through hdiutil.
final class MoreFormatsTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("more-formats-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    private func picture(width: Int, height: Int, name: String = "picture.png") throws -> URL {
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(CGColor(red: 0.4, green: 0.1, blue: 0.2, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let url = folder.appendingPathComponent(name)
        let destination = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, context.makeImage()!, nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return url
    }

    private func sizes(of url: URL) -> [CGSize] {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return [] }
        return (0..<CGImageSourceGetCount(source)).compactMap { index in
            let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any]
            guard let width = properties?[kCGImagePropertyPixelWidth] as? Int,
                  let height = properties?[kCGImagePropertyPixelHeight] as? Int else { return nil }
            return CGSize(width: width, height: height)
        }
    }

    func testPicturesBecomeSquareIconsAtSeveralSizes() throws {
        let wide = try picture(width: 600, height: 300)
        let ico = try XCTUnwrap(Converter.convert(wide, to: .ico, options: ConversionOptions()))
        let icoSizes = sizes(of: ico)
        XCTAssertEqual(icoSizes.map(\.width).sorted(), [16, 32, 48, 64, 128, 256].map(CGFloat.init))
        XCTAssertTrue(icoSizes.allSatisfy { $0.width == $0.height })

        let icns = try XCTUnwrap(Converter.convert(wide, to: .icns, options: ConversionOptions()))
        let icnsSides = Set(sizes(of: icns).map(\.width))
        XCTAssertTrue(icnsSides.isSuperset(of: [16, 32, 128, 256, 512]), "\(icnsSides)")
        XCTAssertFalse(icnsSides.contains(1024), "a 600-pixel picture is not blown up to 1024")
    }

    func testLayeredAndHDRFormatsAreWritten() throws {
        let source = try picture(width: 40, height: 30)
        for target in [FileFormat.psd, .tga, .exr] {
            let output = try XCTUnwrap(Converter.convert(source, to: target, options: ConversionOptions()))
            XCTAssertEqual(output.pathExtension, target.fileExtension)
            XCTAssertEqual(sizes(of: output).first, CGSize(width: 40, height: 30), target.rawValue)
        }
    }

    func testAPresetSizeLimitShrinksOnlyLargerPictures() throws {
        var options = ConversionOptions()
        options.maxPixelSize = 100
        let large = try picture(width: 400, height: 200, name: "large.png")
        let small = try picture(width: 80, height: 60, name: "small.png")
        let shrunk = try XCTUnwrap(Converter.convert(large, to: .jpg, options: options))
        XCTAssertEqual(sizes(of: shrunk).first, CGSize(width: 100, height: 50))
        let kept = try XCTUnwrap(Converter.convert(small, to: .jpg, options: options))
        XCTAssertEqual(sizes(of: kept).first, CGSize(width: 80, height: 60))
        options.maxPixelSize = 120
        let webp = try XCTUnwrap(Converter.convert(large, to: .webp, options: options))
        XCTAssertEqual(sizes(of: webp).first, CGSize(width: 120, height: 60))
    }

    func testFoldersPackInto7ZAndISOAndBack() throws {
        let content = folder.appendingPathComponent("Отчёт")
        try FileManager.default.createDirectory(at: content, withIntermediateDirectories: true)
        try "текст".write(to: content.appendingPathComponent("заметка с длинным именем.txt"), atomically: true, encoding: .utf8)
        for target in [FileFormat.sevenZip, .iso] {
            let archive = try XCTUnwrap(Converter.convert(content, to: target, options: ConversionOptions()))
            let unpacked = try ArchiveConverter.extractNextToArchive(archive)
            let note = unpacked.appendingPathComponent("Отчёт/заметка с длинным именем.txt")
            XCTAssertEqual(try String(contentsOf: note, encoding: .utf8), "текст", target.rawValue)
        }
    }

    func testAMacDiskImageIsUnpacked() throws {
        let content = folder.appendingPathComponent("Payload")
        try FileManager.default.createDirectory(at: content, withIntermediateDirectories: true)
        try "внутри".write(to: content.appendingPathComponent("readme.txt"), atomically: true, encoding: .utf8)
        let image = folder.appendingPathComponent("Disk.dmg")
        try ExternalTool.run("/usr/bin/hdiutil", ["create", "-quiet", "-srcfolder", content.path, "-format", "UDZO",
                                                  "-volname", "Disk", image.path])
        XCTAssertEqual(FileFormat.detect(image), .dmg)
        let unpacked = try ArchiveConverter.extractNextToArchive(image)
        XCTAssertEqual(try String(contentsOf: unpacked.appendingPathComponent("readme.txt"), encoding: .utf8), "внутри")
        XCTAssertNil(try? FileManager.default.contentsOfDirectory(atPath: unpacked.path).first { $0.hasPrefix(".") })
    }

    /// A typical installer image has a link to /Applications: it stays a link, what it points at is not copied.
    func testALinkInADiskImageStaysALink() throws {
        let outside = folder.appendingPathComponent("Outside")
        let content = folder.appendingPathComponent("Payload")
        for directory in [outside, content] {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        try "чужое".write(to: outside.appendingPathComponent("secret.txt"), atomically: true, encoding: .utf8)
        try "внутри".write(to: content.appendingPathComponent("readme.txt"), atomically: true, encoding: .utf8)
        try FileManager.default.createSymbolicLink(at: content.appendingPathComponent("Link"), withDestinationURL: outside)
        let image = folder.appendingPathComponent("Linked.dmg")
        try ExternalTool.run("/usr/bin/hdiutil", ["create", "-quiet", "-srcfolder", content.path, "-format", "UDZO",
                                                  "-volname", "Linked", image.path])

        let unpacked = try ArchiveConverter.extractNextToArchive(image)
        XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: unpacked.appendingPathComponent("Link").path),
                       outside.path)
        XCTAssertEqual(try String(contentsOf: unpacked.appendingPathComponent("readme.txt"), encoding: .utf8), "внутри")

        let zip = try XCTUnwrap(Converter.convert(image, to: .zip, options: ConversionOptions()))
        let names = try ExternalTool.run("/usr/bin/zipinfo", ["-1", zip.path])
        XCTAssertTrue(names.contains("Link"), names)
        XCTAssertFalse(names.contains("secret.txt"), names)
    }

    /// On a case-sensitive image "a" can be a link and "A" a folder; on the Mac's disk they are the same name, so
    /// the folder must not be written through the link.
    func testALinkInADiskImageCannotRedirectAnotherItem() throws {
        let outside = folder.appendingPathComponent("Outside")
        let mount = folder.appendingPathComponent("Mount")
        for directory in [outside, mount] {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        let image = folder.appendingPathComponent("Case.dmg")
        try ExternalTool.run("/usr/bin/hdiutil", ["create", "-quiet", "-size", "10m", "-fs", "Case-sensitive APFS",
                                                  "-volname", "Case", image.path])
        try ExternalTool.run("/usr/bin/hdiutil", ["attach", "-quiet", "-nobrowse", "-mountpoint", mount.path, image.path])
        do {
            defer { _ = try? ExternalTool.run("/usr/bin/hdiutil", ["detach", "-quiet", "-force", mount.path]) }
            try FileManager.default.createSymbolicLink(at: mount.appendingPathComponent("a"), withDestinationURL: outside)
            let real = mount.appendingPathComponent("A")
            try FileManager.default.createDirectory(at: real, withIntermediateDirectories: false)
            try "файл".write(to: real.appendingPathComponent("top.txt"), atomically: false, encoding: .utf8)
        }
        let unpacked = try ArchiveConverter.extractNextToArchive(image)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: outside.path), [])
        XCTAssertEqual(try String(contentsOf: unpacked.appendingPathComponent("A/top.txt"), encoding: .utf8), "файл")
    }

    func testAFaviconSetIsPackedForTheWeb() throws {
        // A wide picture on a transparent background.
        let context = CGContext(data: nil, width: 300, height: 200, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(CGColor(red: 0.8, green: 0.1, blue: 0.2, alpha: 1))
        context.fill(CGRect(x: 50, y: 25, width: 200, height: 150))
        let source = folder.appendingPathComponent("logo.png")
        let writer = CGImageDestinationCreateWithURL(source as CFURL, "public.png" as CFString, 1, nil)!
        CGImageDestinationAddImage(writer, context.makeImage()!, nil)
        XCTAssertTrue(CGImageDestinationFinalize(writer))

        XCTAssertTrue(FormatCatalog.targets(for: .png).contains(.favicon))
        XCTAssertNil(FileFormat.detect(URL(fileURLWithPath: "/tmp/x.favicon")), "only ever written")
        let archive = try XCTUnwrap(Converter.convert(source, to: .favicon, options: ConversionOptions()))
        XCTAssertEqual(archive.lastPathComponent, "logo - favicon.zip")
        let files = try ZipArchive.read(Data(contentsOf: archive))
        XCTAssertEqual(Set(files.keys), [
            "favicon.ico", "favicon-16x16.png", "favicon-32x32.png", "apple-touch-icon.png",
            "android-chrome-192x192.png", "android-chrome-512x512.png", "android-chrome-maskable-512x512.png",
            "site.webmanifest", "html-tags.txt",
        ])

        func image(_ name: String) throws -> CGImage {
            let source = try XCTUnwrap(CGImageSourceCreateWithData(XCTUnwrap(files[name]) as CFData, nil))
            return try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
        }
        func corner(_ image: CGImage) -> (alpha: UInt8, red: UInt8) {
            let pixel = CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            pixel.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            let bytes = pixel.data!.assumingMemoryBound(to: UInt8.self)
            return (bytes[3], bytes[0])
        }
        for (name, side) in [("favicon-16x16.png", 16), ("favicon-32x32.png", 32), ("apple-touch-icon.png", 180),
                             ("android-chrome-192x192.png", 192), ("android-chrome-512x512.png", 512)] {
            let icon = try image(name)
            XCTAssertEqual([icon.width, icon.height], [side, side], name)
        }
        XCTAssertEqual(corner(try image("android-chrome-512x512.png")).alpha, 0, "transparency kept where allowed")
        XCTAssertEqual(corner(try image("apple-touch-icon.png")).alpha, 255, "iOS needs an opaque icon")
        XCTAssertEqual(corner(try image("android-chrome-maskable-512x512.png")).red, 255, "room on the white background")

        let ico = try XCTUnwrap(CGImageSourceCreateWithData(XCTUnwrap(files["favicon.ico"]) as CFData, nil))
        let sides = (0..<CGImageSourceGetCount(ico)).compactMap {
            (CGImageSourceCopyPropertiesAtIndex(ico, $0, nil) as? [CFString: Any])?[kCGImagePropertyPixelWidth] as? Int
        }
        XCTAssertEqual(Set(sides), [16, 32, 48])

        let manifest = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(files["site.webmanifest"])) as? [String: Any])
        XCTAssertEqual(manifest["name"] as? String, "logo")
        XCTAssertEqual(manifest["theme_color"] as? String, "#ffffff")
        XCTAssertEqual((manifest["icons"] as? [[String: String]])?.map { $0["src"] ?? "" },
                       ["android-chrome-192x192.png", "android-chrome-512x512.png", "android-chrome-maskable-512x512.png"])
    }

    func testNewReadOnlyFormatsAreRecognised() {
        XCTAssertEqual(FileFormat.detect(URL(fileURLWithPath: "/tmp/scan.dcm")), .dicom)
        XCTAssertEqual(FileFormat.detect(URL(fileURLWithPath: "/tmp/texture.dds")), .dds)
        XCTAssertEqual(FileFormat.detect(URL(fileURLWithPath: "/tmp/setup.cab")), .cab)
        XCTAssertTrue(FormatCatalog.targets(for: .dicom).contains(.png))
        XCTAssertFalse(FormatCatalog.targets(for: .dicom).contains(.dicom))
        XCTAssertTrue(FormatCatalog.targets(for: .dmg).contains(.zip))
        // New slices start on the back so the familiar faces stay as they were.
        XCTAssertEqual(WheelLayout.placement(of: "convert.icns", choices: [:]), .back)
        XCTAssertEqual(WheelLayout.placement(of: "convert.favicon", choices: [:]), .back)
        XCTAssertEqual(WheelLayout.placement(of: "convert.png", choices: [:]), .front)
    }
}
