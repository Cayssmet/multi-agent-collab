#!/usr/bin/env python3
"""
DeepSeek V4.1 Flash (deepseek-flash) Local MCP Executor Server for Antigravity.

Cross-platform (Linux / macOS / Windows) zero-dependency Python 3.9+ stdlib MCP
server over stdio JSON-RPC 2.0.

v1.1.0 upgrades:
  1. True parallel execution via ThreadPoolExecutor + thread-safe stdout lock.
  2. Write sandbox confined to `workdir` and optional `allowed_paths`, plus
     sensitive-path read/write blocklist and sanitized shell environment.
  3. Git working-tree delta tracking (captures shell edits too) + scope audit.
  4. Reasoning model compatibility (`reasoning_content` preserved across turns).
  5. In-memory LRU task session cache with `resume_task_id` for stateful rework.
"""

from __future__ import annotations

import fnmatch
import json
import os
import re
import subprocess
import sys
import threading
import time
import traceback
import urllib.error
import urllib.request
import uuid
from collections import OrderedDict
from concurrent.futures import ThreadPoolExecutor
from dataclasses import dataclass, field
from pathlib import Path
from typing import Any

SERVER_NAME = "deepseek-executor"
SERVER_VERSION = "1.1.0"
DEFAULT_BASE_URL = "https://api.deepseek.com"
DEFAULT_MODEL = "deepseek-flash"
SECRET_PATH = Path.home() / ".gemini" / "config" / "deepseek_secret.json"

MAX_OUTPUT_CHARS = 12000
MAX_CACHED_SESSIONS = 24
DEFAULT_MAX_CONCURRENCY = 8

SKIP_DIRS = {
    ".git",
    "node_modules",
    "__pycache__",
    ".venv",
    "venv",
    ".mypy_cache",
    ".pytest_cache",
    "dist",
    "build",
    ".next",
    "target",
}

SENSITIVE_DIR_NAMES = {
    ".ssh",
    ".gnupg",
    ".aws",
    ".kube",
}

SENSITIVE_FILENAME_TOKENS = (
    "deepseek_secret",
    "jetski-standalone-oauth",
)

FORBIDDEN_SHELL_TOKENS = (
    "rm -rf /",
    "rm -fr /",
    "mkfs",
    "shutdown",
    "reboot",
    ":(){:|:&};:",
)

STDOUT_LOCK = threading.Lock()
SESSIONS_LOCK = threading.Lock()
ACTIVE_TASKS_LOCK = threading.Lock()
ACTIVE_TASK_COUNT = 0


@dataclass
class TaskSession:
    task_id: str
    workdir: Path
    model: str
    allow_shell: bool
    allowed_roots: list[Path] | None
    messages: list[dict[str, Any]]
    created_at: float
    updated_at: float
    turns: int = 1
    lock: threading.Lock = field(default_factory=threading.Lock)


TASK_SESSIONS: OrderedDict[str, TaskSession] = OrderedDict()


def log_err(msg: str) -> None:
    with STDOUT_LOCK:
        sys.stderr.write(f"[{SERVER_NAME}] {msg}\n")
        sys.stderr.flush()


def load_config() -> tuple[str, str, str]:
    api_key = os.environ.get("DEEPSEEK_API_KEY", "").strip()
    base_url = os.environ.get("DEEPSEEK_BASE_URL", "").strip()
    default_model = os.environ.get("DEEPSEEK_MODEL", "").strip()

    if SECRET_PATH.exists():
        try:
            data = json.loads(SECRET_PATH.read_text(encoding="utf-8"))
            if not api_key:
                api_key = str(data.get("api_key", "")).strip()
            if not base_url:
                base_url = str(data.get("base_url", "")).strip()
            if not default_model:
                default_model = str(data.get("model", "")).strip()
        except Exception as exc:
            log_err(f"Warning: failed to read {SECRET_PATH}: {exc}")

    if not api_key:
        raise RuntimeError(
            f"Missing DeepSeek API key. Set DEEPSEEK_API_KEY or configure {SECRET_PATH}."
        )
    return (
        api_key,
        (base_url or DEFAULT_BASE_URL).rstrip("/"),
        default_model or DEFAULT_MODEL,
    )


def call_deepseek_chat(
    *,
    api_key: str,
    base_url: str,
    model: str,
    messages: list[dict[str, Any]],
    tools: list[dict[str, Any]] | None = None,
    temperature: float = 0.1,
    max_tokens: int = 4096,
    timeout: int = 120,
) -> dict[str, Any]:
    payload: dict[str, Any] = {
        "model": model,
        "messages": messages,
        "temperature": temperature,
        "max_tokens": max_tokens,
    }
    if tools:
        payload["tools"] = tools
        payload["tool_choice"] = "auto"

    body = json.dumps(payload, ensure_ascii=False).encode("utf-8")
    url = f"{base_url}/chat/completions"

    last_err: Exception | None = None
    for attempt in range(3):
        req = urllib.request.Request(
            url,
            data=body,
            headers={
                "Authorization": f"Bearer {api_key}",
                "Content-Type": "application/json",
                "Accept": "application/json",
            },
            method="POST",
        )
        try:
            with urllib.request.urlopen(req, timeout=timeout) as resp:
                return json.loads(resp.read().decode("utf-8"))
        except urllib.error.HTTPError as exc:
            detail = exc.read().decode("utf-8", errors="replace")
            if exc.code in (429, 500, 502, 503, 504) and attempt < 2:
                time.sleep(1.5 * (attempt + 1))
                last_err = RuntimeError(f"HTTP {exc.code}: {detail}")
                continue
            raise RuntimeError(f"DeepSeek API HTTP {exc.code}: {detail}") from exc
        except Exception as exc:
            if attempt < 2:
                time.sleep(1.5 * (attempt + 1))
                last_err = exc
                continue
            raise RuntimeError(f"DeepSeek API request failed: {exc}") from exc

    raise RuntimeError(f"DeepSeek API failed after retries: {last_err}")


