import Foundation
import os

/// The offline exports are presentation data. They confer no access to an original.
/// Every read starts from the same scoped, completed L2 snapshot as local search.
enum SessionReadings {
    struct Reference: Identifiable, Sendable, Hashable {
        let sessionID, originalID, agent, label, quote: String
        let date: Date
        let item: String
        let version: Int
        let pointer: String?
        let role: String
        var id: String { sessionID + "/" + label + "/" + String(date.timeIntervalSince1970) }

        func citedTurn(in turns: [SessionTurn]) -> Int? {
            if let pointer {
                let formatter = ISO8601DateFormatter()
                formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
                let citation = OriginalVectors.Citation(id: pointer, role: role, at: formatter.string(from: date))
                return OriginalVectors.Hit(item: item, kind: "引文", segment: sessionID, version: version,
                                           excerpt: quote, citations: [citation]).citedTurn(in: turns)
            }
            // A historical user label is not a message ordinal. Require a unique
            // literal match in the cited second before highlighting a turn.
            let second = floor(date.timeIntervalSince1970)
            let matches = turns.indices.filter { index in
                let turn = turns[index]
                guard turn.role == role, let at = turn.at, floor(at) == second else { return false }
                return turn.text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
                    .range(of: quote, options: .literal) != nil
            }
            return matches.count == 1 ? matches[0] : nil
        }
    }

    struct Session: Identifiable, Sendable, Hashable {
        let id, originalID, agent, title, summary: String
        let first, end: Date
        let count: Int
        let refs: [Reference]
        var activityTimes: [Date] = []
        var date: Date { end }
    }

    struct Change: Identifiable, Sendable, Hashable {
        let id, topic, kind, title, summary: String
        let date: Date
        let reviewed: Bool
        let refs: [Reference]
    }

    struct Snapshot: Sendable {
        let id = UUID()
        let sessions: [Session]
        let changes: [Change]
        let perspectives: [Change]
        let directory: PerspectiveIndex
        let changeSeries: TimelineSeries?

        init(sessions: [Session], changes: [Change], perspectives: [Change] = []) {
            self.sessions = sessions
            self.changes = changes
            self.perspectives = perspectives
            directory = PerspectiveIndex(perspectives: perspectives, changes: changes)
            let dates = changes.compactMap { $0.reviewed ? $0.date.timeIntervalSince1970 : nil }
            changeSeries = dates.isEmpty ? nil : TimelineSeries(kind: .change, times: dates)
        }
        static let empty = Self(sessions: [], changes: [])
    }

    private static let queue = DispatchQueue(label: "com.personos.local.session-readings", qos: .userInitiated)

