#!/usr/bin/env python3
"""Claude Code 终端标签标题兜底 hook。

Winc 终端标签优先显示程序设置的 OSC 0/2 标题（手动命名优先于标题）。
Claude 正常会话会自动生成 AI 标题并写入 OSC；但以下情况只显示 `Claude Code`：
- `/goal` 会话（不触发 AI 标题生成）；
- AI 标题生成失败或缺失；
- 只有 derived 会话名（如 `aisam-66`）的旧会话被恢复。

本 hook 在 SessionStart / UserPromptSubmit 时通过 `sessionTitle`（等价 `/rename`）
把标题设为会话名；已有 AI/自定义标题或普通新会话首轮不干预，保留 AI 标题生成。
"""

import json
import os
import sys
from pathlib import Path

MAX_TITLE = 120
SCAN_LIMIT = 4 * 1024 * 1024


def clean_title(text):
    if not isinstance(text, str):
        return ""
    out = "".join(ch if ch >= " " and ch != "\x7f" else " " for ch in text)
    return " ".join(out.split())[:MAX_TITLE].strip()


def config_root():
    env = os.environ.get("CLAUDE_CONFIG_DIR")
    if env:
        return Path(env)
    return Path(os.environ.get("HOME") or str(Path.home())) / ".claude"


def find_session_name(session_id, root):
    if not session_id:
        return ""
    best = ""
    best_mtime = -1.0
    for path in (root / "sessions").glob("*.json"):
        try:
            doc = json.loads(path.read_text(encoding="utf-8"))
            if not isinstance(doc, dict) or doc.get("sessionId") != session_id:
                continue
            name = clean_title(doc.get("name"))
            if not name:
                continue
            mtime = path.stat().st_mtime
        except Exception:
            continue
        if mtime >= best_mtime:
            best, best_mtime = name, mtime
    return best


def transcript_state(path):
    """返回 (是否有 assistant 回复, 是否已有 ai-title/custom-title)。"""
    if not path or not os.path.isfile(path):
        return False, False
    has_assistant = False
    has_title = False
    consumed = 0
    try:
        with open(path, "rb") as fh:
            while consumed < SCAN_LIMIT:
                raw = fh.readline()
                if not raw:
                    break
                consumed += len(raw)
                maybe_title = not has_title and (
                    b'"ai-title"' in raw or b'"custom-title"' in raw
                )
                maybe_assistant = not has_assistant and b"assistant" in raw
                if not maybe_title and not maybe_assistant:
                    continue
                try:
                    rec = json.loads(raw)
                except Exception:
                    continue
                if not isinstance(rec, dict):
                    continue
                kind = rec.get("type")
                if kind in ("ai-title", "custom-title"):
                    has_title = True
                elif kind == "assistant":
                    has_assistant = True
                if has_assistant and has_title:
                    break
    except Exception:
        return has_assistant, has_title
    return has_assistant, has_title


def emit(event, title):
    print(
        json.dumps(
            {"hookSpecificOutput": {"hookEventName": event, "sessionTitle": title}},
            ensure_ascii=False,
        )
    )


def resolve_title(data):
    session_id = data.get("session_id") or ""
    cwd = data.get("cwd") or ""
    title = find_session_name(session_id, config_root())
    if not title and cwd:
        title = clean_title(Path(cwd).name)
    return title


def handle(data):
    event = data.get("hook_event_name") or ""
    if event not in ("SessionStart", "UserPromptSubmit"):
        return
    # 已有自定义标题（/rename、--name、上一次 hook 设置）时不覆盖。
    if clean_title(data.get("session_title")):
        return
    transcript = data.get("transcript_path") or ""
    has_assistant, has_title = transcript_state(transcript)
    if has_title:
        return

    if event == "SessionStart":
        if data.get("source") not in ("resume", "fork"):
            return
        if not has_assistant:
            return
        title = resolve_title(data)
        if title:
            emit(event, title)
        return

    prompt = (data.get("prompt") or "").lstrip()
    # 用户显式重命名时不抢先设置，避免与 /rename 竞争。
    if prompt == "/rename" or prompt.startswith("/rename ") or prompt.startswith(
        "/rename\t"
    ):
        return
    is_goal = prompt == "/goal" or (
        prompt.startswith("/goal") and prompt[5:6].isspace()
    )
    # 普通新会话首轮交给 Claude 生成 AI 标题；/goal 首轮即兜底，
    # 其余会话在已有 assistant 回复但仍无标题时兜底（AI 标题生成失败）。
    if not is_goal and not has_assistant:
        return
    title = resolve_title(data)
    if title:
        emit(event, title)


def main():
    try:
        data = json.load(sys.stdin)
    except Exception:
        return
    if isinstance(data, dict):
        handle(data)


if __name__ == "__main__":
    try:
        main()
    except Exception:
        pass