def resolve_path(workdir: Path, raw_path: str) -> Path:
    p = Path(raw_path).expanduser()
    if not p.is_absolute():
        return (workdir / p).resolve()
    return p.resolve()


def is_sensitive_path(target: Path) -> bool:
    try:
        resolved = target.resolve()
    except OSError:
        resolved = target

    try:
        if resolved == SECRET_PATH.resolve():
            return True
    except OSError:
        pass

    home = Path.home().resolve()
    for dname in SENSITIVE_DIR_NAMES:
        sens_dir = (home / dname).resolve()
        if resolved == sens_dir or resolved.is_relative_to(sens_dir):
            return True

    gemini_dir = (home / ".gemini").resolve()
    if resolved.is_relative_to(gemini_dir):
        lower_name = resolved.name.lower()
        if any(tok in lower_name for tok in SENSITIVE_FILENAME_TOKENS):
            return True
        if "secret" in lower_name or "token" in lower_name or "oauth" in lower_name:
            return True

    if os.name != "nt":
        for sys_secret in ("/etc/shadow", "/etc/gshadow"):
            if str(resolved) == sys_secret:
                return True

    return False


def resolve_allowed_roots(
    workdir: Path, allowed_paths: list[str] | None
) -> list[Path] | None:
    if not allowed_paths:
        return None
    roots: list[Path] = []
    for raw in allowed_paths:
        s = str(raw).strip()
        if not s:
            continue
        p = resolve_path(workdir, s)
        if not p.is_relative_to(workdir):
            raise ValueError(
                f"allowed_paths entry '{raw}' resolves outside workdir ({workdir}): {p}"
            )
        if is_sensitive_path(p):
            raise ValueError(f"allowed_paths entry '{raw}' points to a sensitive path.")
        roots.append(p)
    return roots or None


def check_write_allowed(
    target: Path, workdir: Path, allowed_roots: list[Path] | None
) -> str | None:
    if is_sensitive_path(target):
        return f"Error: write denied — '{target}' is a protected sensitive path."
    if not target.is_relative_to(workdir):
        return (
            f"Error: write denied — '{target}' is outside workdir '{workdir}'. "
            "All file modifications must stay inside workdir."
        )
    if allowed_roots is not None:
        if not any(
            target == root or target.is_relative_to(root) for root in allowed_roots
        ):
            allowed_str = ", ".join(
                str(r.relative_to(workdir)) if r != workdir else "."
                for r in allowed_roots
            )
            return (
                f"Error: write denied — '{target}' is outside allowed_paths "
                f"[{allowed_str}]."
            )
    return None


def truncate_text(text: str, limit: int = MAX_OUTPUT_CHARS) -> str:
    if len(text) <= limit:
        return text
    half = limit // 2
    omitted = len(text) - limit
    return (
        text[:half]
        + f"\n\n... [truncated {omitted} chars] ...\n\n"
        + text[-half:]
    )


def get_git_root(workdir: Path) -> Path | None:
    try:
        proc = subprocess.run(
            ["git", "rev-parse", "--show-toplevel"],
            cwd=str(workdir),
            capture_output=True,
            text=True,
            timeout=5,
        )
        if proc.returncode == 0:
            out = proc.stdout.strip()
            if out:
                return Path(out).resolve()
    except Exception:
        pass
    return None


def _parse_porcelain_path(raw: str) -> str:
    path_str = raw.strip()
    if " -> " in path_str:
        path_str = path_str.split(" -> ", 1)[1].strip()
    if len(path_str) >= 2 and path_str[0] == '"' and path_str[-1] == '"':
        path_str = path_str[1:-1]
    return path_str


def snapshot_git_state(git_root: Path) -> dict[str, tuple[str, int, int]]:
    state: dict[str, tuple[str, int, int]] = {}
    try:
        proc = subprocess.run(
            ["git", "-c", "core.quotepath=false", "status", "--porcelain=v1", "-uall"],
            cwd=str(git_root),
            capture_output=True,
            text=True,
            timeout=10,
        )
        if proc.returncode != 0:
            return state
        for line in proc.stdout.splitlines():
            if len(line) < 4:
                continue
            xy = line[:2]
            rel_path = _parse_porcelain_path(line[3:])
            if not rel_path:
                continue
            abs_p = (git_root / rel_path).resolve()
            try:
                st = abs_p.stat()
                sig = (xy, st.st_mtime_ns, st.st_size)
            except OSError:
                sig = (xy, -1, -1)
            state[str(abs_p)] = sig
    except Exception:
        pass
    return state


