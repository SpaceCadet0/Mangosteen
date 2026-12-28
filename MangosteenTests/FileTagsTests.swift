import AVFoundation
import PDFKit
import XCTest

/// Metadata of audio, video and PDF: read, change, clear and remove, always in a copy.
final class FileTagsTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("tags-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    private func media(_ name: String, _ arguments: [String]) throws -> URL {
        let url = folder.appendingPathComponent(name)
        try ExternalTool.run("ffmpeg", ["-hide_banner", "-loglevel", "error", "-y"] + arguments + [url.path])
        return url
    }

    func testAudioTagsAreChangedWithoutReencoding() throws {
        let song = try media("song.mp3", ["-f", "lavfi", "-i", "sine=frequency=440:duration=1", "-c:a", "libmp3lame",
                                          "-metadata", "title=Old", "-metadata", "artist=Someone", "-metadata", "genre=Rock"])
        XCTAssertEqual(try FileTags.read(song)[.title], "Old")
        let output = try FileTags.write(song, changes: [.title: "Новое название", .genre: "", .album: "Альбом"], removeAll: false)
        XCTAssertEqual(output.lastPathComponent, "song (метаданные).mp3")
        let tags = try FileTags.read(output)
        XCTAssertEqual(tags[.title], "Новое название")
        XCTAssertEqual(tags[.artist], "Someone", "untouched fields stay")
        XCTAssertEqual(tags[.album], "Альбом")
        XCTAssertNil(tags[.genre], "an emptied field is cleared")
        XCTAssertEqual(try FileTags.read(song)[.title], "Old", "the original is not changed")

        let bare = try FileTags.write(song, changes: [:], removeAll: true)
        XCTAssertTrue(try FileTags.read(bare).isEmpty)
    }

    func testVideoTagsInMP4() throws {
        let video = try media("clip.mp4", ["-f", "lavfi", "-i", "testsrc=size=160x120:duration=1", "-c:v", "libx264",
                                           "-pix_fmt", "yuv420p"])
        let output = try FileTags.write(video, changes: [.title: "Отпуск", .date: "2026", .comment: "Море"], removeAll: false)
        let tags = try FileTags.read(output)
        XCTAssertEqual(tags[.title], "Отпуск")
        XCTAssertEqual(tags[.date], "2026")
        XCTAssertEqual(tags[.comment], "Море")
        XCTAssertEqual(FileTags.fields(for: .mp4), [.title, .artist, .date, .comment])
    }

    /// What the system (Finder, Music, QuickTime Player, Photos) reads, by identifier. ffprobe also reads tags
    /// stored in a way no Apple app understands, so `FileTags.read` alone does not prove a file is right.
    private func systemMetadata(_ url: URL) throws -> [AVMetadataItem] {
        let done = expectation(description: "metadata")
        var items: [AVMetadataItem] = []
        Task {
            items = (try? await AVURLAsset(url: url).load(.metadata)) ?? []
            for item in items { _ = try? await item.load(.value) }
            done.fulfill()
        }
        wait(for: [done], timeout: 20)
        return items
    }

    private func value(_ key: AVMetadataKey, in items: [AVMetadataItem]) -> String? {
        items.first { $0.commonKey == key }?.value as? String
    }

    func testTheSystemSeesTagsOfMP4AndM4A() throws {
        let video = try media("clip.mp4", ["-f", "lavfi", "-i", "testsrc=size=160x120:duration=1", "-c:v", "libx264",
                                           "-pix_fmt", "yuv420p", "-metadata", "title=Old", "-metadata", "artist=Someone"])
        var items = try systemMetadata(FileTags.write(video, changes: [.title: "Отпуск"], removeAll: false))
        XCTAssertEqual(value(.commonKeyTitle, in: items), "Отпуск")
        XCTAssertEqual(value(.commonKeyArtist, in: items), "Someone")

        let cover = try media("cover.jpg", ["-f", "lavfi", "-i", "color=red:size=64x64", "-frames:v", "1"])
        let song = try media("song.m4a", ["-f", "lavfi", "-i", "sine=duration=1", "-i", cover.path, "-map", "0", "-map", "1",
                                          "-c:a", "aac", "-c:v", "copy", "-disposition:v", "attached_pic",
                                          "-metadata", "title=Old", "-metadata", "artist=Someone"])
        items = try systemMetadata(FileTags.write(song, changes: [.title: "Песня"], removeAll: false))
        XCTAssertEqual(value(.commonKeyTitle, in: items), "Песня")
        XCTAssertEqual(value(.commonKeyArtist, in: items), "Someone")
        XCTAssertTrue(items.contains { $0.commonKey == .commonKeyArtwork }, "the cover stays")
    }

    /// A clip with the metadata an iPhone writes.
    private func phoneClip() throws -> URL {
        let plain = try media("plain.mov", ["-f", "lavfi", "-i", "testsrc=size=160x120:duration=1", "-c:v", "libx264",
                                            "-pix_fmt", "yuv420p"])
        func item(_ identifier: AVMetadataIdentifier, _ value: String) -> AVMetadataItem {
            let item = AVMutableMetadataItem()
            item.identifier = identifier
            item.value = value as NSString
            item.dataType = kCMMetadataBaseDataType_UTF8 as String
            return item
        }
        let url = folder.appendingPathComponent("IMG_0001.mov")
        let session = try XCTUnwrap(AVAssetExportSession(asset: AVURLAsset(url: plain), presetName: AVAssetExportPresetPassthrough))
        session.outputURL = url
        session.outputFileType = .mov
        session.metadata = [
            item(.quickTimeMetadataLocationISO6709, "+55.7+037.6/"), item(.quickTimeMetadataMake, "Apple"),
            item(.quickTimeMetadataCreationDate, "2024-01-02T03:04:05+0300"), item(.quickTimeMetadataTitle, "OldPhoneTitle"),
            item(.quickTimeMetadataComment, "OldPhoneComment"),
        ]
        let done = expectation(description: "export")
        session.exportAsynchronously { done.fulfill() }
        wait(for: [done], timeout: 20)
        XCTAssertNil(session.error)
        return url
    }

    /// QuickTime Player can play the file and show a frame of it.
    private func assertTheSystemPlays(_ url: URL, line: UInt = #line) {
        let done = expectation(description: "frame")
        var playable = false, image: CGImage?
        Task {
            let asset = AVURLAsset(url: url)
            playable = (try? await asset.load(.isPlayable)) ?? false
            image = try? await AVAssetImageGenerator(asset: asset).image(at: .zero).image
            done.fulfill()
        }
        wait(for: [done], timeout: 20)
        XCTAssertTrue(playable, line: line)
        XCTAssertEqual(image?.width, 160, line: line)
    }

    func testTheSystemSeesAChangedDateOfAPhoneClip() throws {
        let output = try FileTags.write(phoneClip(), changes: [.date: "2026"], removeAll: false)
        XCTAssertEqual(value(.commonKeyCreationDate, in: try systemMetadata(output)), "2026")
        XCTAssertEqual(try FileTags.read(output)[.date], "2026")
    }

    func testAPhoneClipKeepsItsPlaceAndDate() throws {
        let clip = try phoneClip()
        XCTAssertEqual(try FileTags.read(clip)[.title], "OldPhoneTitle")
        XCTAssertEqual(try FileTags.read(clip)[.date], "2024-01-02")

        let output = try FileTags.write(clip, changes: [.title: "Море", .comment: ""], removeAll: false)
        let items = try systemMetadata(output)
        XCTAssertEqual(value(.commonKeyTitle, in: items), "Море")
        XCTAssertEqual(value(.commonKeyLocation, in: items), "+55.7+037.6/")
        XCTAssertEqual(value(.commonKeyMake, in: items), "Apple")
        XCTAssertEqual(value(.commonKeyCreationDate, in: items), "2024-01-02T03:04:05+0300")
        let tags = try FileTags.read(output)
        XCTAssertEqual(tags[.title], "Море")
        XCTAssertNil(tags[.comment], "an emptied field is cleared")
        assertTheSystemPlays(output)

        func streams(_ url: URL) throws -> String {
            try ExternalTool.run("ffmpeg", ["-v", "error", "-i", url.path, "-map", "0", "-c", "copy", "-f", "md5", "-"])
        }
        XCTAssertEqual(try streams(output), try streams(clip), "nothing is re-encoded")
        // Old values must not linger in the space the old header took.
        let bytes = try Data(contentsOf: output)
        XCTAssertNil(bytes.range(of: Data("OldPhoneTitle".utf8)))
        XCTAssertNil(bytes.range(of: Data("OldPhoneComment".utf8)))
    }

    func testRemovingEverythingLeavesNoTraceInAPhoneClip() throws {
        let output = try FileTags.write(phoneClip(), changes: [.title: "Новое"], removeAll: true)
        let items = try systemMetadata(output)
        XCTAssertEqual(value(.commonKeyTitle, in: items), "Новое")
        XCTAssertNil(value(.commonKeyLocation, in: items))
        let bytes = try Data(contentsOf: output)
        for old in ["+55.7", "OldPhoneTitle", "2024-01-02T03"] {
            XCTAssertNil(bytes.range(of: Data(old.utf8)), old)
        }
    }

    /// A header at the front of the file moves to its end when it grows, leaving the old one behind.
    func testTagsOfAMOVWithItsHeaderFirst() throws {
        let clip = try media("web.mov", ["-f", "lavfi", "-i", "testsrc=size=160x120:duration=1", "-c:v", "libx264",
                                         "-pix_fmt", "yuv420p", "-movflags", "+faststart", "-metadata", "title=OldFrontTitle",
                                         "-metadata", "artist=Someone", "-metadata", "comment=OldNote"])
        let output = try FileTags.write(clip, changes: [.title: "Новое", .comment: "", .date: "2026"], removeAll: false)
        let tags = try FileTags.read(output)
        XCTAssertEqual(tags[.title], "Новое")
        XCTAssertEqual(tags[.artist], "Someone")
        XCTAssertEqual(tags[.date], "2026")
        XCTAssertNil(tags[.comment])
        let items = try systemMetadata(output)
        XCTAssertEqual(value(.commonKeyTitle, in: items), "Новое")
        XCTAssertEqual(value(.commonKeyCreationDate, in: items), "2026")
        assertTheSystemPlays(output)
        XCTAssertNil(try Data(contentsOf: output).range(of: Data("OldFrontTitle".utf8)))
        XCTAssertEqual(try FileTags.read(clip)[.title], "OldFrontTitle", "the original is not changed")
        XCTAssertEqual(try MediaTools.frame(output, at: 0.5).width, 160)
    }

    /// What ffprobe shows, by the full names of the keys.
    private func probedTags(_ url: URL) throws -> [String: String] {
        let output = try ExternalTool.run("ffprobe", ["-v", "error", "-show_entries", "format_tags", "-of", "json", url.path])
        let json = try JSONSerialization.jsonObject(with: Data(output.utf8)) as? [String: Any]
        return (json?["format"] as? [String: Any])?["tags"] as? [String: String] ?? [:]
    }

    private func streamHashes(_ url: URL) throws -> String {
        try ExternalTool.run("ffmpeg", ["-v", "error", "-i", url.path, "-map", "0", "-c", "copy", "-f", "streamhash", "-"])
    }

    private func value(_ identifier: String, in items: [AVMetadataItem]) -> String? {
        items.first { $0.identifier?.rawValue == identifier }?.value as? String
    }

    private func assertNoNamelessTags(_ items: [AVMetadataItem], line: UInt = #line) {
        let nameless = items.compactMap { $0.identifier?.rawValue }.filter { $0.hasPrefix("itsk/%00") }
        XCTAssertEqual(nameless, [], line: line)
    }

    /// ffmpeg with "use_metadata_tags" (and Mangosteen before 0.10.8) keeps the list with keys in the user data, where
    /// AVFoundation does not see the names of the keys.
    func testAMOVWithItsTagsInTheUserDataKeepsThem() throws {
        let apple = "com.apple.quicktime."
        for (name, flags) in [("last.mov", "use_metadata_tags"), ("first.mov", "use_metadata_tags+faststart")] {
            let clip = try media(name, [
                "-f", "lavfi", "-i", "testsrc=size=160x120:duration=1", "-f", "lavfi", "-i", "sine=duration=1",
                "-c:v", "libx264", "-pix_fmt", "yuv420p", "-c:a", "aac", "-movflags", flags,
                "-metadata", apple + "title=OldUserDataTitle", "-metadata", apple + "location.ISO6709=+55.75+037.61/",
                "-metadata", apple + "comment=Note", "-metadata", apple + "artist=OldUserDataArtist",
            ])
            let output = try FileTags.write(clip, changes: [.title: "Новое", .artist: ""], removeAll: false)

            let items = try systemMetadata(output)
            XCTAssertEqual(value("mdta/\(apple)title", in: items), "Новое", name)
            XCTAssertEqual(value("mdta/\(apple)location.ISO6709", in: items), "+55.75+037.61/", name)
            XCTAssertEqual(value("mdta/\(apple)comment", in: items), "Note", name)
            XCTAssertNil(value(.commonKeyArtist, in: items), name)
            assertNoNamelessTags(items)

            let tags = try probedTags(output)
            XCTAssertEqual(tags[apple + "title"], "Новое", name)
            XCTAssertEqual(tags[apple + "location.ISO6709"], "+55.75+037.61/", name)
            XCTAssertEqual(tags[apple + "comment"], "Note", name)
            XCTAssertNil(tags[apple + "artist"], name)

            let bytes = try Data(contentsOf: output)
            XCTAssertNil(bytes.range(of: Data("OldUserDataTitle".utf8)), name)
            XCTAssertNil(bytes.range(of: Data("OldUserDataArtist".utf8)), name)
            XCTAssertEqual(try streamHashes(output), try streamHashes(clip), "nothing is re-encoded: \(name)")
            assertTheSystemPlays(output)
            XCTAssertEqual(try FileTags.read(clip)[.title], "OldUserDataTitle", "the original is not changed")
        }
    }

    /// The old version wrote the new value under a short key ("title") next to the one the iPhone had written.
    func testAPhoneClipEditedByTheOldVersion() throws {
        let apple = "com.apple.quicktime."
        let old = folder.appendingPathComponent("old.mov")
        try ExternalTool.run("ffmpeg", ["-hide_banner", "-loglevel", "error", "-y", "-i", phoneClip().path, "-map", "0", "-c", "copy",
                                        "-map_metadata", "0", "-movflags", "use_metadata_tags",
                                        "-metadata", "title=OldShortTitle", "-metadata", "comment=OldShortComment",
                                        "-metadata", "artist=Someone", "-metadata", "title-eng=OldEnglishTitle", old.path])
        XCTAssertNotNil(try probedTags(old)["title"])

        let output = try FileTags.write(old, changes: [.title: "Море", .comment: ""], removeAll: false)
        func check(_ url: URL, title: String, line: UInt = #line) throws {
            let items = try systemMetadata(url)
            XCTAssertEqual(value("mdta/\(apple)title", in: items), title, line: line)
            XCTAssertEqual(value(.commonKeyLocation, in: items), "+55.7+037.6/", line: line)
            XCTAssertEqual(value(.commonKeyMake, in: items), "Apple", line: line)
            XCTAssertEqual(value(.commonKeyCreationDate, in: items), "2024-01-02T03:04:05+0300", line: line)
            XCTAssertEqual(value("mdta/artist", in: items), "Someone", "untouched fields keep their own key", line: line)
            assertNoNamelessTags(items, line: line)
            let probed = try probedTags(url)
            XCTAssertEqual(probed[apple + "title"], title, line: line)
            XCTAssertEqual(probed[apple + "location.ISO6709"], "+55.7+037.6/", line: line)
            XCTAssertEqual(probed[apple + "make"], "Apple", line: line)
            let tags = try FileTags.read(url)
            XCTAssertEqual(tags[.title], title, line: line)
            XCTAssertEqual(tags[.artist], "Someone", line: line)
            XCTAssertNil(tags[.comment], line: line)
            let bytes = try Data(contentsOf: url)
            for text in ["OldPhoneTitle", "OldPhoneComment", "OldShortTitle", "OldShortComment", "OldEnglishTitle"] {
                XCTAssertNil(bytes.range(of: Data(text.utf8)), text, line: line)
            }
            XCTAssertEqual(try streamHashes(url), try streamHashes(old), line: line)
        }
        try check(output, title: "Море")
        let again = try FileTags.write(output, changes: [.title: "Горы"], removeAll: false)
        try check(again, title: "Горы")
        XCTAssertNil(try Data(contentsOf: again).range(of: Data("Море".utf8)))

        let undated = try FileTags.write(old, changes: [.date: ""], removeAll: false)
        XCTAssertNil(value(.commonKeyCreationDate, in: try systemMetadata(undated)))
        XCTAssertNil(try Data(contentsOf: undated).range(of: Data("2024-01-02T".utf8)))
    }

    /// Two lists at once: the one in its proper place wins, the other adds what is missing there.
    func testAMOVWithTwoListsOfTags() throws {
        func number(_ value: Int) -> Data { withUnsafeBytes(of: UInt32(value).bigEndian) { Data($0) } }
        func atom(_ type: String, _ content: Data) -> Data { number(content.count + 8) + Data(type.utf8) + content }
        func list(_ tags: [(String, String)]) -> Data {
            var keys = number(0) + number(tags.count), values = Data()
            for (index, (key, value)) in tags.enumerated() {
                keys += atom("mdta", Data("com.apple.quicktime.\(key)".utf8))
                let data = atom("data", number(1) + number(0) + Data(value.utf8))
                values += number(data.count + 8) + number(index + 1) + data
            }
            return atom("hdlr", Data(count: 8) + Data("mdta".utf8) + Data(count: 13)) + atom("keys", keys) + atom("ilst", values)
        }
        let plain = try media("plain.mov", ["-f", "lavfi", "-i", "testsrc=size=160x120:duration=1", "-c:v", "libx264",
                                            "-pix_fmt", "yuv420p", "-map_metadata", "-1"])
        var file = try Data(contentsOf: plain)
        // The header is the last atom, so it can grow.
        let start = try XCTUnwrap(file.range(of: Data("moov".utf8), options: .backwards)).lowerBound - 4
        let header = Data(file[(start + 8)...])
        file.removeSubrange(start...)
        let stray = atom("udta", atom("meta", number(0) + list([("make", "StrayMake"), ("model", "StrayModel")])) + number(0))
        file += atom("moov", header + atom("meta", list([("make", "Apple"), ("title", "OldTitle")])) + stray)
        let clip = folder.appendingPathComponent("two.mov")
        try file.write(to: clip)

        let items = try systemMetadata(FileTags.write(clip, changes: [.title: "Новое"], removeAll: false))
        XCTAssertEqual(value(.commonKeyTitle, in: items), "Новое")
        XCTAssertEqual(value(.commonKeyMake, in: items), "Apple")
        XCTAssertEqual(value(.commonKeyModel, in: items), "StrayModel")
        XCTAssertEqual(items.filter { $0.commonKey == .commonKeyMake }.count, 1)
        assertNoNamelessTags(items)
    }

    func testPDFProperties() throws {
        let url = folder.appendingPathComponent("doc.pdf")
        var box = CGRect(x: 0, y: 0, width: 200, height: 200)
        let context = CGContext(url as CFURL, mediaBox: &box, [kCGPDFContextTitle: "Old"] as CFDictionary)!
        context.beginPDFPage(nil); context.endPDFPage(); context.closePDF()
        XCTAssertEqual(try FileTags.read(url)[.title], "Old")
        let output = try FileTags.write(url, changes: [.title: "Отчёт", .artist: "Отдел", .keywords: "план, итоги"], removeAll: false)
        let tags = try FileTags.read(output)
        XCTAssertEqual(tags[.title], "Отчёт")
        XCTAssertEqual(tags[.artist], "Отдел")
        XCTAssertEqual(tags[.keywords], "план, итоги")
    }
}
