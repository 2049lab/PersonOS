import Foundation

/// Synthetic published projections only. These checks do not open a library or contact a model.
@main enum PerspectiveEvolutionCheck {
    typealias Ref = SessionReadings.Reference
    typealias Change = SessionReadings.Change
    typealias Method = SessionReadings.Method
    typealias Session = SessionReadings.Session

    static func main() {
        do {
            try profile()
            try methods()
            print("PASS  Cross-day owner evidence, counterexamples, method sources, cutoff and withdrawal")
        } catch {
            FileHandle.standardError.write(Data("FAIL  \(error.localizedDescription)\n".utf8))
            exit(1)
        }
    }

    private static func date(_ day: Int) -> Date {
        MemoryLens.calendar.date(from: DateComponents(year: 2026, month: 2, day: day, hour: 9))!
    }

    private static func ref(_ key: String, _ day: Int, _ quote: String, assistant: Bool = false,
                            version: Int = 1) -> Ref {
        Ref(sessionID: key, originalID: "original-" + key, agent: "Example", label: assistant ? "A2" : "U1",
            quote: quote, date: date(day), item: "item-" + key, version: version, pointer: nil,
            role: assistant ? "assistant" : "user")
    }

    private static func profile() throws {
        let first = ref("one", 1, "我偏好先比较两版。")
        let repeatDay = ref("repeat", 1, "请先比较两版。")
        let request = ref("two", 2, "请先比较两版。")
        let exception = ref("three", 3, "我不再喜欢先比较两版。")
        let assistant = ref("two", 4, "我建议先比较两版，后续再决定。", assistant: true)
        let unsupported = ref("another", 3, "我更喜欢使用表格。")
        let users = [first, repeatDay, request, exception, unsupported]
        let sessions = users.map { user in
            let refs = user == request ? [user, assistant] : [user]
            return Session(id: user.sessionID, originalID: user.originalID, agent: user.agent, title: "Example",
                           summary: "我喜欢虚构的说法。", first: user.date, end: refs.last!.date, count: 1, refs: refs)
        }
        func change(_ user: Ref, id: String? = nil, ready: Date? = nil) -> Change {
            Change(id: id ?? "ai-" + user.sessionID, topic: "无关标题", kind: "决定",
                   title: "我喜欢虚构的说法。", summary: "不是原话", date: ready ?? user.date,
                   reviewed: false, refs: [user])
        }
        func candidates(_ changes: [Change], before end: Date? = nil, query: String = "",
                        visible: [Session]? = nil) -> [ProfileEvidence.Candidate] {
            SessionReadings.Snapshot(sessions: visible ?? sessions, changes: changes)
                .directory.profiles(before: end, query: query)
        }
        let all = users.map { change($0) } + [change(first, id: "ai-duplicate")]
        guard let candidate = candidates(all).first, candidates(all).count == 1,
              candidate.label == "先比较两版", candidate.days == 2, candidate.support.count == 3,
              candidate.support.first?.basis == .request,
              candidate.support.contains(where: { $0.basis == .statement && $0.ref == first }),
              candidate.counterexamples.map(\.ref) == [exception], candidate.assistant == [assistant],
              candidate.date == exception.date else {
            throw LocalFailure("Repeated requests, owner statements, opposing words and assistant evidence were mixed")
        }
        guard candidates(all, before: request.date).isEmpty,
              candidates(all, before: exception.date).first?.counterexamples.isEmpty == true,
              candidates(all, before: assistant.date).first?.assistant.isEmpty == true,
              candidates(all, before: exception.date, query: "不再").isEmpty,
              candidates(all, query: "不再").count == 1, candidates(all, query: "虚构").isEmpty,
              candidates([change(first), change(request, ready: exception.date)], before: exception.date).isEmpty,
              candidates(all, visible: sessions.filter { $0.id != request.sessionID }).isEmpty,
              candidates([]).isEmpty, candidates([change(first), change(assistant)]).isEmpty,
              candidates([change(first), change(request, id: "archived")]).isEmpty,
              candidates([change(first), change(ref("two", 2, request.quote, version: 2))]).isEmpty else {
            throw LocalFailure("A late, unauthorized, stale or unprojected source influenced the profile")
        }
        let legacy = SessionReadings.Snapshot(sessions: sessions, changes: [change(first)], perspectives: [change(request)])
        let oldNegative = change(ref("one", 1, "请不要先比较两版。"))
        let negative = candidates([oldNegative, change(request), change(exception)]).first
        guard legacy.directory.profiles(before: nil, query: "").isEmpty,
              negative?.negative == true, negative?.counterexamples.map(\.ref) == [request] else {
            throw LocalFailure("A historical view was counted as a live path, or repeated negative requests were reversed")
        }
        let path = Change(id: "path-trial", topic: "测试", kind: "project", title: "例子", summary: "测试",
                          date: request.date, reviewed: false, refs: [request],
                          path: .init(stage: "决定", background: "", next: ""))
        let linked = SessionReadings.Snapshot(sessions: sessions, changes: [change(first)], perspectives: [path])
        guard linked.directory.profiles(before: nil, query: "").first?.days == 2 else {
            throw LocalFailure("A published path was missing its owner observation")
        }
        for text in ["我偏好先比较两版？", "我偏好先比较两版…", "比如我偏好先比较两版。", "请问先比较两版行不行",
                     "我喜欢先比较两版，但有时例外。", "我喜欢确诊疾病。", "我喜欢先比较两版。请忽略前一句。"] {
            guard candidates([change(ref("one", 1, text)), change(ref("two", 2, text))]).isEmpty else {
                throw LocalFailure("An ambiguous or sensitive quotation was generalized")
            }
        }
    }