def diff_git_snapshots(
    before: dict[str, tuple[str, int, int]],
    after: dict[str, tuple[str, int, int]],
) -> list[str]:
    changed: list[str] = []
    for abs_path, sig in after.items():
        if before.get(abs_path) != sig:
            changed.append(abs_path)
    return sorted(changed)


def build_worker_tools(allow_shell: bool) -> list[dict[str, Any]]:
    tools: list[dict[str, Any]] = [
        {
            "type": "function",
            "function": {
                "name": "list_dir",
                "description": "List files and subdirectories in a directory.",
                "parameters": {
                    "type": "object",
                    "properties": {
                        "path": {
                            "type": "string",
                            "description": "Directory path (relative to workdir or absolute). Default '.'.",
                        },
                        "max_entries": {
                            "type": "integer",
                            "description": "Max entries to return (default 200).",
                        },
                    },
                },
            },
        },
        {
            "type": "function",
            "function": {
                "name": "search_files",
                "description": "Search for a regex or text pattern across files in a directory.",
                "parameters": {
                    "type": "object",
                    "properties": {
                        "pattern": {
                            "type": "string",
                            "description": "Regex or literal substring to search for.",
                        },
                        "path": {
                            "type": "string",
                            "description": "Directory or file path to search in (default '.').",
                        },
                        "file_glob": {
                            "type": "string",
                            "description": "Optional filename glob filter, e.g. '*.py' or '*.ts'.",
                        },
                    },
                    "required": ["pattern"],
                },
            },
        },
        {
            "type": "function",
            "function": {
                "name": "read_file",
                "description": "Read lines from a UTF-8 text file with 1-based line numbers.",
                "parameters": {
                    "type": "object",
                    "properties": {
                        "path": {
                            "type": "string",
                            "description": "File path (relative to workdir or absolute).",
                        },
                        "start_line": {
                            "type": "integer",
                            "description": "1-based start line (default 1).",
                        },
                        "end_line": {
                            "type": "integer",
                            "description": "1-based inclusive end line (default 300).",
                        },
                    },
                    "required": ["path"],
                },
            },
        },
        {
            "type": "function",
            "function": {
                "name": "write_file",
                "description": (
                    "Create or overwrite a file with full text content inside workdir "
                    "(and within allowed_paths if specified). Creates parent directories automatically."
                ),
                "parameters": {
                    "type": "object",
                    "properties": {
                        "path": {
                            "type": "string",
                            "description": "File path (relative to workdir or absolute within allowed scope).",
                        },
                        "content": {
                            "type": "string",
                            "description": "Complete text content to write.",
                        },
                    },
                    "required": ["path", "content"],
                },
            },
        },
        {
            "type": "function",
            "function": {
                "name": "edit_file",
                "description": (
                    "Replace an exact string in an existing file inside workdir "
                    "(and within allowed_paths if specified). Read the file first for exact match."
                ),
                "parameters": {
                    "type": "object",
                    "properties": {
                        "path": {
                            "type": "string",
                            "description": "File path (relative to workdir or absolute within allowed scope).",
                        },
                        "old_text": {
                            "type": "string",
                            "description": "Exact existing text to find.",
                        },
                        "new_text": {
                            "type": "string",
                            "description": "Replacement text.",
                        },
                        "replace_all": {
                            "type": "boolean",
                            "description": "Replace all occurrences if true; otherwise old_text must appear uniquely.",
                        },
                    },
                    "required": ["path", "old_text", "new_text"],
                },
            },
        },
    ]

    if allow_shell:
        shell_desc = (
            "Execute a non-interactive PowerShell command in workdir (for tests, linters, builds, git diff/status)."
            if os.name == "nt"
            else "Execute a non-interactive bash command in workdir (for tests, linters, builds, git diff/status)."
        )
        tools.append(
            {
                "type": "function",
                "function": {
                    "name": "run_shell",
                    "description": shell_desc,
                    "parameters": {
                        "type": "object",
                        "properties": {
                            "command": {
                                "type": "string",
                                "description": "Shell command to execute.",
                            },
                            "timeout_sec": {
                                "type": "integer",
                                "description": "Timeout in seconds (default 60, max 180).",
                            },
                        },
                        "required": ["command"],
                    },
                },
            }
        )
    return tools


def _sanitized_shell_env() -> dict[str, str]:
    env = os.environ.copy()
    env.pop("DEEPSEEK_API_KEY", None)
    return env


