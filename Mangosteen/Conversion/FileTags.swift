import AVFoundation
import PDFKit

/// Tags of video, audio and PDF files: title, artist and the like. Media tags are written by ffmpeg copying the
/// streams as they are (in QuickTime files by AVFoundation), so nothing is re-encoded; PDF properties by PDFKit. Results are new files,
/// "<name> (метаданные).<ext>"; the original stays as it was.
enum FileTags {
    enum Field: String, CaseIterable, Identifiable {
        case title, artist, album, date, genre, comment
        // PDF document properties.
        case subject, keywords

        var id: String { rawValue }

        var title: String {
            switch self {
            case .title: String(localized: "Название")
            case .artist: String(localized: "Автор")
            case .album: String(localized: "Альбом")
            case .date: String(localized: "Год")
            case .genre: String(localized: "Жанр")
            case .comment: String(localized: "Комментарий")
            case .subject: String(localized: "Тема")
            case .keywords: String(localized: "Ключевые слова")
            }
        }

        /// The PDF document attribute.
        var pdfAttribute: PDFDocumentAttribute? {
            switch self {
            case .title: .titleAttribute
            case .artist: .authorAttribute
            case .subject: .subjectAttribute
            case .keywords: .keywordsAttribute
            default: nil
            }
        }

        /// The names ffprobe gives the field, best first. Clips from an iPhone use the "com.apple.quicktime" ones.
        var probeKeys: [String] {
            let apple = "com.apple.quicktime."
            return switch self {
            case .title: [apple + "title", "title"]
            case .artist: [apple + "artist", apple + "author", "artist"]
            case .date: [apple + "year", "date", "year", apple + "creationdate", "creation_time"]
            case .comment: [apple + "comment", "comment", apple + "description", "description"]
            default: [rawValue]
            }
        }

        /// Every place a QuickTime file may keep the field; the first is the one written.
        var quickTimeIdentifiers: [AVMetadataIdentifier] {
            switch self {
            case .title: [.quickTimeMetadataTitle, .quickTimeUserDataFullName]
            case .artist: [.quickTimeMetadataArtist, .quickTimeMetadataAuthor, .quickTimeUserDataArtist, .quickTimeUserDataAuthor]
            // The creation date is what Apple apps show; none of them looks at the year.
            case .date: [.quickTimeMetadataCreationDate, .quickTimeMetadataYear, .quickTimeUserDataCreationDate]
            case .comment: [.quickTimeMetadataComment, .quickTimeMetadataDescription, .quickTimeUserDataComment,
                            .quickTimeUserDataDescription]
            default: []
            }
        }

        /// Whether a QuickTime tag holds the field, under any of its names. ffmpeg also writes plain keys ("title"),
        /// sometimes with a language ("title-eng").
        func isHeld(by identifier: AVMetadataIdentifier) -> Bool {
            if quickTimeIdentifiers.contains(identifier) { return true }
            let name = identifier.rawValue.lowercased()
            guard name.hasPrefix("mdta/") else { return false }
            let key = name.dropFirst(5).replacingOccurrences(of: "-[a-z]{3}$", with: "", options: .regularExpression)
            return probeKeys.contains(key) || (self == .artist && key == "author")
        }
    }

    /// The fields that make sense for a format.
    static func fields(for format: FileFormat) -> [Field] {
        switch format.category {
        case .audio: [.title, .artist, .album, .date, .genre, .comment]
        case .video: [.title, .artist, .date, .comment]
        case .pdf: [.title, .artist, .subject, .keywords]
        default: []
        }
    }

    static func supports(_ format: FileFormat) -> Bool { !fields(for: format).isEmpty }

    // MARK: Reading

    static func read(_ url: URL) throws -> [Field: String] {
        guard let format = FileFormat.detect(url) else { throw ConversionError.unrecognized(url) }
        if format == .pdf {
            guard let document = PDFDocument(url: url) else { throw PDFToolError.unreadable(url) }
            let attributes = document.documentAttributes ?? [:]
            var result: [Field: String] = [:]
            for field in fields(for: .pdf) {
                guard let key = field.pdfAttribute, let value = attributes[key] else { continue }
                let text = (value as? [String])?.joined(separator: ", ") ?? "\(value)"
                if !text.isEmpty { result[field] = text }
            }
            return result
        }
        let output = try ExternalTool.run("ffprobe", ["-v", "error", "-show_entries", "format_tags", "-of", "json", url.path])
        let json = try JSONSerialization.jsonObject(with: Data(output.utf8)) as? [String: Any]
        let tags = (json?["format"] as? [String: Any])?["tags"] as? [String: String] ?? [:]
        // Containers spell keys differently (TITLE in Ogg and FLAC, ©nam mapped to title in MP4).
        let lowered = Dictionary(tags.map { ($0.key.lowercased(), $0.value) }, uniquingKeysWith: { first, _ in first })
        var result: [Field: String] = [:]
        for field in fields(for: format) {
            if let value = field.probeKeys.lazy.compactMap({ lowered[$0] }).first(where: { !$0.isEmpty }) {
                result[field] = field == .date && value.count > 10 ? String(value.prefix(10)) : value
            }
        }
        return result
    }

