import ImageIO
import XCTest

/// Watermarks on photos and videos: one mark at an anchor, a mosaic over the frame, a mark drifting over a video,
/// and settings kept for the next time.
final class WatermarkTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("watermark-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    /// White, fully opaque text: easy to find on black.
    private var white: WatermarkSettings {
        var settings = WatermarkSettings()
        settings.text = "MANGOSTEEN"
        settings.textColor = .white
        settings.opacity = 1
        settings.shadow = false
        return settings
    }

    private func blackPicture(width: Int = 400, height: Int = 300, name: String = "photo.png") throws -> URL {
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        context.setFillColor(CGColor(gray: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let url = folder.appendingPathComponent(name)
        let destination = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, context.makeImage()!, nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return url
    }

    /// Bright pixels per quarter of the frame (top-left, top-right, bottom-left, bottom-right) and their mean x.
    private func brightness(_ image: CGImage) -> (quarters: [Int], meanX: Double) {
        let width = image.width, height = image.height
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        let bytes = context.data!.assumingMemoryBound(to: UInt8.self)
        var quarters = [0, 0, 0, 0]
        var sumX = 0.0, count = 0.0
        for y in 0..<height {
            for x in 0..<width where bytes[(y * width + x) * 4] > 128 {
                // Memory rows run top to bottom.
                quarters[(y < height / 2 ? 0 : 2) + (x < width / 2 ? 0 : 1)] += 1
                sumX += Double(x); count += 1
            }
        }
        return (quarters, count > 0 ? sumX / count : -1)
    }

    private func load(_ url: URL) throws -> CGImage {
        try ImageConverter.load(url).image
    }

    func testASingleMarkSitsAtItsCorner() throws {
        var settings = white
        settings.anchor = .bottomRight
        let output = try Watermark.apply(blackPicture(), settings: settings, options: ConversionOptions())
        XCTAssertEqual(output.lastPathComponent, "photo (водяной знак).png")
        let image = try load(output)
        XCTAssertEqual([image.width, image.height], [400, 300])
        let quarters = brightness(image).quarters
        XCTAssertGreaterThan(quarters[3], 50, "the mark is in the bottom-right quarter")
        XCTAssertEqual(quarters[0] + quarters[1] + quarters[2], 0, "and nowhere else")
    }

    func testAMosaicCoversTheWholeFrame() throws {
        var settings = white
        settings.layout = .tiled
        settings.size = 0.2
        settings.rotation = -30
        let quarters = brightness(try load(Watermark.apply(blackPicture(), settings: settings, options: ConversionOptions()))).quarters
        XCTAssertTrue(quarters.allSatisfy { $0 > 50 }, "\(quarters)")
    }

    func testOpacityAndTheEmptyMark() throws {
        var settings = white
        settings.opacity = 0.3
        let image = try Watermark.compose(load(blackPicture()), settings: settings, logo: nil)
        XCTAssertEqual(brightness(image).quarters.reduce(0, +), 0, "a 30% white mark stays below half brightness")

        settings.text = "   "
        XCTAssertThrowsError(try Watermark.apply(blackPicture(), settings: settings, options: ConversionOptions()))
        settings.content = .logo
        settings.logoPath = folder.appendingPathComponent("missing.png").path
        XCTAssertThrowsError(try Watermark.apply(blackPicture(), settings: settings, options: ConversionOptions()))
    }

    func testALogoIsPlacedBesideTheText() throws {
        let logoURL = try blackPicture(width: 50, height: 50, name: "logo.png")
        var settings = white
        settings.content = .both
        settings.logoPath = logoURL.path
        let logo = try XCTUnwrap(Watermark.loadLogo(settings))
        let both = try XCTUnwrap(Watermark.mark(settings, logo: logo, frameSize: CGSize(width: 4000, height: 4000)))
        settings.content = .text
        let text = try XCTUnwrap(Watermark.mark(settings, logo: nil, frameSize: CGSize(width: 4000, height: 4000)))
        XCTAssertEqual(Double(both.width), Double(text.width), accuracy: 2, "the whole mark has the chosen width")
        XCTAssertLessThan(Double(both.width) / Double(both.height), Double(text.width) / Double(text.height),
                          "the logo, beside the text and a little taller, makes the mark less elongated")
        settings.content = .logo
        let alone = try XCTUnwrap(Watermark.mark(settings, logo: logo, frameSize: CGSize(width: 4000, height: 4000)))
        XCTAssertEqual([alone.width, alone.height], [1000, 1000], "a square logo stays square")
    }

    func testEveryMotionStaysInTheFrame() {
        var settings = white
        settings.period = 10
        settings.margin = 0.05
        let frame = CGSize(width: 1000, height: 500), mark = CGSize(width: 200, height: 50)
        settings.motion = .dvd
        let dvd = Watermark.path(settings, frameSize: frame, markSize: mark)
        XCTAssertEqual(dvd.x.value(at: 0), 1000 - 200 - 25, accuracy: 0.01, "the bounce starts at the right")
        XCTAssertEqual(dvd.x.value(at: 10), 25, accuracy: 0.01, "and crosses in one period")
        XCTAssertEqual(dvd.x.value(at: 20), dvd.x.value(at: 0), accuracy: 0.01)

        settings.motion = .rain
        let rain = Watermark.path(settings, frameSize: frame, markSize: mark)
        XCTAssertEqual(rain.y.value(at: 0), -50, accuracy: 0.01, "a drop starts just above the frame")
        XCTAssertEqual(rain.y.value(at: 9.999), 500, accuracy: 0.1, "and leaves it at the bottom")
        XCTAssertGreaterThan(rain.x.value(at: 9), rain.x.value(at: 1), "drifting sideways on the way")
        XCTAssertNotEqual(rain.x.value(at: 10), rain.x.value(at: 0), accuracy: 1, "the next drop falls elsewhere")

        settings.motion = .circle
        let circle = Watermark.path(settings, frameSize: frame, markSize: mark)
        XCTAssertEqual(circle.x.value(at: 0), circle.x.value(at: 10), accuracy: 0.01, "one turn per period")
        XCTAssertNotEqual(circle.y.value(at: 2.5), circle.y.value(at: 7.5), accuracy: 10)

        settings.motion = .spiral
        let spiral = Watermark.path(settings, frameSize: frame, markSize: mark)
        let centre = CGPoint(x: 400, y: 225)
        XCTAssertEqual(spiral.x.value(at: 30), centre.x, accuracy: 0.01, "after three turns it reaches the centre")
        XCTAssertEqual(spiral.y.value(at: 30), centre.y, accuracy: 0.01)

        for motion in [WatermarkSettings.Motion.dvd, .circle, .spiral] {
            settings.motion = motion
            let path = Watermark.path(settings, frameSize: frame, markSize: mark)
            for time in stride(from: 0.0, through: 60, by: 0.7) {
                let x = path.x.value(at: time), y = path.y.value(at: time)
                XCTAssertTrue((24.99...775.01).contains(x) && (24.99...425.01).contains(y), "\(motion) \(time): \(x), \(y)")
            }
        }
    }

    func testOldSettingsWithAMovingLayoutStillLoad() throws {
        let json = #"{"layout":"moving","text":"Old","period":7}"#
        let settings = try JSONDecoder().decode(WatermarkSettings.self, from: Data(json.utf8))
        XCTAssertEqual(settings.layout, .single)
        XCTAssertEqual(settings.motion, .dvd)
        XCTAssertEqual(settings.text, "Old")
        XCTAssertEqual(settings.period, 7)
        XCTAssertEqual(settings.opacity, WatermarkSettings().opacity)
    }

    func testSettingsAreKeptForTheNextTime() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "watermark-\(UUID().uuidString)"))
        XCTAssertEqual(WatermarkSettings.saved(in: defaults), WatermarkSettings())
        var settings = white
        settings.layout = .tiled
        settings.textColor = RGBAColor(red: 0.2, green: 0.4, blue: 0.6)
        settings.logoPath = "/tmp/logo.png"
        settings.save(in: defaults)
        XCTAssertEqual(WatermarkSettings.saved(in: defaults), settings)
    }

    func testAVideoGetsAStillAndAMovingMark() throws {
        try XCTSkipUnless(ExternalTool.isAvailable("ffmpeg") && ExternalTool.isAvailable("ffprobe"), "ffmpeg is not installed")
        let input = folder.appendingPathComponent("clip.mp4")
        try ExternalTool.run("ffmpeg", [
            "-hide_banner", "-loglevel", "error", "-y",
            "-f", "lavfi", "-i", "color=c=black:size=320x240:rate=25:duration=3",
            "-f", "lavfi", "-i", "sine=frequency=440:duration=3",
            "-c:v", "libx264", "-pix_fmt", "yuv420p", "-c:a", "aac", "-shortest", input.path,
        ])

        var settings = white
        settings.anchor = .topLeft
        let still = try Watermark.apply(input, settings: settings, options: ConversionOptions())
        XCTAssertEqual(still.lastPathComponent, "clip (водяной знак).mp4")
        XCTAssertNotNil(try MediaConverter.probe(still).duration)
        let quarters = brightness(try MediaTools.frame(still, at: 1)).quarters
        XCTAssertGreaterThan(quarters[0], 30, "\(quarters)")
        XCTAssertEqual(quarters[3], 0, "\(quarters)")

        try FileManager.default.removeItem(at: still)
        settings.motion = .dvd
        settings.period = 4
        let moving = try Watermark.apply(input, settings: settings, options: ConversionOptions())
        let early = brightness(try MediaTools.frame(moving, at: 0.1)).meanX
        let late = brightness(try MediaTools.frame(moving, at: 2.5)).meanX
        XCTAssertGreaterThan(early, late + 60, "the mark starts at the right and drifts left")
    }

    /// The saved video shows each motion where the preview put it at the same moment.
    func testVideoMotionMatchesThePreview() throws {
        try XCTSkipUnless(ExternalTool.isAvailable("ffmpeg") && ExternalTool.isAvailable("ffprobe"), "ffmpeg is not installed")
        let input = folder.appendingPathComponent("clip.mp4")
        try ExternalTool.run("ffmpeg", [
            "-hide_banner", "-loglevel", "error", "-y",
            "-f", "lavfi", "-i", "color=c=black:size=320x240:rate=25:duration=2",
            "-c:v", "libx264", "-pix_fmt", "yuv420p", input.path,
        ])
        let black = try MediaTools.frame(input, at: 0)
        func bright(_ image: CGImage) -> Set<Int> {
            let context = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
                                    bytesPerRow: image.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            let bytes = context.data!.assumingMemoryBound(to: UInt8.self)
            return Set((0..<(image.width * image.height)).filter { bytes[$0 * 4] > 128 })
        }
        let time = 1.32 // frame 33 at 25 fps
        for layout in WatermarkSettings.Layout.allCases {
            for motion in WatermarkSettings.Motion.allCases where motion != .none {
                var settings = white
                settings.layout = layout
                settings.motion = motion
                settings.size = layout == .tiled ? 0.2 : 0.3
                settings.period = 3
                let output = try Watermark.apply(input, settings: settings, options: ConversionOptions())
                defer { try? FileManager.default.removeItem(at: output) }
                let video = bright(try MediaTools.frame(output, at: time))
                let preview = bright(try Watermark.compose(black, settings: settings, logo: nil, time: time))
                XCTAssertFalse(preview.isEmpty, "\(layout) \(motion)")
                // ffmpeg places the layer on whole pixels and the video is compressed: look for the best match
                // within a few pixels.
                var best = (overlap: 0.0, dx: 0, dy: 0)
                for dy in -4...4 {
                    for dx in -4...4 {
                        let shifted = Set(preview.compactMap { index -> Int? in
                            let x = index % 320 + dx, y = index / 320 + dy
                            return (0..<320).contains(x) && (0..<240).contains(y) ? y * 320 + x : nil
                        })
                        let overlap = Double(video.intersection(shifted).count) / Double(max(video.union(shifted).count, 1))
                        if overlap > best.overlap { best = (overlap, dx, dy) }
                    }
                }
                print("motion \(layout) \(motion): overlap \(best.overlap) at \(best.dx), \(best.dy)")
                XCTAssertGreaterThan(best.overlap, 0.6, "\(layout) \(motion): the video and the preview disagree")
                XCTAssertLessThanOrEqual(abs(best.dx) + abs(best.dy), 3, "\(layout) \(motion)")
            }
        }
    }
}
