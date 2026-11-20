import AppKit
import CoreText
import Foundation
import ImageIO

/// What a watermark looks like and where it goes. Sizes are fractions of the frame, so the same settings look the
/// same on a 6000-pixel photo and a 720p video. Kept between uses in UserDefaults.
struct WatermarkSettings: Codable, Equatable {
    enum Content: String, Codable, CaseIterable, Identifiable {
        case text, logo, both
        var id: String { rawValue }
        var title: String {
            switch self {
            case .text: String(localized: "Текст")
            case .logo: String(localized: "Логотип")
            case .both: String(localized: "Логотип и текст")
            }
        }
    }

    enum Layout: String, Codable, CaseIterable, Identifiable {
        /// One mark at an anchor.
        case single
        /// The mark repeated over the whole frame in staggered rows: the hardest to crop or paint out.
        case tiled
        var id: String { rawValue }
        var title: String {
            switch self {
            case .single: String(localized: "Один знак")
            case .tiled: String(localized: "Мозаика")
            }
        }

        /// Settings saved by the first version had a third layout, "moving"; it is now a single mark with a motion.
        init(from decoder: Decoder) throws {
            self = Layout(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .single
        }
    }

    /// How the mark moves on a video, so no fixed crop removes it. Photos always show it standing still.
    enum Motion: String, Codable, CaseIterable, Identifiable {
        case none
        /// Bounces between the edges, like the DVD player's screen saver.
        case dvd
        /// Falls from top to bottom, drifting slightly sideways; each pass starts in a new place.
        case rain
        case circle
        /// Circles while the radius shrinks to the centre and grows back.
        case spiral
        var id: String { rawValue }
        var title: String {
            switch self {
            case .none: String(localized: "Нет")
            case .dvd: "DVD-video"
            case .rain: String(localized: "Дождь")
            case .circle: String(localized: "По кругу")
            case .spiral: String(localized: "По спирали")
            }
        }
    }

    enum Anchor: String, Codable, CaseIterable, Identifiable {
        case topLeft, top, topRight, left, center, right, bottomLeft, bottom, bottomRight
        var id: String { rawValue }
        /// 0, 0.5 or 1 across and down.
        var unit: CGPoint {
            let index = Self.allCases.firstIndex(of: self)!
            return CGPoint(x: Double(index % 3) / 2, y: Double(index / 3) / 2)
        }
    }

    var content = Content.text
    var text = "© " + NSFullUserName()
    /// A font family; empty for the system font.
    var fontFamily = ""
    var bold = true
    var textColor = RGBAColor.white
    var shadow = true
    var logoPath: String?
    var layout = Layout.single
    var motion = Motion.none
    var anchor = Anchor.bottomRight
    /// Width of the mark (before rotation) against the frame's width.
    var size = 0.25
    var opacity = 0.6
    /// Degrees, counter-clockwise.
    var rotation = 0.0
    /// Distance from the edges against the frame's shorter side.
    var margin = 0.03
    /// Mosaic: the gap between marks against the mark's own size.
    var spacing = 0.6
    /// Seconds for one cycle of the motion: a crossing, a fall, a turn.
    var period = 12.0

    var usesText: Bool { content != .logo }
    var usesLogo: Bool { content != .text }
    var logoURL: URL? { logoPath.map { URL(fileURLWithPath: $0) } }

    init() {}

