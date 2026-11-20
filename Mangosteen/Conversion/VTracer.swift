import CoreGraphics
import Foundation

/// Colour tracing with vtracer (github.com/visioncortex/vtracer, MIT), the command-line tool carried in the app's
/// Tools folder. It clusters colours hierarchically and fits splines, which keeps soft shading and gives smoother
/// curves than our own colour tracing. Its SVG is read back into layers, so the preview, "No background" and the
/// saved file work as for black and white.
enum VTracer {
    static let tool = "vtracer"

    static func trace(_ image: CGImage, options: VectorTracer.Options, isCancelled: () -> Bool) throws -> VectorTracer.Result {
        let size = CGSize(width: image.width, height: image.height)
        let workspace = FileManager.default.temporaryDirectory.appendingPathComponent("mangosteen-vtracer-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: workspace) }

        // vtracer works on the picture at most `workingSize` across; the shapes are scaled back afterwards.
        let longest = max(image.width, image.height)
        let scale = longest > VectorTracer.workingSize ? CGFloat(longest) / CGFloat(VectorTracer.workingSize) : 1
        let working = scale > 1 ? try resized(image, by: 1 / scale) : image
        let input = workspace.appendingPathComponent("in.png")
        let output = workspace.appendingPathComponent("out.svg")
        try ImageConverter.encode(working, as: .png, quality: nil).write(to: input)
        // vtracer's own "--max-colors" merged red into black on a white, black and red picture; the colours are
        // chosen by our k-means instead and handed over as a fixed palette.
        let palette = try self.palette(working, colors: options.colors)
        guard !palette.isEmpty else { return VectorTracer.Result(size: size, layers: []) }
        if isCancelled() { throw CancellationError() }
        try run(arguments(input: input, output: output, options: options, palette: palette), isCancelled: isCancelled)

        let svg = try String(contentsOf: output, encoding: .utf8)
        var layers = parse(svg, scale: scale)
        if options.dropBackground, let background = edgeColor(working, among: Set(layers.map(\.color))) {
            layers.removeAll { $0.color == background }
        }
        return VectorTracer.Result(size: size, layers: layers)
    }

    /// The picture's main colours, as many as asked for and none twice.
    static func palette(_ image: CGImage, colors: Int) throws -> [VectorTracer.RGB] {
        let pixels = try VectorTracer.Pixels(image, maxSide: 800)
        let (centers, labels) = VectorTracer.quantize(pixels, colors: min(max(colors, 2), 16))
        let used = Set(labels.filter { $0 >= 0 })
        var seen = Set<String>()
        return centers.indices.filter { used.contains($0) }.map { centers[$0] }.filter { seen.insert($0.hex).inserted }
    }

    /// Detail 1 keeps patches down to 2 px and fits curves closely; detail 0 drops patches under 16 px.
    static func arguments(input: URL, output: URL, options: VectorTracer.Options, palette: [VectorTracer.RGB]) -> [String] {
        let speckle = Int((16 - 14 * options.detail).rounded())
        return [
            "--input", input.path, "--output", output.path,
            "--clustering", "color-cluster", "--hierarchical", "stacked",
            "--mode", options.smooth ? "spline" : "polygon",
            "--palette", palette.map(\.hex).joined(separator: ","),
            "--filter-speckle", String(speckle),
            "--path-precision", "2",
        ]
    }

    /// Runs vtracer, stopping it as soon as `isCancelled` says the result is no longer wanted.
    private static func run(_ arguments: [String], isCancelled: () -> Bool) throws {
        guard let executable = ExternalTool.locate(tool) else { throw ExternalTool.Missing(tool: tool) }
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        let errors = Pipe()
        process.standardError = errors
        process.standardOutput = FileHandle.nullDevice
        try process.run()
        while process.isRunning {
            if isCancelled() {
                process.terminate()
                process.waitUntilExit()
                throw CancellationError()
            }
            Thread.sleep(forTimeInterval: 0.03)
        }
        guard process.terminationStatus == 0 else {
            let message = String(data: errors.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            throw ExternalTool.Failure(tool: tool, status: process.terminationStatus, output: message)
        }
    }

    private static func resized(_ image: CGImage, by factor: CGFloat) throws -> CGImage {
        let width = max(1, Int((CGFloat(image.width) * factor).rounded()))
        let height = max(1, Int((CGFloat(image.height) * factor).rounded()))
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw ConversionError.encodeFailed(.svg)
        }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let result = context.makeImage() else { throw ConversionError.encodeFailed(.svg) }
        return result
    }

    /// The traced colour nearest to most of the picture's border pixels (transparent ones do not count).
    private static func edgeColor(_ image: CGImage, among colors: Set<VectorTracer.RGB>) -> VectorTracer.RGB? {
        guard !colors.isEmpty, let pixels = try? VectorTracer.Pixels(image, maxSide: 400) else { return nil }
        var counts: [VectorTracer.RGB: Int] = [:]
        let width = pixels.width, height = pixels.height
        var border: [Int] = []
        for x in 0..<width { border += [x, (height - 1) * width + x] }
        for y in 0..<height { border += [y * width, y * width + width - 1] }
        for index in border where pixels.alpha(index) >= 0.5 {
            let pixel = pixels.rgb(index)
            let nearest = colors.min { distance($0, pixel) < distance($1, pixel) }!
            counts[nearest, default: 0] += 1
        }
        return counts.max { $0.value < $1.value }?.key
    }

    private static func distance(_ a: VectorTracer.RGB, _ b: VectorTracer.RGB) -> Double {
        let dr = a.red - b.red, dg = a.green - b.green, db = a.blue - b.blue
        return dr * dr + dg * dg + db * db
    }

    // MARK: Reading vtracer's SVG

    /// Every `<path d="…" fill="#rrggbb" transform="translate(x,y)">` becomes a layer, in drawing order.
    static func parse(_ svg: String, scale: CGFloat) -> [VectorTracer.Layer] {
        var layers: [VectorTracer.Layer] = []
        for match in svg.matches(of: /<path\b[^>]*>/) {
            let element = String(match.output)
            guard let data = attribute("d", in: element), let fill = attribute("fill", in: element),
                  let color = color(fill) else { continue }
            var transform = CGAffineTransform(scaleX: scale, y: scale)
            if let translate = attribute("transform", in: element) {
                let offsets = numbers(in: translate)
                if offsets.count >= 2 {
                    transform = CGAffineTransform(translationX: offsets[0], y: offsets[1]).concatenating(transform)
                }
            }
            let path = PathData.path(data)
            guard !path.isEmpty, let scaled = path.copy(using: &transform) else { continue }
            layers.append(VectorTracer.Layer(color: color, path: scaled, evenOdd: false))
        }
        return layers
    }

    private static func attribute(_ name: String, in element: String) -> String? {
        guard let range = element.range(of: " \(name)=\"") else { return nil }
        let rest = element[range.upperBound...]
        guard let end = rest.firstIndex(of: "\"") else { return nil }
        return String(rest[..<end])
    }

    private static func color(_ text: String) -> VectorTracer.RGB? {
        var hex = text.trimmingCharacters(in: .whitespaces)
        guard hex.hasPrefix("#") else { return nil }
        hex.removeFirst()
        if hex.count == 3 { hex = hex.map { "\($0)\($0)" }.joined() }
        guard hex.count == 6, let value = UInt32(hex, radix: 16) else { return nil }
        return VectorTracer.RGB(red: Double(value >> 16 & 0xFF) / 255, green: Double(value >> 8 & 0xFF) / 255,
                                blue: Double(value & 0xFF) / 255)
    }

    private static func numbers(in text: String) -> [CGFloat] {
        PathData.tokens(text).compactMap { if case .number(let value) = $0 { value } else { nil } }
    }
}

/// SVG path data ("M10 20c1.5-.5,2 3Z") to a CGPath: moves, lines, cubic and quadratic curves with their smooth and
/// relative forms. Arcs are not used by vtracer and are drawn as lines to their end point.
enum PathData {
    enum Token: Equatable {
        case command(Character)
        case number(CGFloat)
    }

