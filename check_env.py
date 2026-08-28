#!/usr/bin/env python3
"""Environment doctor for aiguide_standalone.

Reports what is installed, what is missing, and the exact command that fixes
each gap.  Run it any time; it never modifies the machine.

    python check_env.py            # full report
    python check_env.py --quiet    # only problems

Exit code: 0 = ready to run, 1 = a required item is missing.
"""
from __future__ import annotations

import argparse
import importlib
import importlib.metadata as md
import os
import platform
import shutil
import subprocess
import sys
from pathlib import Path

SCRIPT_DIR = Path(__file__).resolve().parent
REPO_ROOT = Path(__file__).resolve().parent

OK, WARN, BAD = "OK  ", "WARN", "FAIL"

_problems: list[str] = []
_warnings: list[str] = []
_quiet = False


def report(status: str, item: str, detail: str = "", fix: str = "") -> None:
    if status == BAD:
        _problems.append(f"{item}: {fix or detail}")
    elif status == WARN:
        _warnings.append(f"{item}: {fix or detail}")
    if _quiet and status == OK:
        return
    mark = {OK: "\033[32m[ OK ]\033[0m", WARN: "\033[33m[WARN]\033[0m", BAD: "\033[31m[FAIL]\033[0m"}[status]
    line = f"  {mark} {item}"
    if detail:
        line += f"  —  {detail}"
    print(line)
    if fix and status != OK:
        print(f"         fix: {fix}")


def section(title: str) -> None:
    print(f"\n\033[1m{title}\033[0m")


# --------------------------------------------------------------------------
# Checks
# --------------------------------------------------------------------------

def check_python() -> None:
    section("Python")
    v = sys.version_info
    detail = f"{platform.python_version()} at {sys.executable}"
    if v >= (3, 10):
        report(OK, "interpreter", detail)
    else:
        report(BAD, "interpreter", detail, "aiguide_standalone needs Python >= 3.10 (uses PEP 604 / match syntax)")

    in_venv = sys.prefix != getattr(sys, "base_prefix", sys.prefix)
    # CONDA_DEFAULT_ENV is only set by `conda activate`; the run scripts invoke
    # the conda interpreter by absolute path, so detect the prefix instead.
    in_conda = (Path(sys.prefix) / "conda-meta").is_dir()
    if in_venv:
        report(OK, "isolation", f"virtualenv at {sys.prefix}")
    elif in_conda:
        report(OK, "isolation", f"conda env at {sys.prefix}")
    else:
        report(WARN, "isolation", "installing into the system interpreter",
               "consider ./setup_env.sh --venv")


# name -> (distribution, required, why)
PACKAGES: list[tuple[str, str, bool, str]] = [
    ("playwright", "playwright", True, "drives Chromium against the AUT"),
    ("openai", "openai", True, "default LLM backend"),
    ("bs4", "beautifulsoup4", True, "DOM simplification (semantic viewport)"),
    ("lxml", "lxml", True, "HTML parser backend"),
    ("psutil", "psutil", True, "process supervision in the launcher"),
    ("matplotlib", "matplotlib", True, "coverage / site-map chart output"),
    ("networkx", "networkx", True, "site-map graph rendering"),
    ("PIL", "pillow", True, "launcher GUI icons"),
    ("google.generativeai", "google-generativeai", False, "optional Gemini backend (LLM_PROVIDER=gemini)"),
    ("docx", "python-docx", False, "optional: docs/ thesis scripts"),
    ("pytest", "pytest", False, "optional: running tests/"),
]


def check_packages() -> None:
    section("Python packages")
    for module, dist, required, why in PACKAGES:
        try:
            importlib.import_module(module)
        except Exception as exc:  # ImportError, but a broken install can raise anything
            fix = f"pip install {dist}"
            if required:
                report(BAD, dist, f"not importable ({exc.__class__.__name__}) — {why}", fix)
            else:
                report(WARN, dist, f"not installed — {why}", fix)
            continue
        try:
            version = md.version(dist)
        except Exception:
            version = "?"
        report(OK, dist, version)