    // MARK: Writing

    /// Writes a copy with `changes` applied: a value sets the field, an empty string clears it; fields not listed
    /// stay as they were. `removeAll` drops every tag first.
    static func write(_ input: URL, changes: [Field: String], removeAll: Bool,
                      progress: ((Double) -> Void)? = nil, cancellation: CancellationToken? = nil) throws -> URL {
        guard let format = FileFormat.detect(input), supports(format) else { throw ConversionError.unrecognized(input) }
        let baseName = String(localized: "\(OutputNaming.baseName(of: input)) (метаданные)")
        if format == .pdf {
            guard let document = PDFDocument(url: input) else { throw PDFToolError.unreadable(input) }
            guard !document.isLocked else { throw PDFToolError.locked(input) }
            var attributes = removeAll ? [:] : (document.documentAttributes ?? [:])
            for (field, value) in changes {
                guard let key = field.pdfAttribute else { continue }
                if value.isEmpty {
                    attributes[key] = nil
                } else if field == .keywords {
                    attributes[key] = value.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
                } else {
                    attributes[key] = value
                }
            }
            document.documentAttributes = attributes
            return try OutputNaming.writeAtomically(directory: input.deletingLastPathComponent(), baseName: baseName,
                                                    pathExtension: "pdf") { output in
                guard document.write(to: output) else { throw PDFToolError.writeFailed }
            }
        }
        if format == .mov, !removeAll {
            return try OutputNaming.writeAtomically(directory: input.deletingLastPathComponent(), baseName: baseName,
                                                    pathExtension: input.pathExtension.lowercased()) { output in
                try writeQuickTime(input, changes: changes, to: output, cancellation: cancellation)
                progress?(1)
            }
        }
        // No "-movflags use_metadata_tags": tags written that way are read back by ffmpeg but by no Apple app.
        var arguments = ["-map", "0", "-c", "copy", "-map_metadata", removeAll ? "-1" : "0"]
        // Data tracks can hold the place too (an iPhone's or a GoPro's timed metadata).
        if removeAll { arguments += ["-map", "-0:d?"] }
        for (field, value) in changes.sorted(by: { $0.key.rawValue < $1.key.rawValue }) {
            arguments += ["-metadata", "\(field.rawValue)=\(value)"]
        }
        let duration = try? MediaConverter.probe(input).duration
        return try OutputNaming.writeAtomically(directory: input.deletingLastPathComponent(), baseName: baseName,
                                                pathExtension: input.pathExtension.lowercased()) { output in
            // Not MediaConverter.run: it appends "-map_metadata 0", which would undo "remove all".
            try MediaConverter.runFFmpeg(["-i", input.path] + arguments, output: output, duration: duration,
                                         progress: progress, cancellation: cancellation)
        }
    }
    /// Changes the tags of a QuickTime file in a copy of it. ffmpeg would drop what an iPhone writes (place, camera,
    /// date of shooting) or store it where no Apple app looks; AVFoundation rewrites only the header, and the
    /// pictures and sound stay byte for byte.
    private static func writeQuickTime(_ input: URL, changes: [Field: String], to output: URL,
                                       cancellation: CancellationToken?) throws {
        try cancellation?.throwIfCancelled()
        let fileManager = FileManager.default
        try fileManager.copyItem(at: input, to: output)
        // The copy of a locked or read-only original must still be writable.
        try fileManager.setAttributes([.immutable: false], ofItemAtPath: output.path)
        try fileManager.setAttributes([.posixPermissions: 0o644], ofItemAtPath: output.path)

        try cancellation?.throwIfCancelled()
        let movie = try AVMutableMovie(url: output, options: nil)
        var items = movie.metadata
        let userDataList = try Self.userDataList(of: output)
        if let named = userDataList?.metadata, !named.isEmpty {
            // The movie itself gives the same tags with numbers for names, "itsk/%00%00%00%01".
            items.removeAll { $0.identifier?.rawValue.hasPrefix("itsk/%00") == true }
            let known = Set(items.compactMap(\.identifier))
            items += named.filter { $0.identifier.map(known.contains) != true }
        }
        items.removeAll { item in
            guard let identifier = item.identifier else { return false }
            return changes.keys.contains { $0.isHeld(by: identifier) }
        }
        for (field, value) in changes where !value.isEmpty {
            guard let identifier = field.quickTimeIdentifiers.first else { continue }
            let item = AVMutableMetadataItem()
            item.identifier = identifier
            item.value = value as NSString
            item.dataType = kCMMetadataBaseDataType_UTF8 as String
            items.append(item)
        }
        movie.metadata = items
        // The items may still read their values from the movie they came from.
        try withExtendedLifetime(userDataList) {
            try movie.writeHeader(to: output, fileType: .mov, options: .addMovieHeaderToDestination)
        }
        try eraseFreeSpace(output)
    }