    /// Numbers may run together: "-.5.5" is -0.5 and 0.5; "1e-3" is one number.
    static func tokens(_ text: String) -> [Token] {
        var tokens: [Token] = []
        let characters = Array(text.utf8)
        var index = 0
        while index < characters.count {
            let c = characters[index]
            if (c >= 65 && c <= 90) || (c >= 97 && c <= 122), c != 101, c != 69 {
                tokens.append(.command(Character(UnicodeScalar(c))))
                index += 1
            } else if (c >= 48 && c <= 57) || c == 46 || c == 45 || c == 43 {
                let start = index
                var seenDot = false, seenExponent = false
                if c == 45 || c == 43 { index += 1 }
                while index < characters.count {
                    let d = characters[index]
                    if d >= 48 && d <= 57 {
                        index += 1
                    } else if d == 46, !seenDot, !seenExponent {
                        seenDot = true
                        index += 1
                    } else if (d == 101 || d == 69), !seenExponent {
                        seenExponent = true
                        index += 1
                        if index < characters.count, characters[index] == 45 || characters[index] == 43 { index += 1 }
                    } else {
                        break
                    }
                }
                if let value = Double(String(decoding: characters[start..<index], as: UTF8.self)) {
                    tokens.append(.number(CGFloat(value)))
                }
            } else {
                index += 1
            }
        }
        return tokens
    }

