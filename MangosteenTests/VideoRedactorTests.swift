import XCTest

final class VideoRedactorTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        try XCTSkipUnless(ExternalTool.isAvailable("ffmpeg") && ExternalTool.isAvailable("ffprobe"), "ffmpeg is not installed")
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("vredact-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let directory { try? FileManager.default.removeItem(at: directory) }
    }

    private func makeVideo() throws -> URL {
        let url = directory.appendingPathComponent("clip.mp4")
        try ExternalTool.run("ffmpeg", [
            "-hide_banner", "-loglevel", "error", "-y",
            "-f", "lavfi", "-i", "testsrc2=size=320x240:rate=25:duration=4",
            "-f", "lavfi", "-i", "sine=frequency=440:duration=4",
            "-c:v", "libx264", "-pix_fmt", "yuv420p", "-c:a", "aac", "-shortest", url.path,
        ])
        return url
    }

    /// Red channel at the centre of the frame at `time`.
    private func centreRed(_ url: URL, at time: Double) throws -> UInt8 {
        let image = try MediaTools.frame(url, at: time)
        let context = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
                                bytesPerRow: image.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let bytes = context.data!.assumingMemoryBound(to: UInt8.self)
        let offset = (image.height / 2 * image.width + image.width / 2) * 4
        return bytes[offset]
    }

    func testSolidRegionOnlyDuringItsTimeRange() throws {
        let input = try makeVideo()
        let region = VideoRedactor.Region(rect: CGRect(x: 0.25, y: 0.25, width: 0.5, height: 0.5), start: 1, end: 2.5)
        let output = try VideoRedactor.redact(input, regions: [region], style: .solid,
                                              color: RGBAColor(red: 1, green: 0, blue: 0))
        XCTAssertEqual(output.lastPathComponent, "clip (скрыто).mp4")
        XCTAssertGreaterThan(try centreRed(output, at: 1.8), 230)
        let info = try MediaConverter.probe(output)
        XCTAssertEqual(info.audioCodec, "aac")
        XCTAssertEqual(try XCTUnwrap(info.duration), 4, accuracy: 0.2)
        // Outside the range the picture is the original.
        let before = try centreRed(input, at: 0.5)
        XCTAssertEqual(Int(try centreRed(output, at: 0.5)), Int(before), accuracy: 25)
    }

    /// Green channel of a pixel of the frame at one second.
    private func green(_ url: URL, x: Int, y: Int) throws -> UInt8 {
        let image = try MediaTools.frame(url, at: 1)
        let context = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
                                bytesPerRow: image.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return context.data!.assumingMemoryBound(to: UInt8.self)[(y * image.width + x) * 4 + 1]
    }

    private func whiteClip(_ name: String, size: String, _ arguments: [String] = []) throws -> URL {
        let url = directory.appendingPathComponent(name)
        try ExternalTool.run("ffmpeg", ["-hide_banner", "-loglevel", "error", "-y", "-f", "lavfi",
                                        "-i", "color=white:size=\(size):rate=10:duration=2", "-c:v", "libx264", "-crf", "1",
                                        "-pix_fmt", "yuv420p"] + arguments + [url.path])
        return url
    }

    /// Frames are processed in even steps; the hidden box may grow by a pixel, never shrink.
    func testARegionWithOddEdgesIsHiddenCompletely() throws {
        let input = try whiteClip("odd edges.mp4", size: "320x240")
        let region = VideoRedactor.Region(rect: CGRect(x: 65.0 / 320, y: 37.0 / 240, width: 101.0 / 320, height: 71.0 / 240),
                                          start: 0, end: 2)
        let output = try VideoRedactor.redact(input, regions: [region], style: .solid, color: RGBAColor(red: 0, green: 0, blue: 0))
        for (x, y) in [(65, 37), (165, 37), (65, 107), (165, 107)] {
            XCTAssertLessThan(try green(output, x: x, y: y), 60, "\(x), \(y)")
        }
        XCTAssertGreaterThan(try green(output, x: 170, y: 112), 200, "the rest stays")
        XCTAssertGreaterThan(try green(output, x: 60, y: 32), 200, "the rest stays")
    }

    /// Every other column black and white: blurred or pixelated they average to grey.
    func testBlurAndPixelateReachOddEdges() throws {
        let stripes = ["-vf", "geq=lum='if(mod(X,2),255,0)':cb=128:cr=128"]
        let even = try whiteClip("stripes.mp4", size: "320x240", stripes)
        let odd = try whiteClip("stripes.webm", size: "161x121", stripes + ["-c:v", "libvpx-vp9", "-b:v", "0"])
        XCTAssertEqual(try VideoRedactor.frameSize(odd), CGSize(width: 161, height: 121))
        let inside = CGRect(x: 65.0 / 320, y: 37.0 / 240, width: 101.0 / 320, height: 71.0 / 240)
        let corner = CGRect(x: 0.5, y: 0.5, width: 0.5, height: 0.5)
        for style in [RedactionStyle.blur, .pixelate] {
            for (input, rect, points) in [(even, inside, [(65, 37), (165, 107)]), (odd, corner, [(81, 61), (160, 120)])] {
                let region = VideoRedactor.Region(rect: rect, start: 0, end: 2)
                let output = try VideoRedactor.redact(input, regions: [region], style: style, color: .white)
                for (x, y) in points {
                    XCTAssertTrue((60...200).contains(try green(output, x: x, y: y)), "\(style) \(x), \(y)")
                }
                XCTAssertGreaterThan(try green(output, x: 21, y: 21), 200, "the rest stays")
            }
        }
        let region = VideoRedactor.Region(rect: corner, start: 0, end: 2)
        let solid = try VideoRedactor.redact(odd, regions: [region], style: .solid, color: RGBAColor(red: 0, green: 1, blue: 0))
        XCTAssertGreaterThan(try green(solid, x: 160, y: 120), 200)
    }

    func testAHiddenVideoCarriesNoMetadata() throws {
        let input = try whiteClip("place.mp4", size: "160x120", ["-metadata", "location=+55.7+037.6/", "-metadata", "title=Secret",
                                                                "-metadata", "artist=Someone"])
        let probe = ["-v", "error", "-show_entries", "format_tags", "-of", "json"]
        XCTAssertTrue(try ExternalTool.run("ffprobe", probe + [input.path]).contains("+55.7"))
        let region = VideoRedactor.Region(rect: CGRect(x: 0, y: 0, width: 0.5, height: 0.5), start: 0, end: 2)
        let output = try VideoRedactor.redact(input, regions: [region], style: .solid, color: RGBAColor(red: 0, green: 0, blue: 0))
        let tags = try ExternalTool.run("ffprobe", probe + [output.path])
        for secret in ["+55.7", "Secret", "Someone"] { XCTAssertFalse(tags.contains(secret), tags) }
    }

    func testBlurAndPixelateAndPreview() throws {
        let input = try makeVideo()
        let regions = [
            VideoRedactor.Region(rect: CGRect(x: 0, y: 0, width: 0.4, height: 0.4), start: 0, end: 4),
            VideoRedactor.Region(rect: CGRect(x: 0.5, y: 0.5, width: 0.3, height: 0.3), start: 2, end: 3),
        ]
        for style in [RedactionStyle.blur, .pixelate] {
            let output = try VideoRedactor.redact(input, regions: regions, style: style, color: .white)
            XCTAssertEqual(try MediaConverter.probe(output).width, 320, "\(style)")
            try FileManager.default.removeItem(at: output)
        }
        let frame = try VideoRedactor.previewFrame(input, regions: regions, style: .solid,
                                                   color: RGBAColor(red: 1, green: 0, blue: 0),
                                                   frameSize: CGSize(width: 320, height: 240), at: 2.5)
        XCTAssertEqual(frame.width, 320)
    }
}
