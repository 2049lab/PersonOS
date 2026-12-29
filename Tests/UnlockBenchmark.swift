// Run with Tests/run.sh --benchmark-unlock in an isolated synthetic library.
import AppKit

@MainActor private final class BenchmarkDevice: DeviceSecurity {
    func inspect() async -> FingerprintState { .ready }
    func verify(in window: NSWindow?) async throws -> Bool { true }
    func cancel() {}
}

@main @MainActor enum UnlockBenchmark {
    private static func seed(day: Date) throws {
        let media = try SQL(Library.imported)
        try media.run("""
            CREATE TABLE timeline_media (
                id TEXT PRIMARY KEY, kind TEXT, local_time TEXT, path TEXT,
                live_path TEXT, width INTEGER, height INTEGER, duration_ms INTEGER)
            """)
        try media.run("""
            WITH RECURSIVE photos(i) AS (SELECT 0 UNION ALL SELECT i+1 FROM photos WHERE i<11999)
            INSERT INTO timeline_media SELECT i,'photo',strftime('%Y-%m-%dT%H:%M:%S',?-i*5400,'unixepoch','localtime'),
                i||'.jpg','',640,480,0 FROM photos
            """, [String(day.timeIntervalSince1970)])
        let seed = KristalArchive()
        for i in 0..<2048 {
            let t = day.timeIntervalSince1970 - Double(i * 36000)
            let note = Capture(id: "seed-\(i)", kind: "journal", url: "", title: "Sample",
                               text: String(repeating: "Short note. ", count: 54), source: "Notes",
                               created: t, updated: t)
            _ = try seed.call(.init(op: "put", channel: "manual", capture: note))
        }
    }

    private static func wait(until condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(90))
        while !condition() {
            guard ContinuousClock.now < deadline else { throw LocalFailure("Unlock benchmark timed out") }
            try await Task.sleep(for: .milliseconds(1))
        }
    }

    private static func ms(_ start: ContinuousClock.Instant) -> Double {
        let elapsed = start.duration(to: .now).components
        return Double(elapsed.seconds) * 1000 + Double(elapsed.attoseconds) / 1e15
    }

    static func main() async throws {
        let root = Bundle.main.executableURL!.deletingLastPathComponent()
        precondition(root.lastPathComponent.hasPrefix("smoke.") &&
                     Library.support.path == root.appendingPathComponent("library").path &&
                     Library.media.path == root.appendingPathComponent("media").path)
        NSApplication.shared.setActivationPolicy(.prohibited)
        let day = Dates.sql.date(from: "2026-12-20T13:00:00")!
        try seed(day: day)
        let lock = AppLock(device: BenchmarkDevice(), consoleUnlocked: { true })
        let desktop = Desktop(lock: lock)
        let launch = Notification(name: NSApplication.didFinishLaunchingNotification)
        desktop.applicationDidFinishLaunching(launch)
        defer { desktop.applicationWillTerminate(launch) }
        desktop.window.setFrameOrigin(NSPoint(x: -9000, y: -9000))
        lock.canReveal = { true }
        var shells = [Double](), timelines = [Double](), refreshes = [Double]()
        for i in 0..<8 {
            let start = ContinuousClock.now
            lock.unlock()
            try await wait { lock.unlocked && desktop.model != nil }
            let model = desktop.model!
            shells.append(ms(start))
            if i == 0 { model.choose(day, expand: false) }
            try await wait { !model.fetching }
            timelines.append(ms(start))
            guard model.error.isEmpty, model.timelineRecords.events.contains(where: { $0.id == "seed-0" }),
                  model.timelineRecords.events.contains(where: { $0.id == "media-0" }) else {
                throw LocalFailure("Incomplete timeline: " + model.error)
            }
            let refresh = ContinuousClock.now
            model.reload()
            try await wait { !model.fetching }
            refreshes.append(ms(refresh))
            desktop.lockNow()
            try await Task.sleep(for: .milliseconds(50))
        }
        print("2048 notes + 12000 photos; ms from simulated authentication (includes scheduling, excludes display)")
        for (name, samples) in [("shell", shells), ("timeline", timelines), ("reload", refreshes)] {
            print(String(format: "%@: first %.2f, repeat median %.2f, max repeat %.2f",
                         name, samples[0], samples.dropFirst().sorted()[3], samples.dropFirst().max()!))
        }
    }
}
