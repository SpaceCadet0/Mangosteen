import Foundation

/// Which output formats are offered for which inputs.
enum FormatCatalog {
    /// ICO, ICNS, PSD, TGA and OpenEXR are written by ImageIO too; their slices start on the wheel's back.
    static let imageOutputs: [FileFormat] = [.png, .jpg, .webp, .heic, .tiff, .avif, .gif, .pdf, .favicon, .ico, .icns, .psd, .tga, .exr]
    /// Formats an edited image is saved back in; BMP is not offered on the wheel but is still kept. Icons, layered
    /// and HDR formats are saved as PNG: an edit would flatten them anyway.
    static let editableImageFormats: [FileFormat] = [.png, .jpg, .webp, .heic, .tiff, .avif, .gif, .bmp]

    /// The format a tool saves an edited picture in: the original's when it can be written, HEIC for camera RAW and
    /// JPEG XL (a PNG of a 50-megapixel photo runs to 100 MB and more), PNG for the other read-only formats.
    static func editedFormat(for source: FileFormat) -> FileFormat {
        if editableImageFormats.contains(source) { return source }
        return source == .raw || source == .jxl ? .heic : .png
    }
    /// Books (EPUB, FB2) convert like documents, and documents become one-chapter books.
    static let documentOutputs: [FileFormat] = [.pdf, .docx, .odt, .rtf, .rtfd, .txt, .md, .html, .epub, .fb2]
    static let pdfOutputs: [FileFormat] = [.png, .jpg, .txt, .md, .rtf, .docx, .html]
    static let subtitleOutputs: [FileFormat] = [.srt, .vtt, .ass, .txt]
    static let tableOutputs: [FileFormat] = [.csv, .tsv, .xlsx, .json]
    static let archiveOutputs: [FileFormat] = [.zip, .tar, .tgz, .sevenZip, .iso]
    static let videoOutputs: [FileFormat] = [.mp4, .mov, .mkv, .webm, .avi, .wmv, .gif, .mp3]
    static let audioOutputs: [FileFormat] = [.mp3, .m4a, .wav, .flac, .ogg, .opus, .aiff, .wma]

    /// Order of segments on the wheel when the selection mixes kinds of files.
    private static let displayOrder: [FileFormat] = [
        .png, .jpg, .webp, .heic, .tiff, .avif, .gif, .pdf, .favicon, .ico, .icns, .psd, .tga, .exr,
        .docx, .odt, .rtf, .rtfd, .txt, .md, .html, .epub, .fb2,
        .srt, .vtt, .ass, .csv, .tsv, .xlsx, .json,
        .mp4, .mov, .mkv, .webm, .avi, .wmv,
        .mp3, .m4a, .wav, .flac, .ogg, .opus, .aiff, .wma,
        .zip, .tar, .tgz, .sevenZip, .iso,
    ]

    static func outputs(for category: FormatCategory) -> [FileFormat] {
        switch category {
        case .image: imageOutputs
        case .pdf: pdfOutputs
        case .document: documentOutputs
        case .subtitle: subtitleOutputs
        case .table: tableOutputs
        case .archive: archiveOutputs
        case .video: videoOutputs
        case .audio: audioOutputs
        }
    }

    static func targets(for source: FileFormat) -> [FileFormat] {
        outputs(for: source.category).filter { $0 != source }
    }

    /// The detected format of an item (nil for plain folders) and what it can become.
    static func conversion(for url: URL) -> (source: FileFormat?, targets: [FileFormat]) {
        if let source = FileFormat.detect(url) {
            return (source, targets(for: source))
        }
        let isDirectory = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
        return (nil, isDirectory ? archiveOutputs : [])
    }

    /// Formats offered for a selection. A format is offered when every convertible item can either be
    /// converted to it or already is it (those items are skipped), and at least one item needs converting.
    /// Items that cannot be converted at all are ignored.
    static func targets(for urls: [URL]) -> [FileFormat] {
        let items = urls.map(conversion(for:)).filter { !$0.targets.isEmpty }
        guard !items.isEmpty else { return [] }
        // A single kind of file keeps that kind's own order (video: MP4 first, GIF near the end).
        let categories = Set(items.map { $0.source?.category ?? .archive })
        let order = categories.count == 1 ? outputs(for: categories.first!) : displayOrder
        return order.filter { target in
            items.allSatisfy { $0.source == target || $0.targets.contains(target) }
                && items.contains { $0.source != target }
        }
    }
}