    static func path(_ data: String) -> CGPath {
        let path = CGMutablePath()
        let tokens = tokens(data)
        var index = 0
        var command: Character = "M"
        var current = CGPoint.zero, start = CGPoint.zero
        var lastControl: CGPoint?
        var lastWasCubic = false, lastWasQuad = false

        func next() -> CGFloat? {
            guard index < tokens.count, case .number(let value) = tokens[index] else { return nil }
            index += 1
            return value
        }
        func point(_ relative: Bool) -> CGPoint? {
            guard let x = next(), let y = next() else { return nil }
            return relative ? CGPoint(x: current.x + x, y: current.y + y) : CGPoint(x: x, y: y)
        }

        while index < tokens.count {
            if case .command(let c) = tokens[index] {
                command = c
                index += 1
                if c == "Z" || c == "z" {
                    path.closeSubpath()
                    current = start
                    lastWasCubic = false; lastWasQuad = false
                    continue
                }
            }
            let relative = command.isLowercase
            var cubic = false, quad = false
            switch command.uppercased() {
            case "M":
                guard let p = point(relative) else { index += 1; continue }
                path.move(to: p)
                current = p; start = p
                // Further pairs after a move are lines.
                command = relative ? "l" : "L"
            case "L":
                guard let p = point(relative) else { index += 1; continue }
                path.addLine(to: p); current = p
            case "H":
                guard let x = next() else { index += 1; continue }
                current = CGPoint(x: relative ? current.x + x : x, y: current.y)
                path.addLine(to: current)
            case "V":
                guard let y = next() else { index += 1; continue }
                current = CGPoint(x: current.x, y: relative ? current.y + y : y)
                path.addLine(to: current)
            case "C":
                guard let c1 = point(relative), let c2 = point(relative), let p = point(relative) else { index += 1; continue }
                path.addCurve(to: p, control1: c1, control2: c2)
                lastControl = c2; current = p; cubic = true
            case "S":
                let c1 = lastWasCubic ? CGPoint(x: 2 * current.x - (lastControl?.x ?? current.x),
                                                y: 2 * current.y - (lastControl?.y ?? current.y)) : current
                guard let c2 = point(relative), let p = point(relative) else { index += 1; continue }
                path.addCurve(to: p, control1: c1, control2: c2)
                lastControl = c2; current = p; cubic = true
            case "Q":
                guard let c = point(relative), let p = point(relative) else { index += 1; continue }
                path.addQuadCurve(to: p, control: c)
                lastControl = c; current = p; quad = true
            case "T":
                let c = lastWasQuad ? CGPoint(x: 2 * current.x - (lastControl?.x ?? current.x),
                                              y: 2 * current.y - (lastControl?.y ?? current.y)) : current
                guard let p = point(relative) else { index += 1; continue }
                path.addQuadCurve(to: p, control: c)
                lastControl = c; current = p; quad = true
            case "A":
                // rx ry rotation large-arc sweep x y
                guard next() != nil, next() != nil, next() != nil, next() != nil, next() != nil,
                      let p = point(relative) else { index += 1; continue }
                path.addLine(to: p); current = p
            default:
                index += 1
            }
            lastWasCubic = cubic
            lastWasQuad = quad
        }
        return path
    }
}