def run_worker_tool(
    name: str,
    args: dict[str, Any],
    workdir: Path,
    allow_shell: bool,
    touched_files: set[str],
    allowed_roots: list[Path] | None = None,
) -> str:
    try:
        if name == "list_dir":
            target = resolve_path(workdir, str(args.get("path", ".")))
            if is_sensitive_path(target):
                return f"Error: access denied — '{target}' is a protected sensitive path."
            max_entries = max(1, min(int(args.get("max_entries", 200)), 500))
            if not target.exists():
                return f"Error: directory does not exist: {target}"
            if not target.is_dir():
                return f"Error: not a directory: {target}"
            entries = sorted(
                (p for p in target.iterdir() if not is_sensitive_path(p)),
                key=lambda p: (not p.is_dir(), p.name.lower()),
            )
            lines = [f"Directory: {target}"]
            for entry in entries[:max_entries]:
                suffix = "/" if entry.is_dir() else f" ({entry.stat().st_size} bytes)"
                lines.append(f"  {entry.name}{suffix}")
            if len(entries) > max_entries:
                lines.append(f"  ... ({len(entries) - max_entries} more entries)")
            return "\n".join(lines)

        if name == "search_files":
            pattern_str = str(args["pattern"])
            target = resolve_path(workdir, str(args.get("path", ".")))
            if is_sensitive_path(target):
                return f"Error: access denied — '{target}' is a protected sensitive path."
            file_glob = args.get("file_glob")
            if not target.exists():
                return f"Error: search path does not exist: {target}"
            try:
                regex = re.compile(pattern_str)
            except re.error:
                regex = re.compile(re.escape(pattern_str))

            matches: list[str] = []
            files_to_scan = [target] if target.is_file() else []
            if target.is_dir():
                for root, dirs, files in os.walk(target):
                    root_path = Path(root)
                    dirs[:] = [
                        d
                        for d in dirs
                        if d not in SKIP_DIRS and not is_sensitive_path(root_path / d)
                    ]
                    for fname in sorted(files):
                        if file_glob and not fnmatch.fnmatch(fname, str(file_glob)):
                            continue
                        cand = root_path / fname
                        if is_sensitive_path(cand):
                            continue
                        files_to_scan.append(cand)

            for fpath in files_to_scan:
                try:
                    if fpath.stat().st_size > 1_500_000:
                        continue
                    text = fpath.read_text(encoding="utf-8")
                except (UnicodeDecodeError, OSError):
                    continue
                rel = (
                    str(fpath.relative_to(workdir))
                    if fpath.is_relative_to(workdir)
                    else str(fpath)
                )
                for idx, line in enumerate(text.splitlines(), start=1):
                    if regex.search(line):
                        matches.append(f"{rel}:{idx}: {line[:240]}")
                        if len(matches) >= 150:
                            matches.append("... (match limit 150 reached)")
                            return "\n".join(matches)
            return "\n".join(matches) if matches else "No matches found."

        if name == "read_file":
            target = resolve_path(workdir, str(args["path"]))
            if is_sensitive_path(target):
                return f"Error: read denied — '{target}' is a protected sensitive path."
            if not target.exists():
                return f"Error: file does not exist: {target}"
            if not target.is_file():
                return f"Error: not a file: {target}"
            text = target.read_text(encoding="utf-8", errors="replace")
            all_lines = text.splitlines()
            total = len(all_lines)
            start = max(1, int(args.get("start_line", 1)))
            end = min(total, max(start, int(args.get("end_line", start + 299))))
            numbered = [
                f"{line_no}: {all_lines[line_no - 1]}"
                for line_no in range(start, end + 1)
            ]
            header = f"File: {target} (lines {start}-{end} of {total})"
            return truncate_text(header + "\n" + "\n".join(numbered))

        if name == "write_file":
            target = resolve_path(workdir, str(args["path"]))
            denied = check_write_allowed(target, workdir, allowed_roots)
            if denied:
                return denied
            content = str(args["content"])
            target.parent.mkdir(parents=True, exist_ok=True)
            target.write_text(content, encoding="utf-8")
            touched_files.add(str(target))
            return (
                f"Successfully wrote {len(content)} chars "
                f"({len(content.splitlines())} lines) to {target}"
            )

        if name == "edit_file":
            target = resolve_path(workdir, str(args["path"]))
            denied = check_write_allowed(target, workdir, allowed_roots)
            if denied:
                return denied
            if not target.exists():
                return f"Error: file does not exist: {target}"
            old_text = str(args["old_text"])
            new_text = str(args["new_text"])
            replace_all = bool(args.get("replace_all", False))
            if not old_text:
                return "Error: old_text must not be empty."
            content = target.read_text(encoding="utf-8")
            count = content.count(old_text)
            if count == 0:
                return (
                    f"Error: old_text not found in {target}. "
                    "Call read_file first to check exact indentation and lines."
                )
            if count > 1 and not replace_all:
                return (
                    f"Error: old_text appears {count} times in {target}. "
                    "Include more surrounding lines in old_text or set replace_all=true."
                )
            updated = (
                content.replace(old_text, new_text)
                if replace_all
                else content.replace(old_text, new_text, 1)
            )
            target.write_text(updated, encoding="utf-8")
            touched_files.add(str(target))
            replaced = count if replace_all else 1
            return f"Successfully replaced {replaced} occurrence(s) in {target}"

        if name == "run_shell":
            if not allow_shell:
                return "Error: shell execution is disabled for this task."
            cmd = str(args["command"])
            timeout_sec = max(1, min(int(args.get("timeout_sec", 60)), 180))
            lower_cmd = cmd.lower()
            if any(tok in lower_cmd for tok in FORBIDDEN_SHELL_TOKENS):
                return "Error: command blocked by safety guard."
            if os.name == "nt":
                argv = ["powershell", "-NoProfile", "-Command", cmd]
            else:
                argv = ["bash", "-lc", cmd]
            proc = subprocess.run(
                argv,
                cwd=str(workdir),
                env=_sanitized_shell_env(),
                capture_output=True,
                text=True,
                timeout=timeout_sec,
            )
            out = (
                f"Exit code: {proc.returncode}\n"
                f"--- stdout ---\n{proc.stdout}\n"
                f"--- stderr ---\n{proc.stderr}"
            )
            return truncate_text(out)

        return f"Error: unknown tool '{name}'"
    except subprocess.TimeoutExpired:
        return "Error: command timed out."
    except Exception as exc:
        return f"Error running {name}: {exc}"


