#!/usr/bin/env python3
"""Enable context-mode PostToolUse replacement for Codex.

Codex 0.180 replaces a completed tool result when a PostToolUse hook returns
``{"decision":"block","reason":...}``.  context-mode's upstream Codex adapter
currently drops its computed ``replace`` result because it only knows Claude's
``updatedToolOutput`` shape.  This patch keeps the upstream minified names but:

1. lets the Codex adapter enter the replace path; and
2. encodes ``replace`` as Codex's ``decision:"block"`` + ``reason``.

The patch is idempotent and is applied after each context-mode plugin install
or update by magpie-install.
"""

from __future__ import annotations

import os
import re
import sys
import tempfile
from pathlib import Path

MARKER = "/*magpie:codex-posttooluse-replace*/"
GATE_OLD = '!we(t)||e.ctxTools===!1)return N;'
GATE_NEW = '(!we(t)&&t.id!=="codex")||e.ctxTools===!1)return N;'


def _atomic_write(path: Path, text: str) -> None:
    fd, tmp_name = tempfile.mkstemp(prefix=f".{path.name}.", dir=path.parent)
    tmp = Path(tmp_name)
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as handle:
            handle.write(text)
        os.chmod(tmp, path.stat().st_mode)
        os.replace(tmp, path)
    finally:
        if tmp.exists():
            tmp.unlink()


def _codex_encoder(text: str) -> tuple[re.Match[str], str]:
    adapter = text.find('id:"codex"')
    if adapter < 0:
        raise ValueError("codex adapter not found")

    field = text.find("encode:", adapter)
    if field < 0 or field - adapter > 2000:
        raise ValueError("codex encoder field not found")

    match = re.match(r"encode:([A-Za-z_$][A-Za-z0-9_$]*)", text[field:])
    if match is None:
        raise ValueError("codex encoder name not found")
    name = match.group(1)

    pattern = re.compile(
        r"function "
        + re.escape(name)
        + r"\(([A-Za-z_$][A-Za-z0-9_$]*),([A-Za-z_$][A-Za-z0-9_$]*),"
        r"([A-Za-z_$][A-Za-z0-9_$]*)\)\{return \1\.event===([A-Za-z_$][A-Za-z0-9_$]*)"
        r"\?([A-Za-z_$][A-Za-z0-9_$]*):([A-Za-z_$][A-Za-z0-9_$]*)\(\1,\2,!1\)\}"
    )
    body = pattern.search(text)
    if body is None:
        raise ValueError(f"codex encoder body not matched: {name}")
    return body, name


def main() -> int:
    if len(sys.argv) != 2:
        print(f"usage: {sys.argv[0]} <path/to/hook.mjs>", file=sys.stderr)
        return 2

    path = Path(sys.argv[1])
    if not path.is_file():
        print(f"context-mode codex patch: missing hook file: {path}", file=sys.stderr)
        return 1

    text = path.read_text(encoding="utf-8")
    if MARKER in text:
        return 0

    if GATE_NEW not in text:
        if GATE_OLD not in text:
            print(
                f"context-mode codex patch: replace gate not found in {path}",
                file=sys.stderr,
            )
            return 1
        text = text.replace(GATE_OLD, GATE_NEW, 1)

    try:
        body, name = _codex_encoder(text)
    except ValueError as error:
        print(f"context-mode codex patch: {error}", file=sys.stderr)
        return 1

    event, decision, _extra, stop, empty, encoder = body.groups()
    replacement = (
        f"function {name}({event},{decision},{_extra})"
        f"{{if({event}.event==={stop})return {empty};"
        f'return {decision}.kind==="replace"&&{event}.event==="PostToolUse"'
        f'?{{stdout:JSON.stringify({{decision:"block",reason:{decision}.output}}),exitCode:0}}'
        f":{encoder}({event},{decision},!1)}}"
    )
    text = text[: body.start()] + MARKER + replacement + text[body.end() :]
    _atomic_write(path, text)
    print(f"patched context-mode Codex hook: {path}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
