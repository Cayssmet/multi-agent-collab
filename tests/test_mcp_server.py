#!/usr/bin/env python3
"""Offline unit & stdio integration tests for deepseek_mcp_server.py (v1.1.0)."""

from __future__ import annotations

import importlib.util
import json
import os
import re
import subprocess
import sys
import tempfile
import threading
import time
import unittest
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from unittest import mock

THIS_FILE = Path(__file__).resolve()
CANDIDATE_SERVERS = [
    THIS_FILE.parent.parent / "scripts" / "deepseek_mcp_server.py",
    THIS_FILE.parent.parent / "deepseek_mcp_server.py",
]
SERVER_PATH = next((p for p in CANDIDATE_SERVERS if p.exists()), CANDIDATE_SERVERS[0])

SPEC = importlib.util.spec_from_file_location("deepseek_mcp_server", SERVER_PATH)
assert SPEC and SPEC.loader, f"Failed to load {SERVER_PATH}"
srv = importlib.util.module_from_spec(SPEC)
sys.modules["deepseek_mcp_server"] = srv
SPEC.loader.exec_module(srv)


def _init_git_repo(repo_dir: Path) -> None:
    subprocess.run(["git", "init"], cwd=str(repo_dir), check=True, capture_output=True)
    subprocess.run(
        ["git", "config", "user.email", "test@example.com"],
        cwd=str(repo_dir),
        check=True,
        capture_output=True,
    )
    subprocess.run(
        ["git", "config", "user.name", "Test User"],
        cwd=str(repo_dir),
        check=True,
        capture_output=True,
    )