    /// Fills the unused blocks of a QuickTime file with zeros: the old header, with the old tags in it, is only
    /// marked as free when the new one is written.
    private static func eraseFreeSpace(_ url: URL) throws {
        let file = try FileHandle(forUpdating: url)
        defer { try? file.close() }
        for atom in try atoms(in: file, range: 0..<file.seekToEnd()) where ["free", "skip"].contains(atom.type) {
            try file.seek(toOffset: atom.content.lowerBound)
            var left = atom.content.count
            while left > 0 {
                let chunk = min(left, 1 << 20)
                try file.write(contentsOf: Data(count: chunk))
                left -= chunk
            }
        }
    }

    /// The list of keys and values that ffmpeg with "use_metadata_tags" (and Mangosteen before 0.10.8) puts into the
    /// user data, as a movie of its own without tracks; nil when there is none. AVFoundation names the entries only
    /// when the list is in the movie header itself, so here it gets a small header with the list in that place.
    private static func userDataList(of url: URL) throws -> AVMutableMovie? {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        func content(_ atom: Atom) throws -> Data {
            try file.seek(toOffset: atom.content.lowerBound)
            return try file.read(upToCount: atom.content.count) ?? Data()
        }
        func bytes(_ type: String, _ content: Data) -> Data {
            withUnsafeBytes(of: UInt32(content.count + 8).bigEndian) { Data($0) } + Data(type.utf8) + content
        }
        guard let movie = try atoms(in: file, range: 0..<file.seekToEnd()).first(where: { $0.type == "moov" }) else { return nil }
        let parts = try atoms(in: file, range: movie.content)
        guard let header = parts.first(where: { $0.type == "mvhd" }) else { return nil }
        for userData in parts where userData.type == "udta" {
            for meta in try atoms(in: file, range: userData.content) where meta.type == "meta" {
                var list = try content(meta)
                // The MPEG-4 kind starts with four bytes of version and flags, QuickTime's own does not.
                if list.dropFirst(8).prefix(4) == Data("hdlr".utf8) { list = Data(list.dropFirst(4)) }
                // Size, "hdlr", version and flags, component type, then the kind of the list.
                guard list.dropFirst(4).prefix(4) == Data("hdlr".utf8), list.dropFirst(16).prefix(4) == Data("mdta".utf8) else { continue }
                let brand = Data("qt  ".utf8)
                let small = try bytes("ftyp", brand + Data(count: 4) + brand)
                    + bytes("moov", bytes("mvhd", content(header)) + bytes("meta", list))
                return AVMutableMovie(data: small, options: nil)
            }
        }
        return nil
    }

    /// A block of a QuickTime file: its type and where its content is.
    private struct Atom {
        let type: String
        let content: Range<UInt64>
    }

    /// The blocks in a part of the file, up to the first one that makes no sense.
    private static func atoms(in file: FileHandle, range: Range<UInt64>) throws -> [Atom] {
        var result: [Atom] = []
        var offset = range.lowerBound
        while offset + 8 <= range.upperBound {
            try file.seek(toOffset: offset)
            guard let header = try file.read(upToCount: 16), header.count >= 8 else { break }
            let bytes = [UInt8](header)
            func number(_ range: Range<Int>) -> UInt64 { bytes[range].reduce(0) { $0 << 8 | UInt64($1) } }
            var size = number(0..<4)
            var headerSize: UInt64 = 8
            if size == 1, bytes.count == 16 { size = number(8..<16); headerSize = 16 }
            // Zero means "to the end of the file".
            if size == 0 { size = range.upperBound - offset }
            guard size >= headerSize, size <= range.upperBound - offset else { break }
            result.append(Atom(type: String(decoding: bytes[4..<8], as: UTF8.self), content: offset + headerSize..<offset + size))
            offset += size
        }
        return result
    }
}
