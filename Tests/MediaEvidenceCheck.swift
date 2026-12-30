import AVFoundation
import Foundation
import QuartzCore

@main enum MediaEvidenceCheck {
    static func check(_ ok: Bool, _ line: Int = #line) throws {
        if !ok { throw LocalFailure("Media evidence regression at line \(line)") }
    }

    static func rejects(_ operation: () throws -> Void, _ line: Int = #line) throws {
        do { try operation() } catch { return }
        throw LocalFailure("Expected refusal at line \(line)")
    }

    static let matching = "instr(lower(json_extract(p.value,'$.text')),lower(?1))"

    @MainActor static func checkOverlay(_ boxes: [CGRect]) throws {
        let image = CALayer()
        let marks = PhotoHighlights()
        image.frame = CGRect(x: 20, y: 90, width: 1320, height: 740)
        marks.show(boxes, on: image)
        guard let highlight = image.sublayers?.first else { throw LocalFailure("No highlight layer") }
        // The synthetic text starts at x=96 with a baseline 514 points above the bottom.
        try check(highlight.frame.contains(CGPoint(x: 120, y: 535)))
        try check(!highlight.frame.contains(CGPoint(x: 120, y: 205)))
        image.frame = CGRect(x: -160, y: -200, width: 2640, height: 1480)
        marks.layout(on: image)
        try check(highlight.frame.contains(CGPoint(x: 240, y: 1070)))
        try check(abs(highlight.frame.width - boxes[0].width * 2640 - 6) < 0.01)
        marks.show([], on: image)
        try check(highlight.superlayer == nil)
        print("PASS  Core Animation highlight on the actual text line, including zoom and removal")
    }

    static func gallery(_ db: SQL) throws {
        try db.run("ATTACH DATABASE ':memory:' AS vision")
        try db.run("CREATE TABLE vision.frames(id TEXT PRIMARY KEY,sha TEXT,data TEXT)")
        try db.run("CREATE TEMP TABLE visible_media(id TEXT,sha256 TEXT,kind TEXT,local_time TEXT,duration_ms INTEGER)")
        try db.run("INSERT INTO visible_media VALUES('photo','v1','photo','2025-01-01',0),('clip','v2','video','2025-01-02',4000)")
        try db.run("INSERT INTO vision.frames VALUES('photo','v1',?),('clip','v2',?)", [
            #"{"id":"photo","description":"灯塔","text":"路标甲","passages":[{"kind":"ocr","text":"隐藏","withheld":true}],"labels":["coast"]}"#,
            #"{"id":"clip","passages":[{"kind":"speech","text":"集合","seconds":1.25,"end":3.5,"publication":"token"}]}"#
        ])
        func search(_ word: String, _ token: String = "") throws -> MediaMatch? {
            let query = MediaMatch.galleryQuery(predicate: "1", raw: "instr(f.data,?1)", matching: matching, limit: 5)
            return try db.run(query, [word, token, token]).first.flatMap {
                MediaMatch($0, words: [word], publication: token, generation: "demo")
            }
        }
        try check(try search("灯塔")?.id == "media-photo")
        try check(try search("路标甲")?.label == String(localized: "画面文字"))
        try check(try search("隐藏") == nil && search("photo") == nil)
        try check(try search("集合") == nil && search("集合", "stale") == nil)
        try check(try search("集合", "token")?.end == 3.5)
        try db.run("UPDATE vision.frames SET data=json_set(data,'$.text','摘要隐藏段落') WHERE id='photo'")
        try check(try search("隐藏") == nil && search("灯塔")?.id == "media-photo")
        try db.run("UPDATE vision.frames SET data=json_remove(data,'$.passages[0].publication') WHERE id='clip'")
        try check(try search("集合", "token") == nil)
        try db.run("UPDATE visible_media SET sha256='new'")
        try check(try search("灯塔") == nil && search("集合", "token") == nil)
        try db.run("DELETE FROM visible_media")
        try check(try search("路标甲") == nil)
    }

