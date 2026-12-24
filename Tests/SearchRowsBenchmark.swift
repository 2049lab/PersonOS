import Foundation

/// Measure preparation of three-column search results, excluding the SQL query and SwiftUI drawing.
/// Run with Tests/run.sh --benchmark-search. The fixture never reads or writes an archive.
@main
enum SearchRowsBenchmark {
    @MainActor static func main() {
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
            print("BENCH", count, "baseline-ms", prior, "first-ms", first, "cached-ms", cached)
        }
        print("BENCH checksum", checksum)
    }
}