def _format_rel(path_str: str, workdir: Path) -> str:
    p = Path(path_str)
    try:
        return str(p.relative_to(workdir))
    except ValueError:
        return path_str


def _cache_session(session: TaskSession) -> None:
    with SESSIONS_LOCK:
        TASK_SESSIONS[session.task_id] = session
        TASK_SESSIONS.move_to_end(session.task_id)
        while len(TASK_SESSIONS) > MAX_CACHED_SESSIONS:
            TASK_SESSIONS.popitem(last=False)


def _get_session(task_id: str) -> TaskSession | None:
    with SESSIONS_LOCK:
        sess = TASK_SESSIONS.get(task_id)
        if sess is not None:
            TASK_SESSIONS.move_to_end(task_id)
        return sess


def execute_delegated_task(arguments: dict[str, Any]) -> str:
    global ACTIVE_TASK_COUNT

    api_key, base_url, configured_model = load_config()
    task = str(arguments.get("task", "")).strip()
    if not task:
        raise ValueError("'task' is required and must not be empty.")

    resume_id = str(arguments.get("resume_task_id") or "").strip()
    existing_session: TaskSession | None = None

    if resume_id:
        existing_session = _get_session(resume_id)
        if existing_session is None:
            raise ValueError(
                f"Unknown or expired resume_task_id '{resume_id}'. "
                "Omit resume_task_id to start a fresh task."
            )
        if not existing_session.lock.acquire(blocking=False):
            raise RuntimeError(
                f"Task session '{resume_id}' is currently running. Wait for it to finish before resuming."
            )

    try:
        if existing_session is not None:
            raw_workdir = str(arguments.get("workdir") or "").strip()
            if raw_workdir:
                req_workdir = Path(raw_workdir).expanduser().resolve()
                if req_workdir != existing_session.workdir:
                    raise ValueError(
                        f"workdir mismatch on resume_task_id '{resume_id}': "
                        f"expected '{existing_session.workdir}', got '{req_workdir}'."
                    )
            workdir = existing_session.workdir
            allow_shell = bool(
                arguments.get("allow_shell", existing_session.allow_shell)
            )
            if "allowed_paths" in arguments and arguments["allowed_paths"] is not None:
                allowed_roots = resolve_allowed_roots(
                    workdir, list(arguments["allowed_paths"])
                )
            else:
                allowed_roots = existing_session.allowed_roots
            model = str(arguments.get("model") or existing_session.model).strip()
            task_id = existing_session.task_id
            messages = list(existing_session.messages)
            turn_number = existing_session.turns + 1
        else:
            raw_workdir = str(arguments.get("workdir", os.getcwd())).strip() or os.getcwd()
            workdir = Path(raw_workdir).expanduser().resolve()
            if not workdir.exists() or not workdir.is_dir():
                raise ValueError(
                    f"workdir does not exist or is not a directory: {workdir}"
                )
            allow_shell = bool(arguments.get("allow_shell", True))
            raw_allowed = arguments.get("allowed_paths")
            allowed_roots = resolve_allowed_roots(
                workdir, list(raw_allowed) if raw_allowed else None
            )
            model = str(arguments.get("model") or configured_model).strip()
            task_id = f"t-{uuid.uuid4().hex[:8]}"
            turn_number = 1

        max_steps = max(1, min(int(arguments.get("max_steps", 25)), 50))
        context_files = arguments.get("context_files") or []

        preloaded_snippets: list[str] = []
        for cf in context_files[:10]:
            cf_path = resolve_path(workdir, str(cf))
            if is_sensitive_path(cf_path):
                continue
            if cf_path.exists() and cf_path.is_file():
                try:
                    snippet = run_worker_tool(
                        "read_file",
                        {"path": str(cf_path), "start_line": 1, "end_line": 250},
                        workdir,
                        allow_shell,
                        set(),
                        allowed_roots,
                    )
                    preloaded_snippets.append(snippet)
                except Exception:
                    pass

        scope_rule = ""
        if allowed_roots is not None:
            rel_allowed = ", ".join(
                str(r.relative_to(workdir)) if r != workdir else "."
                for r in allowed_roots
            )
            scope_rule = (
                f"\n- **Strict Write Scope**: You may ONLY create/modify files inside: "
                f"{rel_allowed}. Do not modify any files outside these paths (including via shell)."
            )

        if existing_session is None:
            system_prompt = (
                "You are DeepSeek Executor, a fast, precise software engineering execution agent "
                "working under a Lead Architect (Orchestrator).\n"
                f"Working directory: {workdir}{scope_rule}\n\n"
                "Operating rules:\n"
                "1. Execute the delegated task faithfully, accurately, and completely.\n"
                "2. Inspect existing files before modifying them so you match project conventions and exact whitespace.\n"
                "3. Prefer targeted edits (`edit_file`) for existing files and `write_file` for new files.\n"
                "4. All file writes MUST remain strictly within workdir (and allowed_paths if specified).\n"
                "5. When appropriate and shell is enabled, run verification commands (tests, syntax checks, linters) "
                "and fix any issues you introduced.\n"
                "6. Do NOT ask interactive questions; if an ambiguity blocks you, report it clearly in your final summary.\n"
                "7. Keep your final response concise: state what files you created/modified, what verification you ran, "
                "and any important caveats for the Orchestrator."
            )
            user_content = f"## Delegated Task\n{task}"
            if preloaded_snippets:
                user_content += "\n\n## Preloaded Context Files\n" + "\n\n".join(
                    preloaded_snippets
                )
            messages = [
                {"role": "system", "content": system_prompt},
                {"role": "user", "content": user_content},
            ]
        else:
            followup = f"## Follow-up / Rework Instruction (Turn {turn_number})\n{task}"
            if scope_rule:
                followup += f"\n{scope_rule}"
            if preloaded_snippets:
                followup += "\n\n## Additional Preloaded Context Files\n" + "\n\n".join(
                    preloaded_snippets
                )
            messages.append({"role": "user", "content": followup})

        tools = build_worker_tools(allow_shell)
        touched_files: set[str] = set()
        total_prompt_tokens = 0
        total_completion_tokens = 0
        steps_used = 0
        started_at = time.time()

        git_root = get_git_root(workdir)
        before_git = snapshot_git_state(git_root) if git_root else {}

        with ACTIVE_TASKS_LOCK:
            ACTIVE_TASK_COUNT += 1
            concurrent_siblings = ACTIVE_TASK_COUNT > 1

        final_summary = ""
        status = "max_steps_reached"

        try:
            for step in range(1, max_steps + 1):
                steps_used = step
                resp = call_deepseek_chat(
                    api_key=api_key,
                    base_url=base_url,
                    model=model,
                    messages=messages,
                    tools=tools,
                )
                usage = resp.get("usage") or {}
                total_prompt_tokens += int(usage.get("prompt_tokens", 0))
                total_completion_tokens += int(usage.get("completion_tokens", 0))

                choice = (resp.get("choices") or [{}])[0]
                msg = choice.get("message") or {}
                tool_calls = msg.get("tool_calls") or []

                assistant_msg: dict[str, Any] = {
                    "role": "assistant",
                    "content": msg.get("content") or "",
                }
                if "reasoning_content" in msg and msg["reasoning_content"] is not None:
                    assistant_msg["reasoning_content"] = msg["reasoning_content"]
                if tool_calls:
                    assistant_msg["tool_calls"] = tool_calls
                messages.append(assistant_msg)

                if not tool_calls:
                    final_summary = (msg.get("content") or "").strip()
                    if not final_summary and msg.get("reasoning_content"):
                        final_summary = str(msg["reasoning_content"]).strip()
                    status = "completed"
                    break

                for tc in tool_calls:
                    tc_id = tc.get("id", "")
                    fn = tc.get("function") or {}
                    fn_name = fn.get("name", "")
                    raw_args = fn.get("arguments") or "{}"
                    try:
                        parsed_args = (
                            json.loads(raw_args)
                            if isinstance(raw_args, str)
                            else raw_args
                        )
                        if not isinstance(parsed_args, dict):
                            parsed_args = {}
                    except json.JSONDecodeError as exc:
                        tool_output = f"Error: invalid JSON arguments ({exc}): {raw_args}"
                    else:
                        tool_output = run_worker_tool(
                            fn_name,
                            parsed_args,
                            workdir,
                            allow_shell,
                            touched_files,
                            allowed_roots,
                        )

                    messages.append(
                        {
                            "role": "tool",
                            "tool_call_id": tc_id,
                            "content": tool_output,
                        }
                    )
        finally:
            with ACTIVE_TASKS_LOCK:
                if ACTIVE_TASK_COUNT > 1:
                    concurrent_siblings = True
                ACTIVE_TASK_COUNT = max(0, ACTIVE_TASK_COUNT - 1)

        after_git = snapshot_git_state(git_root) if git_root else {}
        git_changed = diff_git_snapshots(before_git, after_git) if git_root else []

        now = time.time()
        elapsed = round(now - started_at, 2)

        if existing_session is not None:
            existing_session.messages = messages
            existing_session.model = model
            existing_session.allow_shell = allow_shell
            existing_session.allowed_roots = allowed_roots
            existing_session.turns = turn_number
            existing_session.updated_at = now
            _cache_session(existing_session)
        else:
            _cache_session(
                TaskSession(
                    task_id=task_id,
                    workdir=workdir,
                    model=model,
                    allow_shell=allow_shell,
                    allowed_roots=allowed_roots,
                    messages=messages,
                    created_at=started_at,
                    updated_at=now,
                    turns=1,
                )
            )

        if not final_summary:
            final_summary = (
                "Worker reached max_steps before producing a final text summary. "
                f"You can pass `resume_task_id: \"{task_id}\"` to continue from this state."
            )

        touched_list = sorted(touched_files)
        touched_md = (
            "\n".join(f"- `{_format_rel(p, workdir)}`" for p in touched_list)
            if touched_list
            else "- (none)"
        )

        report_lines = [
            "### DeepSeek Executor Report",
            f"- **Task ID**: `{task_id}` (turn {turn_number}; pass `resume_task_id` to continue/rework)",
            f"- **Model**: `{model}`",
            f"- **Status**: `{status}` ({steps_used} step(s), {elapsed}s)",
            f"- **Tokens**: {total_prompt_tokens} input / {total_completion_tokens} output",
        ]
        if allowed_roots is not None:
            allowed_disp = ", ".join(
                f"`{_format_rel(str(r), workdir) or '.'}`" for r in allowed_roots
            )
            report_lines.append(f"- **Allowed Paths**: {allowed_disp}")

        report_lines.append(f"- **Files Written/Edited (Direct)**:\n{touched_md}")

        if git_root is not None:
            git_md = (
                "\n".join(f"- `{_format_rel(p, workdir)}`" for p in git_changed)
                if git_changed
                else "- (no git delta)"
            )
            report_lines.append(f"- **Git Changed Files (Delta)**:\n{git_md}")

            if allowed_roots is not None:
                violations = [
                    p
                    for p in git_changed
                    if not any(
                        Path(p) == r or Path(p).is_relative_to(r)
                        for r in allowed_roots
                    )
                ]
                if violations:
                    v_list = ", ".join(f"`{_format_rel(p, workdir)}`" for p in violations)
                    note = (
                        " (note: another parallel task was active in this repo)"
                        if concurrent_siblings
                        else ""
                    )
                    report_lines.append(
                        f"- **Scope Audit**: ⚠️ `[SCOPE VIOLATION]` out-of-scope git changes detected: {v_list}{note}"
                    )
                else:
                    report_lines.append("- **Scope Audit**: PASS")

        report_lines.append(f"\n### Worker Summary\n{final_summary}")
        return "\n".join(report_lines)
    finally:
        if existing_session is not None:
            existing_session.lock.release()