def check_browser() -> None:
    section("Playwright browser")
    try:
        importlib.import_module("playwright")
    except Exception:
        report(BAD, "chromium", "playwright not installed", "pip install -r requirements.txt")
        return

    fix = f"{sys.executable} -m playwright install chromium --with-deps"
    # `install --dry-run` reports the install location without starting the
    # driver process, so this stays quiet even when nothing is downloaded yet.
    out = _run([sys.executable, "-m", "playwright", "install", "--dry-run", "chromium"])
    if out is None:
        report(BAD, "chromium", "`playwright install --dry-run` failed", fix)
        return

    locations = [
        line.split(":", 1)[1].strip()
        for line in out.splitlines()
        if line.strip().startswith("Install location:")
    ]
    if not locations:
        report(BAD, "chromium", "playwright reported no install location", fix)
        return

    missing = [loc for loc in locations if not Path(loc).is_dir()]
    if missing:
        report(BAD, "chromium", f"not downloaded ({len(missing)}/{len(locations)} missing)", fix)
    else:
        report(OK, "chromium", locations[0])


def check_tk() -> None:
    section("GUI launcher (optional)")
    try:
        import tkinter
        report(OK, "tkinter", f"Tk {tkinter.TkVersion}")
    except Exception:
        report(WARN, "tkinter", "not available — agent_launcher.py / launcher.py GUI will not start",
               "sudo apt install python3-tk   (conda: conda install tk)")
    if os.environ.get("DISPLAY") or os.environ.get("WAYLAND_DISPLAY"):
        report(OK, "display", os.environ.get("DISPLAY") or os.environ.get("WAYLAND_DISPLAY"))
    else:
        report(WARN, "display", "no DISPLAY/WAYLAND_DISPLAY — GUI unavailable, CLI runs are unaffected")


def _run(cmd: list[str]) -> str | None:
    try:
        out = subprocess.run(cmd, capture_output=True, text=True, timeout=20)
    except Exception:
        return None
    return out.stdout.strip() if out.returncode == 0 else None


def check_docker() -> None:
    section("Docker (hosts the AUTs)")
    if not shutil.which("docker"):
        report(BAD, "docker", "not on PATH", "install Docker Engine — https://docs.docker.com/engine/install/")
        return
    version = _run(["docker", "--version"])
    if version is None:
        report(BAD, "docker daemon", "`docker --version` failed", "start Docker, or add your user to the docker group")
        return
    report(OK, "docker", version)

    if _run(["docker", "info", "--format", "{{.ServerVersion}}"]) is None:
        report(BAD, "docker daemon", "not reachable",
               "start the daemon (systemctl --user start docker-desktop / sudo systemctl start docker)")
    else:
        report(OK, "docker daemon", "reachable")

    compose = _run(["docker", "compose", "version"])
    if compose:
        report(OK, "docker compose", compose.splitlines()[0])
    elif shutil.which("docker-compose"):
        report(WARN, "docker compose", "only the legacy docker-compose v1 binary found",
               "install the Compose v2 plugin — some run scripts call `docker compose`")
    else:
        report(BAD, "docker compose", "not available", "install the Docker Compose v2 plugin")

    if not shutil.which("curl"):
        report(WARN, "curl", "not on PATH — AUT health checks and seed steps in run_aiguide_python.sh need it",
               "sudo apt install curl")