    static func main() async throws {
        let root = URL(fileURLWithPath: CommandLine.arguments[1]).standardizedFileURL
        guard ProcessInfo.processInfo.environment["PERSONOS_HOME"] == root.appendingPathComponent("home").path,
              root.lastPathComponent.hasPrefix("media-evidence.") else { throw LocalFailure("Isolated home required") }
        let archive = try Archive()
        let picture = root.appendingPathComponent("fixture.png")
        let audio = root.appendingPathComponent("fixture.wav")
        func fixture(_ name: String, _ text: String) throws -> URL {
            let file = root.appendingPathComponent(name)
            try Data(text.utf8).write(to: file)
            return file
        }
        func find(_ word: String, scope: String = "", using source: Archive? = nil) throws -> [MediaMatch] {
            let db = source ?? archive
            try db.refresh()
            return try db.withPhotoCache { attached in
                let query = Archive.fileMediaQuery(scope: scope, matching: matching, limit: 10, indexed: attached)
                return try db.db.run(query, [word]).compactMap { MediaMatch($0, words: [word]) }
            }
        }
        func kinds(_ c: Capture) throws -> Set<String>? {
            try archive.mediaKinds(id: c.id, item: c.itemID!, version: c.itemVersion!)
        }
        func save(_ id: String, _ file: URL, _ kind: String, _ duration: Double? = nil) throws -> Capture {
            try archive.save(Capture(id: id, kind: kind, url: "", title: file.lastPathComponent, text: "",
                                     source: "测试", duration: duration), channel: "files", file: file)
        }

        try PhotoFixtures.write(picture, text: "NORTHBRIDGE 742")
        let pixels = PhotoVision.read(picture)
        try check(pixels.readable && pixels.caption == nil && pixels.text.contains("NORTHBRIDGE"))
        let encoded = String(decoding: try JSONEncoder().encode(pixels.lines), as: UTF8.self)
        let boxes = PhotoLine.highlights(encoded, words: ["northbridge"])
        try check(boxes.count == 1 && boxes[0].minY > 0.6 && boxes[0].maxX < 0.9 && boxes[0].width > 0.5)
        let blue = root.appendingPathComponent("blue.png")
        try PhotoFixtures.write(blue, text: nil)
        let noText = PhotoVision.read(blue)
        try check(noText.lines.isEmpty && noText.color == "蓝色 blue")
        print("PASS  Apple Vision OCR on flattened pixels, upright line coordinates and text-free color")
        let photo = try save("folder-photo", picture, "file")
        try check(try kinds(photo) == [])
        guard let pending = try archive.pendingPhotos().first else { throw LocalFailure("Missing unindexed photo") }
        let result = try await PhotoRecognizer.shared.recognize(pending)
        try check(try archive.storePhoto(pending, status: result.status, passages: result.passages))
        try check(try archive.pendingPhotos().isEmpty)
        let cached = try Archive()
        let scanned = try find("northbridge", scope: "kind='file' AND mime_type LIKE 'image/%'", using: cached)
        try check(scanned.count == 1 && scanned[0].file?.item == photo.itemID && scanned[0].id == photo.id)
        try check(scanned[0].highlights == boxes && scanned[0].visionToken != nil)
        try checkOverlay(scanned[0].highlights)
        let located = await PhotoRecognizer.shared.locate(["northbridge"], in: pending.url!)
        try check(located == boxes)
        try check(try cached.pendingPhotos().isEmpty)
        try archive.setEnabled("files", false)
        try check(try find("northbridge", using: cached).isEmpty)
        try check(try !archive.storePhoto(pending, status: result.status, passages: result.passages))
        try archive.setEnabled("files", true)
        try check(try cached.pendingPhotos().count == 1 && find("northbridge").isEmpty)
        try check(try archive.storePhoto(pending, status: result.status, passages: result.passages))
        try archive.setEnabled("restore:" + photo.id, false)
        try check(try find("northbridge").isEmpty)
        try archive.setEnabled("restore:" + photo.id, true)
        try check(try archive.pendingPhotos().count == 1)
        let colorPhoto = try save("folder-color", blue, "file")
        let colorInput = try archive.pendingPhotos(id: colorPhoto.id)[0]
        let colorResult = try await PhotoRecognizer.shared.recognize(colorInput)
        try check(colorResult.status == "noText")
        try check(try archive.storePhoto(colorInput, status: colorResult.status, passages: colorResult.passages))
        try check(try find("蓝色").first?.id == colorPhoto.id && find("blue").first?.highlights == [])
        try archive.remove(colorPhoto.id)
        try check(try find("蓝色", using: cached).isEmpty)
        let signal = root.appendingPathComponent("shape.png")
        try PhotoFixtures.trafficLight(signal)
        let signalPhoto = try save("folder-shape", signal, "file")
        let signalInput = try archive.pendingPhotos(id: signalPhoto.id)[0]
        let signalResult = try await PhotoRecognizer.shared.recognize(signalInput)
        try check(try archive.storePhoto(signalInput, status: signalResult.status, passages: signalResult.passages))
        if signalResult.passages.contains("traffic light") {
            try check(try find("红绿灯").first?.id == signalPhoto.id && find("traffic light").first?.id == signalPhoto.id)
            try check(try find("红绿灯").first?.highlights == [])
            print("PASS  Vision classified the text-free drawing as traffic_light, searchable in Chinese and English")
        } else {
            print("SKIP  this system Vision model did not classify the drawing as traffic_light")
        }
        try archive.remove(signalPhoto.id)
        try check(try SQL(Archive.photoCache, readOnly: true).run("SELECT source FROM images").isEmpty)
        try check(try archive.storePhoto(pending, status: result.status, passages: result.passages))
        let caption = try MediaEdit.read(fixture("caption.txt", "雪桥边的松树"), kind: "description")
        let described = try archive.editMedia(caption, on: photo)
        try check(try !archive.storePhoto(pending, status: result.status, passages: result.passages))
        try check(try find("northbridge", using: cached).isEmpty)
        print("PASS  Vision cache, cold reopen, coordinates, stale write, policy purge and source deletion")
        let ocr = try MediaEdit.read(fixture("ocr.txt", "站牌 Z49"), kind: "ocr")
        let annotated = try archive.editMedia(ocr, on: described)
        try check(try kinds(annotated) == ["ocr", "description"])
        try check(try find("松树", scope: "mime_type LIKE 'image/%'").first?.id == photo.id)
        try check(try find("Z49").first?.file?.version == annotated.itemVersion)
        try check(try find("松树", scope: "kind='audio'").isEmpty && kinds(photo) == nil)
        try rejects { _ = try archive.editMedia(ocr, on: photo) }
        try check(annotated.text.isEmpty && annotated.note.isEmpty && annotated.blobPath == photo.blobPath)
        try check(try find("description").isEmpty)
        var note = annotated
        note.note = "批注"
        let saved = try archive.save(note, channel: "files", annotation: true)
        try check(try kinds(saved) == ["ocr", "description"])
        _ = try archive.editMedia(MediaEdit(kind: "ocr", clear: true), on: saved)
        try check(try find("Z49").isEmpty && find("松树").count == 1)
        _ = try save(photo.id, audio, "audio", 4)
        try check(try find("松树").isEmpty)

        let voice = try save("file-audio", audio, "audio", 4)
        try check(try kinds(voice) == [])
        let transcript = try fixture("track.srt", "1\n00:00:00,100 --> 00:00:01,000\n上半段\n\n2\n00:00:01,250 --> 00:00:03,500\n下半段 Bluejay\n")
        let spoken = try archive.editMedia(MediaEdit.read(transcript, kind: "speech", duration: 4), on: voice)
        try check(try kinds(spoken) == ["speech"])
        let reopened = try Archive()
        let hits = try find("bluejay", scope: "kind='audio'", using: reopened)
        try check(hits.count == 1 && hits[0].id == voice.id && hits[0].seconds == 1.25 && hits[0].end == 3.5)
        try check(hits[0].file?.item == voice.itemID && hits[0].file?.version == spoken.itemVersion)
        try check(hits[0].excerpt == "下半段 Bluejay" && !hits[0].excerpt.contains("上半段"))
        let blob = Library.url(spoken.blobPath!, under: Library.kristal)!
        let seconds = try await playbackAsset(blob, mime: spoken.mimeType).load(.duration).seconds
        try check(abs(seconds - 4) < 0.01)
        let player = await MediaPlayback.player(playbackAsset(blob, mime: spoken.mimeType), start: hits[0].seconds)
        let actual = player.currentTime().seconds
        try check(abs(actual - 1.25) < 0.01 && player.rate == 0)
        print("PASS  paused AVPlayer at \(actual)s in archived synthetic WAV")
        player.replaceCurrentItem(with: nil)
        try rejects { _ = try MediaEdit.read(transcript, kind: "speech", duration: 1) }
        try rejects { _ = try archive.editMedia(ocr, on: spoken) }
        for key in ["files", "restore:" + voice.id, "local-journal:" + voice.id] {
            try archive.setEnabled(key, false)
            try check(try find("bluejay").isEmpty && kinds(spoken) == nil)
            try rejects { _ = try archive.editMedia(MediaEdit(kind: "speech", clear: true), on: spoken) }
            try archive.setEnabled(key, true)
        }
        let vtt = try fixture("track.vtt", "WEBVTT\n\n00:02.000 --> 00:03.000\n更新的片段\n")
        let replacement = try archive.editMedia(MediaEdit.read(vtt, kind: "speech"), on: spoken)
        try check(try find("bluejay", using: reopened).isEmpty && find("更新的片段").first?.seconds == 2)
        let plain = try fixture("track.txt", "未带时间的转写")
        _ = try archive.editMedia(MediaEdit.read(plain, kind: "speech"), on: replacement)
        let untimed = try find("未带时间")
        try check(untimed.count == 1 && untimed[0].seconds == nil)
        try archive.remove(voice.id)
        try check(try find("未带时间", using: reopened).isEmpty)
        try gallery(archive.db)
        print("PASS  local photo description/OCR, timed and untimed speech, blob, versions, policy, replacement and removal")
    }
}
