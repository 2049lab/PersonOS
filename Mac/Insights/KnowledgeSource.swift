import Foundation

/// Card links describe relative filenames. Only the user can supply a directory.
struct KnowledgeSource {
    private let components: [String]
    var path: String { components.joined(separator: "/") }

    init?(_ url: URL) {
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              parts.scheme?.lowercased() == "personos-source",
              let host = parts.host?.lowercased(), host == "local" || host == "qpp",
              parts.user == nil, parts.password == nil, parts.port == nil,
              parts.query == nil, parts.fragment == nil, parts.percentEncodedPath.hasPrefix("/") else { return nil }
        let segments = parts.percentEncodedPath.dropFirst().components(separatedBy: "/")
        var names: [String] = []
        for segment in segments {
            guard let name = segment.removingPercentEncoding, !name.isEmpty, name != ".", name != "..",
                  !name.contains("/"), !name.contains("\\"),
                  name.rangeOfCharacter(from: .controlCharacters) == nil else { return nil }
            names.append(name)
        }
        components = names
    }

    func resolve(in directory: URL) -> URL? {
        func type(of url: URL) -> FileAttributeType? {
            try? FileManager.default.attributesOfItem(atPath: url.path)[.type] as? FileAttributeType
        }
        guard directory.isFileURL, type(of: directory) == .typeDirectory else { return nil }
        var file = directory
        // Inspect each component without following a symlink, including the final file.
        for (index, name) in components.enumerated() {
            let folder = index < components.count - 1
            file.appendPathComponent(name, isDirectory: folder)
            guard type(of: file) == (folder ? .typeDirectory : .typeRegular) else { return nil }
        }
        return file
    }
}