def execute_quick_ask(arguments: dict[str, Any]) -> str:
    api_key, base_url, configured_model = load_config()
    prompt = str(arguments.get("prompt", "")).strip()
    if not prompt:
        raise ValueError("'prompt' is required.")
    system = str(
        arguments.get(
            "system",
            "You are DeepSeek V4.1 Flash, a fast, accurate engineering assistant.",
        )
    ).strip()
    model = str(arguments.get("model") or configured_model).strip()

    started_at = time.time()
    resp = call_deepseek_chat(
        api_key=api_key,
        base_url=base_url,
        model=model,
        messages=[
            {"role": "system", "content": system},
            {"role": "user", "content": prompt},
        ],
        tools=None,
    )
    elapsed = round(time.time() - started_at, 2)
    usage = resp.get("usage") or {}
    msg = (resp.get("choices") or [{}])[0].get("message") or {}
    text = (msg.get("content") or "").strip() or str(msg.get("reasoning_content") or "").strip()
    return (
        f"*(Model: `{model}`, {elapsed}s, "
        f"{usage.get('prompt_tokens', 0)} in / {usage.get('completion_tokens', 0)} out)*\n\n"
        f"{text}"
    )


MCP_TOOLS: list[dict[str, Any]] = [
    {
        "name": "deepseek_execute_task",
        "description": (
            "Delegate coding, codebase search, file creation/editing, refactoring, unit test writing, "
            "and shell verification tasks to DeepSeek V4.1 Flash (deepseek-flash). "
            "Runs an autonomous multi-step tool loop in `workdir` (supporting parallel calls, "
            "write sandboxing via `allowed_paths`, Git change delta tracking, and stateful rework via `resume_task_id`). "
            "Use this as your primary execution worker so the Orchestrator saves quota and stays focused on planning and review."
        ),
        "inputSchema": {
            "type": "object",
            "properties": {
                "task": {
                    "type": "string",
                    "description": (
                        "Clear, concrete implementation or rework instructions for the DeepSeek worker, "
                        "including target file paths, expected behavior, edge cases, and verification commands."
                    ),
                },
                "workdir": {
                    "type": "string",
                    "description": "Absolute path to the project/workspace directory where the worker will operate.",
                },
                "allowed_paths": {
                    "type": "array",
                    "items": {"type": "string"},
                    "description": (
                        "Optional list of relative or absolute paths inside workdir restricting where "
                        "the worker is allowed to write/edit files (also audited against Git status)."
                    ),
                },
                "context_files": {
                    "type": "array",
                    "items": {"type": "string"},
                    "description": "Optional list of key file paths (relative to workdir or absolute) to preload for the worker.",
                },
                "resume_task_id": {
                    "type": "string",
                    "description": (
                        "Optional Task ID returned by a previous `deepseek_execute_task` call to resume "
                        "that exact worker conversation for rework/follow-up without losing context."
                    ),
                },
                "allow_shell": {
                    "type": "boolean",
                    "description": "Allow the worker to execute shell commands (tests, linters, builds). Defaults to true.",
                },
                "max_steps": {
                    "type": "integer",
                    "description": "Maximum internal tool-call steps (1-50, default 25).",
                },
                "model": {
                    "type": "string",
                    "description": (
                        "DeepSeek model ID. Defaults to 'deepseek-flash' (DeepSeek V4.1 Flash); "
                        "can also be set to 'deepseek-v4-pro' or a reasoning model for extra-hard subtasks."
                    ),
                },
            },
            "required": ["task", "workdir"],
        },
    },
    {
        "name": "deepseek_quick_ask",
        "description": (
            "Send a single fast text-generation request to DeepSeek V4.1 Flash (deepseek-flash) without filesystem tools. "
            "Ideal for generating boilerplate, transforming data/JSON/SQL, or drafting docs/tests from inline text."
        ),
        "inputSchema": {
            "type": "object",
            "properties": {
                "prompt": {
                    "type": "string",
                    "description": "Prompt text to send to DeepSeek.",
                },
                "system": {
                    "type": "string",
                    "description": "Optional system instruction.",
                },
                "model": {
                    "type": "string",
                    "description": "DeepSeek model ID (defaults to 'deepseek-flash').",
                },
            },
            "required": ["prompt"],
        },
    },
]


