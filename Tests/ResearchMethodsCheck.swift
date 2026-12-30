import Foundation

enum ResearchMethodsCheck {
    static func check() throws {
        typealias Method = SessionReadings.Method
        func example(_ id: String, _ day: Int, _ topic: String, _ text: String) -> Method {
            let date = Date(timeIntervalSince1970: Double(day) * 86_400)
            let ref = SessionReadings.Reference(sessionID: id, originalID: "note-" + id, agent: "Notes",
                label: "U1", quote: "Evidence " + id, date: date, item: id, version: 1, pointer: nil, role: "user")
            return Method(id: id, title: "Test exposure", topic: topic, purpose: "Photograph at dusk",
                          steps: ["Measure the light", text], checks: ["Compare shadows"], date: date, refs: [ref])
        }
        let old = example("early", 1, "Coast", "Use a tripod")
        let latest = example("latest", 3, "coast", "Shield the lens")
        let other = example("unrelated", 2, "Mountain", "Use a timer")
        let source = [latest, other, old]
        let methods = ResearchMethods(source, before: nil)
        guard methods.series.count == 2, let first = methods.series.first,
              first.versions.map(\.id) == [latest.id, old.id],
              first.versions.first?.steps == latest.steps,
              methods.matches("TRIPOD").first?.preferred == old,
              methods.matches("tripod").first?.versions.count == 2,
              methods.matches("Evidence early").first?.preferred == old,
              methods.matches("Mountain").map(\.preferred) == [other],
              methods.matches("dusk").count == 2, methods.matches("shadows").count == 2 else {
            throw LocalFailure("Research methods must keep order, sources, topic boundaries and matching revisions")
        }
        let past = ResearchMethods(source, before: latest.date)
        guard past.matches("shield").isEmpty, past.matches("Coast").first?.versions == [old],
              ResearchMethods([], before: nil).matches("").isEmpty else {
            throw LocalFailure("A future or withdrawn method was visible")
        }
        print("PASS  Research methods, revisions by evidence date, search, cutoff and withdrawal")
    }
}
