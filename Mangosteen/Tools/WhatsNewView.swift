import SwiftUI

/// "What's new": a few slides about the latest release, shown once after an update and from the menu. The pictures
/// are system symbols, so the slides add nothing to the app's size.
enum WhatsNew {
    struct Slide: Identifiable {
        let symbol: String
        let title: String
        let text: String
        var id: String { symbol + title }
    }

    /// The release these slides describe; they are shown once to people updating from an older version.
    static let version = "0.10.9"
    static let seenKey = "whatsNewSeenVersion"

    static var slides: [Slide] {
        [
            Slide(symbol: "tag", title: String(localized: "Теги роликов MOV"),
                  text: String(localized: "Если вы меняли теги ролика MOV в версии 0.10.7, при новой правке он сохранит место съёмки, комментарий и остальные теги.")),
            Slide(symbol: "c.circle", title: String(localized: "Водяной знак"),
                  text: String(localized: "Текст, логотип или всё вместе на фото и видео: один знак в нужном месте или мозаика на весь кадр. На видео знак может двигаться: отскакивать от краёв, падать дождём, идти по кругу или по спирали.")),
            Slide(symbol: "book", title: String(localized: "Электронные книги"),
                  text: String(localized: "EPUB и FB2 превращаются друг в друга, в PDF, Word, текст и Markdown, а документ — в книгу. Между EPUB и FB2 сохраняются главы и картинки.")),
            Slide(symbol: "scribble.variable", title: String(localized: "Цветной вектор"),
                  text: String(localized: "«В вектор» теперь точнее обводит цветные логотипы и рисунки и лучше сохраняет их цвета в SVG.")),
            Slide(symbol: "globe", title: String(localized: "Значки для сайта"),
                  text: String(localized: "Формат Favicon на обратной стороне колеса конвертации собирает из картинки архив для сайта: favicon.ico, PNG, значки для iPhone и Android и готовые теги для страницы.")),
            Slide(symbol: "checkmark.shield", title: String(localized: "Важные исправления"),
                  text: String(localized: "macOS снова видит теги MP4 и M4A после правки, а ролики с iPhone сохраняют место и дату съёмки. «Скрыть» на видео закрывает область целиком и убирает геометку. Распаковка DMG больше не копирует папку «Программы».")),
        ]
    }

    /// True when this copy is at least `version` and its slides have not been seen yet.
    static func shouldShow(current: String, seen: String?) -> Bool {
        guard !AppVersion.isNewer(version, than: current) else { return false }
        guard let seen else { return true }
        return AppVersion.isNewer(version, than: seen)
    }
}

struct WhatsNewView: View {
    let close: () -> Void
    #if DEBUG
    /// Snapshots open on the slide in MANGOSTEEN_SLIDE.
    @State private var index = Int(ProcessInfo.processInfo.environment["MANGOSTEEN_SLIDE"] ?? "") ?? 0
    #else
    @State private var index = 0
    #endif
    private let slides = WhatsNew.slides

    var body: some View {
        VStack(spacing: 18) {
            Text(String(localized: "Что нового в Mangosteen \(WhatsNew.version)"))
                .font(.title2.weight(.semibold))
            let slide = slides[index]
            VStack(spacing: 14) {
                Image(systemName: slide.symbol)
                    .font(.system(size: 54, weight: .light))
                    .foregroundStyle(Brand.color)
                    .frame(height: 70)
                Text(slide.title)
                    .font(.headline)
                Text(slide.text)
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(width: 440, height: 220)
            .id(index)
            .transition(.opacity)
            HStack(spacing: 6) {
                ForEach(slides.indices, id: \.self) { dot in
                    Circle()
                        .fill(dot == index ? Brand.color : Color.secondary.opacity(0.35))
                        .frame(width: 7, height: 7)
                }
            }
            .accessibilityHidden(true)
            HStack {
                Button(String(localized: "Назад")) { withAnimation { index -= 1 } }
                    .disabled(index == 0)
                Spacer()
                if index < slides.count - 1 {
                    Button(String(localized: "Далее")) { withAnimation { index += 1 } }
                        .keyboardShortcut(.defaultAction)
                } else {
                    Button(String(localized: "Готово"), action: close)
                        .keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding(24)
        .frame(width: 500)
    }
}
