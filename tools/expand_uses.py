#!/usr/bin/env python3
"""Expand `use "path";` imports into one source file.

Solidify's parser accepts `use` declarations, but the bootstrap compiler is a
pure EVM function and cannot read the filesystem. The build driver resolves
imports before it hands the source to the compiler instead.

Paths are resolved relative to the importing file. `std/...` resolves against
the repository root. A file is included once; cycles are an error.
"""
from __future__ import annotations

import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
USE = re.compile(r'^[ \t]*use[ \t]+"([^"]+)"[ \t]*;[ \t]*$', re.MULTILINE)


class ImportError_(Exception):
    pass


def resolve(spec: str, importer: Path) -> Path:
    path = ROOT / spec if spec.startswith("std/") else importer.parent / spec
    if not path.suffix:
        path = path.with_suffix(".sld")
    return path.resolve()


def expand(path: Path, seen: set[Path], active: list[Path]) -> str:
    path = path.resolve()
    if path in active:
        chain = " -> ".join(str(p.relative_to(ROOT)) for p in active + [path])
        raise ImportError_(f"import cycle: {chain}")
    if path in seen:
        return ""
    seen.add(path)
    active.append(path)
    try:
        text = path.read_text(encoding="utf-8")
    except OSError as exc:
        raise ImportError_(f"cannot read {path}: {exc}") from exc

    def replace(match: re.Match[str]) -> str:
        spec = match.group(1)
        target = resolve(spec, path)
        if not target.exists():
            raise ImportError_(
                f'{path.relative_to(ROOT)}: cannot find "{spec}" ({target})'
            )
        body = expand(target, seen, active)
        return body if body else ""

    out = USE.sub(replace, text)
    active.pop()
    return out


def main() -> int:
    if len(sys.argv) < 2:
        print("usage: expand_uses.py <input.sld> [output.sld]", file=sys.stderr)
        return 2
    source = Path(sys.argv[1]).resolve()
    try:
        result = expand(source, set(), [])
    except ImportError_ as exc:
        print(f"expand_uses: {exc}", file=sys.stderr)
        return 1

    if len(sys.argv) >= 3:
        Path(sys.argv[2]).write_text(result, encoding="utf-8", newline="\n")
    else:
        sys.stdout.write(result)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
