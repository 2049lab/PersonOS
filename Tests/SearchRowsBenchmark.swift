import Foundation

/// Measure search and expanded-day layout, excluding the SQL query and SwiftUI drawing.
/// Run with Tests/run.sh --benchmark-search. The fixture never reads or writes an archive.
@main
enum SearchRowsBenchmark {
    @MainActor static func main() {
        verifyTimeline()
        let model = PersonModel()
        var checksum = 0
        func median(_ trials: Int, setup: () -> Void = {}, body: () -> [TimelineRow]) -> Double {
            var runs: [Double] = []
            for _ in 0..<trials {
                setup()
                let start = DispatchTime.now().uptimeNanoseconds
                let rows = body()
                let finish = DispatchTime.now().uptimeNanoseconds
                runs.append(Double(finish - start) / 1_000_000)
                checksum += rows.count + (rows.last?.items.count ?? 0)
            }
            return runs.sorted()[trials / 2]
        }

        // Each minute has four photos and one 90-second clip overlapping the next minute.
        print("Median milliseconds for 31 fresh layouts and 101 cached lookups")
        for count in [80, 800, 2400] {
            let examples = (0..<count).map { i -> Event in
                let video = i % 5 == 4
                let hour = 23 - i / 300
                let minute = 59 - i / 5 % 60
                let stamp = String(format: "2024-02-29T%02d:%02d:00", hour, minute)
                return Event(DBRow(values: ["id": String(i), "kind": video ? "video" : "photo",
                                            "local_time": stamp, "path": video ? "clip.mov" : "picture.jpg",
                                            "duration_ms": video ? "90000" : "0"]))
            }
            model.found = examples
            // Before the split, every invalidation rebuilt the feed's duration rails.
            func baseline() -> [TimelineRow] { TimelineRow.rows(model.found.filter(model.accepts), columns: 3) }
            func search() -> [TimelineRow] { model.searchRows(columns: 3) }
            precondition(baseline().map { $0.items.map(\.id) } == search().map { $0.items.map(\.id) })
            let prior = median(31, body: baseline)
            let first = median(31, setup: { model.found = examples }, body: search)
            let cached = median(101, body: search)
            let feed = median(31) { TimelineRow.rows(examples, columns: 5) }
            print("BENCH", count, "baseline-ms", prior, "first-ms", first, "cached-ms", cached, "feed-ms", feed)
        }
        print("BENCH checksum", checksum)
    }

    private static func verifyTimeline() {
        func media(_ id: String, _ time: String, _ path: String = "a.jpg", clip: Bool = false) -> Event {
            Event(DBRow(values: ["id": id, "kind": clip ? "video" : "photo", "path": path,
                                 "local_time": time, "duration_ms": clip ? "90000" : "0"]))
        }
        let day = "2024-02-29T"
        let events = [
            media("1", day + "12:10:00"),
            media("2", day + "12:01:30"),
            media("3", day + "12:01:29", "a.mov"),
            media("4", day + "12:01:15"),
            media("5", day + "12:01:05"),
            media("6", day + "12:00:00", "v.mov", clip: true),
        ]
        let rows = TimelineRow.rows(events, columns: 5)
        precondition(rows.map { $0.items.count } == [1, 1, 1, 2, 1])
        precondition(rows.map(\.showsClock) == [true, true, false, false, true])
        precondition(rows.map(\.spansBelow) == [[], [], [.video], [.video], []])
        precondition(rows.map(\.spansAbove) == [[], [], [], [.video], [.video]])
        let activity = DayActivity(events)
        precondition(activity.peak == 6 && activity.periods[12].total == 6)
        let moments = MonthMoment.sample(events, capacity: 6)
        precondition(moments.map(\.count) == [1, 5])
        let separated = [media("1", day + "12:10:00"), media("2", day + "12:09:59"), media("3", day + "12:00:00")]
        precondition(MonthMoment.sample(separated, capacity: 6).map(\.count) == [2, 1])
        precondition(MonthMoment.sample(separated, capacity: 1).first?.first.id == separated.last?.id)
        precondition(MonthMoment.sample([], capacity: 6).isEmpty)
    }
}