class TestDeepSeekMcpServer(unittest.TestCase):
    def setUp(self) -> None:
        with srv.SESSIONS_LOCK:
            srv.TASK_SESSIONS.clear()

    def test_write_sandbox_and_allowed_paths(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp).resolve()
            workdir = root / "proj"
            (workdir / "src").mkdir(parents=True)
            (workdir / "other").mkdir(parents=True)
            (workdir / "other" / "keep.txt").write_text("orig", encoding="utf-8")

            allowed_roots = srv.resolve_allowed_roots(workdir, ["src"])
            touched: set[str] = set()

            ok = srv.run_worker_tool(
                "write_file",
                {"path": "src/a.txt", "content": "hello"},
                workdir,
                True,
                touched,
                allowed_roots,
            )
            self.assertIn("Successfully wrote", ok)
            self.assertEqual((workdir / "src" / "a.txt").read_text(encoding="utf-8"), "hello")

            denied_scope = srv.run_worker_tool(
                "write_file",
                {"path": "other/bad.txt", "content": "nope"},
                workdir,
                True,
                touched,
                allowed_roots,
            )
            self.assertIn("write denied", denied_scope)
            self.assertFalse((workdir / "other" / "bad.txt").exists())

            denied_edit = srv.run_worker_tool(
                "edit_file",
                {"path": "other/keep.txt", "old_text": "orig", "new_text": "hack"},
                workdir,
                True,
                touched,
                allowed_roots,
            )
            self.assertIn("write denied", denied_edit)
            self.assertEqual((workdir / "other" / "keep.txt").read_text(encoding="utf-8"), "orig")

            denied_escape = srv.run_worker_tool(
                "write_file",
                {"path": "../escape.txt", "content": "escape"},
                workdir,
                True,
                touched,
                None,
            )
            self.assertIn("outside workdir", denied_escape)
            self.assertFalse((root / "escape.txt").exists())

            with self.assertRaises(ValueError):
                srv.resolve_allowed_roots(workdir, ["../outside"])

    def test_sensitive_path_and_shell_env_sanitization(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            workdir = Path(tmp).resolve()
            fake_secret = Path.home() / ".gemini" / "config" / "deepseek_secret.json"
            self.assertTrue(srv.is_sensitive_path(fake_secret))
            self.assertTrue(srv.is_sensitive_path(Path.home() / ".ssh" / "id_rsa"))
            self.assertTrue(
                srv.is_sensitive_path(
                    Path.home() / ".gemini" / "jetski-standalone-oauth-token-unified"
                )
            )

            res = srv.run_worker_tool(
                "read_file", {"path": str(fake_secret)}, workdir, True, set(), None
            )
            self.assertIn("read denied", res)

            with mock.patch.dict(os.environ, {"DEEPSEEK_API_KEY": "sk-super-secret-value"}):
                cmd = (
                    'Write-Output "VAL=$env:DEEPSEEK_API_KEY"'
                    if os.name == "nt"
                    else 'echo "VAL=${DEEPSEEK_API_KEY}"'
                )
                out = srv.run_worker_tool(
                    "run_shell", {"command": cmd}, workdir, True, set(), None
                )
                self.assertNotIn("sk-super-secret-value", out)
                self.assertIn("VAL=", out)

    def test_git_delta_and_scope_audit(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            workdir = Path(tmp).resolve()
            _init_git_repo(workdir)
            (workdir / "src").mkdir()
            (workdir / "docs").mkdir()
            (workdir / "src" / "app.py").write_text("x = 1\n", encoding="utf-8")
            (workdir / "docs" / "note.md").write_text("v1\n", encoding="utf-8")
            (workdir / "pre_dirty.txt").write_text("baseline\n", encoding="utf-8")
            subprocess.run(["git", "add", "."], cwd=str(workdir), check=True, capture_output=True)
            subprocess.run(
                ["git", "commit", "-m", "init"],
                cwd=str(workdir),
                check=True,
                capture_output=True,
            )
            # Pre-existing dirty file must not be blamed if untouched
            (workdir / "pre_dirty.txt").write_text("dirty-before\n", encoding="utf-8")

            shell_cmd = (
                'Set-Content -Path "docs\\note.md" -Value "shell-edited"'
                if os.name == "nt"
                else 'echo "shell-edited" > docs/note.md'
            )

            responses = [
                {
                    "usage": {"prompt_tokens": 100, "completion_tokens": 20},
                    "choices": [
                        {
                            "message": {
                                "role": "assistant",
                                "content": "",
                                "tool_calls": [
                                    {
                                        "id": "call_1",
                                        "type": "function",
                                        "function": {
                                            "name": "edit_file",
                                            "arguments": json.dumps(
                                                {
                                                    "path": "src/app.py",
                                                    "old_text": "x = 1",
                                                    "new_text": "x = 2",
                                                }
                                            ),
                                        },
                                    },
                                    {
                                        "id": "call_2",
                                        "type": "function",
                                        "function": {
                                            "name": "run_shell",
                                            "arguments": json.dumps({"command": shell_cmd}),
                                        },
                                    },
                                ],
                            }
                        }
                    ],
                },
                {
                    "usage": {"prompt_tokens": 120, "completion_tokens": 15},
                    "choices": [
                        {"message": {"role": "assistant", "content": "Done editing."}}
                    ],
                },
            ]

            with (
                mock.patch.object(srv, "load_config", return_value=("k", "https://api.deepseek.com", "deepseek-flash")),
                mock.patch.object(srv, "call_deepseek_chat", side_effect=responses),
            ):
                report = srv.execute_delegated_task(
                    {
                        "task": "Update src/app.py",
                        "workdir": str(workdir),
                        "allowed_paths": ["src"],
                    }
                )

            self.assertIn("Git Changed Files (Delta)", report)
            self.assertIn("app.py", report)
            self.assertIn("note.md", report)
            self.assertNotIn("pre_dirty.txt", report)
            self.assertIn("[SCOPE VIOLATION]", report)

    def test_reasoning_content_preserved_and_resume_rework(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            workdir = Path(tmp).resolve()
            (workdir / "hello.txt").write_text("v1\n", encoding="utf-8")

            captured_calls: list[dict] = []

            def fake_chat(**kwargs):
                # Deep-copy messages as sent at this turn
                captured_calls.append(
                    {
                        "model": kwargs["model"],
                        "messages": json.loads(json.dumps(kwargs["messages"])),
                    }
                )
                idx = len(captured_calls)
                if idx == 1:
                    return {
                        "usage": {"prompt_tokens": 50, "completion_tokens": 25},
                        "choices": [
                            {
                                "message": {
                                    "role": "assistant",
                                    "content": "",
                                    "reasoning_content": "Let me inspect hello.txt first.",
                                    "tool_calls": [
                                        {
                                            "id": "tc_1",
                                            "type": "function",
                                            "function": {
                                                "name": "read_file",
                                                "arguments": json.dumps({"path": "hello.txt"}),
                                            },
                                        }
                                    ],
                                }
                            }
                        ],
                    }
                if idx == 2:
                    return {
                        "usage": {"prompt_tokens": 70, "completion_tokens": 15},
                        "choices": [
                            {"message": {"role": "assistant", "content": "Turn 1 complete."}}
                        ],
                    }
                return {
                    "usage": {"prompt_tokens": 90, "completion_tokens": 18},
                    "choices": [
                        {"message": {"role": "assistant", "content": "Turn 2 rework complete."}}
                    ],
                }

            with (
                mock.patch.object(srv, "load_config", return_value=("k", "https://api.deepseek.com", "deepseek-flash")),
                mock.patch.object(srv, "call_deepseek_chat", side_effect=fake_chat),
            ):
                rep1 = srv.execute_delegated_task(
                    {"task": "Check hello.txt", "workdir": str(workdir)}
                )
                m = re.search(r"\*\*Task ID\*\*: `(t-[0-9a-f]+)`", rep1)
                self.assertIsNotNone(m, f"Task ID not found in report:\n{rep1}")
                task_id = m.group(1)

                # Step 2 outbound messages must preserve reasoning_content from Step 1
                step2_msgs = captured_calls[1]["messages"]
                assistant_msgs = [x for x in step2_msgs if x["role"] == "assistant"]
                self.assertEqual(
                    assistant_msgs[0].get("reasoning_content"),
                    "Let me inspect hello.txt first.",
                )

                # Turn 2: resume same task with upgraded model
                rep2 = srv.execute_delegated_task(
                    {
                        "task": "Now fix edge case",
                        "workdir": str(workdir),
                        "resume_task_id": task_id,
                        "model": "deepseek-v4-pro",
                    }
                )
                self.assertIn(f"`{task_id}` (turn 2", rep2)
                self.assertIn("`deepseek-v4-pro`", rep2)
                self.assertEqual(captured_calls[2]["model"], "deepseek-v4-pro")
                # Must retain previous turn context
                self.assertGreaterEqual(len(captured_calls[2]["messages"]), 5)

                # Mismatched workdir on resume must fail
                with self.assertRaises(ValueError):
                    srv.execute_delegated_task(
                        {
                            "task": "Wrong dir",
                            "workdir": str(workdir.parent),
                            "resume_task_id": task_id,
                        }
                    )

    def test_true_parallel_execution_over_stdio_jsonrpc(self) -> None:
        delay_sec = 0.35

        class MockDeepSeekHandler(BaseHTTPRequestHandler):
            def log_message(self, format: str, *args) -> None:  # noqa: A002
                return

            def do_POST(self) -> None:
                length = int(self.headers.get("Content-Length", "0"))
                body = json.loads(self.rfile.read(length).decode("utf-8"))
                user_msg = body["messages"][-1]["content"]
                time.sleep(delay_sec)
                resp = {
                    "usage": {"prompt_tokens": 10, "completion_tokens": 5},
                    "choices": [
                        {"message": {"role": "assistant", "content": f"ECHO:{user_msg}"}}
                    ],
                }
                raw = json.dumps(resp).encode("utf-8")
                self.send_response(200)
                self.send_header("Content-Type", "application/json")
                self.send_header("Content-Length", str(len(raw)))
                self.end_headers()
                self.wfile.write(raw)

        httpd = ThreadingHTTPServer(("127.0.0.1", 0), MockDeepSeekHandler)
        port = httpd.server_address[1]
        server_thread = threading.Thread(target=httpd.serve_forever, daemon=True)
        server_thread.start()

        try:
            env = os.environ.copy()
            env["DEEPSEEK_API_KEY"] = "test-mock-key"
            env["DEEPSEEK_BASE_URL"] = f"http://127.0.0.1:{port}"
            env["DEEPSEEK_MODEL"] = "deepseek-flash"

            proc = subprocess.Popen(
                [sys.executable, str(SERVER_PATH)],
                stdin=subprocess.PIPE,
                stdout=subprocess.PIPE,
                stderr=subprocess.PIPE,
                text=True,
                env=env,
            )
            assert proc.stdin and proc.stdout

            reqs = [
                {"jsonrpc": "2.0", "id": 1, "method": "initialize", "params": {"protocolVersion": "2025-03-26"}},
                {"jsonrpc": "2.0", "id": 2, "method": "tools/list", "params": {}},
                {"jsonrpc": "2.0", "id": 10, "method": "tools/call", "params": {"name": "deepseek_quick_ask", "arguments": {"prompt": "job-A"}}},
                {"jsonrpc": "2.0", "id": 11, "method": "tools/call", "params": {"name": "deepseek_quick_ask", "arguments": {"prompt": "job-B"}}},
                {"jsonrpc": "2.0", "id": 12, "method": "tools/call", "params": {"name": "deepseek_quick_ask", "arguments": {"prompt": "job-C"}}},
            ]

            payload = "\n".join(json.dumps(r) for r in reqs) + "\n"
            t0 = time.monotonic()
            stdout_data, stderr_data = proc.communicate(input=payload, timeout=10)
            elapsed = time.monotonic() - t0
            self.assertEqual(proc.returncode, 0, f"stderr: {stderr_data}")

            parsed = [json.loads(line) for line in stdout_data.splitlines() if line.strip()]
            by_id = {item["id"]: item for item in parsed}
            self.assertEqual(set(by_id.keys()), {1, 2, 10, 11, 12})
            self.assertEqual(by_id[1]["result"]["serverInfo"]["version"], "1.1.0")
            self.assertIn("ECHO:job-A", by_id[10]["result"]["content"][0]["text"])
            self.assertIn("ECHO:job-B", by_id[11]["result"]["content"][0]["text"])
            self.assertIn("ECHO:job-C", by_id[12]["result"]["content"][0]["text"])
            # 3 x 0.35s = 1.05s if serial; parallel should finish well under 0.95s
            self.assertLess(
                elapsed,
                0.95,
                f"Expected parallel execution (<0.95s), took {elapsed:.2f}s (serial regression!)",
            )
        finally:
            httpd.shutdown()
            httpd.server_close()

    def test_rules_frontmatter(self) -> None:
        rules_path = THIS_FILE.parent.parent / "rules" / "AGENTS.md"
        if rules_path.exists():
            txt = rules_path.read_text(encoding="utf-8")
            self.assertTrue(txt.startswith("---\n"), "rules/AGENTS.md must start with YAML frontmatter")
            self.assertIn("trigger: always_on", txt)

    def test_linux_only_tree_and_lf_line_endings(self) -> None:
        repo_root = THIS_FILE.parent.parent
        forbidden_suffixes = {".ps1", ".cmd", ".exe"}
        offenders = sorted(
            str(p.relative_to(repo_root))
            for p in repo_root.rglob("*")
            if p.is_file()
            and p.suffix.lower() in forbidden_suffixes
            and ".git" not in p.parts
        )
        self.assertEqual(
            offenders,
            [],
            f"Windows-only files must not exist in the repo tree: {offenders}",
        )

        required_files = [
            "scripts/deepseek_mcp_server.py",
            "rules/AGENTS.md",
        ]
        # The installed copy under ~/.gemini/config/plugins/... does not carry
        # install.sh; check it whenever present (always true in the clean repo).
        if (repo_root / "install.sh").exists():
            required_files.append("install.sh")

        for rel in required_files:
            target = repo_root / rel
            self.assertTrue(target.is_file(), f"Missing required file: {rel}")
            raw = target.read_bytes()
            self.assertNotIn(b"\r\n", raw, f"{rel} must use LF line endings (found CRLF)")
            self.assertNotIn(b"\r", raw, f"{rel} must not contain CR bytes")


if __name__ == "__main__":
    unittest.main()