    /// Fields missing from older saved settings keep their defaults.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        func value<T: Decodable>(_ key: CodingKeys, _ fallback: T) -> T {
            (try? container.decodeIfPresent(T.self, forKey: key)) ?? fallback
        }
        let defaults = WatermarkSettings()
        content = value(.content, defaults.content)
        text = value(.text, defaults.text)
        fontFamily = value(.fontFamily, defaults.fontFamily)
        bold = value(.bold, defaults.bold)
        textColor = value(.textColor, defaults.textColor)
        shadow = value(.shadow, defaults.shadow)
        logoPath = value(.logoPath, defaults.logoPath)
        layout = value(.layout, defaults.layout)
        anchor = value(.anchor, defaults.anchor)
        size = value(.size, defaults.size)
        opacity = value(.opacity, defaults.opacity)
        rotation = value(.rotation, defaults.rotation)
        margin = value(.margin, defaults.margin)
        spacing = value(.spacing, defaults.spacing)
        period = value(.period, defaults.period)
        // The first version kept the bouncing mark as layout "moving".
        let legacyMoving = (try? container.decode(String.self, forKey: .layout)) == "moving"
        motion = value(.motion, legacyMoving ? .dvd : defaults.motion)
    }

    private static let key = "watermarkSettings"

    /// The settings of the last watermark saved, or the defaults.
    static func saved(in defaults: UserDefaults = .standard) -> WatermarkSettings {
        guard let data = defaults.data(forKey: key),
              let settings = try? JSONDecoder().decode(WatermarkSettings.self, from: data) else { return WatermarkSettings() }
        return settings
    }

    func save(in defaults: UserDefaults = .standard) {
        defaults.set(try? JSONEncoder().encode(self), forKey: Self.key)
    }
}

enum WatermarkError: LocalizedError {
    case empty
    case unreadableLogo(URL?)

    var errorDescription: String? {
        switch self {
        case .empty: String(localized: "Водяной знак пуст: введите текст или выберите логотип.")
        case .unreadableLogo(let url):
            url.map { String(localized: "Не удалось открыть логотип «\($0.lastPathComponent)».") }
                ?? String(localized: "Логотип не выбран.")
        }
    }
}

/// A formula of time, written once and used twice: evaluated for the preview, and printed as an ffmpeg expression
/// for the video, so the saved video moves exactly as the preview showed.
indirect enum MotionExpr: ExpressibleByFloatLiteral, ExpressibleByIntegerLiteral {
    case number(Double)
    case time
    case add(MotionExpr, MotionExpr)
    case subtract(MotionExpr, MotionExpr)
    case multiply(MotionExpr, MotionExpr)
    case divide(MotionExpr, MotionExpr)
    /// The remainder with the dividend's sign, as both `fmod` and ffmpeg's `mod` give it.
    case mod(MotionExpr, MotionExpr)
    case abs(MotionExpr)
    case sin(MotionExpr)
    case cos(MotionExpr)
    case floor(MotionExpr)

    init(floatLiteral value: Double) { self = .number(value) }
    init(integerLiteral value: Int) { self = .number(Double(value)) }
    init(_ value: CGFloat) { self = .number(Double(value)) }

    static func + (a: MotionExpr, b: MotionExpr) -> MotionExpr { .add(a, b) }
    static func - (a: MotionExpr, b: MotionExpr) -> MotionExpr { .subtract(a, b) }
    static func * (a: MotionExpr, b: MotionExpr) -> MotionExpr { .multiply(a, b) }
    static func / (a: MotionExpr, b: MotionExpr) -> MotionExpr { .divide(a, b) }

    /// 1 → 0 → 1 as x goes 0 → 1 → 2, repeating: a bounce.
    static func triangle(_ x: MotionExpr) -> MotionExpr { .abs(.mod(x, 2) - 1) }

    func value(at t: Double) -> Double {
        switch self {
        case .number(let value): value
        case .time: t
        case .add(let a, let b): a.value(at: t) + b.value(at: t)
        case .subtract(let a, let b): a.value(at: t) - b.value(at: t)
        case .multiply(let a, let b): a.value(at: t) * b.value(at: t)
        case .divide(let a, let b): a.value(at: t) / b.value(at: t)
        case .mod(let a, let b): a.value(at: t).truncatingRemainder(dividingBy: b.value(at: t))
        case .abs(let a): Swift.abs(a.value(at: t))
        case .sin(let a): Foundation.sin(a.value(at: t))
        case .cos(let a): Foundation.cos(a.value(at: t))
        case .floor(let a): Foundation.floor(a.value(at: t))
        }
    }

    var ffmpeg: String {
        switch self {
        case .number(let value): value < 0 ? "(\(String(format: "%.4f", value)))" : String(format: "%.4f", value)
        case .time: "t"
        case .add(let a, let b): "(\(a.ffmpeg)+\(b.ffmpeg))"
        case .subtract(let a, let b): "(\(a.ffmpeg)-\(b.ffmpeg))"
        case .multiply(let a, let b): "(\(a.ffmpeg)*\(b.ffmpeg))"
        case .divide(let a, let b): "(\(a.ffmpeg)/\(b.ffmpeg))"
        case .mod(let a, let b): "mod(\(a.ffmpeg),\(b.ffmpeg))"
        case .abs(let a): "abs(\(a.ffmpeg))"
        case .sin(let a): "sin(\(a.ffmpeg))"
        case .cos(let a): "cos(\(a.ffmpeg))"
        case .floor(let a): "floor(\(a.ffmpeg))"
        }
    }
}

