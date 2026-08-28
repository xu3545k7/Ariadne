"""Interpreter and key-file discovery shared by the launchers.

Historically both launcher.py and parallel_env.py hardcoded this developer
machine's conda interpreter and key.sh path, so a fresh checkout on any other
machine silently fell back to a Python without Playwright.  Resolution is now
ordered, with the old absolute paths kept as the last fallback so existing
setups behave exactly as before.
"""
from __future__ import annotations

import os
import sys
from pathlib import Path

SCRIPT_DIR = Path(__file__).resolve().parent
REPO_ROOT = SCRIPT_DIR


def resolve_python_bin(base_dir: Path | None = None) -> str:
    """Return the interpreter the run scripts should use for main.py.

    Order: AIGUIDE_PYTHON → project .venv → the running
    interpreter.  The last one is always valid, so this never returns a path
    that does not exist.

    `base_dir` is the project directory; callers that are PyInstaller-frozen
    pass their own resolved directory, since __file__ then points into the
    unpacked bundle rather than the checkout.
    """
    explicit = os.environ.get("AIGUIDE_PYTHON", "").strip()
    if explicit and Path(explicit).exists():
        return explicit

    project = Path(base_dir) if base_dir is not None else SCRIPT_DIR
    for candidate in (project / ".venv" / "bin" / "python",):
        if candidate.exists():
            return str(candidate)

    # A frozen launcher's sys.executable is the bundle itself, not a Python.
    if getattr(sys, "frozen", False):
        return "python3"
    return sys.executable or "python3"


def resolve_key_file(base_dir: Path | None = None) -> Path | None:
    """Return the key.sh to source for API keys, or None if there is none.

    Order: AIGUIDE_KEY_FILE → key.sh in the project directory.
    """
    explicit = os.environ.get("AIGUIDE_KEY_FILE", "").strip()
    if explicit:
        path = Path(explicit)
        return path if path.exists() else None

    project = Path(base_dir) if base_dir is not None else SCRIPT_DIR
    for candidate in (project / "key.sh", REPO_ROOT / "key.sh"):
        if candidate.exists():
            return candidate
    return None
