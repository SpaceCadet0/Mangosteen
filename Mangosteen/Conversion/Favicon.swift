import CoreGraphics
import Foundation
import ImageIO

/// A website's icons from one picture, as browsers and phones look for them today:
/// - favicon.ico (16, 32 and 48 px) for old browsers and Windows shortcuts;
/// - favicon-16x16.png and favicon-32x32.png for the browser tab;
/// - apple-touch-icon.png, 180 px and opaque, for an iPhone's home screen (iOS fills transparency with black);
/// - android-chrome-192x192.png and -512x512.png for Android and installed web apps, plus a maskable 512 px one
///   with room around the picture, since Android crops icons to a circle or a rounded square;
/// - site.webmanifest that names them, with relative paths so the set works in any folder;
/// - icon.svg when the picture is an SVG (modern browsers prefer it: sharp at any size);
/// - html-tags.txt with the lines to put into the page's <head>.
/// A picture that is not square is centred on a square, never stretched.
enum Favicon {
    static func archive(from input: URL, name: String) throws -> Data {
        let image = try ImageConverter.load(input, maxPixelSize: 1024).image
        let background = backgroundColor(of: image)
        let backgroundCG = CGColor(colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!,
                                   components: [background.red, background.green, background.blue, 1])!
        func png(_ size: Int, padding: CGFloat = 0, opaque: Bool = false) throws -> Data {
            let icon = try ImageConverter.squareIcon(image, size: size, padding: padding, background: opaque ? backgroundCG : nil)
            return try ImageConverter.encode(icon, as: .png, quality: nil)
        }

        var entries: [(path: String, data: Data)] = [
            ("favicon.ico", try ico(image, sizes: [16, 32, 48])),
            ("favicon-16x16.png", try png(16)),
            ("favicon-32x32.png", try png(32)),
            ("apple-touch-icon.png", try png(180, opaque: true)),
            ("android-chrome-192x192.png", try png(192)),
            ("android-chrome-512x512.png", try png(512)),
            // Android's safe zone is the middle 80%: a tenth of room on each side, on the background colour.
            ("android-chrome-maskable-512x512.png", try png(512, padding: 0.1, opaque: true)),
        ]
        let hasSVG = FileFormat.detect(input) == .svg
        if hasSVG { entries.append(("icon.svg", try Data(contentsOf: input))) }
        entries.append(("site.webmanifest", Data(manifest(name: name, color: background.hex).utf8)))
        entries.append(("html-tags.txt", Data(tags(hasSVG: hasSVG, color: background.hex).utf8)))
        return ZipArchive.write(entries)
    }

    /// One ICO holding the picture at every size.
    static func ico(_ image: CGImage, sizes: [Int]) throws -> Data {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data as CFMutableData, "com.microsoft.ico" as CFString,
                                                                 sizes.count, nil) else {
            throw ConversionError.encodeFailed(.ico)
        }
        for size in sizes {
            CGImageDestinationAddImage(destination, try ImageConverter.squareIcon(image, size: size), nil)
        }
        guard CGImageDestinationFinalize(destination) else { throw ConversionError.encodeFailed(.ico) }
        return data as Data
    }

    static func manifest(name: String, color: String) -> String {
        let escaped = name.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        return """
        {
          "name": "\(escaped)",
          "short_name": "\(escaped)",
          "icons": [
            { "src": "android-chrome-192x192.png", "sizes": "192x192", "type": "image/png" },
            { "src": "android-chrome-512x512.png", "sizes": "512x512", "type": "image/png" },
            { "src": "android-chrome-maskable-512x512.png", "sizes": "512x512", "type": "image/png", "purpose": "maskable" }
          ],
          "theme_color": "\(color)",
          "background_color": "\(color)",
          "display": "standalone"
        }

        """
    }

    static func tags(hasSVG: Bool, color: String) -> String {
        var lines = [#"<link rel="icon" href="/favicon.ico" sizes="48x48">"#]
        if hasSVG { lines.append(#"<link rel="icon" href="/icon.svg" type="image/svg+xml">"#) }
        lines += [
            #"<link rel="icon" type="image/png" sizes="32x32" href="/favicon-32x32.png">"#,
            #"<link rel="icon" type="image/png" sizes="16x16" href="/favicon-16x16.png">"#,
            #"<link rel="apple-touch-icon" href="/apple-touch-icon.png">"#,
            #"<link rel="manifest" href="/site.webmanifest">"#,
            #"<meta name="theme-color" content=""# + color + #"">"#,
        ]
        return """
        Put the files in the site's root folder and these lines in the <head> of every page.
        Разместите файлы в корневой папке сайта, а эти строки — в <head> каждой страницы.

        \(lines.joined(separator: "\n"))

        """
    }

    /// The colour behind the icon where it must be opaque (iPhone, Android): the picture's own border colour when
    /// the border is solid, white when it is transparent.
    static func backgroundColor(of image: CGImage) -> VectorTracer.RGB {
        guard let pixels = try? VectorTracer.Pixels(image, maxSide: 256) else { return VectorTracer.RGB(red: 1, green: 1, blue: 1) }
        let width = pixels.width, height = pixels.height
        var border: [Int] = []
        for x in 0..<width { border += [x, (height - 1) * width + x] }
        for y in 0..<height { border += [y * width, y * width + width - 1] }
        let opaque = border.filter { pixels.alpha($0) >= 0.9 }
        guard opaque.count * 2 > border.count else { return VectorTracer.RGB(red: 1, green: 1, blue: 1) }
        var red = 0.0, green = 0.0, blue = 0.0
        for index in opaque {
            let color = pixels.rgb(index)
            red += color.red; green += color.green; blue += color.blue
        }
        let count = Double(opaque.count)
        return VectorTracer.RGB(red: red / count, green: green / count, blue: blue / count)
    }
}