/// Puts a text or logo watermark on pictures and videos. The mark is drawn once with CoreGraphics; a picture gets it
/// drawn on top, a video gets the same picture through ffmpeg's overlay, so both look exactly like the preview.
enum Watermark {
    // MARK: The mark

    /// The logo the settings name, ready to draw; nil when they use none.
    static func loadLogo(_ settings: WatermarkSettings) throws -> CGImage? {
        guard settings.usesLogo else { return nil }
        guard let url = settings.logoURL, let image = try? ImageConverter.load(url, maxPixelSize: 2048).image else {
            throw WatermarkError.unreadableLogo(settings.logoURL)
        }
        return image
    }

    static func hasContent(_ settings: WatermarkSettings, logo: CGImage?) -> Bool {
        let hasText = settings.usesText && !settings.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let hasLogo = settings.usesLogo && logo != nil
        return hasText || hasLogo
    }

    private static func font(_ settings: WatermarkSettings, size: CGFloat) -> NSFont {
        if !settings.fontFamily.isEmpty,
           let font = NSFontManager.shared.font(withFamily: settings.fontFamily, traits: settings.bold ? .boldFontMask : [],
                                                weight: 5, size: size) {
            return font
        }
        return NSFont.systemFont(ofSize: size, weight: settings.bold ? .bold : .regular)
    }

