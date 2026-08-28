#!/usr/bin/env python3
from __future__ import annotations

import argparse
import os
import re
import shutil
from pathlib import Path


AUTS = ("timeoff", "nodebb", "petclinic", "keystonejs", "faveo", "mern", "phpmyadmin", "unknown")
RESULTS_ROOT = Path(__file__).resolve().parent / "results"


def _activity_mtime(run_dir: Path) -> float:
    candidates = [
        run_dir / "logs" / "agent_status.json",
        run_dir / "logs" / "coverage_history.json",
        run_dir / "logs" / "coverage.json",
        run_dir / "logs",
        run_dir,
    ]
    mtimes = []
    for path in candidates:
        try:
            mtimes.append(path.stat().st_mtime)
        except OSError:
            continue
    return max(mtimes) if mtimes else 0.0


def _infer_aut_from_name(name: str) -> str | None:
    for aut in AUTS:
        if aut != "unknown" and (name.endswith(f"_{aut}") or f"_{aut}_" in name):
            return aut
    return None


def _infer_aut_from_log(run_dir: Path) -> str:
    log_path = run_dir / "logs" / "run_python.log"
    if not log_path.exists():
        return "unknown"
    try:
        text = log_path.read_text(encoding="utf-8", errors="ignore")
    except OSError:
        return "unknown"

    patterns = [
        r"Starting — AUT=([a-z0-9_]+)",
        r"\bAUT_NAME=([a-z0-9_]+)\b",
        r"\baut=([a-z0-9_]+)\b",
    ]
    for pattern in patterns:
        match = re.search(pattern, text)
        if match:
            aut = match.group(1).strip().lower()
            if aut in AUTS:
                return aut
    return "unknown"


def _infer_aut(run_dir: Path) -> str:
    return _infer_aut_from_name(run_dir.name) or _infer_aut_from_log(run_dir)


def _normalized_day(run_dir: Path) -> str:
    digits = re.sub(r"\D", "", run_dir.name)
    if len(digits) >= 8:
        return digits[:8]
    try:
        return __import__("time").strftime("%Y%m%d", __import__("time").localtime(run_dir.stat().st_mtime))
    except OSError:
        return "unknown"


def _is_run_dir(path: Path) -> bool:
    return path.is_dir() and (path / "logs").is_dir()


def _iter_top_level_run_dirs() -> list[Path]:
    runs: list[Path] = []
    if not RESULTS_ROOT.exists():
        return runs
    for path in RESULTS_ROOT.iterdir():
        if path.name.startswith("latest"):
            continue
        if path.is_symlink():
            continue
        if _is_run_dir(path):
            runs.append(path)
    return runs


def _resolve_destination(run_dir: Path) -> Path:
    aut = _infer_aut(run_dir)
    day = _normalized_day(run_dir)
    dest = RESULTS_ROOT / day / aut / run_dir.name
    if dest == run_dir:
        return dest
    if not dest.exists():
        return dest
    suffix = 1
    while True:
        candidate = dest.with_name(f"{dest.name}__dup{suffix}")
        if not candidate.exists():
            return candidate
        suffix += 1


def _refresh_aliases() -> None:
    run_dirs = [p for p in RESULTS_ROOT.glob("*/*/*") if _is_run_dir(p)]
    by_aut: dict[str, list[Path]] = {}
    for run_dir in run_dirs:
        aut = run_dir.parent.name
        by_aut.setdefault(aut, []).append(run_dir)

    def _replace_symlink(link: Path, target: Path) -> None:
        try:
            if link.exists() or link.is_symlink():
                link.unlink()
            link.symlink_to(os.path.relpath(target, link.parent))
        except OSError:
            pass

    if run_dirs:
        latest = max(run_dirs, key=_activity_mtime)
        _replace_symlink(RESULTS_ROOT / "latest", latest)

    for aut, dirs in by_aut.items():
        latest = max(dirs, key=_activity_mtime)
        _replace_symlink(RESULTS_ROOT / f"latest_{aut}", latest)


def reorganize(*, dry_run: bool = False) -> list[tuple[Path, Path]]:
    moves: list[tuple[Path, Path]] = []
    for run_dir in sorted(_iter_top_level_run_dirs()):
        dest = _resolve_destination(run_dir)
        if dest == run_dir:
            continue
        moves.append((run_dir, dest))
        if not dry_run:
            dest.parent.mkdir(parents=True, exist_ok=True)
            shutil.move(str(run_dir), str(dest))
    if not dry_run:
        _refresh_aliases()
    return moves


def main() -> int:
    parser = argparse.ArgumentParser(description="Reorganize results into results/YYYYMMDD/aut/run_dir")
    parser.add_argument("--dry-run", action="store_true")
    args = parser.parse_args()

    moves = reorganize(dry_run=args.dry_run)
    if not moves:
        print("No top-level run directories needed migration.")
        return 0

    for src, dest in moves:
        prefix = "DRY-RUN move" if args.dry_run else "Moved"
        print(f"{prefix}: {src.relative_to(RESULTS_ROOT)} -> {dest.relative_to(RESULTS_ROOT)}")
    if not args.dry_run:
        print(f"Reorganized {len(moves)} run directorie(s).")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
