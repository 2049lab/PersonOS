"""Exercise the on-device protocol without loading weights or starting a child process."""

from __future__ import annotations

import io
import json
import os
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import Mock, patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "Mac/Kristal"))
import local_reflection as runtime


def line(text):
    return (json.dumps(text, ensure_ascii=False) + "\n").encode()


class LocalReflection(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.support = Path(temp.name)
        folder = self.support / "Runtime/timem-video"
        self.python = folder / "vl/bin/python"
        self.python.parent.mkdir(parents=True)
        self.python.touch(mode=0o700)
        self.weights = folder / "Qwen3-VL"
        self.weights.mkdir()
        for name in ("config.json", "tokenizer.json", "model.safetensors"):
            (self.weights / name).write_bytes(b"fixture")
        self.sandbox = self.support / "sandbox-exec"
        self.sandbox.touch(mode=0o700)
        self.replace(runtime, "SANDBOX", str(self.sandbox))
        self.launch = self.replace(runtime.subprocess, "Popen")
        self.proc = self.launch.return_value
        self.proc.__enter__.return_value = self.proc

    def replace(self, obj, name, *args):
        replacement = patch.object(obj, name, *args)
        self.addCleanup(replacement.stop)
        return replacement.start()

    def protocol(self, replies=b""):
        """Model short writes and reads, honoring the requested buffer size."""
        self.sent = io.BytesIO()
        self.replies = io.BytesIO(replies)
        system = self.replace(runtime, "os", Mock(wraps=os, X_OK=os.X_OK))
        system.write.side_effect = lambda _, data: self.sent.write(data[:1024])
        system.read.side_effect = lambda _, size: self.replies.read(size)
        selector = self.replace(runtime.selectors, "DefaultSelector")
        self.wait = selector.return_value.__enter__.return_value.select
        self.wait.return_value = [True]
        return system

    def test_version_tracks_model_template_and_prompt_revision(self):
        first = runtime.version(self.support)
        self.assertIsNotNone(first)
        (self.weights / "unrelated.txt").touch()
        self.assertEqual(runtime.version(self.support), first)
        with patch("timem_reflection.REVISION", "fixture-change"):
            self.assertNotEqual(runtime.version(self.support), first)
        (self.weights / "chat_template.jinja").touch()
        second = runtime.version(self.support)
        self.assertNotEqual(second, first)
        (self.weights / "tokenizer.json").write_text("changed fixture")
        self.assertNotEqual(runtime.version(self.support), second)
        self.launch.assert_not_called()

    def test_reinstall_preserves_version_until_code_changes(self):
        worker = self.support / "local_reflection.py"
        prompt = self.support / "timem_reflection.py"
        self.replace(runtime, "__file__", str(worker))
        for module in (worker, prompt, self.support / "timem_pursuits.py"):
            module.write_bytes(b"fixture A")
        first = runtime.version(self.support)
        self.assertIsNotNone(first)
        for module in (worker, prompt, self.support / "timem_pursuits.py"):
            with self.subTest(module=module.name):
                os.utime(module, (1, 1))
                self.assertEqual(runtime.version(self.support), first)
                module.write_bytes(b"fixture B")
                os.utime(module, (1, 1))
                self.assertNotEqual(runtime.version(self.support), first)
                module.write_bytes(b"fixture A")

    def test_incomplete_installation_never_launches(self):
        for path in (self.python, self.sandbox, *self.weights.iterdir()):
            with self.subTest(missing=path.name):
                missing = path.rename(path.with_suffix(".missing"))
                with runtime.open_model(self.support) as model:
                    self.assertIsNone(model)
                missing.rename(path)
        self.python.chmod(0o600)
        self.assertIsNone(runtime.version(self.support))
        self.launch.assert_not_called()

    def test_lazy_single_offline_process_and_text_only_protocol(self):
        prompt = "候鸟\n" + "湖" * 23997
        self.protocol(line("先看地图\n再试走"))
        with patch.dict(os.environ, PERSONOS_FIXTURE_SECRET="private"):
            with runtime.open_model(self.support) as model:
                self.assertEqual(model.version, runtime.version(self.support))
                for invalid, raw in (("", None), (prompt + "！", None), ("照片", b"image")):
                    with self.assertRaises(ValueError):
                        model.generate(invalid, raw)
                self.launch.assert_not_called()
                self.assertEqual(model.generate(prompt), "先看地图\n再试走")
                self.replies = io.BytesIO(line("完毕"))
                self.assertEqual(model.generate("下一步"), "完毕")
                self.assertEqual(self.sent.getvalue(), line(prompt) + line("下一步"))
                self.launch.assert_called_once()
                (command,), kwargs = self.launch.call_args
                self.assertEqual(command[:2], [str(self.sandbox), "-p"])
                self.assertIn("(deny network*)", command[2])
                self.assertEqual(
                    command[3:],
                    [str(self.python), "-IBu", str(Path(runtime.__file__).resolve()), str(self.weights.resolve())],
                )
                self.assertFalse(kwargs.get("shell"))
                self.assertEqual(kwargs["stdin"], subprocess.PIPE)
                self.assertEqual(kwargs["stdout"], subprocess.PIPE)
                self.assertEqual(kwargs["stderr"], subprocess.DEVNULL)
                env = kwargs["env"]
                self.assertNotIn("PERSONOS_FIXTURE_SECRET", env)
                for key in ("HF_HUB_OFFLINE", "TRANSFORMERS_OFFLINE", "HF_HUB_DISABLE_TELEMETRY"):
                    self.assertEqual(env[key], "1")
                temporary = Path(kwargs["cwd"])
                self.assertEqual(temporary, Path(env["HOME"]))
                self.assertEqual(temporary, Path(env["TMPDIR"]))
                self.assertEqual(list(temporary.iterdir()), [])
        self.assertFalse(temporary.exists())
        self.proc.stdin.close.assert_called_once()
        self.proc.wait.assert_called_once_with(timeout=4)
        self.proc.kill.assert_not_called()

    def test_fragmented_reply_respects_byte_limit(self):
        system = self.protocol()
        for extra in (0, 1):
            with self.subTest(extra=extra), runtime.open_model(self.support) as model:
                text = "候" + "x" * (runtime.MAX_REPLY - len(line("候")) + extra)
                self.replies = io.BytesIO(line(text))
                # A short first read leaves the final chunk off the 4 KiB boundary.
                system.read.side_effect = lambda _, size: self.replies.read(size if self.replies.tell() else 1)
                if extra:
                    with self.assertRaises(RuntimeError):
                        model.generate("湖畔")
                else:
                    self.assertEqual(model.generate("湖畔"), text)

    def test_eof_truncated_or_non_text_reply_fails_closed(self):
        self.protocol()
        for reply in (b"", b'"unfinished"', line({"items": []}), b"invalid\n"):
            with self.subTest(reply=reply), runtime.open_model(self.support) as model:
                self.replies = io.BytesIO(reply)
                with self.assertRaises((RuntimeError, ValueError)):
                    model.generate("湖畔")

    def test_timeouts_close_pipes_and_kill_an_unresponsive_worker(self):
        self.protocol()
        self.proc.wait.side_effect = subprocess.TimeoutExpired("fixture", 4)
        for events in ([False], [True, False]):
            self.wait.side_effect = events
            with self.subTest(events=events), self.assertRaises(TimeoutError):
                with runtime.open_model(self.support) as model:
                    model.generate("湖畔")
            self.assertFalse(Path(self.launch.call_args.kwargs["cwd"]).exists())
        self.assertEqual(self.proc.stdin.close.call_count, 2)
        self.assertEqual(self.proc.kill.call_count, 2)
        self.assertEqual(self.proc.__exit__.call_count, 2)

    def test_server_disables_remote_code_and_keeps_model_logs_off_the_wire(self):
        mlx = Mock()
        model, processor = Mock(), Mock()
        mlx.load.return_value = model, processor
        mlx.apply_chat_template.return_value = "fixture"
        mlx.generate.return_value = SimpleNamespace(text="路线\n待核对")
        incoming = SimpleNamespace(buffer=io.BytesIO(line("湖畔")))
        outgoing = io.BytesIO()
        self.replace(runtime, "sys", SimpleNamespace(stdin=incoming))
        system = self.replace(runtime, "os")
        system.fdopen.return_value.__enter__.return_value = outgoing
        with patch.dict(sys.modules, {"mlx_vlm": mlx}):
            runtime._serve(str(self.weights))
        system.dup.assert_called_once_with(1)
        system.dup2.assert_called_once_with(2, 1)
        mlx.load.assert_called_once_with(str(self.weights), trust_remote_code=False)
        mlx.apply_chat_template.assert_called_once_with(processor, model.config, "湖畔", num_images=0)
        self.assertFalse(mlx.generate.call_args.kwargs["verbose"])
        self.assertEqual(outgoing.getvalue(), line("路线\n待核对"))


if __name__ == "__main__":
    unittest.main()