    /// The mark alone, scaled for a frame of `frameSize`, rotated, at its opacity, with room for the shadow.
    static func mark(_ settings: WatermarkSettings, logo: CGImage?, frameSize: CGSize) -> CGImage? {
        guard hasContent(settings, logo: logo) else { return nil }
        // Laid out at a reference size, then scaled to the requested width.
        let fontSize: CGFloat = 200
        var line: CTLine?
        var textSize = CGSize.zero
        var descent: CGFloat = 0
        let text = settings.text.trimmingCharacters(in: .whitespacesAndNewlines)
        if settings.usesText, !text.isEmpty {
            let attributes: [NSAttributedString.Key: Any] = [
                .font: font(settings, size: fontSize),
                NSAttributedString.Key(kCTForegroundColorAttributeName as String): settings.textColor.cgColor,
            ]
            let built = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attributes))
            var ascent: CGFloat = 0
            let width = CTLineGetTypographicBounds(built, &ascent, &descent, nil)
            line = built
            textSize = CGSize(width: width, height: ascent + descent)
        }
        var logoSize = CGSize.zero
        if settings.usesLogo, let logo, logo.width > 0, logo.height > 0 {
            let aspect = CGFloat(logo.width) / CGFloat(logo.height)
            // Beside text the logo is a little taller than the letters; alone it gets a reference width.
            logoSize = line != nil ? CGSize(width: textSize.height * 1.3 * aspect, height: textSize.height * 1.3)
                                   : CGSize(width: 1000, height: 1000 / aspect)
        }
        let gap: CGFloat = line != nil && logoSize != .zero ? textSize.height * 0.3 : 0
        let content = CGSize(width: logoSize.width + gap + textSize.width, height: max(logoSize.height, textSize.height))
        guard content.width > 0, content.height > 0 else { return nil }

        let scale = max(settings.size * frameSize.width, 4) / content.width
        let angle = CGFloat(settings.rotation) * .pi / 180
        let scaled = CGSize(width: content.width * scale, height: content.height * scale)
        let box = CGSize(width: Swift.abs(scaled.width * Foundation.cos(angle)) + Swift.abs(scaled.height * Foundation.sin(angle)),
                         height: Swift.abs(scaled.width * Foundation.sin(angle)) + Swift.abs(scaled.height * Foundation.cos(angle)))
        let blur = settings.shadow ? max(scaled.height * 0.06, 1) : 0
        let padding = ceil(blur * 2)
        let width = Int(ceil(box.width + padding * 2)), height = Int(ceil(box.height + padding * 2))
        guard width > 0, height > 0, width < 30000, height < 30000,
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.interpolationQuality = .high
        context.setAlpha(settings.opacity)
        if settings.shadow {
            context.setShadow(offset: CGSize(width: 0, height: -blur * 0.4), blur: blur,
                              color: CGColor(gray: 0, alpha: 0.55))
        }
        context.beginTransparencyLayer(auxiliaryInfo: nil)
        context.translateBy(x: CGFloat(width) / 2, y: CGFloat(height) / 2)
        context.rotate(by: angle)
        context.scaleBy(x: scale, y: scale)
        context.translateBy(x: -content.width / 2, y: -content.height / 2)
        if let logo, logoSize != .zero {
            context.draw(logo, in: CGRect(x: 0, y: (content.height - logoSize.height) / 2,
                                          width: logoSize.width, height: logoSize.height))
        }
        if let line {
            context.textPosition = CGPoint(x: logoSize.width + gap, y: (content.height - textSize.height) / 2 + descent)
            CTLineDraw(line, context)
        }
        context.endTransparencyLayer()
        return context.makeImage()
    }

    // MARK: Placement

    /// Top-left corner of a still single mark of `markSize` in a frame, in top-left coordinates.
    static func anchoredOrigin(_ settings: WatermarkSettings, frameSize: CGSize, markSize: CGSize) -> CGPoint {
        let margin = settings.margin * min(frameSize.width, frameSize.height)
        let unit = settings.anchor.unit
        func along(_ unit: CGFloat, _ frame: CGFloat, _ mark: CGFloat) -> CGFloat {
            margin + (frame - mark - margin * 2) * unit
        }
        return CGPoint(x: along(unit.x, frameSize.width, markSize.width), y: along(unit.y, frameSize.height, markSize.height))
    }

    /// Down-to-across period ratio of the bounce: the golden ratio, so its path never repeats closely.
    private static let golden = 1.618034

    /// The top-left corner of a moving single mark over time, in top-left coordinates.
    static func path(_ settings: WatermarkSettings, frameSize: CGSize, markSize: CGSize) -> (x: MotionExpr, y: MotionExpr) {
        let margin = settings.margin * min(frameSize.width, frameSize.height)
        let m = MotionExpr(margin)
        let rangeX = MotionExpr(max(frameSize.width - markSize.width - margin * 2, 0))
        let rangeY = MotionExpr(max(frameSize.height - markSize.height - margin * 2, 0))
        let radius = MotionExpr(max(min(frameSize.width - markSize.width, frameSize.height - markSize.height) / 2 - margin, 0))
        let period = MotionExpr(max(settings.period, 1))
        let cycles = MotionExpr.time / period
        let angle = cycles * MotionExpr(2 * Double.pi)
        let centreX = m + rangeX / 2, centreY = m + rangeY / 2
        switch settings.motion {
        case .none:
            let still = anchoredOrigin(settings, frameSize: frameSize, markSize: markSize)
            return (MotionExpr(still.x), MotionExpr(still.y))
        case .dvd:
            return (m + rangeX * .triangle(cycles), m + rangeY * .triangle(MotionExpr.time / (period * MotionExpr(golden))))
        case .rain:
            // From just above the frame to just below it; each pass starts in a new column (golden-ratio steps
            // spread them evenly) and drifts a fifth of the width sideways on the way down.
            let fall = MotionExpr.mod(cycles, 1)
            let column = MotionExpr.mod(MotionExpr.floor(cycles) * MotionExpr(golden - 1) + 0.5, 1)
            let height = MotionExpr(markSize.height)
            return (m + rangeX * (column * 0.8 + fall * 0.2),
                    MotionExpr(0) - height + (MotionExpr(frameSize.height) + height) * fall)
        case .circle:
            return (centreX + radius * .cos(angle), centreY + radius * .sin(angle))
        case .spiral:
            // Inward over three turns, then out again.
            let turning = radius * .triangle(cycles / 3)
            return (centreX + turning * .cos(angle), centreY + turning * .sin(angle))
        }
    }

    /// A mosaic: marks every `step` across, rows `step.height` apart, every other row shifted by half a step.
    /// It repeats every `period` (two rows down).
    struct Tiles {
        let step: CGSize
        var period: CGSize { CGSize(width: step.width, height: step.height * 2) }
        /// Where the mark the pattern is built around sits when still: in the frame's centre.
        let centre: CGPoint

        init(_ settings: WatermarkSettings, frameSize: CGSize, markSize: CGSize) {
            step = CGSize(width: max(markSize.width * (1 + settings.spacing), 1),
                          height: max(markSize.height * (1 + settings.spacing), 1))
            centre = CGPoint(x: (frameSize.width - markSize.width) / 2, y: (frameSize.height - markSize.height) / 2)
        }

        /// The top-left corners of every mark touching an area of `size`, for a pattern built around `origin`.
        func origins(around origin: CGPoint, covering size: CGSize, markSize: CGSize) -> [CGPoint] {
            let firstRow = Int(Foundation.floor((-origin.y - markSize.height) / step.height))
            let lastRow = Int(ceil((size.height - origin.y) / step.height))
            var points: [CGPoint] = []
            for row in firstRow...lastRow {
                let shift = row.isMultiple(of: 2) ? 0 : step.width / 2
                let rowX = origin.x + shift
                let firstColumn = Int(Foundation.floor((-rowX - markSize.width) / step.width))
                let lastColumn = Int(ceil((size.width - rowX) / step.width))
                for column in firstColumn...lastColumn {
                    points.append(CGPoint(x: rowX + CGFloat(column) * step.width, y: origin.y + CGFloat(row) * step.height))
                }
            }
            return points
        }
    }

    /// How far a moving mosaic has shifted over time, never negative.
    static func drift(_ settings: WatermarkSettings, frameSize: CGSize) -> (x: MotionExpr, y: MotionExpr) {
        let side = min(frameSize.width, frameSize.height)
        let period = MotionExpr(max(settings.period, 1))
        let cycles = MotionExpr.time / period
        let angle = cycles * MotionExpr(2 * Double.pi)
        let radius = MotionExpr(side / 6)
        switch settings.motion {
        case .none:
            return (0, 0)
        case .dvd:
            return (MotionExpr(frameSize.width / 3) * .triangle(cycles),
                    MotionExpr(frameSize.height / 3) * .triangle(MotionExpr.time / (period * MotionExpr(golden))))
        case .rain:
            // A frame's height down per cycle, a quarter of that sideways.
            let down = MotionExpr(frameSize.height) * cycles
            return (down * 0.25, down)
        case .circle:
            return (radius * (MotionExpr(1) + .cos(angle)), radius * (MotionExpr(1) + .sin(angle)))
        case .spiral:
            let turning = radius * .triangle(cycles / 3)
            return (radius + turning * .cos(angle), radius + turning * .sin(angle))
        }
    }

    /// Draws the marks over a context of `frameSize` (CoreGraphics coordinates, origin bottom-left). `time` moves
    /// them on a video; nil (a photo) keeps them still.
    private static func draw(_ mark: CGImage, settings: WatermarkSettings, in context: CGContext, frameSize: CGSize,
                             time: Double?) {
        let markSize = CGSize(width: mark.width, height: mark.height)
        func put(_ topLeft: CGPoint) {
            context.draw(mark, in: CGRect(x: topLeft.x, y: frameSize.height - topLeft.y - markSize.height,
                                          width: markSize.width, height: markSize.height))
        }
        var settings = settings
        if time == nil { settings.motion = .none }
        switch settings.layout {
        case .single:
            let path = path(settings, frameSize: frameSize, markSize: markSize)
            put(CGPoint(x: path.x.value(at: time ?? 0), y: path.y.value(at: time ?? 0)))
        case .tiled:
            let tiles = Tiles(settings, frameSize: frameSize, markSize: markSize)
            let drift = drift(settings, frameSize: frameSize)
            let origin = CGPoint(x: tiles.centre.x + drift.x.value(at: time ?? 0), y: tiles.centre.y + drift.y.value(at: time ?? 0))
            tiles.origins(around: origin, covering: frameSize, markSize: markSize).forEach(put)
        }
    }

    private static func canvas(_ size: CGSize) -> CGContext? {
        CGContext(data: nil, width: Int(ceil(size.width)), height: Int(ceil(size.height)), bitsPerComponent: 8,
                  bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    }

    /// A transparent picture of the frame's size holding every mark.
    static func overlay(_ settings: WatermarkSettings, logo: CGImage?, frameSize: CGSize, time: Double? = nil) -> CGImage? {
        guard let mark = mark(settings, logo: logo, frameSize: frameSize), let context = canvas(frameSize) else { return nil }
        draw(mark, settings: settings, in: context, frameSize: frameSize, time: time)
        return context.makeImage()
    }

    /// The picture with the watermark on it. `time` places a moving mark, for a video's preview.
    static func compose(_ image: CGImage, settings: WatermarkSettings, logo: CGImage?, time: Double? = nil) throws -> CGImage {
        let frameSize = CGSize(width: image.width, height: image.height)
        guard let mark = mark(settings, logo: logo, frameSize: frameSize) else { throw WatermarkError.empty }
        let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!
        let space = image.colorSpace.flatMap { $0.model == .rgb ? $0 : nil } ?? sRGB
        guard let context = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { throw WatermarkError.empty }
        context.draw(image, in: CGRect(origin: .zero, size: frameSize))
        draw(mark, settings: settings, in: context, frameSize: frameSize, time: time)
        guard let result = context.makeImage() else { throw WatermarkError.empty }
        return result
    }

    // MARK: Files

    /// `<name> (водяной знак).<ext>` next to the original.
    private static func baseName(_ input: URL) -> String {
        String(localized: "\(OutputNaming.baseName(of: input)) (водяной знак)")
    }

    static func apply(_ input: URL, settings: WatermarkSettings, options: ConversionOptions,
                      progress: ((Double) -> Void)? = nil, cancellation: CancellationToken? = nil) throws -> URL {
        guard let format = FileFormat.detect(input) else { throw ConversionError.unrecognized(input) }
        let logo = try loadLogo(settings)
        guard hasContent(settings, logo: logo) else { throw WatermarkError.empty }
        if format.category == .video {
            return try applyToVideo(input, settings: settings, logo: logo, progress: progress, cancellation: cancellation)
        }
        let (image, metadata) = try ImageConverter.load(input)
        let result = try compose(image, settings: settings, logo: logo)
        let target = FormatCatalog.editedFormat(for: format)
        return try OutputNaming.writeAtomically(directory: input.deletingLastPathComponent(), baseName: baseName(input),
                                                pathExtension: target.fileExtension) { url in
            try ImageConverter.write(result, as: target, to: url, options: options,
                                     metadata: options.preserveMetadata ? metadata : nil)
        }
    }

    /// The picture ffmpeg lays over the video and where: a still watermark is the whole frame at 0:0; a moving mark
    /// is the mark alone following `path`; a moving mosaic is the pattern one period larger than the frame, shifted
    /// by the drift within that period (the pattern repeats, so it looks endless).
    static func videoLayer(_ settings: WatermarkSettings, logo: CGImage?, frameSize: CGSize)
        -> (image: CGImage, x: MotionExpr, y: MotionExpr)? {
        guard let mark = mark(settings, logo: logo, frameSize: frameSize) else { return nil }
        let markSize = CGSize(width: mark.width, height: mark.height)
        switch (settings.motion, settings.layout) {
        case (.none, _):
            guard let image = overlay(settings, logo: logo, frameSize: frameSize) else { return nil }
            return (image, 0, 0)
        case (_, .single):
            let path = path(settings, frameSize: frameSize, markSize: markSize)
            return (mark, path.x, path.y)
        case (_, .tiled):
            let tiles = Tiles(settings, frameSize: frameSize, markSize: markSize)
            let size = CGSize(width: frameSize.width + tiles.period.width, height: frameSize.height + tiles.period.height)
            guard let context = canvas(size) else { return nil }
            for point in tiles.origins(around: tiles.centre, covering: size, markSize: markSize) {
                context.draw(mark, in: CGRect(x: point.x, y: CGFloat(context.height) - point.y - markSize.height,
                                              width: markSize.width, height: markSize.height))
            }
            guard let image = context.makeImage() else { return nil }
            let drift = drift(settings, frameSize: frameSize)
            let periodX = MotionExpr(tiles.period.width), periodY = MotionExpr(tiles.period.height)
            return (image, .mod(drift.x, periodX) - periodX, .mod(drift.y, periodY) - periodY)
        }
    }

    /// ffmpeg's graph for a layer at `x`, `y`; the result is labelled `[v]`.
    static func filterGraph(x: MotionExpr, y: MotionExpr) -> String {
        "[0:v][1:v]overlay=x='\(x.ffmpeg)':y='\(y.ffmpeg)',format=yuv420p[v]"
    }

    private static func applyToVideo(_ input: URL, settings: WatermarkSettings, logo: CGImage?,
                                     progress: ((Double) -> Void)?, cancellation: CancellationToken?) throws -> URL {
        guard let source = FileFormat.detect(input), source.category == .video else { throw MediaError.noVideo(input) }
        let info = try MediaConverter.probe(input)
        let format = MediaTools.outputFormat(for: source)
        let frameSize = try VideoRedactor.frameSize(input)
        guard let layer = videoLayer(settings, logo: logo, frameSize: frameSize) else { throw WatermarkError.empty }
        let png = FileManager.default.temporaryDirectory.appendingPathComponent("watermark-\(UUID().uuidString).png")
        defer { try? FileManager.default.removeItem(at: png) }
        try ImageConverter.encode(layer.image, as: .png, quality: nil).write(to: png)

        let audio = MediaTools.canCopyStreams(from: source, to: format) ? ["-c:a", "copy"] : AudioTools.audioCodecArguments(forVideo: format)
        var arguments = ["-i", input.path, "-i", png.path, "-filter_complex", filterGraph(x: layer.x, y: layer.y),
                         "-map", "[v]", "-map", "0:a?"]
            + VideoRedactor.videoCodecArguments(for: format) + audio
        if format == .mp4 { arguments += ["-movflags", "+faststart"] }
        return try OutputNaming.writeAtomically(directory: input.deletingLastPathComponent(), baseName: baseName(input),
                                                pathExtension: format.fileExtension) { output in
            try MediaConverter.runFFmpeg(arguments, output: output, duration: info.duration,
                                         progress: progress, cancellation: cancellation)
        }
    }
}