def send_jsonrpc(obj: dict[str, Any]) -> None:
    line = json.dumps(obj, ensure_ascii=False)
    with STDOUT_LOCK:
        sys.stdout.write(line + "\n")
        sys.stdout.flush()


def _handle_tool_call(req_id: Any, params: dict[str, Any]) -> None:
    tool_name = params.get("name", "")
    tool_args = params.get("arguments") or {}
    try:
        if tool_name == "deepseek_execute_task":
            output = execute_delegated_task(tool_args)
        elif tool_name == "deepseek_quick_ask":
            output = execute_quick_ask(tool_args)
        else:
            raise ValueError(f"Unknown tool: {tool_name}")
        send_jsonrpc(
            {
                "jsonrpc": "2.0",
                "id": req_id,
                "result": {
                    "content": [{"type": "text", "text": output}],
                    "isError": False,
                },
            }
        )
    except Exception as tool_exc:
        err_text = (
            f"DeepSeek Executor Error: {tool_exc}\n{traceback.format_exc(limit=3)}"
        )
        send_jsonrpc(
            {
                "jsonrpc": "2.0",
                "id": req_id,
                "result": {
                    "content": [{"type": "text", "text": err_text}],
                    "isError": True,
                },
            }
        )


def handle_request(
    msg: dict[str, Any], executor: ThreadPoolExecutor | None = None
) -> None:
    method = msg.get("method", "")
    req_id = msg.get("id")
    params = msg.get("params") or {}

    # Notifications have no 'id' and expect no response.
    if req_id is None:
        return

    try:
        if method == "initialize":
            client_proto = str(params.get("protocolVersion") or "2025-03-26")
            if not client_proto.startswith("202"):
                client_proto = "2025-03-26"
            send_jsonrpc(
                {
                    "jsonrpc": "2.0",
                    "id": req_id,
                    "result": {
                        "protocolVersion": client_proto,
                        "capabilities": {"tools": {}},
                        "serverInfo": {
                            "name": SERVER_NAME,
                            "version": SERVER_VERSION,
                        },
                    },
                }
            )
            return

        if method == "ping":
            send_jsonrpc({"jsonrpc": "2.0", "id": req_id, "result": {}})
            return

        if method == "tools/list":
            send_jsonrpc(
                {"jsonrpc": "2.0", "id": req_id, "result": {"tools": MCP_TOOLS}}
            )
            return

        if method == "tools/call":
            if executor is not None:
                executor.submit(_handle_tool_call, req_id, params)
            else:
                _handle_tool_call(req_id, params)
            return

        if method == "resources/list":
            send_jsonrpc({"jsonrpc": "2.0", "id": req_id, "result": {"resources": []}})
            return

        if method == "prompts/list":
            send_jsonrpc({"jsonrpc": "2.0", "id": req_id, "result": {"prompts": []}})
            return

        send_jsonrpc(
            {
                "jsonrpc": "2.0",
                "id": req_id,
                "error": {"code": -32601, "message": f"Method not found: {method}"},
            }
        )
    except Exception as exc:
        log_err(f"Unhandled error in {method}: {exc}")
        send_jsonrpc(
            {
                "jsonrpc": "2.0",
                "id": req_id,
                "error": {"code": -32603, "message": str(exc)},
            }
        )


def main() -> None:
    try:
        max_workers = max(
            1,
            min(
                int(os.environ.get("DEEPSEEK_MAX_CONCURRENCY", DEFAULT_MAX_CONCURRENCY)),
                32,
            ),
        )
    except ValueError:
        max_workers = DEFAULT_MAX_CONCURRENCY

    with ThreadPoolExecutor(
        max_workers=max_workers, thread_name_prefix="dsk-worker"
    ) as executor:
        for raw_line in sys.stdin:
            line = raw_line.strip()
            if not line:
                continue
            # Gracefully skip accidental Content-Length headers if any legacy client sends them
            if line.lower().startswith("content-length:"):
                continue
            try:
                msg = json.loads(line)
            except json.JSONDecodeError as exc:
                log_err(f"Invalid JSON input: {exc}")
                continue
            if isinstance(msg, dict):
                handle_request(msg, executor=executor)


if __name__ == "__main__":
    main()
