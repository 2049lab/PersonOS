"""Compile the actual settings types and exercise the staged JSON pipe without launching the app."""
import os
import platform
import shlex
import subprocess
import sys
import tempfile
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
from native import ROOT, source


def declarations():
    yield source("Mac/Shared/Library", stop="struct DBRow {")
    yield source("Mac/Shared/ArchiveHealth", stop="enum WorkspaceRun {")
    yield source("Mac/Shared/KristalArchive", "enum WorkerRuntime {", "struct IndexRevisionChanged:")
    yield source("Mac/Shared/KristalArchive", "final class KristalJSONPipe {")
    yield source("Mac/Access/AgentSocket", "struct AgentContext:", "struct AgentQuery:")
    yield source("Mac/App/RetrievalOptions")
    yield source("Mac/App/RetrievalLab")
    yield source("Mac/App/Shell", stop="struct POShell:")
    yield source("Mac/App/DesignTokens")
    yield source("Mac/App/DesignComponents", stop="struct POSBackdrop:")
    yield source("Hub/connectors/agent-sessions/mac/AgentSources", "enum LocalAgent:", "  var directory:") + "}"
    yield source("Mac/Insights/PicoHarness", stop="extension PicoHarness {")
    yield source("Mac/Insights/PAModel")
    yield source("Mac/Insights/OpenCodeCatalog")
    yield source("Mac/Insights/PASettings", stop="struct PAConfigurationView:")
    yield source("Mac/App/RetrievalComparisonView")
    yield source("Mac/App/AdvancedRetrievalSettings")
    yield (HERE / "LabHost.swift").read_text()


def main():
    with tempfile.TemporaryDirectory(prefix="rag-settings-") as tmp:
        home = Path(tmp).resolve()
        resources = home / "Resources"
        python = resources / "Runtime/Archive/bin/python3.11"
        python.parent.mkdir(parents=True)
        python.write_text("#!/bin/sh\nexec " + shlex.quote(sys.executable) + ' "$@"\n')
        python.chmod(0o700)
        env = dict(PATH="/usr/bin:/bin", HOME=str(home), PERSONOS_HOME=str(home / "support"), TMPDIR=str(home))
        for script in ["prepare-library", "prepare-retrieval-lab"]:
            subprocess.run(["/bin/bash", "Scripts/" + script + ".sh", resources / "Kristal"],
                           env=env, cwd=ROOT, check=True)
        swift = home / "Host.swift"
        swift.write_text("\n".join(declarations()))
        if os.environ.get("DEVELOPER_DIR"):
            env["DEVELOPER_DIR"] = os.environ["DEVELOPER_DIR"]
        elif Path("/Applications/Xcode.app").exists():
            env["DEVELOPER_DIR"] = "/Applications/Xcode.app/Contents/Developer"
        subprocess.run(["/usr/bin/xcrun", "--sdk", "macosx", "swiftc", "-j", "2", "-parse-as-library", "-swift-version", "5",
                        "-target", platform.machine() + "-apple-macosx26.0", "-module-cache-path",
                        str(home / "modules"), str(swift), "-o", str(home / "host")], check=True, cwd=home, env=env)
        if "--preview" in sys.argv:
            preview = HERE / ".build/preview"
            preview.mkdir(parents=True, exist_ok=True)
            env["LAB_PREVIEW"] = str(preview)
        profiles = sorted((HERE / "profiles").glob("*.json"))
        subprocess.run([home / "host", *profiles], check=True, cwd=home, env=env, timeout=90)


if __name__ == "__main__":
    main()
