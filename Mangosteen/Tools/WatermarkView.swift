import SwiftUI
import UniformTypeIdentifiers

/// Watermark tool: a text and/or logo mark on photos and videos — one in a corner, a mosaic over the whole frame, or
/// (video) one that drifts around. The settings are kept for the next time.
struct WatermarkView: View {
    let urls: [URL]
    let close: () -> Void

    @State private var settings = WatermarkSettings.saved()
    @State private var logo: CGImage?
    @State private var logoFailed = false
    /// The first file's picture, or the video's frame at `time`, at preview size.
    @State private var frame: CGImage?
    @State private var rendered: NSImage?
    @State private var duration = 0.0
    @State private var time = 0.0

    private static let fontFamilies = NSFontManager.shared.availableFontFamilies.sorted()

    private var files: [URL] {
        urls.filter { FileFormat.detect($0).map { $0.category == .image || $0.category == .video } ?? false }
    }
    private var hasVideo: Bool { files.contains { FileFormat.detect($0)?.category == .video } }
    private var isMoving: Bool { hasVideo && settings.motion != .none }
    private var previewIsVideo: Bool { files.first.flatMap(FileFormat.detect)?.category == .video }
    private var canSave: Bool { Watermark.hasContent(settings, logo: logo) && !(settings.usesLogo && logo == nil) }

