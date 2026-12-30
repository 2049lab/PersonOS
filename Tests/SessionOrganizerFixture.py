"""Test the actual bundled reader with a deterministic, in-process HTTP boundary."""
import json
import sys
from pathlib import Path
from unittest.mock import patch

import httpx

root = Path(__file__).resolve().parent
assert root.name.startswith("smoke.")
request = json.load(sys.stdin)
assert Path(request["support"]) == root / "library"
assert Path(request["archive"]) == root / "library/.kristal"
assert request["apiKey"] == "fixture-credential"
assert request["endpoint"] == "https://model.invalid/v1/chat/completions"
sys.path.insert(0, str(root / "Resources/SessionMemory/Scripts/session_memory"))
import managed

seen = []


def provider(url, **kwargs):
    import changes
    import project_paths
    import project_structure

    assert url == request["endpoint"]
    prompt = kwargs["json"]["messages"][-1]["content"]
    assert "旧日航程" not in prompt
    if prompt.startswith(project_paths.PROMPT):
        event = dict(kind="project", topic="海岸摄影", stage="决定", title="决定改拍灯塔",
                     summary="海岸摄影决定改拍灯塔。", background="", next="", refs=["U1"])
        answer = dict(events=[event, dict(event, title="拍好第一张灯塔照片", stage="进展")])
        seen.append("paths")
    elif prompt.startswith(project_structure.PROMPT):
        answer = dict(relations=[], methods=[])
    elif prompt.startswith(project_structure.PAIR):
        answer = dict(links=[], aliases=[])
    elif prompt.startswith(changes.PROMPT):
        answer = dict(events=[])
    else:
        assert "海岸摄影" in prompt
        answer = dict(id="S", title="拍摄安排", summary="灯塔拍摄已进入蓝色时刻。",
                      summary_refs=["U1"], claims=[], signals=[])
        seen.append("summary")
    return httpx.Response(200, json=dict(model="test-model", choices=[
        dict(message=dict(content=json.dumps(answer)), finish_reason="stop")]))


with patch.object(httpx.Client, "post", side_effect=provider):
    result = managed.execute(request, connected=lambda: True)
    assert result["state"] == "current", result
    assert result["l2_sessions"] == 1, result
    assert seen == ["summary", "paths"], (seen, result)