    /// The owner clears displayed rows when it locks. Never publish a result that crossed a lock.
    @MainActor static func load(canPresent: @MainActor () -> Bool) async -> Snapshot {
        guard !Task.isCancelled, canPresent() else { return .empty }
        let job = Process()
        let cancelled = OSAllocatedUnfairLock(initialState: false)
        let value: Snapshot = await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                queue.async {
                    let result = try? read(job, cancelled: cancelled)
                    continuation.resume(returning: result ?? .empty)
                }
            }
        } onCancel: {
            cancelled.withLock { $0 = true }
            if job.isRunning { job.terminate() }
        }
        guard !Task.isCancelled, canPresent() else { return .empty }
        return value
    }

    private static func read(_ job: Process, cancelled: OSAllocatedUnfairLock<Bool>) throws -> Snapshot {
        guard !cancelled.withLock({ $0 }) else { return .empty }
        let binary = URL(fileURLWithPath: CommandLine.arguments[0]).standardizedFileURL.deletingLastPathComponent()
        let fixture = binary.appendingPathComponent("Resources/Kristal/session_readings.py")
        let script = Bundle.main.url(forResource: "session_readings", withExtension: "py", subdirectory: "Kristal")
            ?? (FileManager.default.isReadableFile(atPath: fixture.path) ? fixture :
                binary.deletingLastPathComponent().appendingPathComponent("Resources/Kristal/session_readings.py"))
        let folder = script.deletingLastPathComponent()
        guard FileManager.default.isReadableFile(atPath: script.path),
              FileManager.default.isReadableFile(atPath: folder.appendingPathComponent("session_recipe.json").path)
        else { return .empty }
        let output = Pipe()
        job.executableURL = WorkerRuntime.python(for: script)
        job.arguments = ["-ISB", "-c", projection, folder.path, Library.support.path, Library.kristal.path]
        job.environment = ["HOME": Library.support.path, "PATH": "/usr/bin:/bin", "LANG": "en_US.UTF-8"]
        job.currentDirectoryURL = folder
        job.standardInput = FileHandle.nullDevice
        job.standardOutput = output
        job.standardError = FileHandle.nullDevice
        try job.run()
        let timeout = DispatchWorkItem { if job.isRunning { job.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + 20, execute: timeout)
        defer {
            timeout.cancel()
            try? output.fileHandleForReading.close()
            if job.isRunning { job.terminate() }
        }
        guard !cancelled.withLock({ $0 }) else { return .empty }
        let data = try output.fileHandleForReading.readToEnd() ?? Data()
        job.waitUntilExit()
        guard job.terminationStatus == 0, !cancelled.withLock({ $0 }) else { return .empty }
        return try decode(data)
    }

    private struct Projection: Decodable {
        struct Row: Decodable {
            let id, key, agent, title, summary: String
            let item: String
            let version: Int
            let first, end: Double
            let count: Int
            let refs: [Citation]
            let additional: [Citation]?
            let turns: [[String]]
        }
        struct Citation: Decodable {
            let at: Double
            let label, quote, pointer, role: String
        }
        struct Event: Decodable {
            let id, topic, kind, title, summary: String
            let refs: [[String]]
        }
        let sessions: [Row]
        let reviewed, automatic: [Event]
        let perspectives: [Event]?
    }

    /// L2 citation labels can be renumbered by a merge. L3 must resolve against the
    /// original turn labels, session and local second, without a fuzzy fallback.
    static func decode(_ data: Data) throws -> Snapshot {
        let input = try JSONDecoder().decode(Projection.self, from: data)
        let clock = DateFormatter()
        clock.locale = Locale(identifier: "en_US_POSIX")
        clock.timeZone = TimeZone(identifier: "Asia/Shanghai")
        clock.dateFormat = "yyyy-MM-dd HH:mm:ss"
        var sessions = [Session]()
        var byID = [String: Projection.Row]()
        for row in input.sessions {
            guard byID[row.id] == nil else { return .empty }
            guard !row.id.isEmpty, !row.key.isEmpty, !row.title.isEmpty, !row.summary.isEmpty,
                  row.first <= row.end, row.count >= 0, !row.refs.isEmpty,
                  row.refs.allSatisfy({ !$0.quote.isEmpty && !$0.label.isEmpty && row.first <= $0.at && $0.at <= row.end })
            else { continue }
            let refs = row.refs.map {
                Reference(sessionID: row.id, originalID: row.key, agent: row.agent, label: $0.label,
                          quote: $0.quote, date: Date(timeIntervalSince1970: $0.at), item: row.item,
                          version: row.version, pointer: $0.pointer, role: $0.role)
            }
            byID[row.id] = row
            let times = row.turns.compactMap { turn -> Date? in
                guard turn.count == 3, turn[1].first == "U", let date = clock.date(from: turn[0]),
                      date.timeIntervalSince1970 >= floor(row.first), date.timeIntervalSince1970 <= row.end
                else { return nil }
                return date
            }.sorted()
            sessions.append(Session(id: row.id, originalID: row.key, agent: row.agent, title: row.title,
                                    summary: row.summary, first: Date(timeIntervalSince1970: row.first),
                                    end: Date(timeIntervalSince1970: row.end), count: row.count, refs: refs,
                                    activityTimes: times))
        }
        func resolve(_ tuple: [String], extended: Bool = false) -> Reference? {
            guard tuple.count == 4, let row = byID[tuple[0]] else { return nil }
            let at = tuple[1], label = tuple[2], quote = tuple[3]
            guard label.first == "U", let number = Int(label.dropFirst()), number > 0,
                  !quote.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  let date = clock.date(from: at), clock.string(from: date) == at else { return nil }
            let matches = row.turns.filter { $0.count == 3 && $0[0] == at && $0[1] == label }
            guard matches.count == 1 else { return nil }
            if extended, let citation = (row.additional ?? []).first(where: {
                $0.label == label && $0.role == "user" && floor($0.at) == date.timeIntervalSince1970 &&
                    $0.quote.range(of: quote, options: .literal) != nil
            }) {
                return Reference(sessionID: row.id, originalID: row.key, agent: row.agent, label: label,
                                 quote: quote, date: Date(timeIntervalSince1970: citation.at), item: row.item,
                                 version: row.version, pointer: citation.pointer, role: citation.role)
            }
            guard matches[0][2].range(of: quote, options: .literal) != nil else { return nil }
            return Reference(sessionID: row.id, originalID: row.key, agent: row.agent, label: label,
                             quote: quote, date: date, item: row.item, version: row.version, pointer: nil, role: "user")
        }
        var changes = [Change]()
        var reviewedOrigins = Set<String>(), seen = Set<String>()
        for (reviewed, rows) in [(true, input.reviewed), (false, input.automatic)] {
            for row in rows {
                let refs = row.refs.compactMap { resolve($0) }.sorted { $0.date < $1.date }
                guard !row.id.isEmpty, !row.topic.isEmpty, !row.title.isEmpty, !row.summary.isEmpty,
                      let last = refs.last, refs.count == row.refs.count, seen.insert(row.id).inserted else { continue }
                if reviewed {
                    reviewedOrigins.formUnion(refs.map(\.id))
                } else if refs.allSatisfy({ reviewedOrigins.contains($0.id) }) { continue }
                changes.append(Change(id: row.id, topic: row.topic, kind: row.kind, title: row.title,
                                      summary: row.summary, date: last.date, reviewed: reviewed, refs: refs))
            }
        }
        sessions.sort { ($0.end, $0.id) > ($1.end, $1.id) }
        changes.sort { ($0.date, $0.id) > ($1.date, $1.id) }
        let perspectives = (input.perspectives ?? []).compactMap { row -> Change? in
            guard ["profile", "project", "goal"].contains(row.kind), !row.topic.isEmpty,
                  !row.title.isEmpty, row.refs.count == 1,
                  let ref = resolve(row.refs[0], extended: true), seen.insert(row.id).inserted else { return nil }
            return Change(id: row.id, topic: row.topic, kind: row.kind, title: row.title,
                          summary: row.summary, date: ref.date, reviewed: false, refs: [ref])
        }
        return Snapshot(sessions: sessions, changes: changes, perspectives: perspectives.sorted { $0.date > $1.date })
    }

    // Import only the packaged read-only module, never the installed job. Read the
    // serialized exports as inert JSON and compare them to the selected versions.
    // No original message, unmasked evidence or private route leaves this process.
    private static let projection = #"""
    import json, os, re, stat, sys
    from contextlib import closing
    from datetime import datetime
    from pathlib import Path
    from zoneinfo import ZoneInfo
    sys.path.insert(0, sys.argv[1])
    import session_readings as scope
    support, archive = map(Path, sys.argv[2:])
    folder = support / "TiMem/sessions"
    zone = ZoneInfo("Asia/Shanghai")

    def private(info):
        return (stat.S_ISREG(info.st_mode) and info.st_uid == os.getuid()
                and not info.st_mode & 0o077 and info.st_nlink == 1)

    def enabled(name):
        try:
            return private((folder / name).lstat())
        except OSError:
            return False

    def read(name, variable=None):
        try:
            flags = os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK
            with os.fdopen(os.open(folder / name, flags), "rb") as f:
                info = os.fstat(f.fileno())
                if not private(info) or info.st_size > 64 * 1024 * 1024:
                    return {}
                data = f.read(info.st_size).decode().strip()
            if variable:
                data = re.sub(r"\A// [a-f0-9]{64}\n", "", data, count=1)
                prefix = "window." + variable + "="
                if not data.startswith(prefix) or not data.endswith(";"):
                    return {}
                data = data[len(prefix):-1]
            result = json.loads(data)
            return result if isinstance(result, dict) else {}
        except (OSError, ValueError):
            return {}

    def events(payload):
        for event in payload.get("events") or []:
            if (isinstance(event, dict) and isinstance(event.get("refs"), list) and event["refs"]
                    and all(isinstance(event.get(k), str) for k in ("id","topic","kind","title","summary"))
                    and all(isinstance(r, list) and len(r) == 4 and all(isinstance(s, str) for s in r)
                            for r in event["refs"])):
                yield event

    def project(row, card, source):
        version, last, turns, _ = source
        if version != row["item_version"] or row["mode"] not in ("maas", "reviewed_snapshot"):
            return
        fields = ("id","agent","stream","title","summary","date","summary_refs","count","version")
        if any(card.get(k) != row.get(k) for k in fields) or card.get("turns") != json.loads(turns):
            return
        first = min((datetime.fromisoformat(t[0]).replace(tzinfo=zone).timestamp()
                     for t in card["turns"]), default=last)
        refs = []
        for label in row["summary_refs"]:
            citation = row["citations"][label]
            at = datetime.fromisoformat(citation["at"])
            if not at.tzinfo or card["times"][label] != at.astimezone(zone).strftime("%Y-%m-%d %H:%M:%S"):
                return
            quote = card["evidence"][label]
            text = " ".join(row["evidence"][label].split())
            if quote not in ("此处仅保留引用位置。", text if len(text) <= 420 else text[:419] + "…"):
                return
            refs.append(dict(label=label, at=at.timestamp(), quote=quote, pointer=citation["id"], role=citation["role"]))
            first = min(first, at.timestamp())
        if row["date"] and row["date"] < datetime.fromtimestamp(first, zone).date().isoformat():
            first = datetime.fromisoformat(row["date"]).replace(tzinfo=zone).timestamp()
        return dict(id=row["id"], key=row["key"], agent=row["agent"], title=row["title"],
                    item=row["item"], version=row["item_version"],
                    summary=row["summary"], count=row["count"], first=first, end=last,
                    refs=refs, turns=card["turns"])

    def load():
        stamp, rows = scope.snapshot(support, archive)
        if not stamp or not enabled("timeline.enabled"):
            return
        cards = read("timeline.js", "personosSessions").get("sessions", [])
        index = {c["id"]: c for c in cards}
        if len(cards) != len(index) or len({r["id"] for r in rows}) != len(rows):
            return
        allowed = json.dumps([[r["key"], r["item"], r["item_version"]] for r in rows])
        with closing(scope.readonly(folder / "reading.sqlite3")) as db:
            sources = {key: data for key, *data in db.execute("""
                select s.id, s.version, s.at, t.data, c.events
                from json_each(?) a join sessions s on s.id=json_extract(a.value,'$[0]')
                    and s.item=json_extract(a.value,'$[1]') and s.version=json_extract(a.value,'$[2]')
                join timeline_inputs t on s.id=t.id and s.version=t.version and t.schema_version=1
                left join session_changes c on c.id=s.id and c.version=s.version and c.state='done'
            """, (allowed,))}
        history = read("l3-history.json")
        views = list(events({"events": history.get("perspectives", [])}))
        labels = {}
        for e in views:
            for sid, at, label, quote in e["refs"]:
                labels.setdefault(sid, set()).add(label)
        accepted, sessions = {}, []
        for row in rows:
            source, card = sources.get(row["key"]), index.get(row["id"])
            if source and card and (result := project(row, card, source)):
                # The timeline masks and shortens owner snippets. Only an already
                # authorized, matching L2 citation can supply a longer passage.
                for label in labels.get(row["id"], ()):
                    citation = row["citations"].get(label)
                    if not citation or citation["role"] != "user":
                        continue
                    text = " ".join(row["evidence"][label].split())
                    excerpt = text if len(text) <= 420 else text[:419] + "…"
                    if card["evidence"].get(label) == excerpt:
                        result.setdefault("additional", []).append(dict(label=label, role="user",
                            pointer=citation["id"], quote=excerpt, at=datetime.fromisoformat(citation["at"]).timestamp()))
                sessions.append(result)
                for event in json.loads(source[3] or "[]"):
                    if all(ref[0] == row["id"] for ref in event["refs"]):
                        accepted[event["id"]] = event
        automatic = []
        if enabled("l3.enabled"):
            automatic = [e for e in events(read("changes.js", "personosChanges")) if accepted.get(e["id"]) == e]
        current = {s["id"] for s in sessions}
        reviewed = [e for e in events(history) if all(r[0] in current for r in e["refs"])]
        perspectives = [e for e in views if all(r[0] in current for r in e["refs"])]
        payload = json.dumps(dict(sessions=sessions, automatic=automatic, reviewed=reviewed, perspectives=perspectives),
                             ensure_ascii=False, separators=(",",":"), allow_nan=False)
        if (enabled("timeline.enabled") and (not automatic or enabled("l3.enabled"))
                and scope.stamp(support, archive) == stamp):
            print(payload)

    load()
    """#
}