def check_aut_assets() -> None:
    section("AUT assets")
    docker_dir = SCRIPT_DIR / "docker"
    if not docker_dir.is_dir():
        report(BAD, "docker/", "missing — no AUT can be started",
               "obtain the docker/ directory (compose files + coverage adapters); it is not fetched by pip")
        return
    composes = sorted(docker_dir.glob("*.yml")) + sorted(docker_dir.glob("*.yaml"))
    composes += sorted((docker_dir / "temac_candidates").glob("*.yml"))
    if composes:
        report(OK, "compose files", f"{len(composes)} found under docker/")
    else:
        report(BAD, "compose files", "docker/ has no compose YAML", "restore the AUT compose files")

    images = _run(["docker", "images", "--format", "{{.Repository}}"])
    if images is None:
        return
    present = set(images.splitlines())
    wanted = {
        "ntutselab/timeoff_management_with_coverage",
        "ntutselab/keystonejs_with_coverage",
        "ntutselab/mern_forum_app",
        "nodebb-with-coverage-fixed",
        "springcommunity/spring-petclinic:3.5.6",
        "raisiqueira/faveo-imec:1.2",
        "phpmyadmin-with-coverage",
    }
    have = sorted(wanted & present)
    missing = sorted(wanted - present)
    if have:
        report(OK, "AUT images", f"{len(have)}/{len(wanted)} pulled/built locally")
    if missing:
        report(WARN, "AUT images", "not local: " + ", ".join(missing),
               "./setup_env.sh --pull-auts   (ntutselab/* pull from Docker Hub; the rest build from docker/)")


def check_keys() -> None:
    section("API keys")
    key_file = Path(os.environ.get("AIGUIDE_KEY_FILE") or (REPO_ROOT / "key.sh"))
    if key_file.exists():
        report(OK, "key file", str(key_file))
    else:
        report(WARN, "key file", f"{key_file} not found",
               f"cp {REPO_ROOT / 'key.sh.example'} {key_file} and fill in your keys")

    provider = os.environ.get("LLM_PROVIDER", "openai").strip().lower()
    if provider == "gemini":
        var = "GOOGLE_API_KEY" if os.environ.get("GOOGLE_API_KEY") else "GEMINI_API_KEY"
        ok = bool(os.environ.get("GOOGLE_API_KEY") or os.environ.get("GEMINI_API_KEY"))
        report(OK if ok else WARN, var, "set" if ok else "not set in this shell",
               "" if ok else f"source {key_file}")
    else:
        ok = bool(os.environ.get("OPENAI_API_KEY", "").strip())
        report(OK if ok else WARN, "OPENAI_API_KEY",
               "set" if ok else "not set in this shell",
               "" if ok else f"source {key_file}   (the launchers also read it from key.sh directly)")


def check_project() -> None:
    section("Project")
    for rel in ("main.py", "run_ablation.sh", "run_aiguide_python.sh"):
        p = SCRIPT_DIR / rel
        report(OK if p.exists() else BAD, rel, str(p) if p.exists() else "missing",
               "" if p.exists() else "run this script from inside aiguide_standalone/")
    if os.access(SCRIPT_DIR, os.W_OK):
        report(OK, "writable", "results/ and output_runs/ can be created here")
    else:
        report(BAD, "writable", f"{SCRIPT_DIR} is not writable", "runs write results/ and logs/ into this directory")


def main() -> int:
    global _quiet
    ap = argparse.ArgumentParser(description="Check the aiguide_standalone environment.")
    ap.add_argument("--quiet", action="store_true", help="only print problems")
    args = ap.parse_args()
    _quiet = args.quiet

    print("\033[1maiguide_standalone — environment check\033[0m")
    check_python()
    check_packages()
    check_browser()
    check_tk()
    check_docker()
    check_aut_assets()
    check_keys()
    check_project()

    print()
    if _problems:
        print(f"\033[31m{len(_problems)} blocking problem(s):\033[0m")
        for item in _problems:
            print(f"  - {item}")
    if _warnings:
        print(f"\033[33m{len(_warnings)} warning(s) (non-blocking):\033[0m")
        for item in _warnings:
            print(f"  - {item}")
    if not _problems:
        print("\033[32mEnvironment is ready.\033[0m  Try: ./run_aiguide_python.sh   or   python agent_launcher.py --help")
    return 1 if _problems else 0


if __name__ == "__main__":
    sys.exit(main())
