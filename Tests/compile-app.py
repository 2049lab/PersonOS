"""Link an isolated Mac check against the current desktop sources, without the app entry point."""

import fcntl
import hashlib
import os
import platform
import subprocess
import sys
import tempfile
from pathlib import Path

root = Path(__file__).resolve().parents[1]
os.chdir(root)
output = Path(sys.argv[1])
tests = [Path(arg) for arg in sys.argv[2:]]
cache = root / ".build/tests"
cache.mkdir(parents=True, exist_ok=True)
swift = ["xcrun", "--sdk", "macosx", "swiftc", "-swift-version", "5", "-j", "6", "-parse-as-library",
         "-target", f"{platform.machine()}-apple-macosx26.0", "-module-cache-path", str(cache / "Modules"),
         "-framework", "AVKit", "-framework", "Photos", "-framework", "PhotosUI"]
folders = ("Mac/Shared", "Mac/Insights", "Mac/Access", "Link", "Cloud", "AppleSync", "Mac/App")
paths = [path for folder in folders for path in sorted(Path(folder).glob("*.swift"))]
paths.append(Path("Widgets/WidgetBridge.swift"))
# Hash and compile the same bytes even when the editor saves during a build.
sources = {path: path.read_bytes() for path in paths}
lifecycle = Path("Mac/App/Lifecycle.swift")


def app_sources(folder):
    for path, content in sources.items():
        if path == lifecycle:
            content = content.replace(b"@main enum PersonOSApp", b"enum PersonOSApp")
        local = folder / ("App-" + path.name)
        local.write_bytes(f'#sourceLocation(file: "{path}", line: 1)\n'.encode() + content)
        yield local


def run(command, **options):
    # Swift prints its own diagnostics. Avoid dumping every app path on failure.
    result = subprocess.run(command, **options)
    if result.returncode:
        sys.exit(result.returncode)


def build_app():
    # Keep one build. Every test still gets a fresh executable and library directory.
    digest = hashlib.sha256(Path(__file__).read_bytes())
    digest.update(subprocess.check_output(["xcrun", "--sdk", "macosx", "--show-sdk-path"]))
    digest.update(subprocess.check_output(["xcrun", "--sdk", "macosx", "--show-sdk-build-version"]))
    digest.update(subprocess.check_output(["xcrun", "swiftc", "--version"], stderr=subprocess.STDOUT))
    for path, content in sources.items():
        digest.update(os.fsencode(path))
        digest.update(hashlib.sha256(content).digest())
    stamp = cache / "stamp"
    library = cache / "libPersonOSTestApp.a"
    module = cache / "PersonOSTestApp.swiftmodule"
    if library.is_file() and module.is_file() and stamp.exists() and stamp.read_text() == digest.hexdigest():
        return
    stamp.unlink(missing_ok=True)
    print("Building the shared Mac test module", flush=True)
    with tempfile.TemporaryDirectory(dir=cache) as tmp:
        run([*swift, "-enable-batch-mode", "-enable-testing", "-emit-module", "-emit-object",
             "-module-name", "PersonOSTestApp", "-emit-module-path", module,
             *app_sources(Path(tmp))], cwd=tmp)
        run(["xcrun", "libtool", "-static", "-o", library, *Path(tmp).glob("*.o")])
    stamp.write_text(digest.hexdigest())


if tests[0].name == "SearchRowsBenchmark.swift":
    # Keep the benchmark on a release-style build with optimizations.
    with tempfile.TemporaryDirectory(dir=output.parent) as tmp:
        run([*swift, "-O", *app_sources(Path(tmp)), *tests, "-o", output])
else:
    # A concurrent build must not replace the module between compilation and linking.
    with (cache / ".lock").open("a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        build_app()
        inputs = []
        for path in tests:
            local = output.parent / ("Check-" + path.name)
            local.write_text('@testable import PersonOSTestApp\n'
                             f'#sourceLocation(file: "{path}", line: 1)\n' + path.read_text())
            inputs.append(local)
        run([*swift, "-I", cache, "-L", cache, "-lPersonOSTestApp", *inputs, "-o", output])
