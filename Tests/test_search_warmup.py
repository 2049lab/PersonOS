"""Run the real Mac search transport with one temporary worker and no user library."""
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[1]
WORKER = r'''
import json, os, signal, sys, time
from pathlib import Path


def stop(*_):
    raise SystemExit


signal.signal(signal.SIGTERM, stop)
warm = 0
try:
    for line in sys.stdin:
        req = json.loads(line)
        if "warm" in req:
            assert os.environ["PERSONOS_MEDIA"] == str(Path.home() / "Media")
            assert req == {"warm": True, "archive": str(Path.home() / "fake")}
            warm += 1
            Path.home().joinpath("warm").touch()
            print('{"ready":false}', flush=True)
            continue
        if req["action"] == "slow":
            Path.home().joinpath("busy").touch()
            time.sleep(10)
        print(json.dumps({"pid": os.getpid(), "warm": warm}), flush=True)
        if req["action"] == "expire":
            break
finally:
    time.sleep(.05)
    Path.home().joinpath("closed").touch()
'''
HARNESS = r'''
import Foundation

struct Capture: Codable {}
struct SessionTurn: Codable {}
struct LocalFailure: Error { init(_ message: String) {} }
enum Library {
    static let support = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
    static let media = support.appendingPathComponent("Media")
    static let kristal = support.appendingPathComponent("fake")
}

@main enum Check {
    struct Reply: Decodable, Sendable { let pid, warm: Int }
    static func wait(_ name: String) async throws {
        for _ in 0..<200 {
            if FileManager.default.fileExists(atPath: name) { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        fatalError("Missing worker signal: \(name)")
    }

    static func main() async throws {
        let pipe = KristalSearchPipe()
        pipe.warm()
        try await wait("warm")
        pipe.warm()
        let first = try await pipe.call(["action": "read"], as: Reply.self)
        precondition(first.warm == 1)
        let slow = Task { try await pipe.call(["action": "slow"], as: Reply.self) }
        try await wait("busy")
        pipe.close()
        pipe.warm()
        do { _ = try await slow.value; fatalError("Stale result") } catch is CancellationError {}
        do { _ = try await pipe.call(["action": "locked"], as: Reply.self); fatalError("Locked read") }
        catch is CancellationError {}
        try await wait("closed")
        pipe.resume()
        let next = try await pipe.call(["action": "expire"], as: Reply.self)
        precondition(next.pid != first.pid && next.warm == 0)
        try FileManager.default.removeItem(atPath: "warm")
        try await Task.sleep(for: .milliseconds(300))
        pipe.warm()
        try await wait("warm")
        let last = try await pipe.call(["action": "read"], as: Reply.self)
        precondition(last.pid != next.pid && last.warm == 1)
        try FileManager.default.removeItem(atPath: "closed")
        pipe.close()
        try await wait("closed")
    }
}
'''


@unittest.skipUnless(sys.platform == "darwin", "Mac search transport")
class SearchWarmupTests(unittest.TestCase):
    def test_priority_lock_and_idle_expiry(self):
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder).resolve()
            worker = root / "Resources/Kristal/original_search.py"
            worker.parent.mkdir(parents=True)
            worker.write_text(WORKER)
            binary = root / "Resources/Runtime/Archive/bin/python3.11"
            binary.parent.mkdir(parents=True)
            binary.symlink_to(sys.executable)
            (root / "Check.swift").write_text(HARNESS)
            subprocess.run(
                ["xcrun", "swiftc", "-swift-version", "5", "-parse-as-library",
                 ROOT / "Mac/Shared/KristalArchive.swift", ROOT / "Mac/App/KristalSearchPipe.swift",
                 "Check.swift", "-o", "check"], cwd=root, check=True, timeout=60,
            )
            subprocess.run([root / "check"], cwd=root, check=True, timeout=10)


if __name__ == "__main__":
    unittest.main()