    var body: some View {
        VStack(spacing: 16) {
            HStack(alignment: .top, spacing: 16) {
                VStack(spacing: 8) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 10).fill(.quaternary)
                        if let rendered {
                            Image(nsImage: rendered).resizable().scaledToFit().padding(10)
                        } else if frame == nil {
                            ProgressView()
                        } else {
                            Text(String(localized: "Введите текст или выберите логотип"))
                                .foregroundStyle(.secondary)
                        }
                    }
                    if previewIsVideo, duration > 0 {
                        HStack {
                            Image(systemName: "film").foregroundStyle(.secondary)
                            Slider(value: $time, in: 0...duration)
                            Text(Self.clock(time)).monospacedDigit().foregroundStyle(.secondary)
                        }
                        .help(String(localized: "Кадр для предпросмотра"))
                    }
                }
                .frame(minWidth: 460, idealWidth: 560, minHeight: 380, idealHeight: 480)
                controls
            }
            ToolFooter(fileCount: files.count, actionTitle: String(localized: "Сохранить"), actionDisabled: !canSave,
                       cancel: close, action: run)
        }
        .padding(20)
        .task(id: settings.logoPath) { await loadLogo() }
        .task(id: time) { await loadFrame() }
        .task(id: PreviewKey(settings: settings, time: time, hasFrame: frame != nil, hasLogo: logo != nil)) {
            await renderPreview()
        }
    }

    private struct PreviewKey: Equatable {
        let settings: WatermarkSettings
        let time: Double
        let hasFrame: Bool
        let hasLogo: Bool
    }

    // MARK: Controls

    private var controls: some View {
        Form {
            Section {
                Picker(String(localized: "Знак"), selection: $settings.content) {
                    ForEach(WatermarkSettings.Content.allCases) { Text($0.title).tag($0) }
                }
                if settings.usesText {
                    TextField(String(localized: "Текст"), text: $settings.text)
                    Picker(String(localized: "Шрифт"), selection: $settings.fontFamily) {
                        Text(String(localized: "Системный")).tag("")
                        Divider()
                        ForEach(Self.fontFamilies, id: \.self) { Text($0).tag($0) }
                    }
                    Toggle(String(localized: "Жирный"), isOn: $settings.bold)
                    ColorPicker(String(localized: "Цвет"), selection: Binding(
                        get: { settings.textColor.cgColor }, set: { settings.textColor = RGBAColor($0) }), supportsOpacity: false)
                }
                if settings.usesLogo {
                    LabeledContent(String(localized: "Логотип")) {
                        Button(settings.logoURL?.lastPathComponent ?? String(localized: "Выбрать…"), action: chooseLogo)
                    }
                    if logoFailed {
                        Text(String(localized: "Не удалось открыть логотип")).foregroundStyle(.red).font(.callout)
                    }
                }
                Toggle(String(localized: "Тень"), isOn: $settings.shadow)
                    .help(String(localized: "Тень помогает читать знак и на светлом, и на тёмном"))
            }
            Section {
                Picker(String(localized: "Расположение"), selection: $settings.layout) {
                    ForEach(WatermarkSettings.Layout.allCases) { Text($0.title).tag($0) }
                }
                if hasVideo {
                    Picker(String(localized: "Движение"), selection: $settings.motion) {
                        ForEach(WatermarkSettings.Motion.allCases) { Text($0.title).tag($0) }
                    }
                    .help(String(localized: "Только для видео: на фото знак стоит на месте"))
                    if isMoving {
                        LabeledContent(String(localized: "Цикл")) {
                            HStack {
                                Slider(value: $settings.period, in: 2...40)
                                Text(String(localized: "\(Int(settings.period.rounded())) с"))
                                    .monospacedDigit().foregroundStyle(.secondary).frame(width: 40, alignment: .trailing)
                            }
                        }
                        .help(String(localized: "Секунды на один цикл: пересечь кадр, упасть сверху вниз или сделать круг"))
                    }
                }
                switch settings.layout {
                case .single:
                    // A moving mark goes everywhere: only the distance from the edges applies.
                    if !isMoving { anchorGrid }
                    slider(String(localized: "Отступ"), value: $settings.margin, range: 0...0.2)
                case .tiled:
                    slider(String(localized: "Промежуток"), value: $settings.spacing, range: 0.1...3, shownMaximum: 1)
                }
                slider(String(localized: "Размер"), value: $settings.size, range: 0.03...0.9)
                slider(String(localized: "Непрозрачность"), value: $settings.opacity, range: 0.05...1)
                LabeledContent(String(localized: "Поворот")) {
                    HStack {
                        Slider(value: $settings.rotation, in: -90...90)
                        Text(String(format: "%.0f°", settings.rotation))
                            .monospacedDigit().foregroundStyle(.secondary).frame(width: 40, alignment: .trailing)
                    }
                }
            }
        }
        .toolForm()
        .frame(width: 340)
    }

    /// Nine buttons, one per anchor, laid out like the frame.
    private var anchorGrid: some View {
        LabeledContent(String(localized: "Положение")) {
            Grid(horizontalSpacing: 4, verticalSpacing: 4) {
                ForEach(0..<3) { row in
                    GridRow {
                        ForEach(0..<3) { column in
                            let anchor = WatermarkSettings.Anchor.allCases[row * 3 + column]
                            Button { settings.anchor = anchor } label: {
                                Image(systemName: settings.anchor == anchor ? "square.fill" : "square")
                                    .foregroundStyle(settings.anchor == anchor ? Brand.color : .secondary)
                                    .frame(width: 16, height: 16)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
        }
    }

    private func slider(_ title: String, value: Binding<Double>, range: ClosedRange<Double>,
                        shownMaximum: Double = 1) -> some View {
        LabeledContent(title) {
            HStack {
                Slider(value: value, in: range)
                Text("\(Int((value.wrappedValue / shownMaximum * 100).rounded()))%")
                    .monospacedDigit().foregroundStyle(.secondary).frame(width: 40, alignment: .trailing)
            }
        }
    }

    private static func clock(_ seconds: Double) -> String {
        let whole = Int(seconds)
        return String(format: "%d:%02d", whole / 60, whole % 60)
    }

    // MARK: Work

    private func chooseLogo() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        settings.logoPath = url.path
    }

    private func loadLogo() async {
        let path = settings.logoPath
        guard path != nil else { logo = nil; logoFailed = false; return }
        let image = await Task.detached(priority: .userInitiated) {
            var logoOnly = WatermarkSettings()
            logoOnly.content = .logo
            logoOnly.logoPath = path
            return try? Watermark.loadLogo(logoOnly)
        }.value
        logo = image ?? nil
        logoFailed = logo == nil
    }

    private func loadFrame() async {
        guard let first = files.first else { return }
        let isVideo = previewIsVideo
        let time = time
        let needsDuration = duration == 0
        if isVideo, frame != nil {
            // Scrubbing: wait for the slider to rest before asking ffmpeg for a frame.
            try? await Task.sleep(for: .milliseconds(120))
            if Task.isCancelled { return }
        }
        let loaded: (image: CGImage?, duration: Double?) = await Task.detached(priority: .userInitiated) {
            if isVideo {
                let duration = needsDuration ? (try? MediaConverter.probe(first))?.duration : nil
                return (try? MediaTools.frame(first, at: time, maxHeight: 720), duration)
            }
            return (try? ImageConverter.load(first, maxPixelSize: 1400).image, nil)
        }.value
        guard !Task.isCancelled else { return }
        if let found = loaded.duration { duration = found }
        if let image = loaded.image { frame = image }
    }

    private func renderPreview() async {
        guard let frame else { return }
        let settings = settings
        let logo = settings.usesLogo ? logo : nil
        let time: Double? = previewIsVideo ? time : nil
        let image = await Task.detached(priority: .userInitiated) {
            try? Watermark.compose(frame, settings: settings, logo: logo, time: time)
        }.value
        guard !Task.isCancelled else { return }
        rendered = image.map { NSImage(cgImage: $0, size: .zero) }
    }

    private func run() {
        settings.save()
        let settings = settings
        let options = AppSettings.shared.conversionOptions
        ConversionService.shared.runEach(String(localized: "Водяной знак"), inputs: files, maxConcurrent: hasVideo ? 2 : nil) {
            try Watermark.apply($0, settings: settings, options: options, progress: $1, cancellation: $2)
        }
        close()
    }
}
