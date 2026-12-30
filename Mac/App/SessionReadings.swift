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

    struct PathInfo: Sendable, Hashable {
        let stage, background, next: String
    }

    struct Change: Identifiable, Sendable, Hashable {
        let id, topic, kind, title, summary: String
        let date: Date
        let reviewed: Bool
        let refs: [Reference]
        var path: PathInfo? = nil
    }

    struct Relation: Identifiable, Sendable, Hashable {
        let id, kind, source, target, reason: String
        let date: Date
        let refs: [Reference]
    }

    struct Method: Identifiable, Sendable, Hashable {
        let id, title, topic, purpose: String
        let steps, checks: [String]
        let date: Date
        let refs: [Reference]
    }

    struct Snapshot: Sendable {
        let id = UUID()
        let sessions: [Session]
        let changes: [Change]
        let perspectives: [Change]
        let relations: [Relation]
        let methods: [Method]
        let directory: PerspectiveIndex
        let changeSeries: TimelineSeries?

        init(sessions: [Session], changes: [Change], perspectives: [Change] = [],
             relations: [Relation] = [], methods: [Method] = []) {
            self.sessions = sessions
            self.changes = changes
            self.perspectives = perspectives
            self.relations = relations
            self.methods = methods
            directory = PerspectiveIndex(perspectives: perspectives, changes: changes, sessions: sessions)
            let dates = changes.compactMap { $0.reviewed ? $0.date.timeIntervalSince1970 : nil }
            changeSeries = dates.isEmpty ? nil : TimelineSeries(kind: .change, times: dates)
        }
        static let empty = Self(sessions: [], changes: [])
    }

    private static let queue = DispatchQueue(label: "com.personos.local.session-readings", qos: .userInitiated)

    /// The owner clears displayed rows when it locks. Never publish a result that crossed a lock.
    @MainActor static func load(forAgent: Bool = false, canPresent: @MainActor () -> Bool) async -> Snapshot {
        guard !Task.isCancelled, canPresent() else { return .empty }
        let job = Process()
        let cancelled = OSAllocatedUnfairLock(initialState: false)
        let value: Snapshot = await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                queue.async {
                    let result = try? read(job, cancelled: cancelled, forAgent: forAgent)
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

    private static func read(_ job: Process, cancelled: OSAllocatedUnfairLock<Bool>, forAgent: Bool) throws -> Snapshot {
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
        if forAgent { job.arguments?.append("agent") }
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
            let pointers: [Pointer]?
            let turns: [[String]]
        }
        struct Pointer: Decodable {
            let label, pointer: String
            let at: Double
        }
        struct Citation: Decodable {
            let at: Double
            let label, quote, pointer, role: String
        }
        struct Event: Decodable {
            let id, topic, kind, title, summary: String
            let refs: [[String]]
            let stage, background, next: String?
        }
        struct Structure: Decodable {
            let id, kind: String
            let source, target, reason, title, topic, purpose: String?
            let steps, checks: [String]?
            let refs: [[String]]
        }
        let sessions: [Row]
        let reviewed, automatic: [Event]
        let perspectives: [Event]?
        let relations, methods: [Structure]?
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
            let pointers = (row.pointers ?? []).filter { $0.label == label }
            if let link = pointers.first, pointers.count == 1, link.pointer.hasPrefix("turn-"),
               Int(link.pointer.dropFirst(5)) == number - 1, floor(link.at) == date.timeIntervalSince1970 {
                return Reference(sessionID: row.id, originalID: row.key, agent: row.agent, label: label,
                                 quote: quote, date: Date(timeIntervalSince1970: link.at), item: row.item,
                                 version: row.version, pointer: link.pointer, role: "user")
            }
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
        func citations(_ tuples: [[String]], maximum: Int) -> [Reference]? {
            guard (1...maximum).contains(tuples.count) else { return nil }
            let refs = tuples.compactMap { resolve($0) }.sorted { $0.date < $1.date }
            guard let last = refs.last, refs.count == tuples.count,
                  let session = byID[last.sessionID], Set(refs.map(\.label)).count == refs.count,
                  refs.allSatisfy({ $0.sessionID == last.sessionID && $0.date.timeIntervalSince1970 >= floor(session.first)
                      && $0.date.timeIntervalSince1970 <= session.end }) else { return nil }
            return refs
        }
        let perspectives = (input.perspectives ?? []).compactMap { row -> Change? in
            if row.id.hasPrefix("path-") {
                guard row.id.count > 5, ["project", "goal"].contains(row.kind),
                      [row.title, row.topic, row.summary].allSatisfy({ !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }),
                      let stage = row.stage, let background = row.background, let next = row.next,
                      ["起因", "目标", "决定", "进展", "调整", "暂停", "完成", "待办", "约束"].contains(stage),
                      (1...3).contains(row.refs.count) else { return nil }
                // Generated paths cite the original timeline ordinals, never renumbered L2 labels.
                guard let refs = citations(row.refs, maximum: 3), let last = refs.last,
                      seen.insert(row.id).inserted else { return nil }
                return Change(id: row.id, topic: row.topic, kind: row.kind, title: row.title, summary: row.summary,
                              date: last.date, reviewed: false, refs: refs,
                              path: PathInfo(stage: stage, background: background, next: next))
            }
            guard ["profile", "project", "goal"].contains(row.kind), !row.topic.isEmpty,
                  !row.title.isEmpty, row.refs.count == 1,
                  let ref = resolve(row.refs[0], extended: true), seen.insert(row.id).inserted else { return nil }
            return Change(id: row.id, topic: row.topic, kind: row.kind, title: row.title,
                          summary: row.summary, date: ref.date, reviewed: false, refs: [ref])
        }
        func present(_ text: String) -> Bool {
            !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        let relations = (input.relations ?? []).compactMap { row -> Relation? in
            guard row.id.hasPrefix("structure-"), ["alias", "partOf", "serves"].contains(row.kind),
                  let source = row.source, let target = row.target, let reason = row.reason,
                  [source, target, reason].allSatisfy(present), source != target || row.kind == "serves",
                  let refs = citations(row.refs, maximum: row.kind == "serves" ? 6 : 4), let last = refs.last,
                  seen.insert(row.id).inserted else { return nil }
            return Relation(id: row.id, kind: row.kind, source: source, target: target,
                            reason: reason, date: last.date, refs: refs)
        }
        let methods = (input.methods ?? []).compactMap { row -> Method? in
            guard row.id.hasPrefix("structure-"), row.kind == "method",
                  let title = row.title, let purpose = row.purpose, let topic = row.topic,
                  let steps = row.steps, let checks = row.checks, (2...7).contains(steps.count),
                  Set(steps).count == steps.count, checks.count <= 4, [title, purpose].allSatisfy(present),
                  steps.allSatisfy(present), checks.allSatisfy(present),
                  let refs = citations(row.refs, maximum: 7), let last = refs.last,
                  seen.insert(row.id).inserted else { return nil }
            return Method(id: row.id, title: title, topic: topic, purpose: purpose,
                          steps: steps, checks: checks, date: last.date, refs: refs)
        }
        return Snapshot(sessions: sessions, changes: changes, perspectives: perspectives.sorted { $0.date > $1.date },
                        relations: relations, methods: methods)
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
    support, archive = map(Path, sys.argv[2:4])
    agent = sys.argv[4:] == ["agent"]
    folder = support / "TiMem/sessions"
    zone = ZoneInfo("Asia/Shanghai")

    def private(info):
        return (stat.S_ISREG(info.st_mode) and info.st_uid == os.getuid()
                and not info.st_mode & 0o077 and info.st_nlink == 1)

    def revision(name):
        try:
            info = (folder / name).lstat()
            if private(info):
                return info.st_dev, info.st_ino, info.st_size, info.st_mtime_ns, info.st_ctime_ns
        except OSError:
            return None

    def generation():
        names = ("timeline.enabled", "l3.enabled", "timeline.js", "changes.js", "l3-history.json")
        recipe, model, files, *_ = scope._generation(support, archive, folder / "reading.sqlite3")
        with closing(scope.readonly(support / "PersonOS.sqlite3")) as db:
            policy = dict(db.execute("""select key, value from policy where key in
                ('session_memory_generation','session_memory_l2','session_memory_l3')"""))
        return tuple(map(revision, names)) + (policy, recipe, model, files)

    def native_pointers(row, turns, coverage):
        # Only the exact native locator and clock leave this reader. A merged L2
        # label has no ordinal meaning. Old snapshots can use actual cited IDs.
        if coverage is not None:
            def unique(pairs):
                values = dict(pairs)
                return values if len(values) == len(pairs) else {}
            try:
                entries = json.loads(coverage, object_pairs_hook=unique)
            except (TypeError, ValueError, RecursionError):
                return []
            if not isinstance(entries, dict):
                return []
        else:
            entries = {}
            for citation in row["citations"].values():
                pointer = citation["id"]
                if citation["role"] != "user" or not re.fullmatch(r"turn-[0-9]{9}", pointer):
                    continue
                label = "U" + str(int(pointer[5:]) + 1)
                entry = [citation["at"], pointer]
                if entries.setdefault(label, entry) != entry:
                    entries[label] = None
        result = []
        for clock, label, excerpt in turns:
            value = entries.get(label)
            if not excerpt or not isinstance(value, list) or len(value) != 2:
                continue
            at, pointer = value
            if (not isinstance(at, str) or not isinstance(pointer, str)
                    or not re.fullmatch(r"turn-[0-9]{9}", pointer) or label != "U" + str(int(pointer[5:]) + 1)):
                continue
            try:
                time = datetime.fromisoformat(at)
                if time.tzinfo and time.astimezone(zone).strftime("%Y-%m-%d %H:%M:%S") == clock:
                    result.append(dict(label=label, pointer=pointer, at=time.timestamp()))
            except (ValueError, OverflowError):
                continue
        return result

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

    def events(payload, field="events"):
        values = payload.get(field)
        if not isinstance(values, list):
            return
        for event in values:
            if (isinstance(event, dict) and isinstance(event.get("refs"), list) and event["refs"]
                    and all(isinstance(event.get(k), str) for k in ("id","topic","kind","title","summary"))
                    and all(isinstance(r, list) and len(r) == 4 and all(isinstance(s, str) for s in r)
                            for r in event["refs"])):
                yield event

    def paths(raw, sid):
        try:
            data = json.loads(raw)
        except (TypeError, ValueError):
            return
        for event in events({"events": data}):
            if (event["id"].startswith("path-") and event["kind"] in ("project", "goal")
                    and all(isinstance(event.get(k), str) for k in ("stage","background","next"))
                    and len(event["refs"]) <= 3 and all(r[0] == sid for r in event["refs"])):
                yield event

    def structures(raw, sid):
        try:
            values = json.loads(raw)
        except (TypeError, ValueError):
            return
        if not isinstance(values, list):
            return
        for entry in values:
            if not isinstance(entry, dict) or not isinstance(entry.get("id"), str):
                continue
            refs = entry.get("refs")
            if not isinstance(refs, list) or not refs or not all(
                    isinstance(r, list) and len(r)==4 and r[0]==sid and all(isinstance(v,str) for v in r)
                    for r in refs):
                continue
            kind = entry.get("kind")
            if kind == "method":
                if not all(isinstance(entry.get(k), list) and all(isinstance(t,str) for t in entry[k])
                           for k in ("steps","checks")):
                    continue
                fields = ("title","topic","purpose")
                keep = fields + ("steps","checks")
            elif kind in ("partOf","serves","alias"):
                fields = keep = ("source","target","reason")
            else:
                continue
            if all(isinstance(entry.get(k), str) for k in fields):
                yield {k: entry[k] for k in keep + ("kind","id","refs")}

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

    def snapshot(inventory, model, l3):
        # Read the authorized L2 and L3 rows from a single SQLite snapshot.
        if inventory.access == "paused" or not inventory.versions:
            return [], {}, {}
        path_rows = {}
        with closing(scope.readonly(folder / "reading.sqlite3")) as db:
            db.execute("begin")
            current = scope.read_scope(db, inventory, model)
            if current is None:
                return [], {}, {}
            rows = list(scope.readings(db, inventory, model, current))
            allowed = json.dumps([[r["key"], r["item"], r["item_version"]] for r in rows])
            sources = {key: data for key, *data in db.execute("""
                select s.id, s.version, s.at, t.data, c.events
                from json_each(?) a join sessions s on s.id=json_extract(a.value,'$[0]')
                    and s.item=json_extract(a.value,'$[1]') and s.version=json_extract(a.value,'$[2]')
                join timeline_inputs t on s.id=t.id and s.version=t.version and t.schema_version=1
                left join session_changes c on c.id=s.id and c.version=s.version and c.state='done'
            """, (allowed,))}
            # Older workers may have neither table.
            if agent and l3 and db.execute("select 1 from sqlite_master where type='table' and name='timeline_coverage'").fetchone():
                path_rows.update({("timeline_coverage", key): raw for key, raw in db.execute("""
                    select p.id, p.pointers from json_each(?) a join timeline_coverage p
                        on p.id=json_extract(a.value,'$[0]') and p.version=json_extract(a.value,'$[2]')
                """, (allowed,))})
            for table in ("session_paths", "session_structure", "session_assignments") if l3 else ():
                if not db.execute("select 1 from sqlite_master where type='table' and name=?", (table,)).fetchone():
                    continue
                path_rows.update({(table, key): raw for key, raw in db.execute(f"""
                    select p.id, p.events from json_each(?) a join {table} p
                        on p.id=json_extract(a.value,'$[0]') and p.version=json_extract(a.value,'$[2]')
                    where p.state='done' and p.events!='[]'
                """, (allowed,))})
        return rows, sources, path_rows

    def load():
        before = generation()
        timeline, l3 = before[:2]
        policy = before[-4]
        if "session_memory_generation" in policy and any(
                policy.get(key) != "on" for key in ("session_memory_l2", "session_memory_l3")):
            l3 = None
        if not timeline or (agent and not l3):
            return
        inventory = scope.state(support, archive)
        rows, sources, path_rows = snapshot(inventory, before[-2], l3)
        if not rows:
            return
        cards = read("timeline.js", "personosSessions").get("sessions", [])
        index = {c["id"]: c for c in cards}
        if len(cards) != len(index) or len({r["id"] for r in rows}) != len(rows):
            return
        history = read("l3-history.json")
        views = [e for e in events(history, "perspectives") if not e["id"].startswith("path-")]
        labels = {}
        for e in views:
            for sid, at, label, quote in e["refs"]:
                labels.setdefault(sid, set()).add(label)
        accepted, accepted_paths, sessions = {}, {}, []
        for row in rows:
            source, card = sources.get(row["key"]), index.get(row["id"])
            if source and card and (result := project(row, card, source)):
                if agent:
                    result["pointers"] = native_pointers(row, card["turns"], path_rows.get(("timeline_coverage", row["key"])))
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
                for table, parse in (("session_paths", paths), ("session_structure", structures),
                                     ("session_assignments", structures)):
                    if raw := path_rows.get((table, row["key"])):
                        for event in parse(raw, row["id"]):
                            accepted_paths[row["id"], event["id"]] = event
        exported = read("changes.js", "personosChanges") if l3 else {}
        automatic = [e for e in events(exported) if accepted.get(e["id"]) == e]
        current = {s["id"] for s in sessions}
        reviewed = [e for e in events(history) if all(r[0] in current for r in e["refs"])]
        perspectives = [e for e in views if all(r[0] in current for r in e["refs"])]
        perspectives.extend(e for e in events(exported, "perspectives")
                            if accepted_paths.get((e["refs"][0][0], e["id"])) == e)
        def published(field):
            return [e for e in exported.get(field, []) if isinstance(e,dict) and isinstance(e.get("id"),str)
                    and (isinstance(e.get("refs"),list) and e["refs"] and isinstance(e["refs"][0],list)
                         and e["refs"][0] and isinstance(e["refs"][0][0],str))
                    and accepted_paths.get((e["refs"][0][0], e["id"])) == e]
        payload = json.dumps(dict(sessions=sessions, automatic=automatic, reviewed=reviewed, perspectives=perspectives,
                                  relations=published("relations"), methods=published("methods")),
                             ensure_ascii=False, separators=(",",":"), allow_nan=False)
        # Model audits and not-yet-published results may commit continuously during a backfill.
        # If the WAL moved, check the actual inputs again, including withdrawals and edits.
        after = generation()
        if after[:-1] != before[:-1]:
            return
        if after[-1] != before[-1]:
            latest, inputs, paths_now = snapshot(inventory, before[-2], l3)
            if latest != rows or inputs != sources or any(paths_now.get(k) != v for k,v in path_rows.items()):
                return
        if scope.state(support, archive).stamp == inventory.stamp and generation()[:-1] == before[:-1]:
            print(payload)

    load()
    """#
}