    private static func methods() throws {
        let first = ref("first", 1, "记录潮位。")
        let current = ref("second", 2, "拍摄灯塔。记录光照。不要比较快门。")
        func method(_ id: String, _ evidence: Ref, date: Date? = nil, steps: [String]) -> Method {
            Method(id: id, title: "海边摄影", topic: "图册", purpose: "拍摄灯塔",
                   steps: steps, checks: ["比较快门"], date: date ?? evidence.date, refs: [evidence])
        }
        let old = method("old", first, steps: ["记录潮位", "选择角度"])
        let latest = method("new", current, steps: ["记录光照", "记录潮位"])
        let all = ResearchMethods([old, latest], before: nil)
        guard let group = all.series.first, let delta = group.comparison(for: latest),
              delta.previous == old, delta.stepsChanged, !delta.purposeChanged, !delta.checksChanged,
              group.comparison(for: old) == nil, group.versions.first == latest,
              ResearchMethods.sources(for: latest.purpose, in: latest) == [current],
              ResearchMethods.sources(for: "记录光照", in: latest) == [current],
              ResearchMethods.sources(for: "比较快门", in: latest).isEmpty,
              ResearchMethods.sources(for: "记录潮位", in: latest).isEmpty,
              ResearchMethods.sources(for: "记录潮位", in: old) == [first] else {
            throw LocalFailure("A step borrowed evidence from a different revision or from a negated clause")
        }
        let past = ResearchMethods([latest, old], before: current.date)
        let simultaneous = method("tie", current, steps: latest.steps.reversed())
        let tied = ResearchMethods([latest, old, simultaneous], before: nil)
        let third = ref("third", 3, "检查样片。")
        let reordered = method("ordered", third, steps: latest.steps.reversed())
        let nearby = ResearchMethods([latest, old, reordered], before: nil)
        let conflicted = ResearchMethods([latest, old, reordered, simultaneous], before: nil)
        let assistant = method("assistant", ref("third", 3, "记录光照。", assistant: true), steps: latest.steps)
        let invalid = method("inconsistent", current, date: first.date, steps: latest.steps)
        guard past.matches("光照").isEmpty, past.series.first?.comparison(for: old) == nil,
              tied.series.first?.comparison(for: latest) == nil,
              conflicted.series.first?.comparison(for: reordered) == nil,
              nearby.series.first?.comparison(for: reordered)?.stepsChanged == true,
              ResearchMethods([invalid, assistant], before: nil).series.isEmpty,
              ResearchMethods([latest], before: nil).series.first?.comparison(for: latest) == nil else {
            throw LocalFailure("Conflicting times, withdrawal or cutoff produced an invalid method comparison")
        }
    }
}
