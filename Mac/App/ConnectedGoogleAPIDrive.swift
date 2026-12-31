import Foundation

extension GoogleReader {
    private struct FileInfo: Decodable, Equatable {
        enum Kind: String, Decodable {
            case document = "application/vnd.google-apps.document"
            case spreadsheet = "application/vnd.google-apps.spreadsheet"
            case presentation = "application/vnd.google-apps.presentation"

            var label: String {
                switch self {
                case .document: "Google Docs"
                case .spreadsheet: "Google Sheets"
                case .presentation: "Google Slides"
                }
            }
        }
        let id, name, modifiedTime, version: String
        let mimeType: Kind
        let trashed: Bool?
    }

    /// drive.file is restricted to files the user opened with this app. Never list Drive.
    private func file(_ key: String) async throws -> FileInfo {
        guard key.wholeMatch(of: #/[a-zA-Z0-9_-]{1,256}/#) != nil else { throw GoogleHTTP.invalid }
        let file: FileInfo = try await json(.drive, "files/" + key, [
            ("supportsAllDrives", "true"), ("fields", "id,name,modifiedTime,version,mimeType,trashed")
        ])
        guard file.id == key, file.trashed != true, !file.version.isEmpty else { throw GoogleHTTP.changed }
        return file
    }

    func fileChoices(_ ids: [String]) async throws -> [ConnectedChoice] {
        guard (1...10).contains(ids.count) else { throw GoogleHTTP.limit }
        var choices = [ConnectedChoice]()
        for id in ids {
            let info = try await file(id)
            choices.append(ConnectedChoice(id: prefix + id, name: info.name, group: account, detail: info.mimeType.label))
        }
        return choices
    }

    func documents(_ ids: [String], _ batch: GoogleChanges) async throws {
        for id in ids {
            if batch.full { break }
            let info = try await file(id)
            let version = Self.digest([prefix, id, info.version])
            if batch.previous.seen.contains(version) {
                batch.next.seen.insert(version)
                continue
            }
            let text: String
            switch info.mimeType {
            case .document, .presentation:
                let data = try await get(.drive, "files/" + id + "/export", [("mimeType", "text/plain")])
                guard let exported = String(data: data, encoding: .utf8) else { throw GoogleHTTP.invalid }
                text = exported
            case .spreadsheet:
                text = try await spreadsheet(id)
            }
            // Do not checkpoint text assembled across different revisions.
            guard try await file(id) == info else {
                throw ConnectedFailure(String(localized: "文件在读取时发生了变化，请重新同步。"))
            }
            let record = ConnectedRecord(id: recordID(id), title: info.name, text: text.isEmpty ? info.name : text,
                                         date: try Self.timestamp(info.modifiedTime),
                                         url: "https://drive.google.com/open?id=" + id)
            try batch.append(record, version: version)
        }
    }

    private struct Workbook: Decodable {
        struct Sheet: Decodable {
            struct Properties: Decodable { let title: String; let hidden: Bool? }
            let properties: Properties
        }
        let spreadsheetId: String
        let sheets: [Sheet]
    }

    private struct Values: Decodable {
        struct Range: Decodable { let range: String; let values: [[String]]? }
        let spreadsheetId: String
        let valueRanges: [Range]
    }

    /// CSV export silently drops every tab after the first. Fetch formatted values
    /// by visible worksheet name, retaining blank cells, row boundaries and tab names.
    private func spreadsheet(_ id: String) async throws -> String {
        let book: Workbook = try await json(.sheets, id, [("fields", "spreadsheetId,sheets(properties(title,hidden))")])
        guard book.spreadsheetId == id else { throw GoogleHTTP.changed }
        let names = book.sheets.filter { $0.properties.hidden != true }.map(\.properties.title)
        guard !names.isEmpty else { throw GoogleHTTP.missing }
        var text = ""
        for start in stride(from: 0, to: names.count, by: 8) {
            let selected = names.dropFirst(start).prefix(8)
            let ranges = selected.map { ("ranges", "'" + $0.replacingOccurrences(of: "'", with: "''") + "'") }
            let page: Values = try await json(.sheets, id + "/values:batchGet", [
                ("majorDimension", "ROWS"), ("valueRenderOption", "FORMATTED_VALUE")
            ] + ranges)
            guard page.spreadsheetId == id, page.valueRanges.count == selected.count else { throw GoogleHTTP.invalid }
            for (name, range) in zip(selected, page.valueRanges) {
                let quoted = "'" + name.replacingOccurrences(of: "'", with: "''") + "'"
                guard range.range.hasPrefix(name + "!") || range.range.hasPrefix(quoted + "!")
                else { throw GoogleHTTP.changed }
                text += "[" + name + "]\n"
                for row in range.values ?? [] {
                    text += row.joined(separator: "\t") + "\n"
                    guard text.utf8.count <= 128 * 1024 else {
                        throw ConnectedFailure(String(localized: "单条内容超过 128 KB，请缩小范围后重试。"))
                    }
                }
            }
        }
        return text
    }
}
