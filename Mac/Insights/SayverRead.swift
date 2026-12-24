import Foundation

enum SayverRead: Equatable {
  case search(start: String, end: String, query: String?)
  case detail(recording: String, event: String)
  case todos(status: String)

  var request: [String: Any] {
    switch self {
    case let .search(start, end, query):
      var params = ["action": "sayver_search_events", "start": start, "end": end]
      params["query"] = query
      return params
    case let .detail(recording, event):
      return ["action": "sayver_read_event", "recording_id": recording, "event_id": event]
    case let .todos(status):
      return ["action": "sayver_list_todos", "status": status]
    }
  }
}

/// The model can only request an opaque reference from this turn, never a pair of raw IDs.
struct SayverTurn {
  private var details: [String: SayverRead] = [:]

  func read(_ name: String, _ args: [String: Any]) -> SayverRead? {
    let keys = Set(args.keys)
    switch name {
    case "sayver_list_todos":
      guard keys.isSubset(of: ["status"]), let status = (args["status"] ?? "open") as? String,
            ["open", "completed", "all"].contains(status) else { return nil }
      return .todos(status: status)
    case "sayver_search_events":
      guard keys.isSubset(of: ["start", "end", "query"]),
            let start = args["start"] as? String, let end = args["end"] as? String,
            Self.validRange(start, end) else { return nil }
      let query = args["query"] as? String
      if keys.contains("query") {
        guard let query, query.unicodeScalars.count <= 100,
              query.rangeOfCharacter(from: .controlCharacters) == nil else { return nil }
      }
      return .search(start: start, end: end, query: query)
    case "sayver_read_event":
      guard keys == ["event_ref"], let ref = args["event_ref"] as? String else { return nil }
      return details[ref]
    default: return nil
    }
  }

  private static func validRange(_ start: String, _ end: String) -> Bool {
    guard start.utf8.count == 10, end.utf8.count == 10, start >= "1970-01-01", end < "9999-01-01" else { return false }
    let format = DateFormatter()
    format.locale = Locale(identifier: "en_US_POSIX")
    format.timeZone = TimeZone(secondsFromGMT: 0)
    format.dateFormat = "yyyy-MM-dd"
    guard let first = format.date(from: start), let last = format.date(from: end),
          format.string(from: first) == start, format.string(from: last) == end else { return false }
    return (0..<(31 * 86400)).contains(Int(last.timeIntervalSince(first)))
  }

  mutating func project(_ result: [String: Any], for read: SayverRead) throws -> [String: Any] {
    guard case .search = read else { return result }
    guard var hits = result["events"] as? [[String: String]], let partial = result["partial"] as? Bool
    else { throw LocalFailure("未获得有效的事件列表。") }
    var found: [String: SayverRead] = [:]
    for i in hits.indices {
      guard let recording = hits[i].removeValue(forKey: "recording_id"), UUID(uuidString: recording) != nil,
            let event = hits[i].removeValue(forKey: "event_id"), UUID(uuidString: event) != nil
      else { throw LocalFailure("未获得有效的事件来源。") }
      let ref = UUID().uuidString
      found[ref] = .detail(recording: recording, event: event)
      hits[i]["event_ref"] = ref
    }
    details.merge(found) { _, new in new }
    return ["events": hits, "partial": partial]
  }
}
