#!/usr/bin/env python3
"""
Ablation Experiment Launcher — 消融實驗啟動器

Modern dark-themed Tkinter GUI for launching ablation experiments.
Provides:
  - Card-based AUT selector with status indicators
  - Toggle switches for feature flags
  - Timeout / max steps settings
  - Preset profiles (full, full+audit, -itree, etc.)
  - Launch button that calls run_ablation.sh or direct env + run_aiguide_python.sh

Existing run scripts are NOT deleted — this is an overlay.
"""
from __future__ import annotations

import json
import os
import re
import signal
import subprocess
import sys
import time
import tkinter as tk
from tkinter import ttk, messagebox, font as tkfont
from pathlib import Path
try:
    from PIL import Image, ImageTk
    _HAS_PIL = True
except ImportError:
    _HAS_PIL = False
from glob import glob
from urllib.request import urlopen

def _resolve_script_dir() -> Path:
    if getattr(sys, "frozen", False):
        _d = Path(sys.executable).resolve().parent
        for _cand in (_d, *_d.parents):
            if (_cand / "run_ablation.sh").exists():
                return _cand
        return _d
    return Path(__file__).resolve().parent


SCRIPT_DIR = _resolve_script_dir()

try:  # both import styles: `import launcher` and `from . import launcher`
    from .env_paths import resolve_key_file as _resolve_key_file_impl
    from .env_paths import resolve_python_bin as _resolve_python_bin_impl
except ImportError:
    from env_paths import resolve_key_file as _resolve_key_file_impl
    from env_paths import resolve_python_bin as _resolve_python_bin_impl


def _resolve_python_bin() -> str:
    return _resolve_python_bin_impl(SCRIPT_DIR)


def _resolve_key_file() -> Path | None:
    return _resolve_key_file_impl(SCRIPT_DIR)


AUTO_REFRESH_MS = 5_000
COUNTDOWN_REFRESH_MS = 1_000


def _results_dir_activity_mtime(results_dir: Path) -> float:
    """Rank runs by the freshest file the launcher actually reads."""
    candidate_paths = (
        results_dir / "logs" / "agent_status.json",
        results_dir / "logs" / "coverage.json",
        results_dir / "logs" / "coverage_history.json",
        results_dir / "logs",
        results_dir,
    )
    mtimes = []
    for path in candidate_paths:
        try:
            mtimes.append(path.stat().st_mtime)
        except OSError:
            continue
    return max(mtimes) if mtimes else 0.0


def _refresh_results_aliases(results_base: Path) -> None:
    """Best-effort repair of stale latest/latest_<aut> symlinks."""
    if not results_base.exists():
        return

    run_dirs: list[Path] = []
    by_aut: dict[str, list[Path]] = {}
    for logs_dir in results_base.rglob("logs"):
        run_dir = logs_dir.parent
        try:
            if not run_dir.is_dir():
                continue
        except OSError:
            continue
        run_dirs.append(run_dir)
        aut_name = _infer_aut_from_results_dir(run_dir)
        if aut_name:
            by_aut.setdefault(aut_name, []).append(run_dir)

    def _replace_symlink(link: Path, target: Path) -> None:
        try:
            if link.exists() or link.is_symlink():
                link.unlink()
            link.symlink_to(os.path.relpath(target, link.parent))
        except OSError:
            pass

    if run_dirs:
        latest = max(run_dirs, key=_results_dir_activity_mtime)
        _replace_symlink(results_base / "latest", latest)

    for aut_name, dirs in by_aut.items():
        if dirs:
            latest = max(dirs, key=_results_dir_activity_mtime)
            _replace_symlink(results_base / f"latest_{aut_name}", latest)


def _results_dir_matches_aut(results_dir: Path, aut_name: str) -> bool:
    name = results_dir.name
    return (
        name == f"latest_{aut_name}"
        or name.endswith(f"_{aut_name}")
        or f"_{aut_name}_" in name
    )


def _candidate_results_dirs(results_base: Path, aut_name: str | None = None) -> list[Path]:
    if not results_base.exists():
        return []
    _refresh_results_aliases(results_base)

    candidates: list[Path] = []
    seen: set[str] = set()

    def _add(path: Path) -> None:
        try:
            if not path.exists() or not path.is_dir() or not (path / "logs").exists():
                return
            key = str(path.resolve())
        except OSError:
            return
        if key in seen:
            return
        seen.add(key)
        candidates.append(path)

    if aut_name:
        _add(results_base / f"latest_{aut_name}")
    else:
        _add(results_base / "latest")

    nested_candidates: list[Path] = []
    for logs_dir in results_base.rglob("logs"):
        path = logs_dir.parent
        if aut_name and not _results_dir_matches_aut(path, aut_name):
            continue
        nested_candidates.append(path)

    for path in sorted(nested_candidates, key=_results_dir_activity_mtime, reverse=True):
        _add(path)

    return candidates


def _infer_aut_from_results_dir(results_dir: Path) -> str | None:
    """Infer AUT name from a results dir or alias path."""
    name = results_dir.name
    for aut_name in AUTS.keys():
        if (
            name == f"latest_{aut_name}"
            or name.endswith(f"_{aut_name}")
            or f"_{aut_name}_" in name
        ):
            return aut_name
    return None


def _compose_project_name(aut_name: str) -> str:
    slug = re.sub(r"[^a-z0-9_-]+", "_", str(aut_name).strip().lower())
    return f"agentoccam_parallel_{slug or 'aut'}"

# ── AUT definitions (target → port, compose file, coverage tool, health URL) ──
AUTS = {
    "timeoff": {
        "port": 3001,
        "compose": "docker/timeoff_management_with_coverage_3001.yml",
        "coverage_tool": "Istanbul (JS)",
        "container": "docker-timeoff_management_with_coverage_3001-1",
        "image": "ntutselab/timeoff_management_with_coverage",
        "health": "http://localhost:3001/login/",
        # Seed command: run orchestrator/timeoff runner after container is up
        "seed_cmd": (
            "echo '[Launcher] Running TimeOff orchestrator seed...'; "
            f"python3 {str(SCRIPT_DIR.parent)}/AgentOccam/AgentOccam/tools/timeoff_runner.py || echo '[Launcher] timeoff seed failed'; "
        ),
    },
    "nodebb": {
        "port": 4567,
        "compose": "docker/nodebb_with_coverage_4567.yml",
        "coverage_tool": "Istanbul (JS)",
        "container": "docker-nodebb_with_coverage_4567-1",
        "image": "nodebb-with-coverage-fixed",
        "health": "http://localhost:4567",
    },
    "petclinic": {
        "port": 8080,
        "compose": "docker/petclinic_with_coverage_8080.yml",
        "coverage_tool": "JaCoCo (Java)",
        "container": "docker-petclinic_with_coverage_8080-1",
        "image": "springcommunity/spring-petclinic:3.5.6",
        "health": "http://localhost:8080",
        "coverage_port": 8081,
    },
    "keystonejs": {
        "port": 3002,
        "compose": "docker/keystonejs_with_coverage_3002.yml",
        "coverage_tool": "Istanbul (JS)",
        "container": "docker-keystonejs_with_coverage_3002-1",
        "image": "ntutselab/keystonejs_with_coverage",
        "health": "http://localhost:3002",
    },
    "faveo": {
        "port": 3003,
        "compose": "docker/faveo_helpdesk_with_coverage_3003.yml",
        "coverage_tool": "Xdebug→Istanbul (PHP)",
        "container": "docker-faveo_helpdesk_with_coverage_3003-1",
        "image": "raisiqueira/faveo-imec:1.2",
        "health": "http://localhost:3003",
        "coverage_port": 3006,
    },
    "mern": {
        "port": 3004,
        "compose": "docker/mern_forum_app_3004.yml",
        "coverage_tool": "Istanbul (JS)",
        "container": "docker-mern_forum_app_3004-1",
        "image": "ntutselab/mern_forum_app",
        "health": "http://localhost:3004",
        "coverage_port": 3005,
        # MERN uses tmpfs MongoDB — seed admin user via API after startup
        "seed_cmd": (
            "echo '[Launcher] Seeding MERN admin user...';"
            " curl -sf -X POST http://localhost:3005/api/users/register"
            " -H 'Content-Type: application/json'"
            " -d '{\"name\":\"admin\",\"email\":\"admin@test.com\","
            "\"password\":\"selab1623\",\"password2\":\"selab1623\"}'"
            " && echo ' [Launcher] MERN admin seeded'"
            " || echo ' [Launcher] MERN seed skipped (may already exist)';"
        ),
    },
    "phpmyadmin": {
        "port": 3100,
        "compose": "docker/phpmyadmin_3100.yml",
        "coverage_tool": "Xdebug (PHP)",
        "container": "docker-phpmyadmin_3100-1",
        "image": "phpmyadmin-with-coverage",
        "health": "http://localhost:3100",
        "coverage_port": 3101,
    },
    "4gaboards": {
        "port": 3200,
        "compose": "docker/temac_candidates/4gaboards_candidate_3200.yml",
        "coverage_tool": "Source instrumentation + browser window.__coverage__ merge (Node/React)",
        "container": "agentoccam-4gaboards-candidate-3200",
        "image": "agentoccam/4gaboards:3.1.9-coverage",
        "health": "http://localhost:3200",
        "coverage_port": 3205,
        "candidate": True,
        "coverage_ready": True,
        "coverage_experimental": False,
        "coverage_scope": "full-app",
        "benchmark_comparable": True,
        "auth_bootstrap": {
            "script": "scripts/4gaboards_auth_bootstrap.sh",
            "username": "agent.4ga@selab.test",
            "password": "OrbitCedar!9482",
        },
    },
    "realworld": {
        "port": 3203,
        "compose": "docker/temac_candidates/realworld_candidate_3203.yml",
        "coverage_tool": "Istanbul proxy + browser window.__coverage__ merge (Node/TS)",
        "container": "agentoccam-realworld-candidate-3203",
        "image": "realworld:latest",
        "health": "http://localhost:3203",
        "root_url": "http://localhost:3203/signin",
        "coverage_port": 3210,
        "candidate": True,
        "coverage_ready": True,
        "coverage_experimental": False,
        "coverage_scope": "full-app",
        "benchmark_comparable": True,
        "auth_bootstrap": {
            "script": "scripts/realworld_auth_bootstrap.sh",
            "username": "agentoccam_rw",
            "password": "RwaPass!482",
        },
        "auth_bootstrap_after_reset": True,
    },
    "gadael": {
        "port": 3201,
        "compose": "docker/temac_candidates/gadael_candidate_3201.yml",
        "coverage_tool": "Istanbul source instrumentation + browser public/js merge (Node/AngularJS)",
        "container": "agentoccam-gadael-candidate-3201",
        "image": "agentoccam/gadael:0.1.4-coverage",
        "health": "http://localhost:3201",
        "coverage_port": 3206,
        "candidate": True,
        "coverage_ready": True,
        "coverage_experimental": False,
        "coverage_scope": "full-app",
        # Browser (Angular) client files are instrumented under /app/public/js and keyed
        # RELATIVE TO /app/public (see gadael_source_coverage_register.js:122 relativeClientName),
        # so their istanbul keys are "js/<name>.js" — NOT "public/js/...". Server files are keyed
        # relative to /app (app.js, api/, modules/, rest/, schema/...). Excluding "^js/" therefore
        # yields a server-source-only sub-metric directly comparable to TEMAC's server-source scope;
        # full-app remains the primary number.
        "coverage_server_source_exclude": r"^js/",
        "benchmark_comparable": True,
        "build_on_start": True,
        # Public first-run route. This creates no hidden data and remains
        # controlled by ENABLE_SELF_BOOTSTRAP for ablations.
        "self_bootstrap_urls": ("#/login/createfirstadmin",),
        # Minimal authenticated access only. No business records are seeded.
        "auth_bootstrap": {
            "script": "scripts/gadael_auth_bootstrap.sh",
            "username": "vector@selab.com",
            "password": "selab1623",
        },
    },
    "parabank": {
        "port": 3202,
        "compose": "docker/temac_candidates/parabank_candidate_3202.yml",
        "coverage_tool": "JaCoCo→Istanbul (Java)",
        "container": "agentoccam-parabank-candidate-3202",
        "image": "parasoft/parabank:latest",
        "health": "http://localhost:3202/parabank/",
        "root_url": "http://localhost:3202/parabank/",
        "coverage_port": 3209,
        "candidate": True,
        "coverage_ready": True,
        "coverage_experimental": False,
        "coverage_scope": "full-app",
        "benchmark_comparable": True,
        "auth_bootstrap": {
            "script": "scripts/parabank_auth_bootstrap.sh",
            "username": "agentoccam_pb",
            "password": "Passw0rd!42",
        },
    },
    "agilefant": {
        "port": 3204,
        "compose": "docker/temac_candidates/agilefant_candidate_3204.yml",
        "coverage_tool": "JaCoCo→Istanbul (Java)",
        "container": "agentoccam-agilefant-candidate-3204",
        "image": "agentoccam/agilefant:3.5.4-coverage",
        "health": "http://localhost:3204/agilefant/login.jsp",
        "root_url": "http://localhost:3204/agilefant/login.jsp",
        "coverage_port": 3211,
        "candidate": True,
        "coverage_ready": True,
        "coverage_experimental": False,
        "coverage_scope": "full-app",
        "benchmark_comparable": True,
        "auth_bootstrap": {
            "script": "scripts/agilefant_auth_bootstrap.sh",
            "username": "admin",
            "password": "secret",
        },
    },
}

# ── Benchmark target set ──
# These are the AUTs used for cross-tool comparison. Only entries with a
# runnable_aut are backed by this repo's Docker + coverage harness today. The
# pending entries are tracked explicitly so we do not accidentally compare
# against NodeBB-only numbers while thinking we are using the benchmark set.
BENCHMARK_EVALUATION_AUTS = {
    "realworld": {
        "domain": "Blog",
        "runnable_aut": "realworld",
        "source_url": "https://github.com/cypress-io/cypress-realworld-app",
        "compose_candidate": "docker/temac_candidates/realworld_candidate_3203.yml",
        "status": "coverage-ready candidate via local realworld OCI image + merged browser/server Istanbul coverage",
        "coverage_ready": True,
        "coverage_experimental": False,
        "benchmark_comparable": True,
        "coverage_status": "browser window.__coverage__ merged with Node/TS backend __coverage__ exposed through Istanbul-shaped proxy on port 3210",
    },
    "4gaboards": {
        "domain": "Collaboration",
        "runnable_aut": "4gaboards",
        "source_url": "https://github.com/RARgames/4gaBoards",
        "compose_candidate": "docker/temac_candidates/4gaboards_candidate_3200.yml",
        "status": "coverage-ready source-built candidate via merged browser/server instrumentation",
        "coverage_ready": True,
        "coverage_experimental": False,
        "benchmark_comparable": True,
        "coverage_status": "browser window.__coverage__ merged with fixed-denominator server instrumentation on port 3205",
    },
    "timeoff": {
        "domain": "Attendance",
        "runnable_aut": "timeoff",
        "status": "ready",
        "coverage_ready": True,
        "coverage_status": "Istanbul endpoint ready",
    },
    "gadael": {
        "domain": "Management",
        "runnable_aut": "gadael",
        "source_url": "https://www.npmjs.com/package/gadael/v/0.1.4",
        "compose_candidate": "docker/temac_candidates/gadael_candidate_3201.yml",
        "status": "v0.1.4 full-app instrumentation ready via Node server source + public/js browser merge",
        "coverage_ready": True,
        "coverage_experimental": False,
        "benchmark_comparable": True,
        "coverage_status": "fixed-denominator Node server instrumentation merged with instrumented public/js Angular browser coverage",
    },
    "parabank": {
        "domain": "Finance",
        "runnable_aut": "parabank",
        "source_url": "https://hub.docker.com/r/parasoft/parabank",
        "compose_candidate": "docker/temac_candidates/parabank_candidate_3202.yml",
        "status": "coverage-ready candidate via JaCoCo tcpserver + HTTP adapter with fixed class denominator",
        "coverage_ready": True,
        "coverage_experimental": False,
        "benchmark_comparable": True,
        "coverage_status": "JaCoCo tcpserver at 9527 exposed through Istanbul-shaped /coverage/object adapter on port 3209 across the deployed Java webapp classes",
    },
    "agilefant": {
        "domain": "Management",
        "runnable_aut": "agilefant",
        "source_url": "https://sourceforge.net/projects/agilefant/files/Agilefant3/",
        "compose_candidate": "docker/temac_candidates/agilefant_candidate_3204.yml",
        "status": "coverage-ready candidate via Agilefant WAR + MySQL example DB + JaCoCo adapter with fixed class denominator",
        "coverage_ready": True,
        "coverage_experimental": False,
        "benchmark_comparable": True,
        "coverage_status": "JaCoCo tcpserver at 9527 exposed through Istanbul-shaped /coverage/object adapter on port 3211 across the deployed Java webapp classes",
    },
}


def benchmark_target_status_text() -> str:
    comparable = [
        name for name, meta in BENCHMARK_EVALUATION_AUTS.items()
        if (
            meta.get("coverage_ready")
            and not meta.get("coverage_experimental")
            and meta.get("benchmark_comparable", True)
            and meta.get("runnable_aut") in AUTS
        )
    ]
    partial = [
        name for name, meta in BENCHMARK_EVALUATION_AUTS.items()
        if (
            meta.get("coverage_ready")
            and not meta.get("coverage_experimental")
            and not meta.get("benchmark_comparable", True)
            and meta.get("runnable_aut") in AUTS
        )
    ]
    coverage_ready = [
        name for name, meta in BENCHMARK_EVALUATION_AUTS.items()
        if meta.get("coverage_ready") and meta.get("runnable_aut") in AUTS
    ]
    smoke = [
        name for name, meta in BENCHMARK_EVALUATION_AUTS.items()
        if (
            not meta.get("coverage_ready")
            and not meta.get("coverage_experimental")
            and meta.get("runnable_aut") in AUTS
        )
    ]
    experimental = [
        name for name, meta in BENCHMARK_EVALUATION_AUTS.items()
        if (
            not meta.get("coverage_ready")
            and meta.get("coverage_experimental")
            and meta.get("runnable_aut") in AUTS
        )
    ]
    pending = [
        name for name, meta in BENCHMARK_EVALUATION_AUTS.items()
        if meta.get("runnable_aut") not in AUTS
    ]
    return (
        f"Benchmark targets: comparable={', '.join(comparable) or 'none'}; "
        f"partial={', '.join(partial) or 'none'}; "
        f"coverage-ready={', '.join(coverage_ready) or 'none'}; "
        f"experimental={', '.join(experimental) or 'none'}; "
        f"smoke={', '.join(smoke) or 'none'}; "
        f"pending harness={', '.join(pending) or 'none'}"
    )


def benchmark_testable_auts(*, include_experimental: bool = True) -> list[str]:
    testable: list[str] = []
    for name, meta in BENCHMARK_EVALUATION_AUTS.items():
        runnable = str(meta.get("runnable_aut") or "").strip()
        if not runnable or runnable not in AUTS:
            continue
        if not include_experimental and meta.get("coverage_experimental"):
            continue
        testable.append(runnable)
    return testable


def benchmark_batch_groups(batch_size: int = 2, *, include_experimental: bool = True) -> list[list[str]]:
    size = max(1, int(batch_size))
    auts = benchmark_testable_auts(include_experimental=include_experimental)
    return [auts[idx: idx + size] for idx in range(0, len(auts), size)]


# Backward-compatible aliases for older scripts/tests.
TEMAC_EVALUATION_AUTS = BENCHMARK_EVALUATION_AUTS
temac_target_status_text = benchmark_target_status_text
temac_testable_auts = benchmark_testable_auts
temac_batch_groups = benchmark_batch_groups

# ── Feature toggles ──
FEATURES = [
    # (env_var, label, default_on)
    ("ENABLE_ISP",                  "ISP Negative Testing",         True),
    ("ENABLE_INTERACTION_TREE",     "Interaction Tree",             True),
    ("ENABLE_COT_MUTATIONS",        "CoT Mutations",                True),
    ("ENABLE_DELETE_COMMANDER",     "Delete Commander",             True),
    ("ENABLE_KNOWLEDGE_PERSISTENCE","Knowledge Persistence (KB)",   False),
    ("LLM_CLASSIFY",                "LLM Classify",                 True),
    ("LLM_FILL",                    "LLM Fill",                     True),
    ("ENABLE_LLM_DIAGNOSTIC",       "LLM Diagnostic",              True),
    ("TWO_PHASE",                   "Two-Phase State Machine",      True),
    ("ENABLE_DEEP_AUDIT",           "Deep Audit (30min ISP blast)", False),
    ("ENABLE_DEEP_AUDIT_V2",        "DeepAudit V2 (3-Level)",       False),
    ("ENABLE_ACTION_FAILURE_MEMORY","Action Failure Memory",         True),
    ("ENABLE_SIMILARITY_ROUTE_THROTTLING","Similarity Route Throttling", True),
    ("ENABLE_ACTIONABILITY_AWARE_EXPLORATION","Actionability-Aware Exploration", True),
    ("ENABLE_FAMILY_LOCAL_EXPLORATION_MODE","Family-Local Exploration Mode", True),
    ("ENABLE_PERIODIC_FAMILY_AUDIT","Periodic Family Audit", True),
    ("ENABLE_LLM_FAMILY_AUDIT_REVIEWER","LLM Family Audit Reviewer", False),
    ("ENABLE_WORKFLOW_COMMITMENT_POLICY","Workflow Commitment Policy", False),
    ("ENABLE_ADAPTIVE_EXPLORATION_PROFILE","Adaptive Exploration Profile", True),
    ("ENABLE_FRONTIER_PRIORITY_POLICY","Early Frontier Priority", False),
    ("ENABLE_STUCK_FORM_SUBMIT_GUARD","Stuck Form Submit Guard",    True),
    ("ENABLE_LARGE_FORM_SUBMIT_FIRST","Large-Form Submit-First",    True),
    ("ENABLE_SEED_URLS",            "Seed URLs (black-box risk)",   True),
    ("ENABLE_PRESEED",              "Content/API Preseed",          False),
    ("ENABLE_SELF_BOOTSTRAP",       "Self-Bootstrap Routes",        True),
    # Only AUTs declaring auth_bootstrap use this. Gadael otherwise cannot
    # meaningfully pass its first-admin/login wall during comparison runs.
    ("ENABLE_AUTH_BOOTSTRAP",       "Minimal Login Account",        True),
    ("ENABLE_VAULT_CREDENTIALS",    "Vault Credentials (fallback)", True),
    ("ENABLE_COV_VISIBLE",          "Coverage Visible",             True),
    # OFF (default) = do NOT reset white-box coverage at start, so the reported number
    # includes the app's boot/module-load coverage — the SAME basis as the TEMAC baseline
    # crawler (which never resets). ON re-enables the old clean-slate reset. keystone was
    # under-reported ~19pts by the reset (boot 36% > agent 31%); most AUTs explore past
    # boot so are unaffected, but reporting all runs no-reset keeps the comparison fair.
    ("ISTANBUL_RESET_ON_START",     "Coverage Reset On Start (OFF = fair vs baseline)", False),
    ("ENABLE_STRUCTURED_OBSERVER",  "Structured Observer",          False),
    ("ENABLE_GRAPH_PLAN_CONTEXT",   "GraphPlan Context",            False),
    ("ENABLE_WIDGET_INTERACTION_TEACHER","Widget Interaction Teacher", False),
    ("ENABLE_WORKFLOW_OPPORTUNITY_ACTIONS","Workflow Opportunity Actions", False),
    ("ENABLE_BDD_WORKFLOW_PLANNER", "BDD Workflow Planner",         False),
    ("ENABLE_LOGIC_SENSING_TEMPLATES", "Logic Sensing Templates",   True),
    ("ENABLE_LOGIC_SENSING_LLM_ESCALATION", "Logic Sensing LLM Escalation", False),
    ("ENABLE_WORKFLOW_SUCCESS_REFLECTION", "Workflow Success Reflection", True),
    ("ENABLE_WORKFLOW_TODO_LEDGER", "Workflow TODO Ledger", True),
    ("ENABLE_STATE_TRANSITION_AWARENESS", "State Transition Awareness", False),
    ("ENABLE_RESOURCE_DEPENDENCY_CHAINS", "Resource Dependency Chains", False),
    ("ENABLE_ROLE_VALUE_SWITCHING", "Role Value Switching", False),
    ("ENABLE_ROLE_CYCLE_EXPLORATION", "Role Cycle Exploration", False),
    ("ENABLE_ROLE_BLOCKED_DONE_RECOVERY", "Role-Blocked DONE Recovery", True),
    ("ENABLE_STUCK_VIRTUAL_ROLE_TASKS", "Stuck Virtual Role Tasks", True),
    ("ENABLE_TARGETED_OPPORTUNITY_TRIGGER","Opportunity Task Trigger", False),
    ("TARGETED_OPPORTUNITY_WORKFLOW_GATE","Opportunity Workflow Gate", True),
    ("ENABLE_ONLINE_ATTENTION_AUDIT","Online Attention Audit", False),
    ("ENABLE_TARGETED_TASK_FILTER", "Targeted Task Filter",         True),
    ("TARGETED_REJECT_NAV_TASKS",   "Reject Nav-only Tasks",        True),
    ("ENABLE_TARGETED_LIVE_MICRO_PLANNER","Live Task Micro Planner", True),
    ("ENABLE_TARGETED_MICRO_REPAIR","Live Task Repair Loop",        True),
    ("ENABLE_ACTION_TYPED_GROUNDING","Action-Typed Task Grounding", True),
    ("TARGETED_REJECT_WEAK_GROUNDING","Reject Weak Task Grounding", True),
    ("ENABLE_EARLY_DEEP_AUDIT",     "Early Deep Audit Trigger",     False),
    ("ENABLE_ADAPTIVE_CANDIDATE_SCORING","Adaptive Candidate Scoring", True),
    ("ENABLE_VERIFIED_PROBE_LOW_GAIN_COOLDOWN","Probe Low-Gain Cooldown", True),
    ("ENABLE_VERIFIED_PROBE_PATTERN_COOLDOWN","Cross-Family Probe Cooldown", True),
    ("ENABLE_SUPERVISOR_TOOL",      "Supervisor Verifier Tool",     False),
    ("HEADED_MODE",                 "Headed (Visible Browser)",     False),
]

FEATURE_GROUPS = [
    ("Core Exploration", [
        "ENABLE_ISP",
        "TWO_PHASE",
        "ENABLE_ACTION_FAILURE_MEMORY",
        "ENABLE_SIMILARITY_ROUTE_THROTTLING",
        "ENABLE_ACTIONABILITY_AWARE_EXPLORATION",
        "ENABLE_ADAPTIVE_EXPLORATION_PROFILE",
        "ENABLE_FRONTIER_PRIORITY_POLICY",
        "ENABLE_STUCK_FORM_SUBMIT_GUARD",
        "ENABLE_LARGE_FORM_SUBMIT_FIRST",
    ]),
    ("Family & Workflow", [
        "ENABLE_FAMILY_LOCAL_EXPLORATION_MODE",
        "ENABLE_PERIODIC_FAMILY_AUDIT",
        "ENABLE_LLM_FAMILY_AUDIT_REVIEWER",
        "ENABLE_WORKFLOW_COMMITMENT_POLICY",
        "ENABLE_WORKFLOW_OPPORTUNITY_ACTIONS",
    ]),
    ("Memory & Replay", [
        "ENABLE_INTERACTION_TREE",
        "ENABLE_COT_MUTATIONS",
        "ENABLE_DELETE_COMMANDER",
        "ENABLE_KNOWLEDGE_PERSISTENCE",
    ]),
    ("LLM Reasoning", [
        "LLM_CLASSIFY",
        "LLM_FILL",
        "ENABLE_LLM_DIAGNOSTIC",
    ]),
    ("Audit & Probe", [
        "ENABLE_DEEP_AUDIT",
        "ENABLE_DEEP_AUDIT_V2",
        "ENABLE_EARLY_DEEP_AUDIT",
        "ENABLE_ADAPTIVE_CANDIDATE_SCORING",
        "ENABLE_VERIFIED_PROBE_LOW_GAIN_COOLDOWN",
        "ENABLE_VERIFIED_PROBE_PATTERN_COOLDOWN",
        "ENABLE_SUPERVISOR_TOOL",
    ]),
    ("Observer & Structure", [
        "ENABLE_STRUCTURED_OBSERVER",
        "ENABLE_GRAPH_PLAN_CONTEXT",
        "ENABLE_WIDGET_INTERACTION_TEACHER",
    ]),
    ("Task Planning", [
        "ENABLE_BDD_WORKFLOW_PLANNER",
        "ENABLE_LOGIC_SENSING_TEMPLATES",
        "ENABLE_LOGIC_SENSING_LLM_ESCALATION",
        "ENABLE_WORKFLOW_SUCCESS_REFLECTION",
        "ENABLE_WORKFLOW_TODO_LEDGER",
        "ENABLE_STATE_TRANSITION_AWARENESS",
        "ENABLE_RESOURCE_DEPENDENCY_CHAINS",
        "ENABLE_ROLE_VALUE_SWITCHING",
        "ENABLE_ROLE_CYCLE_EXPLORATION",
        "ENABLE_ROLE_BLOCKED_DONE_RECOVERY",
        "ENABLE_STUCK_VIRTUAL_ROLE_TASKS",
        "ENABLE_TARGETED_OPPORTUNITY_TRIGGER",
        "TARGETED_OPPORTUNITY_WORKFLOW_GATE",
        "ENABLE_ONLINE_ATTENTION_AUDIT",
        "ENABLE_TARGETED_TASK_FILTER",
        "TARGETED_REJECT_NAV_TASKS",
        "ENABLE_TARGETED_LIVE_MICRO_PLANNER",
        "ENABLE_TARGETED_MICRO_REPAIR",
        "ENABLE_ACTION_TYPED_GROUNDING",
        "TARGETED_REJECT_WEAK_GROUNDING",
    ]),
    ("Bootstrap & Access", [
        "ENABLE_SEED_URLS",
        "ENABLE_PRESEED",
        "ENABLE_SELF_BOOTSTRAP",
        "ENABLE_AUTH_BOOTSTRAP",
        "ENABLE_VAULT_CREDENTIALS",
    ]),
    ("Runtime & Display", [
        "ENABLE_COV_VISIBLE",
        "ISTANBUL_RESET_ON_START",
        "HEADED_MODE",
    ]),
]

# Targeted planning uses GPT-4o for Summarizer, Reviser, Navigator, and
# Executor-style planning. Keep this default explicit so benchmark-oriented
# runs do not silently fall back to the cheaper development model.
TARGETED_PLANNING_LLM_MODEL = "gpt-4o"
TEMAC_LLM_MODEL = TARGETED_PLANNING_LLM_MODEL  # backward-compatible alias

# ── Always-on features (set but not exposed as toggles) ──
ALWAYS_ON = {
    "ENABLE_GRAPH_MEMORY": "1",
    "ENABLE_ERROR_CORRECTION": "1",
    "ENABLE_COVERAGE_STALL": "1",
    "ENABLE_INPUT_AWARENESS": "1",
    "ENABLE_MULTI_SECTION": "1",
    "ENABLE_CONTROL_TESTING": "1",
    "ENABLE_PLANTREE": "1",
    "CAUSAL_RECOVERY_MODE": "1",
    "ENABLE_SCOPED_DIFF": "1",
    "ENABLE_ERROR_SCAN": "1",
    "PHASE_SWITCH_STALL_STEPS": "25",
    "EARLY_TERMINATION_STALL_STEPS": "500",
    # DEEP_AUDIT_SECONDS set by launcher spinbox (default 30 min)
    "LLM_PROVIDER": "openai",
    "LLM_MODEL": TARGETED_PLANNING_LLM_MODEL,
}

# ── Ablation presets ──
PRESETS = {
    # Comparison-oriented presets:
    # - dom-baseline: high-throughput deterministic DOM crawling with guidance disabled.
    # - guided-lite: cheap structural guidance only; no targeted LLM/supervisor takeover.
    # - guided-heavy: full guided-agent stack for comparison against lite/baseline.
    "dom-baseline": {
        "ENABLE_ISP": False,
        "ENABLE_INTERACTION_TREE": False,
        "ENABLE_COT_MUTATIONS": False,
        "ENABLE_DELETE_COMMANDER": False,
        "ENABLE_KNOWLEDGE_PERSISTENCE": False,
        "LLM_CLASSIFY": False,
        "LLM_FILL": False,
        "ENABLE_LLM_DIAGNOSTIC": False,
        "TWO_PHASE": False,
        "ENABLE_DEEP_AUDIT": False,
        "ENABLE_DEEP_AUDIT_V2": False,
        "ENABLE_ACTION_FAILURE_MEMORY": False,
        "ENABLE_SIMILARITY_ROUTE_THROTTLING": False,
        "ENABLE_ACTIONABILITY_AWARE_EXPLORATION": False,
        "ENABLE_FAMILY_LOCAL_EXPLORATION_MODE": False,
        "ENABLE_PERIODIC_FAMILY_AUDIT": False,
        "ENABLE_LLM_FAMILY_AUDIT_REVIEWER": False,
        "ENABLE_WORKFLOW_COMMITMENT_POLICY": False,
        "ENABLE_ADAPTIVE_EXPLORATION_PROFILE": False,
        "ENABLE_FRONTIER_PRIORITY_POLICY": False,
        "ENABLE_STUCK_FORM_SUBMIT_GUARD": False,
        "ENABLE_LARGE_FORM_SUBMIT_FIRST": False,
        "ENABLE_SEED_URLS": False,
        "ENABLE_PRESEED": False,
        "ENABLE_STRUCTURED_OBSERVER": False,
        "ENABLE_GRAPH_PLAN_CONTEXT": False,
        "ENABLE_WIDGET_INTERACTION_TEACHER": False,
        "ENABLE_WORKFLOW_OPPORTUNITY_ACTIONS": False,
        "ENABLE_BDD_WORKFLOW_PLANNER": False,
        "ENABLE_LOGIC_SENSING_TEMPLATES": False,
        "ENABLE_LOGIC_SENSING_LLM_ESCALATION": False,
        "ENABLE_WORKFLOW_SUCCESS_REFLECTION": False,
        "ENABLE_WORKFLOW_TODO_LEDGER": False,
        "ENABLE_ROLE_VALUE_SWITCHING": False,
        "ENABLE_ROLE_CYCLE_EXPLORATION": False,
        "ENABLE_STUCK_VIRTUAL_ROLE_TASKS": False,
        "ENABLE_TARGETED_OPPORTUNITY_TRIGGER": False,
        "ENABLE_TARGETED_TASK_FILTER": False,
        "TARGETED_REJECT_NAV_TASKS": False,
        "ENABLE_TARGETED_LIVE_MICRO_PLANNER": False,
        "ENABLE_TARGETED_MICRO_REPAIR": False,
        "ENABLE_ACTION_TYPED_GROUNDING": False,
        "TARGETED_REJECT_WEAK_GROUNDING": False,
        "ENABLE_EARLY_DEEP_AUDIT": False,
        "ENABLE_ADAPTIVE_CANDIDATE_SCORING": False,
        "ENABLE_VERIFIED_PROBE_LOW_GAIN_COOLDOWN": False,
        "ENABLE_VERIFIED_PROBE_PATTERN_COOLDOWN": False,
        "ENABLE_SUPERVISOR_TOOL": False,
    },
    "guided-lite": {
        "ENABLE_ISP": False,
        "ENABLE_INTERACTION_TREE": True,
        "ENABLE_COT_MUTATIONS": False,
        "ENABLE_DELETE_COMMANDER": False,
        "ENABLE_KNOWLEDGE_PERSISTENCE": False,
        "LLM_CLASSIFY": False,
        "LLM_FILL": False,
        "ENABLE_LLM_DIAGNOSTIC": False,
        "TWO_PHASE": False,
        "ENABLE_DEEP_AUDIT": False,
        "ENABLE_DEEP_AUDIT_V2": False,
        "ENABLE_ACTION_FAILURE_MEMORY": True,
        "ENABLE_SIMILARITY_ROUTE_THROTTLING": True,
        "ENABLE_ACTIONABILITY_AWARE_EXPLORATION": True,
        "ENABLE_FAMILY_LOCAL_EXPLORATION_MODE": False,
        "ENABLE_PERIODIC_FAMILY_AUDIT": False,
        "ENABLE_LLM_FAMILY_AUDIT_REVIEWER": False,
        "ENABLE_WORKFLOW_COMMITMENT_POLICY": False,
        "ENABLE_ADAPTIVE_EXPLORATION_PROFILE": True,
        "ENABLE_FRONTIER_PRIORITY_POLICY": True,
        "ENABLE_STUCK_FORM_SUBMIT_GUARD": True,
        "ENABLE_LARGE_FORM_SUBMIT_FIRST": True,
        "ENABLE_SEED_URLS": False,
        "ENABLE_PRESEED": False,
        "ENABLE_STRUCTURED_OBSERVER": True,
        "ENABLE_GRAPH_PLAN_CONTEXT": True,
        "ENABLE_WIDGET_INTERACTION_TEACHER": True,
        "ENABLE_WORKFLOW_OPPORTUNITY_ACTIONS": True,
        "ENABLE_BDD_WORKFLOW_PLANNER": True,
        "ENABLE_LOGIC_SENSING_TEMPLATES": True,
        "ENABLE_LOGIC_SENSING_LLM_ESCALATION": False,
        "ENABLE_WORKFLOW_SUCCESS_REFLECTION": True,
        "ENABLE_WORKFLOW_TODO_LEDGER": True,
        "ENABLE_ROLE_VALUE_SWITCHING": False,
        "ENABLE_ROLE_CYCLE_EXPLORATION": False,
        "ENABLE_STUCK_VIRTUAL_ROLE_TASKS": True,
        "ENABLE_TARGETED_OPPORTUNITY_TRIGGER": False,
        "ENABLE_TARGETED_TASK_FILTER": False,
        "TARGETED_REJECT_NAV_TASKS": False,
        "ENABLE_TARGETED_LIVE_MICRO_PLANNER": False,
        "ENABLE_TARGETED_MICRO_REPAIR": False,
        "ENABLE_ACTION_TYPED_GROUNDING": False,
        "TARGETED_REJECT_WEAK_GROUNDING": False,
        "ENABLE_EARLY_DEEP_AUDIT": False,
        "ENABLE_ADAPTIVE_CANDIDATE_SCORING": True,
        "ENABLE_VERIFIED_PROBE_LOW_GAIN_COOLDOWN": False,
        "ENABLE_VERIFIED_PROBE_PATTERN_COOLDOWN": False,
        "ENABLE_SUPERVISOR_TOOL": False,
    },
    "guided-heavy": {
        "ENABLE_ISP": True,
        "ENABLE_INTERACTION_TREE": True,
        "ENABLE_COT_MUTATIONS": True,
        "ENABLE_DELETE_COMMANDER": True,
        "ENABLE_KNOWLEDGE_PERSISTENCE": False,
        "LLM_CLASSIFY": True,
        "LLM_FILL": True,
        "ENABLE_LLM_DIAGNOSTIC": True,
        "TWO_PHASE": True,
        "ENABLE_DEEP_AUDIT": False,
        "ENABLE_DEEP_AUDIT_V2": True,
        "ENABLE_ACTION_FAILURE_MEMORY": True,
        "ENABLE_SIMILARITY_ROUTE_THROTTLING": True,
        "ENABLE_ACTIONABILITY_AWARE_EXPLORATION": True,
        "ENABLE_FAMILY_LOCAL_EXPLORATION_MODE": True,
        "ENABLE_PERIODIC_FAMILY_AUDIT": True,
        "ENABLE_LLM_FAMILY_AUDIT_REVIEWER": True,
        "ENABLE_WORKFLOW_COMMITMENT_POLICY": True,
        "ENABLE_ADAPTIVE_EXPLORATION_PROFILE": True,
        "ENABLE_FRONTIER_PRIORITY_POLICY": True,
        "ENABLE_STUCK_FORM_SUBMIT_GUARD": True,
        "ENABLE_LARGE_FORM_SUBMIT_FIRST": True,
        "ENABLE_SEED_URLS": False,
        "ENABLE_PRESEED": False,
        "ENABLE_STRUCTURED_OBSERVER": True,
        "ENABLE_GRAPH_PLAN_CONTEXT": True,
        "ENABLE_WIDGET_INTERACTION_TEACHER": True,
        "ENABLE_WORKFLOW_OPPORTUNITY_ACTIONS": True,
        "ENABLE_BDD_WORKFLOW_PLANNER": True,
        "ENABLE_LOGIC_SENSING_TEMPLATES": True,
        "ENABLE_LOGIC_SENSING_LLM_ESCALATION": False,
        "ENABLE_WORKFLOW_SUCCESS_REFLECTION": True,
        "ENABLE_WORKFLOW_TODO_LEDGER": True,
        "ENABLE_ROLE_VALUE_SWITCHING": True,
        "ENABLE_ROLE_CYCLE_EXPLORATION": True,
        "ENABLE_STUCK_VIRTUAL_ROLE_TASKS": True,
        "ENABLE_TARGETED_OPPORTUNITY_TRIGGER": True,
        "TARGETED_OPPORTUNITY_WORKFLOW_GATE": True,
        "ENABLE_TARGETED_TASK_FILTER": True,
        "TARGETED_REJECT_NAV_TASKS": True,
        "ENABLE_TARGETED_LIVE_MICRO_PLANNER": True,
        "ENABLE_TARGETED_MICRO_REPAIR": True,
        "ENABLE_ACTION_TYPED_GROUNDING": True,
        "TARGETED_REJECT_WEAK_GROUNDING": True,
        "ENABLE_EARLY_DEEP_AUDIT": False,
        "ENABLE_ADAPTIVE_CANDIDATE_SCORING": True,
        "ENABLE_VERIFIED_PROBE_LOW_GAIN_COOLDOWN": True,
        "ENABLE_VERIFIED_PROBE_PATTERN_COOLDOWN": True,
        "ENABLE_SUPERVISOR_TOOL": True,
    },
    "full":        {"ENABLE_DEEP_AUDIT": False},
    "full+audit":  {"ENABLE_DEEP_AUDIT": True},
    "full+v2":     {"ENABLE_DEEP_AUDIT_V2": True},
    "-itree":      {"ENABLE_INTERACTION_TREE": False, "ENABLE_COT_MUTATIONS": False},
    "-dc":         {"ENABLE_DELETE_COMMANDER": False},
    "-kb":         {"ENABLE_KNOWLEDGE_PERSISTENCE": False},
    "-llm":        {"LLM_CLASSIFY": False, "LLM_FILL": False,
                    "ENABLE_LLM_DIAGNOSTIC": False, "TWO_PHASE": False,
                    "ENABLE_COT_MUTATIONS": False},
    "-isp":        {"ENABLE_ISP": False},
    "-failmem":    {"ENABLE_ACTION_FAILURE_MEMORY": False},
    "-simroute":   {"ENABLE_SIMILARITY_ROUTE_THROTTLING": False},
    "-actaware":   {"ENABLE_ACTIONABILITY_AWARE_EXPLORATION": False},
    "-familymode":{"ENABLE_FAMILY_LOCAL_EXPLORATION_MODE": False},
    "-familyaudit":{"ENABLE_PERIODIC_FAMILY_AUDIT": False},
    "-family":     {"ENABLE_FAMILY_LOCAL_EXPLORATION_MODE": False,
                    "ENABLE_PERIODIC_FAMILY_AUDIT": False,
                    "ENABLE_LLM_FAMILY_AUDIT_REVIEWER": False,
                    "ENABLE_WORKFLOW_COMMITMENT_POLICY": False},
    "-adapprof":   {"ENABLE_ADAPTIVE_EXPLORATION_PROFILE": False},
    "-stuckform":  {"ENABLE_STUCK_FORM_SUBMIT_GUARD": False},
    "-submitfirst":{"ENABLE_LARGE_FORM_SUBMIT_FIRST": False},
    "-adaptivecandidate":{"ENABLE_ADAPTIVE_CANDIDATE_SCORING": False},
    "-twophase":   {"TWO_PHASE": False},
    "-deepaudit":  {"ENABLE_DEEP_AUDIT": False},
    "minimal":     {"LLM_CLASSIFY": False, "LLM_FILL": False,
                    "ENABLE_LLM_DIAGNOSTIC": False, "TWO_PHASE": False,
                    "ENABLE_COT_MUTATIONS": False, "ENABLE_INTERACTION_TREE": False,
                    "ENABLE_DELETE_COMMANDER": False, "ENABLE_KNOWLEDGE_PERSISTENCE": False},
    "full+auditv2":{"ENABLE_DEEP_AUDIT_V2": True, "ENABLE_COV_VISIBLE": False,
                    "ENABLE_SEED_URLS": False, "ENABLE_KNOWLEDGE_PERSISTENCE": False,
                    "ENABLE_VAULT_CREDENTIALS": True},
    "probe-only+verified": {"ENABLE_FAMILY_LOCAL_EXPLORATION_MODE": False,
                            "ENABLE_PERIODIC_FAMILY_AUDIT": False,
                            "ENABLE_LLM_FAMILY_AUDIT_REVIEWER": False,
                            "ENABLE_WORKFLOW_COMMITMENT_POLICY": False},
    "verified-only": {"ENABLE_FAMILY_LOCAL_EXPLORATION_MODE": False,
                      "ENABLE_PERIODIC_FAMILY_AUDIT": False,
                      "ENABLE_LLM_FAMILY_AUDIT_REVIEWER": False,
                      "ENABLE_WORKFLOW_COMMITMENT_POLICY": False},
}

PRESETS["logic-template"] = dict(
    PRESETS["guided-lite"],
    ENABLE_WIDGET_INTERACTION_TEACHER=False,
    ENABLE_WORKFLOW_SUCCESS_REFLECTION=False,
    ENABLE_WORKFLOW_TODO_LEDGER=False,
    ENABLE_ROLE_VALUE_SWITCHING=False,
    ENABLE_ROLE_CYCLE_EXPLORATION=False,
)
PRESETS["reflective-workflow"] = dict(
    PRESETS["guided-lite"],
    ENABLE_WIDGET_INTERACTION_TEACHER=False,
    ENABLE_WORKFLOW_SUCCESS_REFLECTION=True,
    ENABLE_WORKFLOW_TODO_LEDGER=True,
    ENABLE_ROLE_VALUE_SWITCHING=False,
    ENABLE_ROLE_CYCLE_EXPLORATION=False,
)
PRESETS["role-value"] = dict(
    PRESETS["guided-lite"],
    ENABLE_WIDGET_INTERACTION_TEACHER=False,
    ENABLE_WORKFLOW_SUCCESS_REFLECTION=True,
    ENABLE_WORKFLOW_TODO_LEDGER=True,
    ENABLE_STATE_TRANSITION_AWARENESS=False,
    ENABLE_ROLE_VALUE_SWITCHING=True,
    ENABLE_ROLE_CYCLE_EXPLORATION=True,
    ENABLE_STUCK_VIRTUAL_ROLE_TASKS=True,
    ENABLE_FAMILY_LOCAL_EXPLORATION_MODE=True,
)
PRESETS["aligned-planning"] = dict(
    PRESETS["role-value"],
    ENABLE_TARGETED_OPPORTUNITY_TRIGGER=True,
    TARGETED_OPPORTUNITY_WORKFLOW_GATE=True,
    ENABLE_ONLINE_ATTENTION_AUDIT=False,
    ENABLE_TARGETED_TASK_FILTER=True,
    TARGETED_REJECT_NAV_TASKS=True,
    ENABLE_TARGETED_LIVE_MICRO_PLANNER=True,
    ENABLE_TARGETED_MICRO_REPAIR=True,
    ENABLE_ACTION_TYPED_GROUNDING=True,
    TARGETED_REJECT_WEAK_GROUNDING=True,
)
PRESETS["online-attention"] = dict(
    PRESETS["role-value"],
    ENABLE_TARGETED_OPPORTUNITY_TRIGGER=False,
    TARGETED_OPPORTUNITY_WORKFLOW_GATE=False,
    ENABLE_ONLINE_ATTENTION_AUDIT=True,
    ENABLE_TARGETED_TASK_FILTER=False,
    TARGETED_REJECT_NAV_TASKS=False,
    ENABLE_TARGETED_LIVE_MICRO_PLANNER=False,
    ENABLE_TARGETED_MICRO_REPAIR=False,
    ENABLE_ACTION_TYPED_GROUNDING=False,
    TARGETED_REJECT_WEAK_GROUNDING=False,
    # Generic widget-interaction teacher: lets the agent LEARN to drive non-text custom
    # widgets (react-select / date / chooser) that rule-based fill cannot — needed for
    # AUTs like KeystoneJS whose admin forms are mostly such widgets. Structural detection,
    # not per-AUT. Gated on stall/novel-widget so it does not over-fire elsewhere.
    ENABLE_WIDGET_INTERACTION_TEACHER=True,
)
# online-attention-broad: online-attention with form focus OFF (the stuck-form /
# large-form-first submit guards that make the agent linger on and retry forms). The
# registration window + coverage-aware saturation stay on (set in parallel_env for both).
# A clean A/B on form focus.
PRESETS["online-attention-broad"] = dict(
    PRESETS["online-attention"],
    ENABLE_STUCK_FORM_SUBMIT_GUARD=False,
    ENABLE_LARGE_FORM_SUBMIT_FIRST=False,
)
# online-attention-broad+role: broad PLUS role cycling generalized beyond gadael
# (ROLE_CYCLE_GENERAL + one switch, set in parallel_env). After the registration window
# lands a fresh CUSTOMER session, a stall switches to the pre-existing ADMIN role — a
# second role's rendered code + a strong refresh. A/B against '-broad' to isolate whether
# role switching breaks the single-role plateau.
PRESETS["online-attention-broad+role"] = dict(
    PRESETS["online-attention-broad"],
)
# online-attention-broad+config: broad PLUS config-mode-switch (CONFIG_SWITCH_RESATURATION,
# set in parallel_env). A committed enum-value delta on admin.htm (loanProcessor / access
# mode) swaps in a parallel implementation stack; re-running flows under it covers
# different backend code. parabank's dark-code lever (enterprise-pattern demo). A/B
# against '-broad' to isolate it.
PRESETS["online-attention-broad+config"] = dict(
    PRESETS["online-attention-broad"],
)
# online-attention-broad+auto: the AGENTIC merge — at a stall the agent picks config
# sweep vs role switch from the affordances it has actually seen (no per-AUT pre-decide).
# parabank naturally hits config, agilefant role. The self-selecting version of +role/+config.
PRESETS["online-attention-broad+auto"] = dict(
    PRESETS["online-attention-broad"],
)
# full-llm: the missing 2x2 cell — targeted task window (aligned-planning) AND
# online attention audit BOTH on. Isolates whether the two LLM decision hooks
# compose (additive) or are redundant/interfering, on top of the shared
# role-value structural+workflow+role base.
PRESETS["full-llm"] = dict(
    PRESETS["aligned-planning"],
    ENABLE_ONLINE_ATTENTION_AUDIT=True,
    # Keep both hooks online/conditional: no timed fallback → the targeted window
    # stays opportunity-gated, so full-llm is not accidentally phased.
    TARGETED_OPPORTUNITY_TIMED_FALLBACK=False,
)
PRESETS["state-transition"] = dict(
    PRESETS["guided-lite"],
    ENABLE_WIDGET_INTERACTION_TEACHER=False,
    ENABLE_WORKFLOW_SUCCESS_REFLECTION=True,
    ENABLE_WORKFLOW_TODO_LEDGER=True,
    ENABLE_STATE_TRANSITION_AWARENESS=True,
    ENABLE_RESOURCE_DEPENDENCY_CHAINS=False,
    ENABLE_ROLE_VALUE_SWITCHING=True,
    ENABLE_ROLE_CYCLE_EXPLORATION=True,
    ENABLE_STUCK_VIRTUAL_ROLE_TASKS=True,
)
PRESETS["resource-chain"] = dict(
    PRESETS["state-transition"],
    ENABLE_RESOURCE_DEPENDENCY_CHAINS=True,
)

KEY_ABLATION_PRESETS = (
    "dom-baseline",
    "guided-lite",
    "logic-template",
    "reflective-workflow",
    "role-value",
    "aligned-planning",
    "online-attention",
    "online-attention-broad",
    "online-attention-broad+role",
    "online-attention-broad+config",
    "online-attention-broad+auto",
    "full-llm",
)


# ── AUTs supported by run_ablation.sh ──
_ABLATION_AUTS = {"timeoff", "nodebb", "petclinic", "keystonejs", "faveo", "mern", "phpmyadmin", "gadael"}


def _find_running_agents() -> list[dict]:
    """Find running agent processes (main.py, run_aiguide_python.sh, run_ablation.sh).

    Returns list of dicts with keys: pid, cmd, elapsed.
    """
    results = []
    try:
        out = subprocess.check_output(
            ["ps", "-eo", "pid=,etimes=,args="], text=True, timeout=5,
        )
        current_pid = os.getpid()
        script_pat = re.compile(r"(^|/)(main\.py|run_aiguide_python\.sh|run_ablation\.sh|run_nodebb\.sh)(\s|$)")
        for line in out.splitlines():
            parts = line.strip().split(None, 2)
            if len(parts) < 3:
                continue
            try:
                pid = int(parts[0])
                elapsed_s = int(parts[1])
            except ValueError:
                continue
            cmd = parts[2]
            if pid == current_pid:
                continue
            if any(noise in cmd for noise in ("launcher.py", "pgrep -af", "ps -eo", "codex --sandbox-policy")):
                continue
            if not script_pat.search(cmd):
                continue
            results.append({
                "pid": pid,
                "elapsed": str(elapsed_s),
                "cmd": cmd[:120],
            })
    except Exception:
        pass
    return results


def _kill_agents(agents: list[dict]) -> int:
    """Kill agent processes. Returns count of successfully killed processes."""
    killed = 0
    for a in agents:
        try:
            os.kill(a["pid"], signal.SIGTERM)
            killed += 1
        except (ProcessLookupError, PermissionError):
            pass
    return killed


def _terminate_agents_gracefully(agents: list[dict], timeout_s: int = 20) -> dict[str, int]:
    """Request graceful shutdown, then hard-kill any stubborn agent processes."""
    terminated = 0
    killed = 0
    for agent in agents:
        try:
            os.kill(agent["pid"], signal.SIGTERM)
            terminated += 1
        except (ProcessLookupError, PermissionError):
            pass

    remaining = {int(agent["pid"]) for agent in agents}
    deadline = time.time() + max(1, timeout_s)
    while remaining and time.time() < deadline:
        finished = set()
        for pid in remaining:
            try:
                os.kill(pid, 0)
            except OSError:
                finished.add(pid)
        remaining -= finished
        if remaining:
            time.sleep(0.5)

    for pid in list(remaining):
        try:
            os.kill(pid, signal.SIGKILL)
            killed += 1
        except OSError:
            pass

    return {"terminated": terminated, "killed": killed, "remaining": len(remaining)}


# ── Whitelist-based env cleaning for terminal spawning ──
# When VS Code is installed as a snap, its environment contains GTK/GIO/LOCPATH
# overrides that crash gnome-terminal with glibc symbol errors from
# /snap/core20.  Instead of blacklisting individual vars, we whitelist only
# the vars that gnome-terminal and the agent scripts actually need.

_TERMINAL_SAFE_VARS = frozenset({
    # user / shell basics
    "HOME", "USER", "LOGNAME", "SHELL", "TERM", "COLORTERM",
    # display
    "DISPLAY", "WAYLAND_DISPLAY", "XAUTHORITY",
    # dbus / session
    "DBUS_SESSION_BUS_ADDRESS", "XDG_RUNTIME_DIR",
    # locale (LANG only — NOT LOCPATH, which snap hijacks)
    "LANG", "LANGUAGE",
    # SSH agent forwarding
    "SSH_AUTH_SOCK",
    # Docker
    "DOCKER_HOST",
})

# Prefixes for agent-specific vars that _build_env() / ALWAYS_ON / scripts set.
_AGENT_VAR_PREFIXES = (
    "AUT_", "MAX_", "ENABLE_", "LLM_", "OPENAI_", "GEMINI_",
    "EARLY_TERMINATION_", "ISTANBUL_", "CONTAINER_NAME",
    "TIMEOUT_MIN", "ABLATION_PROFILE", "PYTHON_BIN",
    "PHASE_SWITCH_", "CAUSAL_", "DEEP_AUDIT_", "TWO_PHASE",
    "HEADED_MODE", "PLAYWRIGHT_",
)
_SCRIPT_SECRET_PREFIXES = (
    "OPENAI_",
    "GEMINI_",
    "AUTH_BOOTSTRAP_USERNAME",
    "AUTH_BOOTSTRAP_PASSWORD",
    "AUT_DEMO_PASSWORD",
)


def _clean_env_for_terminal(env: dict[str, str]) -> dict[str, str]:
    """Build a minimal env for gnome-terminal, free of snap pollution.

    Uses a whitelist: only known-safe system vars and agent-specific vars
    are forwarded.  All snap GTK/GIO/LOCPATH/XDG overrides are dropped so
    gnome-terminal doesn't crash with glibc symbol errors.
    """
    clean: dict[str, str] = {}

    # 1. Essential system vars
    for var in _TERMINAL_SAFE_VARS:
        val = env.get(var)
        if val:
            clean[var] = val

    # 2. Clean PATH — drop snap entries
    raw_path = env.get("PATH", "/usr/local/bin:/usr/bin:/bin")
    clean["PATH"] = ":".join(
        p for p in raw_path.split(":") if "/snap/" not in p
    ) or "/usr/local/bin:/usr/bin:/bin"

    # 3. Agent-specific vars (set by _build_env / ALWAYS_ON / feature toggles)
    for key, val in env.items():
        if any(key.startswith(pfx) for pfx in _AGENT_VAR_PREFIXES):
            clean[key] = val

    return clean


class AblationLauncher(tk.Tk):

    # ── Color palette (Catppuccin Mocha-inspired) ──
    BG         = "#1e1e2e"   # base background
    BG_CARD    = "#282840"   # card / section background
    BG_INPUT   = "#313244"   # input field background
    FG         = "#cdd6f4"   # primary text
    FG_DIM     = "#a6adc8"   # secondary / dimmed text
    ACCENT     = "#89b4fa"   # primary accent (blue)
    ACCENT_HVR = "#74c7ec"   # hover accent
    GREEN      = "#a6e3a1"   # success / on
    RED        = "#f38ba8"   # error / danger
    YELLOW     = "#f9e2af"   # warning
    SURFACE    = "#45475a"   # separator / border
    OVERLAY    = "#585b70"   # hover overlay

    def __init__(self):
        super().__init__()
        self.title("AI Guide — Ablation Experiment Launcher")
        self.configure(bg=self.BG)
        # Allow horizontal resizing so scrollable canvas can match window width
        self.resizable(True, False)
        self._setup_fonts()
        self._setup_styles()
        self._build_ui()
        # Ensure canvas window gets an initial width after layout
        self.after(50, self._init_canvas_width)
        self.after(500, self._check_running_on_startup)

    # ---- Fonts ----

    def _setup_fonts(self):
        self._font_title = tkfont.Font(family="Helvetica", size=16, weight="bold")
        self._font_section = tkfont.Font(family="Helvetica", size=11, weight="bold")
        self._font_body = tkfont.Font(family="Helvetica", size=10)
        self._font_small = tkfont.Font(family="Helvetica", size=9)
        self._font_mono = tkfont.Font(family="Courier", size=9)
        self._font_btn = tkfont.Font(family="Helvetica", size=10, weight="bold")

    # ---- ttk styles ----

    def _setup_styles(self):
        s = ttk.Style(self)
        s.theme_use("clam")

        # General frame
        s.configure("Card.TFrame", background=self.BG_CARD)
        s.configure("TFrame", background=self.BG)
        s.configure("TLabel", background=self.BG, foreground=self.FG,
                     font=self._font_body)
        s.configure("Dim.TLabel", background=self.BG, foreground=self.FG_DIM,
                     font=self._font_small)
        s.configure("Card.TLabel", background=self.BG_CARD, foreground=self.FG,
                     font=self._font_body)
        s.configure("CardDim.TLabel", background=self.BG_CARD, foreground=self.FG_DIM,
                     font=self._font_small)
        s.configure("Section.TLabel", background=self.BG, foreground=self.ACCENT,
                     font=self._font_section)
        s.configure("Title.TLabel", background=self.BG, foreground=self.FG,
                     font=self._font_title)

        # Checkbutton (toggle style)
        s.configure("Toggle.TCheckbutton",
                     background=self.BG_CARD, foreground=self.FG,
                     font=self._font_body, indicatormargin=6)
        s.map("Toggle.TCheckbutton",
              background=[("active", self.BG_CARD)],
              foreground=[("active", self.ACCENT)])

        # Combobox
        s.configure("TCombobox",
                     fieldbackground=self.BG_INPUT, background=self.BG_INPUT,
                     foreground=self.FG, selectbackground=self.ACCENT,
                     selectforeground=self.BG, arrowcolor=self.ACCENT)
        s.map("TCombobox",
              fieldbackground=[("readonly", self.BG_INPUT)],
              foreground=[("readonly", self.FG)])
        # Combobox dropdown listbox
        self.option_add("*TCombobox*Listbox.background", self.BG_INPUT)
        self.option_add("*TCombobox*Listbox.foreground", self.FG)
        self.option_add("*TCombobox*Listbox.selectBackground", self.ACCENT)
        self.option_add("*TCombobox*Listbox.selectForeground", self.BG)

        # Spinbox
        s.configure("TSpinbox",
                     fieldbackground=self.BG_INPUT, background=self.BG_INPUT,
                     foreground=self.FG, arrowcolor=self.ACCENT)

        # Buttons
        s.configure("Accent.TButton",
                     background=self.ACCENT, foreground=self.BG,
                     font=self._font_btn, padding=(16, 8))
        s.map("Accent.TButton",
              background=[("active", self.ACCENT_HVR), ("pressed", self.ACCENT_HVR)])

        s.configure("Outline.TButton",
                     background=self.BG_CARD, foreground=self.FG,
                     font=self._font_body, padding=(12, 6),
                     bordercolor=self.SURFACE, borderwidth=1)
        s.map("Outline.TButton",
              background=[("active", self.SURFACE)],
              foreground=[("active", self.ACCENT)])

        s.configure("Preset.TButton",
                     background=self.SURFACE, foreground=self.FG,
                     font=self._font_small, padding=(8, 4))
        s.map("Preset.TButton",
              background=[("active", self.OVERLAY)],
              foreground=[("active", self.ACCENT)])

        s.configure("Kill.TButton",
                     background=self.RED, foreground=self.BG,
                     font=self._font_btn, padding=(12, 6))
        s.map("Kill.TButton",
              background=[("active", "#e06080")])

        # Separator
        s.configure("TSeparator", background=self.SURFACE)

    # ---- UI construction ----

    def _build_ui(self):
        # Scrollable outer container (Canvas + vertical scrollbar)
        container = ttk.Frame(self)
        container.pack(fill="both", expand=True)

        canvas = tk.Canvas(container, bg=self.BG, highlightthickness=0)
        vscroll = ttk.Scrollbar(container, orient="vertical", command=canvas.yview)
        canvas.configure(yscrollcommand=vscroll.set)
        vscroll.pack(side="right", fill="y")
        canvas.pack(side="left", fill="both", expand=True)

        # Inner frame placed inside canvas where the UI will be built
        outer = ttk.Frame(canvas, padding=16)
        self._scroll_canvas = canvas
        self._canvas_window = canvas.create_window((0, 0), window=outer, anchor="nw")

        # Ensure the inner frame width follows the canvas width
        def _on_canvas_config(event, canvas=canvas):
            try:
                canvas.itemconfig(self._canvas_window, width=event.width)
            except Exception:
                pass
        canvas.bind("<Configure>", _on_canvas_config)

        # Update scrollregion whenever inner frame changes size
        def _on_frame_config(event, canvas=canvas, frame=outer):
            try:
                canvas.configure(scrollregion=canvas.bbox("all"))
            except Exception:
                pass
        outer.bind("<Configure>", _on_frame_config)

        # Bind mouse enter/leave to enable/disable global mousewheel handling
        outer.bind("<Enter>", lambda e: self._bind_mousewheel())
        outer.bind("<Leave>", lambda e: self._unbind_mousewheel())

        # ── Header ──
        hdr = ttk.Frame(outer)
        hdr.pack(fill="x", pady=(0, 12))
        ttk.Label(hdr, text="🧪  Ablation Experiment Launcher",
                  style="Title.TLabel").pack(side="left")
        self._status_lbl = ttk.Label(hdr, text="", style="Dim.TLabel")
        self._status_lbl.pack(side="right")

        ttk.Separator(outer, orient="horizontal").pack(fill="x", pady=(0, 12))

        # ── AUT Selector Card ──
        self._build_aut_section(outer)

        # ── Feature Toggles ──
        self._build_feature_section(outer)

        # ── Presets ──
        self._build_presets_section(outer)

        # ── Parameters ──
        self._build_params_section(outer)

        # ── Batch Mode ──
        self._build_batch_section(outer)

        ttk.Separator(outer, orient="horizontal").pack(fill="x", pady=(8, 8))

        # ── Coverage Monitor ──
        self._build_coverage_section(outer)

        ttk.Separator(outer, orient="horizontal").pack(fill="x", pady=(8, 8))

        # ── Graph Viewer (PlantTree + WebGraph) ──
        self._build_graph_viewer_section(outer)

        ttk.Separator(outer, orient="horizontal").pack(fill="x", pady=(8, 8))

        # ── Command Preview ──
        self._build_command_section(outer)

        # ── Action Buttons ──
        self._build_action_bar(outer)

    # -- AUT selector --

    def _build_aut_section(self, parent):
        ttk.Label(parent, text="TARGET APPLICATION", style="Section.TLabel").pack(
            anchor="w", pady=(0, 6))

        card = tk.Frame(parent, bg=self.BG_CARD, highlightbackground=self.SURFACE,
                        highlightthickness=1, padx=16, pady=12)
        card.pack(fill="x", pady=(0, 12))

        top = tk.Frame(card, bg=self.BG_CARD)
        top.pack(fill="x")

        tk.Label(top, text="AUT:", bg=self.BG_CARD, fg=self.FG_DIM,
                 font=self._font_small).grid(row=0, column=0, sticky="w")
        self.aut_var = tk.StringVar(value="timeoff")
        self.aut_combo = ttk.Combobox(
            top, textvariable=self.aut_var,
            values=list(AUTS.keys()), state="readonly", width=16,
        )
        self.aut_combo.grid(row=0, column=1, padx=(6, 24), sticky="w")
        self.aut_combo.bind("<<ComboboxSelected>>", self._on_aut_change)

        tk.Label(top, text="Port:", bg=self.BG_CARD, fg=self.FG_DIM,
                 font=self._font_small).grid(row=0, column=2, sticky="w")
        self.port_label = tk.Label(top, text="3001", bg=self.BG_CARD, fg=self.ACCENT,
                                   font=self._font_body, width=6, anchor="w")
        self.port_label.grid(row=0, column=3, padx=(4, 24))

        tk.Label(top, text="Coverage:", bg=self.BG_CARD, fg=self.FG_DIM,
                 font=self._font_small).grid(row=0, column=4, sticky="w")
        self.cov_label = tk.Label(top, text="Istanbul (JS)", bg=self.BG_CARD,
                                  fg=self.GREEN, font=self._font_body, anchor="w")
        self.cov_label.grid(row=0, column=5, padx=(4, 0))

        tk.Label(
            card,
            text=benchmark_target_status_text(),
            bg=self.BG_CARD,
            fg=self.FG_DIM,
            font=self._font_small,
            anchor="w",
        ).pack(fill="x", pady=(8, 0))

    # -- Feature toggles --

    def _build_feature_section(self, parent):
        ttk.Label(parent, text="FEATURE TOGGLES", style="Section.TLabel").pack(
            anchor="w", pady=(0, 6))

        card = tk.Frame(parent, bg=self.BG_CARD, highlightbackground=self.SURFACE,
                        highlightthickness=1, padx=16, pady=12)
        card.pack(fill="x", pady=(0, 12))

        self.feat_vars: dict[str, tk.BooleanVar] = {}
        feature_meta = {env_var: (label, default) for env_var, label, default in FEATURES}
        assigned: set[str] = set()
        grouped_specs: list[tuple[str, list[str]]] = []
        for group_name, env_vars in FEATURE_GROUPS:
            present = [env_var for env_var in env_vars if env_var in feature_meta]
            if present:
                grouped_specs.append((group_name, present))
                assigned.update(present)
        remaining = [env_var for env_var, _label, _default in FEATURES if env_var not in assigned]
        if remaining:
            grouped_specs.append(("Other", remaining))

        groups_wrap = tk.Frame(card, bg=self.BG_CARD)
        groups_wrap.pack(fill="x")

        group_cols = 2
        for group_idx, (group_name, env_vars) in enumerate(grouped_specs):
            group = tk.Frame(
                groups_wrap,
                bg=self.BG_CARD,
                highlightbackground=self.SURFACE,
                highlightthickness=1,
                padx=12,
                pady=10,
            )
            r, c = divmod(group_idx, group_cols)
            group.grid(row=r, column=c, sticky="nsew", padx=(0, 12) if c == 0 else (0, 0), pady=(0, 10))
            groups_wrap.grid_columnconfigure(c, weight=1)

            tk.Label(
                group,
                text=group_name,
                bg=self.BG_CARD,
                fg=self.ACCENT,
                font=self._font_small,
                anchor="w",
            ).pack(anchor="w", pady=(0, 6))

            for env_var in env_vars:
                label, default = feature_meta[env_var]
                var = tk.BooleanVar(value=default)
                self.feat_vars[env_var] = var
                cb = tk.Checkbutton(
                    group, text=label, variable=var,
                    bg=self.BG_CARD, fg=self.FG, selectcolor=self.BG_INPUT,
                    activebackground=self.BG_CARD, activeforeground=self.ACCENT,
                    font=self._font_body, anchor="w",
                    highlightthickness=0, bd=0,
                )
                cb.pack(anchor="w", fill="x", pady=2)

    # -- Presets --

    def _build_presets_section(self, parent):
        ttk.Label(parent, text="QUICK PRESETS", style="Section.TLabel").pack(
            anchor="w", pady=(0, 6))

        row = ttk.Frame(parent)
        row.pack(fill="x", pady=(0, 12))

        self._preset_btns: dict[str, ttk.Button] = {}
        for name in KEY_ABLATION_PRESETS:
            if name not in PRESETS:
                continue
            btn = ttk.Button(row, text=name, style="Preset.TButton",
                             command=lambda n=name: self._apply_preset(n))
            btn.pack(side="left", padx=(0, 6))
            self._preset_btns[name] = btn

    # -- Parameters --

    def _build_params_section(self, parent):
        ttk.Label(parent, text="PARAMETERS", style="Section.TLabel").pack(
            anchor="w", pady=(0, 6))

        card = tk.Frame(parent, bg=self.BG_CARD, highlightbackground=self.SURFACE,
                        highlightthickness=1, padx=16, pady=12)
        card.pack(fill="x", pady=(0, 12))

        tk.Label(card, text="Timeout (min):", bg=self.BG_CARD, fg=self.FG_DIM,
                 font=self._font_small).grid(row=0, column=0, sticky="w")
        self.timeout_var = tk.IntVar(value=120)
        ttk.Spinbox(card, from_=10, to=600, textvariable=self.timeout_var,
                     width=8).grid(row=0, column=1, padx=(6, 32))

        tk.Label(card, text="Max Steps:", bg=self.BG_CARD, fg=self.FG_DIM,
                 font=self._font_small).grid(row=0, column=2, sticky="w")
        self.maxstep_var = tk.IntVar(value=1000)
        self._steps_spinbox = ttk.Spinbox(card, from_=50, to=99999,
                                           textvariable=self.maxstep_var, width=8)
        self._steps_spinbox.grid(row=0, column=3, padx=(6, 32))

        tk.Label(card, text="Deep Audit (min):", bg=self.BG_CARD, fg=self.FG_DIM,
                 font=self._font_small).grid(row=0, column=4, sticky="w")
        self.deep_audit_var = tk.IntVar(value=30)
        ttk.Spinbox(card, from_=5, to=120, textvariable=self.deep_audit_var,
                     width=8).grid(row=0, column=5, padx=(6, 0))

        tk.Label(card, text="Workflow stall:", bg=self.BG_CARD, fg=self.FG_DIM,
                 font=self._font_small).grid(row=1, column=0, sticky="w", pady=(10, 0))
        self.workflow_opp_stall_var = tk.IntVar(value=2)
        ttk.Spinbox(card, from_=1, to=100, textvariable=self.workflow_opp_stall_var,
                     width=8).grid(row=1, column=1, padx=(6, 32), pady=(10, 0))

        tk.Label(card, text="Workflow wait (s):", bg=self.BG_CARD, fg=self.FG_DIM,
                 font=self._font_small).grid(row=1, column=2, sticky="w", pady=(10, 0))
        self.workflow_opp_elapsed_var = tk.IntVar(value=60)
        ttk.Spinbox(card, from_=0, to=3600, textvariable=self.workflow_opp_elapsed_var,
                     width=8).grid(row=1, column=3, padx=(6, 32), pady=(10, 0))

        tk.Label(card, text="Outcome window:", bg=self.BG_CARD, fg=self.FG_DIM,
                 font=self._font_small).grid(row=1, column=4, sticky="w", pady=(10, 0))
        self.workflow_opp_window_var = tk.IntVar(value=4)
        ttk.Spinbox(card, from_=1, to=100, textvariable=self.workflow_opp_window_var,
                     width=8).grid(row=1, column=5, padx=(6, 0), pady=(10, 0))

        tk.Label(card, text="No-gain cooldown:", bg=self.BG_CARD, fg=self.FG_DIM,
                 font=self._font_small).grid(row=2, column=0, sticky="w", pady=(10, 0))
        self.workflow_opp_cooldown_var = tk.IntVar(value=40)
        ttk.Spinbox(card, from_=0, to=9999, textvariable=self.workflow_opp_cooldown_var,
                     width=8).grid(row=2, column=1, padx=(6, 32), pady=(10, 0))

    # -- Coverage monitor --

    def _build_batch_section(self, parent):
        """Build the batch mode section with AUT checkboxes and batch launch button."""
        ttk.Label(parent, text="BATCH MODE", style="Section.TLabel").pack(
            anchor="w", pady=(0, 6))

        card = tk.Frame(parent, bg=self.BG_CARD, highlightbackground=self.SURFACE,
                        highlightthickness=1, padx=16, pady=12)
        card.pack(fill="x", pady=(0, 12))

        desc = tk.Label(card, text="Select AUTs to run sequentially with current settings:",
                        bg=self.BG_CARD, fg=self.FG_DIM, font=self._font_small, anchor="w")
        desc.pack(fill="x", pady=(0, 6))

        # AUT checkboxes in a grid
        grid_frame = tk.Frame(card, bg=self.BG_CARD)
        grid_frame.pack(fill="x", pady=(0, 8))

        self._batch_vars: dict[str, tk.BooleanVar] = {}
        cols = 4
        for idx, aut_name in enumerate(AUTS):
            var = tk.BooleanVar(value=False)
            self._batch_vars[aut_name] = var
            info = AUTS[aut_name]
            label_text = f"{aut_name} (:{info['port']})"
            cb = tk.Checkbutton(
                grid_frame, text=label_text, variable=var,
                bg=self.BG_CARD, fg=self.FG, selectcolor=self.BG_INPUT,
                activebackground=self.BG_CARD, activeforeground=self.ACCENT,
                font=self._font_body, anchor="w",
                highlightthickness=0, bd=0,
            )
            r, c = divmod(idx, cols)
            cb.grid(row=r, column=c, sticky="w", padx=(0, 24), pady=2)

        # Buttons row
        btn_row = tk.Frame(card, bg=self.BG_CARD)
        btn_row.pack(fill="x")

        ttk.Button(btn_row, text="Select All", style="Preset.TButton",
                   command=self._batch_select_all).pack(side="left", padx=(0, 6))
        ttk.Button(btn_row, text="Deselect All", style="Preset.TButton",
                   command=self._batch_deselect_all).pack(side="left", padx=(0, 16))
        ttk.Button(btn_row, text="🚀  Batch Launch", style="Accent.TButton",
                   command=self._batch_launch).pack(side="right")

    def _batch_select_all(self):
        for var in self._batch_vars.values():
            var.set(True)

    def _batch_deselect_all(self):
        for var in self._batch_vars.values():
            var.set(False)

    def _build_env_for_aut(self, aut_name: str) -> dict[str, str]:
        """Build env dict for a specific AUT using current feature/param settings."""
        orig_aut = self.aut_var.get()
        self.aut_var.set(aut_name)
        env = self._build_env()
        self.aut_var.set(orig_aut)
        return env

    def _batch_launch(self):
        """Launch selected AUTs sequentially in a single terminal."""
        selected = [name for name, var in self._batch_vars.items() if var.get()]
        if not selected:
            messagebox.showwarning("Batch Launch", "No AUTs selected.")
            return

        profile = self._detect_profile()

        # Pre-flight: check for running agents
        agents = _find_running_agents()
        if agents:
            lines = [f"  PID {a['pid']}  {a['cmd']}" for a in agents]
            msg = (
                f"Detected {len(agents)} running agent process(es):\n\n"
                + "\n".join(lines)
                + "\n\nKill them before batch launch?  (Yes = kill & continue, No = abort)"
            )
            if messagebox.askyesno("Running Agents — Clear?", msg):
                killed = _kill_agents(agents)
                import time; time.sleep(1)
                messagebox.showinfo("Cleared", f"Sent SIGTERM to {killed} process(es).")
            else:
                return

        confirm = messagebox.askyesno(
            "Batch Launch",
            f"Launch batch experiment?\n\n"
            f"  AUTs:    {', '.join(selected)}\n"
            f"  Profile: {profile}\n"
            f"  Timeout: {self.timeout_var.get()} min each\n"
            f"  Steps:   {self.maxstep_var.get()}\n\n"
            f"This will run {len(selected)} AUTs sequentially."
        )
        if not confirm:
            return

        # Generate batch script
        script_lines = [
            "#!/bin/bash",
            "# Do NOT use set -e: one AUT failure must not abort the batch",
            f"cd {SCRIPT_DIR}",
            f'echo "═══════════════════════════════════════════════════"',
            f'echo "  Batch Run: {len(selected)} AUTs — Profile: {profile}"',
            f'echo "═══════════════════════════════════════════════════"',
            "",
        ]

        for i, aut_name in enumerate(selected, 1):
            env = self._build_env_for_aut(aut_name)
            info = AUTS[aut_name]
            compose_file = str(SCRIPT_DIR / info["compose"])

            script_lines.append(f'echo ""')
            script_lines.append(f'echo "━━━ [{i}/{len(selected)}] Starting: {aut_name} ━━━"')
            script_lines.append(f'echo ""')

            # Export env vars
            for key in sorted(env.keys()):
                if (
                    any(key.startswith(pfx) for pfx in _AGENT_VAR_PREFIXES)
                    and not any(key.startswith(pfx) for pfx in _SCRIPT_SECRET_PREFIXES)
                ):
                    val = env[key].replace("'", "'\\''")
                    script_lines.append(f"export {key}='{val}'")

            script_lines.append("")

            # Docker compose up
            script_lines.append(f'echo "[Batch] docker-compose clean: {aut_name}"')
            script_lines.append(f"docker compose -f {compose_file} down -v --remove-orphans >/dev/null 2>&1 || true")
            script_lines.append(f'echo "[Batch] docker-compose up: {aut_name}"')
            compose_up = "up -d --build" if info.get("build_on_start") else "up -d"
            script_lines.append(f"docker compose -f {compose_file} {compose_up}")

            # Health check wait
            script_lines.append(f'echo "[Batch] Waiting for {aut_name} health check..."')
            script_lines.append(f"for _i in $(seq 1 300); do")
            script_lines.append(f"  curl -sf -o /dev/null {info['health']} && echo '[Batch] {aut_name} ready' && break")
            script_lines.append(f"  sleep 1")
            script_lines.append(f"done")

            # Seed command if applicable
            seed_cmd = info.get("seed_cmd", "")
            if seed_cmd:
                script_lines.append(seed_cmd)
            auth_bootstrap = info.get("auth_bootstrap")
            auth_bootstrap_script = str(auth_bootstrap.get("script") or "").strip() if auth_bootstrap else ""
            if auth_bootstrap_script:
                script_lines.append(
                    "if [ \"${ENABLE_AUTH_BOOTSTRAP:-0}\" = \"1\" ]; then "
                    f"bash {SCRIPT_DIR / auth_bootstrap['script']}; "
                    "if [ -n \"${AUTH_BOOTSTRAP_STATE_FILE:-}\" ] && [ -f \"${AUTH_BOOTSTRAP_STATE_FILE}\" ]; then "
                    "set -a; . \"${AUTH_BOOTSTRAP_STATE_FILE}\"; set +a; "
                    "fi; "
                    "fi"
                )

            script_lines.append("")

            # Run agent (|| true to prevent batch abort on agent failure)
            script_lines.append(f'echo "[Batch] Running agent on {aut_name}..."')
            script_lines.append(f"bash run_aiguide_python.sh || echo '[Batch] WARNING: {aut_name} exited with error (continuing batch)'")

            # Docker compose down
            script_lines.append(f'echo "[Batch] docker-compose down: {aut_name}"')
            script_lines.append(f"docker compose -f {compose_file} down")
            script_lines.append("")
            script_lines.append(f'echo "━━━ [{i}/{len(selected)}] Completed: {aut_name} ━━━"')
            script_lines.append("")

        script_lines.append(f'echo "═══════════════════════════════════════════════════"')
        script_lines.append(f'echo "  Batch Complete: {len(selected)} AUTs finished"')
        script_lines.append(f'echo "═══════════════════════════════════════════════════"')

        # Write temp script
        batch_script = SCRIPT_DIR / "batch_run.sh"
        batch_script.write_text("\n".join(script_lines) + "\n")
        batch_script.chmod(0o755)

        # Build a clean env from the first AUT (just for terminal vars)
        first_env = self._build_env_for_aut(selected[0])
        term_env = _clean_env_for_terminal(first_env)

        try:
            try:
                subprocess.Popen(
                    ["gnome-terminal", "--", "bash", "-c",
                     f"cd {SCRIPT_DIR} && bash batch_run.sh; echo '\\n=== Batch Done. Press Enter ==='; read"],
                    env=term_env,
                )
            except FileNotFoundError:
                subprocess.Popen(
                    ["xterm", "-hold", "-e",
                     f"cd {SCRIPT_DIR} && bash batch_run.sh"],
                    env=term_env,
                )
            messagebox.showinfo("Batch Launched",
                                f"Batch experiment launched in a new terminal.\n\n"
                                f"AUTs: {', '.join(selected)}\n"
                                f"Profile: {profile}\n\n"
                                f"Script: batch_run.sh")
            self._start_auto_refresh()
        except Exception as e:
            messagebox.showerror("Batch Launch Failed", str(e))

    # -- Coverage monitor --

    def _build_coverage_section(self, parent):
        ttk.Label(parent, text="COVERAGE MONITOR", style="Section.TLabel").pack(
            anchor="w", pady=(0, 6))

        card = tk.Frame(parent, bg=self.BG_CARD, highlightbackground=self.SURFACE,
                        highlightthickness=1, padx=16, pady=12)
        card.pack(fill="x", pady=(0, 12))

        # Row 1: status indicators
        row1 = tk.Frame(card, bg=self.BG_CARD)
        row1.pack(fill="x", pady=(0, 6))

        tk.Label(row1, text="Line Coverage:", bg=self.BG_CARD, fg=self.FG_DIM,
             font=self._font_small).grid(row=0, column=0, sticky="w")
        # Allow the coverage label to expand so long counts are visible
        self._cov_line_lbl = tk.Label(row1, text="— %", bg=self.BG_CARD,
                          fg=self.ACCENT, font=self._font_body, anchor="w")
        self._cov_line_lbl.grid(row=0, column=1, padx=(6, 24), sticky="ew")

        tk.Label(row1, text="Branch Coverage:", bg=self.BG_CARD, fg=self.FG_DIM,
             font=self._font_small).grid(row=0, column=2, sticky="w")
        self._cov_branch_lbl = tk.Label(row1, text="— %", bg=self.BG_CARD,
                        fg=self.ACCENT, font=self._font_body, anchor="w")
        self._cov_branch_lbl.grid(row=0, column=3, padx=(6, 24), sticky="ew")

        tk.Label(row1, text="Steps:", bg=self.BG_CARD, fg=self.FG_DIM,
                 font=self._font_small).grid(row=0, column=4, sticky="w")
        self._cov_steps_lbl = tk.Label(row1, text="—", bg=self.BG_CARD,
                                       fg=self.FG, font=self._font_body, width=8, anchor="w")
        self._cov_steps_lbl.grid(row=0, column=5, padx=(6, 24))

        tk.Label(row1, text="Pages:", bg=self.BG_CARD, fg=self.FG_DIM,
                 font=self._font_small).grid(row=0, column=6, sticky="w")
        self._cov_pages_lbl = tk.Label(row1, text="—", bg=self.BG_CARD,
                                       fg=self.FG, font=self._font_body, width=8, anchor="w")
        self._cov_pages_lbl.grid(row=0, column=7, padx=(6, 18))

        tk.Label(row1, text="States:", bg=self.BG_CARD, fg=self.FG_DIM,
                 font=self._font_small).grid(row=0, column=8, sticky="w")
        self._cov_states_lbl = tk.Label(row1, text="—", bg=self.BG_CARD,
                                        fg=self.FG, font=self._font_body, width=8, anchor="w")
        self._cov_states_lbl.grid(row=0, column=9, padx=(6, 0))

        # Make the line and branch columns expandable so long "covered/total" strings fit
        try:
            row1.grid_columnconfigure(1, weight=1)
            row1.grid_columnconfigure(3, weight=1)
        except Exception:
            pass

        # Row 1b: agent stage / phase
        row1b = tk.Frame(card, bg=self.BG_CARD)
        row1b.pack(fill="x", pady=(4, 0))

        tk.Label(row1b, text="Phase:", bg=self.BG_CARD, fg=self.FG_DIM,
                 font=self._font_small).grid(row=0, column=0, sticky="w")
        self._stage_phase_lbl = tk.Label(row1b, text="—", bg=self.BG_CARD,
                                         fg=self.ACCENT, font=self._font_body, width=12, anchor="w")
        self._stage_phase_lbl.grid(row=0, column=1, padx=(6, 24))

        tk.Label(row1b, text="Stage:", bg=self.BG_CARD, fg=self.FG_DIM,
                 font=self._font_small).grid(row=0, column=2, sticky="w")
        self._stage_lbl = tk.Label(row1b, text="—", bg=self.BG_CARD,
                                   fg=self.GREEN, font=self._font_body, width=18, anchor="w")
        self._stage_lbl.grid(row=0, column=3, padx=(6, 24))

        tk.Label(row1b, text="Step:", bg=self.BG_CARD, fg=self.FG_DIM,
                 font=self._font_small).grid(row=0, column=4, sticky="w")
        self._stage_step_lbl = tk.Label(row1b, text="—", bg=self.BG_CARD,
                                        fg=self.FG, font=self._font_body, width=8, anchor="w")
        self._stage_step_lbl.grid(row=0, column=5, padx=(6, 24))

        tk.Label(row1b, text="Elapsed:", bg=self.BG_CARD, fg=self.FG_DIM,
                 font=self._font_small).grid(row=0, column=6, sticky="w")
        self._stage_elapsed_lbl = tk.Label(row1b, text="\u2014", bg=self.BG_CARD,
                                           fg=self.FG, font=self._font_body, width=10, anchor="w")
        self._stage_elapsed_lbl.grid(row=0, column=7, padx=(6, 24))

        tk.Label(row1b, text="Remaining:", bg=self.BG_CARD, fg=self.FG_DIM,
                 font=self._font_small).grid(row=0, column=8, sticky="w")
        self._countdown_lbl = tk.Label(row1b, text="\u2014", bg=self.BG_CARD,
                                       fg=self.YELLOW, font=self._font_body, width=12, anchor="w")
        self._countdown_lbl.grid(row=0, column=9, padx=(6, 0))

        # Row 2: progress bar + controls
        row2 = tk.Frame(card, bg=self.BG_CARD)
        row2.pack(fill="x", pady=(4, 0))

        self._cov_bar = tk.Canvas(row2, height=14, bg=self.BG_INPUT,
                                  highlightthickness=0)
        self._cov_bar.pack(side="left", fill="x", expand=True, padx=(0, 12))
        self._cov_bar.bind("<Configure>", self._draw_coverage_bar)

        ttk.Button(row2, text="🔄 Refresh", style="Preset.TButton",
                   command=self._refresh_coverage).pack(side="right")

        # Coverage state
        self._cov_line_pct = 0.0
        self._cov_branch_pct = 0.0
        self._cov_line_covered = 0
        self._cov_line_total = 0
        self._cov_branch_covered = 0
        self._cov_branch_total = 0
        self._cov_endpoint_error = None
        self._auto_refresh_id = None
        self._countdown_refresh_id = None
        self._latest_agent_status = None

    def _draw_coverage_bar(self, event=None):
        """Draw line/branch coverage as side-by-side bars."""
        c = self._cov_bar
        c.delete("all")
        w = c.winfo_width()
        h = c.winfo_height()
        mid = h // 2

        # Line coverage bar (top half)
        lw = int(w * self._cov_line_pct / 100.0) if self._cov_line_pct > 0 else 0
        c.create_rectangle(0, 0, lw, mid - 1, fill=self.GREEN, outline="")
        _lt = self._cov_line_total
        _line_label = f"Line {self._cov_line_pct:.1f}% ({self._cov_line_covered}/{_lt})" if _lt else f"Line {self._cov_line_pct:.1f}%"
        c.create_text(4, mid // 2, text=_line_label,
                      anchor="w", fill=self.BG, font=self._font_small)

        # Branch coverage bar (bottom half)
        bw = int(w * self._cov_branch_pct / 100.0) if self._cov_branch_pct > 0 else 0
        c.create_rectangle(0, mid + 1, bw, h, fill=self.ACCENT, outline="")
        _bt = self._cov_branch_total
        _branch_label = f"Branch {self._cov_branch_pct:.1f}% ({self._cov_branch_covered}/{_bt})" if _bt else f"Branch {self._cov_branch_pct:.1f}%"
        c.create_text(4, mid + (h - mid) // 2, text=_branch_label,
                      anchor="w", fill=self.BG, font=self._font_small)

    # ---- Mouse wheel / scroll handling for the scrollable UI ----
    def _on_mousewheel(self, event):
        """Handle mouse wheel events and scroll the canvas vertically.

        Supports X11 (<Button-4>/<Button-5>) and <MouseWheel> on Windows/macOS.
        """
        c = getattr(self, "_scroll_canvas", None)
        if not c:
            return
        try:
            if sys.platform.startswith("linux"):
                # X11: event.num == 4 (up) or 5 (down)
                if getattr(event, 'num', None) == 4:
                    delta = -1
                elif getattr(event, 'num', None) == 5:
                    delta = 1
                else:
                    delta = 0
            else:
                # Windows/macOS: event.delta is multiple of 120 (Windows) or small (macOS)
                d = getattr(event, 'delta', 0)
                # Normalize to integer scroll units
                try:
                    delta = int(-1 * (d / 120)) if d else 0
                except Exception:
                    delta = -1 if d > 0 else (1 if d < 0 else 0)
            if delta:
                c.yview_scroll(delta, 'units')
        except Exception:
            pass

    def _bind_mousewheel(self):
        """Bind platform-appropriate mousewheel events to the root while
        the pointer is over the scrollable area."""
        try:
            if sys.platform.startswith("linux"):
                self.bind_all("<Button-4>", self._on_mousewheel)
                self.bind_all("<Button-5>", self._on_mousewheel)
            else:
                self.bind_all("<MouseWheel>", self._on_mousewheel)
        except Exception:
            pass

    def _unbind_mousewheel(self):
        """Unbind previously-bound mousewheel events."""
        try:
            if sys.platform.startswith("linux"):
                self.unbind_all("<Button-4>")
                self.unbind_all("<Button-5>")
            else:
                self.unbind_all("<MouseWheel>")
        except Exception:
            pass

    def _init_canvas_width(self):
        """Set initial canvas window width to avoid clipped/narrow layout.

        Called shortly after UI build when geometry is available.
        """
        try:
            # Ensure geometry values are up-to-date
            self.update_idletasks()
            c = getattr(self, "_scroll_canvas", None)
            if not c:
                return
            w = c.winfo_width()
            if not w or w <= 1:
                # Fallback to root width
                w = self.winfo_width() or 800
            c.itemconfig(self._canvas_window, width=w)
        except Exception:
            pass

    def _find_latest_results_dir(self) -> str | None:
        """Find the most recent results directory."""
        results_base = SCRIPT_DIR / "results"
        aut = self.aut_var.get()
        dirs = _candidate_results_dirs(results_base, aut)
        if not dirs:
            dirs = _candidate_results_dirs(results_base, None)
        for d in dirs:
            return str(d)
        return None

    def _find_latest_results_dir_any(self) -> str | None:
        """Find the most recent results directory across all AUTs."""
        results_base = SCRIPT_DIR / "results"
        dirs = _candidate_results_dirs(results_base, None)
        for d in dirs:
            return str(d)
        return None

    def _find_attachable_results_dir(self) -> str | None:
        """Find the freshest actively-updating run to attach to.

        We only consider runs whose agent_status.json was updated recently and still
        report remaining time. This avoids attaching to stale historical runs that
        happen to have small percentages like 17%.
        """
        results_base = SCRIPT_DIR / "results"
        now = time.time()
        freshest_path: Path | None = None
        freshest_mtime = -1.0

        for candidate in _candidate_results_dirs(results_base, None):
            status_path = candidate / "logs" / "agent_status.json"
            if not status_path.exists():
                continue
            try:
                status_mtime = status_path.stat().st_mtime
                if now - status_mtime > 20 * 60:
                    continue
                with open(status_path) as f:
                    status = json.load(f)
                if int(status.get("remaining_s", 0) or 0) <= 0:
                    continue
            except Exception:
                continue
            if status_mtime > freshest_mtime:
                freshest_mtime = status_mtime
                freshest_path = candidate

        if freshest_path is not None:
            return str(freshest_path)
        return self._find_latest_results_dir_any()

    def _attach_to_running_results(self, results_dir: str | None = None) -> bool:
        """Attach the launcher UI to the freshest persisted run data."""
        target_dir = results_dir or self._find_attachable_results_dir()
        if not target_dir:
            return False

        target_path = Path(target_dir)
        try:
            resolved_path = target_path.resolve()
        except OSError:
            resolved_path = target_path

        inferred_aut = _infer_aut_from_results_dir(resolved_path)
        if inferred_aut and inferred_aut in AUTS:
            self.aut_var.set(inferred_aut)
            self._on_aut_change()

        self._status_lbl.config(
            text=f"Attached: {resolved_path.name}",
            foreground=self.YELLOW,
        )
        self._refresh_coverage()
        self._refresh_graph_images()
        self._start_auto_refresh()
        return True

    def _read_coverage_data(self) -> dict | None:
        """Read coverage.json from the latest results directory that has one."""
        results_base = SCRIPT_DIR / "results"
        aut = self.aut_var.get()
        dirs = _candidate_results_dirs(results_base, aut)
        if not dirs:
            dirs = _candidate_results_dirs(results_base, None)
        for d in dirs:
            cov_path = d / "logs" / "coverage.json"
            if not cov_path.exists():
                continue
            try:
                with open(cov_path) as f:
                    data = json.load(f)
                if isinstance(data, dict) and "summary" in data:
                    # Enrich summary with covered/total counts from vectors
                    cc = data.get("code_coverage", {})
                    lv = cc.get("line_vector", [])
                    bv = cc.get("branch_vector", [])
                    if lv:
                        data["summary"].setdefault("covered_lines", sum(1 for x in lv if x))
                        data["summary"].setdefault("total_lines", len(lv))
                    if bv:
                        data["summary"].setdefault("covered_branches", sum(1 for x in bv if x))
                        data["summary"].setdefault("total_branches", len(bv))
                    return data
            except Exception:
                continue
        return None

    def _read_persisted_coverage(self) -> tuple[dict | None, str | None]:
        """Prefer the freshest persisted run data over live endpoint snapshots.

        coverage.json is the final/periodic coverage snapshot.
        agent_status.json is updated every loop iteration and can be fresher mid-run.
        """
        results_dir = self._find_latest_results_dir()
        if not results_dir:
            return None, None

        results_path = Path(results_dir)
        cov_path = results_path / "logs" / "coverage.json"
        status_path = results_path / "logs" / "agent_status.json"

        cov_data = None
        status_data = None
        cov_mtime = cov_path.stat().st_mtime if cov_path.exists() else -1.0
        status_mtime = status_path.stat().st_mtime if status_path.exists() else -1.0

        if cov_path.exists():
            try:
                with open(cov_path) as f:
                    cov_data = json.load(f)
                if isinstance(cov_data, dict) and "summary" in cov_data:
                    cc = cov_data.get("code_coverage", {})
                    lv = cc.get("line_vector", [])
                    bv = cc.get("branch_vector", [])
                    if lv:
                        cov_data["summary"].setdefault("covered_lines", sum(1 for x in lv if x))
                        cov_data["summary"].setdefault("total_lines", len(lv))
                    if bv:
                        cov_data["summary"].setdefault("covered_branches", sum(1 for x in bv if x))
                        cov_data["summary"].setdefault("total_branches", len(bv))
                else:
                    cov_data = None
            except Exception:
                cov_data = None

        if status_path.exists():
            try:
                with open(status_path) as f:
                    status = json.load(f)
                if isinstance(status, dict) and "coverage" in status:
                    cov = status["coverage"]
                    trust = {}
                    if isinstance(cov_data, dict):
                        summary = cov_data.get("summary") or {}
                        if isinstance(summary, dict):
                            trust = summary.get("coverage_trust") or {}
                    status_data = {
                        "summary": {
                            "line_coverage_rate": cov.get("line_pct", 0.0),
                            "branch_coverage_rate": cov.get("branch_pct", 0.0),
                            "covered_lines": cov.get("covered_lines", 0),
                            "total_lines": cov.get("total_lines", 0),
                            "covered_branches": cov.get("covered_branches", 0),
                            "total_branches": cov.get("total_branches", 0),
                            "coverage_trust": trust,
                        },
                        "step": status.get("step"),
                        "pages": status.get("pages"),
                        "unique_urls": status.get("unique_urls", status.get("pages")),
                        "raw_states": status.get("raw_states"),
                    }
            except Exception:
                status_data = None

        if cov_data and status_data:
            return (status_data, "agent") if status_mtime >= cov_mtime else (cov_data, "file")
        if cov_data:
            return cov_data, "file"
        if status_data:
            return status_data, "agent"
        return None, None

    def _try_live_coverage(self) -> dict | None:
        """Try to fetch live coverage from the AUT's Istanbul endpoint."""
        aut = self.aut_var.get()
        info = AUTS.get(aut, {})
        cov_port = info.get("coverage_port", info.get("port"))
        if not cov_port:
            self._cov_endpoint_error = None
            return None
        url = f"http://localhost:{cov_port}/coverage/object"
        try:
            with urlopen(url, timeout=2) as resp:
                raw = json.loads(resp.read().decode("utf-8"))
            self._cov_endpoint_error = None
            # Parse Istanbul format
            line_vals, branch_vals = [], []
            for _fpath, file_cov in raw.items():
                if not isinstance(file_cov, dict):
                    continue
                if "s" in file_cov:
                    line_vals.extend(file_cov["s"].values())
                if "b" in file_cov:
                    for blist in file_cov["b"].values():
                        if isinstance(blist, list):
                            branch_vals.extend(blist)
                        else:
                            branch_vals.append(blist)
            total_lines = len(line_vals)
            covered_lines = sum(1 for v in line_vals if int(v) > 0)
            total_branches = len(branch_vals)
            covered_branches = sum(1 for v in branch_vals if int(v) > 0)
            return {
                "summary": {
                    "line_coverage_rate": (covered_lines / total_lines * 100.0) if total_lines else 0.0,
                    "branch_coverage_rate": (covered_branches / total_branches * 100.0) if total_branches else 0.0,
                    "covered_lines": covered_lines,
                    "total_lines": total_lines,
                    "covered_branches": covered_branches,
                    "total_branches": total_branches,
                },
                "source": "live",
            }
        except Exception as exc:
            self._cov_endpoint_error = str(exc)
            return None

    def _refresh_coverage(self):
        """Refresh coverage display from file or live endpoint."""
        data, source = self._read_persisted_coverage()

        # Fall back to live Istanbul endpoint only when persisted run data is unavailable.
        if not data:
            data = self._try_live_coverage()
            source = "live"

        if not data or "summary" not in data:
            info = AUTS.get(self.aut_var.get(), {})
            cov_down = bool(
                self._cov_endpoint_error
                and info.get("benchmark_comparable", True)
                and info.get("coverage_ready")
                and info.get("coverage_port")
            )
            empty_text = "Unavailable [DOWN]" if cov_down else "— %"
            empty_color = self.RED if cov_down else self.FG_DIM
            self._cov_line_lbl.config(text=empty_text, fg=empty_color)
            self._cov_branch_lbl.config(text=empty_text, fg=empty_color)
            self._cov_steps_lbl.config(text="—")
            self._cov_pages_lbl.config(text="—")
            self._cov_states_lbl.config(text="—")
            self._cov_line_pct = 0.0
            self._cov_branch_pct = 0.0
            self._cov_line_covered = 0
            self._cov_line_total = 0
            self._cov_branch_covered = 0
            self._cov_branch_total = 0
            self._draw_coverage_bar()
            # Still try to show agent stage even without coverage data
            self._refresh_agent_stage()
            return

        summary = data["summary"]
        line_pct = summary.get("line_coverage_rate", 0.0)
        branch_pct = summary.get("branch_coverage_rate", 0.0)
        steps = summary.get("steps", data.get("steps", data.get("step", "—")))
        pages = summary.get("total_explored_pages", data.get("unique_urls", data.get("pages", "—")))
        raw_states = data.get("raw_states", "—")

        self._cov_line_pct = line_pct
        self._cov_branch_pct = branch_pct
        self._cov_line_covered = int(summary.get("covered_lines", 0))
        self._cov_line_total = int(summary.get("total_lines", 0))
        self._cov_branch_covered = int(summary.get("covered_branches", 0))
        self._cov_branch_total = int(summary.get("total_branches", 0))

        # Color code: green > 50%, yellow 20-50%, red < 20%
        line_color = self.GREEN if line_pct > 50 else (self.YELLOW if line_pct > 20 else self.RED)
        branch_color = self.GREEN if branch_pct > 50 else (self.YELLOW if branch_pct > 20 else self.RED)

        src_tag = {"live": " [LIVE]", "agent": " [AGT]"}.get(source, "")
        trust = summary.get("coverage_trust", {}) if isinstance(summary, dict) else {}
        trust_tier = str(trust.get("tier") or "").strip()
        trust_tag = {
            "comparable": " [COMP]",
            "partial": " [PART]",
            "experimental": " [EXPR]",
            "unavailable": " [NONE]",
        }.get(trust_tier, "")
        is_php_cov = "PHP" in AUTS.get(self.aut_var.get(), {}).get("coverage_tool", "")
        _lc, _lt = self._cov_line_covered, self._cov_line_total
        _bc, _bt = self._cov_branch_covered, self._cov_branch_total
        _line_txt = f"{line_pct:.1f}% ({_lc}/{_lt}){src_tag}{trust_tag}" if _lt else f"{line_pct:.1f}%{src_tag}{trust_tag}"
        if _bt:
            _branch_txt = f"{branch_pct:.1f}% ({_bc}/{_bt}){src_tag}{trust_tag}"
        elif is_php_cov:
            _branch_txt = f"N/A{src_tag}{trust_tag}"
            branch_color = self.FG_DIM
        else:
            _branch_txt = f"{branch_pct:.1f}%{src_tag}{trust_tag}"
        self._cov_line_lbl.config(text=_line_txt, fg=line_color)
        self._cov_branch_lbl.config(text=_branch_txt, fg=branch_color)
        self._cov_steps_lbl.config(text=str(steps))
        self._cov_pages_lbl.config(text=str(pages))
        self._cov_states_lbl.config(text=str(raw_states))
        self._draw_coverage_bar()

        # --- Agent stage display (from agent_status.json) ---
        self._refresh_agent_stage()

    def _read_agent_status(self) -> dict | None:
        """Read agent_status.json from the latest results directory."""
        results_dir = self._find_latest_results_dir()
        if not results_dir:
            return None
        status_path = os.path.join(results_dir, "logs", "agent_status.json")
        if not os.path.exists(status_path):
            return None
        try:
            with open(status_path) as f:
                return json.load(f)
        except Exception:
            return None

    @staticmethod
    def _format_duration(seconds: int) -> str:
        seconds = max(0, int(seconds))
        minutes, secs = divmod(seconds, 60)
        hours, minutes = divmod(minutes, 60)
        return f"{hours}h{minutes:02d}m{secs:02d}s"

    def _render_live_agent_timing(self, status: dict | None):
        """Render elapsed/remaining using absolute timestamps when available."""
        if not status:
            self._stage_elapsed_lbl.config(text="\u2014")
            self._countdown_lbl.config(text="\u2014", fg=self.FG_DIM)
            return

        elapsed_text = str(status.get("elapsed", "\u2014"))
        remaining_text = str(status.get("remaining", "\u2014"))
        remaining_s = status.get("remaining_s")
        now = time.time()

        try:
            started_at = status.get("started_at_epoch")
            if started_at is not None:
                elapsed_s = max(0, int(now - float(started_at)))
                elapsed_text = self._format_duration(elapsed_s)
            elif status.get("elapsed_s") is not None:
                elapsed_text = self._format_duration(int(round(float(status["elapsed_s"]))))
        except Exception:
            pass

        try:
            expected_end = status.get("expected_end_epoch")
            if expected_end is not None:
                remaining_s = max(0, int(float(expected_end) - now))
            elif status.get("status_written_at_epoch") is not None and status.get("remaining_s") is not None:
                remaining_s = max(
                    0,
                    int(float(status["status_written_at_epoch"]) + float(status["remaining_s"]) - now),
                )
            elif remaining_s is not None:
                remaining_s = max(0, int(float(remaining_s)))
            if remaining_s is not None:
                remaining_text = self._format_duration(remaining_s)
        except Exception:
            remaining_s = status.get("remaining_s")

        self._stage_elapsed_lbl.config(text=elapsed_text)

        if remaining_s is not None:
            if remaining_s <= 300:
                cd_color = self.RED
            elif remaining_s <= 600:
                cd_color = self.YELLOW
            else:
                cd_color = self.GREEN
        else:
            cd_color = self.FG_DIM
        self._countdown_lbl.config(text=str(remaining_text), fg=cd_color)

    def _tick_live_agent_timing(self):
        """Refresh elapsed/remaining once per second between full coverage refreshes."""
        self._render_live_agent_timing(self._latest_agent_status)
        self._countdown_refresh_id = self.after(COUNTDOWN_REFRESH_MS, self._tick_live_agent_timing)

    def _refresh_agent_stage(self):
        """Update the agent stage labels from agent_status.json."""
        status = self._read_agent_status()
        self._latest_agent_status = status
        if not status:
            self._stage_phase_lbl.config(text="\u2014", fg=self.FG_DIM)
            self._stage_lbl.config(text="\u2014", fg=self.FG_DIM)
            self._stage_step_lbl.config(text="\u2014")
            self._stage_elapsed_lbl.config(text="\u2014")
            self._countdown_lbl.config(text="\u2014", fg=self.FG_DIM)
            return

        phase = status.get("phase", "—")
        stage = status.get("stage", "—")
        step = status.get("step", "—")

        # Color code phase
        phase_colors = {
            "RULE": self.GREEN,
            "SOLO": self.GREEN,
            "LLM_DIAGNOSIS": self.YELLOW,
            "ABANDON": self.RED,
        }
        phase_color = phase_colors.get(phase, self.FG)
        self._stage_phase_lbl.config(text=phase, fg=phase_color)

        # DeepAudit V2: Prepend level indicator to stage if active
        da_level = status.get("deep_audit_level", -1)
        if da_level >= 0:
            level_labels = {0: "L0", 1: "L1", 2: "L2"}
            level_colors = {0: self.GREEN, 1: self.YELLOW, 2: self.RED}
            level_tag = level_labels.get(da_level, "L?")
            shadow_obs = status.get("shadow_observed", 0)
            shadow_unint = status.get("shadow_uninteracted", 0)
            delta_elem = status.get("delta_elements", 0)
            stage = f"[{level_tag}] {stage}"
            if shadow_obs > 0:
                stage += f"  (👁{shadow_obs}/🔴{shadow_unint}/Δ{delta_elem})"
            self._stage_lbl.config(text=stage, fg=level_colors.get(da_level, self.ACCENT))
        else:
            self._stage_lbl.config(text=stage, fg=self.ACCENT)
        self._stage_step_lbl.config(text=str(step))
        self._render_live_agent_timing(status)

    def _start_auto_refresh(self):
        """Start auto-refreshing coverage every 5 seconds."""
        if self._auto_refresh_id:
            self.after_cancel(self._auto_refresh_id)
            self._auto_refresh_id = None
        if self._countdown_refresh_id is None:
            self._tick_live_agent_timing()
        self._refresh_coverage()
        self._refresh_graph_images()
        self._auto_refresh_id = self.after(AUTO_REFRESH_MS, self._start_auto_refresh)

    def _stop_auto_refresh(self):
        """Stop auto-refreshing coverage."""
        if self._auto_refresh_id:
            self.after_cancel(self._auto_refresh_id)
            self._auto_refresh_id = None
        if self._countdown_refresh_id:
            self.after_cancel(self._countdown_refresh_id)
            self._countdown_refresh_id = None

    # -- Graph viewer (PlantTree + WebGraph) --

    def _build_graph_viewer_section(self, parent):
        ttk.Label(parent, text="GRAPH VIEWER", style="Section.TLabel").pack(
            anchor="w", pady=(0, 6))

        card = tk.Frame(parent, bg=self.BG_CARD, highlightbackground=self.SURFACE,
                        highlightthickness=1, padx=16, pady=12)
        card.pack(fill="x", pady=(0, 12))

        row = tk.Frame(card, bg=self.BG_CARD)
        row.pack(fill="x")

        # PlantTree image
        pt_frame = tk.LabelFrame(row, text="PlanTree", bg=self.BG_CARD, fg=self.FG_DIM,
                                  font=self._font_small, padx=4, pady=4)
        pt_frame.pack(side="left", fill="both", expand=True, padx=(0, 8))
        self._plantree_canvas = tk.Label(pt_frame, text="(no image)", bg=self.BG_INPUT,
                                          fg=self.FG_DIM, font=self._font_small,
                                          width=40, height=10, anchor="center")
        self._plantree_canvas.pack(fill="both", expand=True)

        # WebGraph image
        wg_frame = tk.LabelFrame(row, text="WebGraph", bg=self.BG_CARD, fg=self.FG_DIM,
                                  font=self._font_small, padx=4, pady=4)
        wg_frame.pack(side="left", fill="both", expand=True, padx=(8, 0))
        self._webgraph_canvas = tk.Label(wg_frame, text="(no image)", bg=self.BG_INPUT,
                                          fg=self.FG_DIM, font=self._font_small,
                                          width=40, height=10, anchor="center")
        self._webgraph_canvas.pack(fill="both", expand=True)

        # Keep references so Tk doesn't garbage-collect PhotoImages
        self._plantree_photo = None
        self._webgraph_photo = None

    def _refresh_graph_images(self):
        """Reload plantree.png + webgraph.png from the latest results dir."""
        if not _HAS_PIL:
            return
        results_dir = self._find_latest_results_dir()
        if not results_dir:
            return

        for name, label_widget, attr in [
            ("plantree.png",  self._plantree_canvas,  "_plantree_photo"),
            ("webgraph.png",  self._webgraph_canvas,  "_webgraph_photo"),
        ]:
            img_path = os.path.join(results_dir, "logs", name)
            if not os.path.exists(img_path):
                continue
            try:
                img = Image.open(img_path)
                # Resize to fit thumbnail
                img.thumbnail((360, 200), Image.LANCZOS)
                photo = ImageTk.PhotoImage(img)
                label_widget.config(image=photo, text="")
                setattr(self, attr, photo)  # prevent GC
            except Exception:
                pass

    # -- Command preview --

    def _build_command_section(self, parent):
        self.cmd_text = tk.Text(parent, height=6, width=90, wrap="word",
                                state="disabled",
                                bg=self.BG_INPUT, fg=self.FG, insertbackground=self.FG,
                                font=self._font_mono, relief="flat",
                                highlightbackground=self.SURFACE, highlightthickness=1,
                                padx=10, pady=8)
        self.cmd_text.pack(fill="x", pady=(0, 10))

    # -- Action buttons --

    def _build_action_bar(self, parent):
        bar = ttk.Frame(parent)
        bar.pack(fill="x")

        ttk.Button(bar, text="Preview Command", style="Outline.TButton",
                   command=self._preview).pack(side="left", padx=(0, 8))
        ttk.Button(bar, text="Copy Command", style="Outline.TButton",
                   command=self._copy_cmd).pack(side="left", padx=(0, 8))
        ttk.Button(bar, text="Early Finish", style="Outline.TButton",
                   command=self._early_finish).pack(side="left", padx=(0, 8))

        ttk.Button(bar, text="🚀  Launch", style="Accent.TButton",
                   command=self._launch).pack(side="right")

    # ---- Event handlers ----

    def _on_aut_change(self, _event=None):
        aut = self.aut_var.get()
        info = AUTS.get(aut, {})
        self.port_label.config(text=str(info.get("port", "?")))
        self.cov_label.config(text=info.get("coverage_tool", "?"))

    def _apply_preset(self, name: str):
        overrides = PRESETS.get(name, {})
        # Start from defaults
        for env_var, _label, default in FEATURES:
            self.feat_vars[env_var].set(default)
        # Apply overrides
        for env_var, val in overrides.items():
            if env_var in self.feat_vars:
                self.feat_vars[env_var].set(val)
        # Adjust timeout / steps for specific presets
        if name == "full+auditv2":
            self.timeout_var.set(180)
            # Don't override deep_audit_var — let user set it manually
            self.maxstep_var.set(99999)
            self._steps_spinbox.config(state="disabled")
        elif name == "full+audit":
            self.timeout_var.set(170)
            self._steps_spinbox.config(state="normal")
        elif name in ("aligned-planning", "online-attention", "online-attention-broad", "online-attention-broad+role", "online-attention-broad+config", "online-attention-broad+auto", "full-llm"):
            # LLM-hook profiles run the TEMAC-aligned 60-minute budget.
            self.timeout_var.set(60)
            self._steps_spinbox.config(state="normal")
        else:
            if self.timeout_var.get() in (170, 180):
                self.timeout_var.set(120)
            self._steps_spinbox.config(state="normal")
        self._preview()

    def _build_env(self) -> dict[str, str]:
        """Build the environment variable dict for the launch."""
        env = dict(os.environ)
        aut = self.aut_var.get()
        info = AUTS[aut]

        env["AUT_NAME"] = aut
        env["AUT_PORT"] = str(info["port"])
        env["AUT_HOST"] = "localhost"
        env["CONTAINER_NAME"] = info["container"]
        env["AUT_IMAGE"] = info["image"]
        env["AUT_COMPOSE_FILE"] = str(SCRIPT_DIR / info["compose"])
        env["AUT_COMPOSE_PROJECT_NAME"] = _compose_project_name(aut)
        env["AUT_BUILD_ON_START"] = "1" if info.get("build_on_start") else "0"
        env["SKIP_AUT_STARTUP"] = "1"
        env["AUT_ROOT_URL"] = info.get("root_url", f"http://localhost:{info['port']}/")
        env["AUT_HEALTHCHECK_URL"] = info.get("health", env["AUT_ROOT_URL"])
        env["TIMEOUT_MIN"] = str(self.timeout_var.get())
        env["MAX_STEPS"] = str(self.maxstep_var.get())
        env["MAX_AGENT_STEPS"] = str(self.maxstep_var.get())
        env["DEEP_AUDIT_SECONDS"] = str(self.deep_audit_var.get() * 60)
        env["WORKFLOW_OPPORTUNITY_MIN_STALL_STEPS"] = str(max(1, self.workflow_opp_stall_var.get()))
        env["WORKFLOW_OPPORTUNITY_MIN_ELAPSED_SECONDS"] = str(max(0, self.workflow_opp_elapsed_var.get()))
        env["WORKFLOW_OPPORTUNITY_OUTCOME_WINDOW_STEPS"] = str(max(1, self.workflow_opp_window_var.get()))
        env["WORKFLOW_OPPORTUNITY_NO_GAIN_COOLDOWN_STEPS"] = str(max(0, self.workflow_opp_cooldown_var.get()))
        env["AUT_COVERAGE_TOOL"] = str(info.get("coverage_tool", ""))
        env["AUT_COVERAGE_SCOPE"] = str(info.get("coverage_scope", "full-app"))
        env["AUT_COVERAGE_SERVER_SOURCE_EXCLUDE"] = str(info.get("coverage_server_source_exclude", ""))
        env["AUT_COVERAGE_EXPERIMENTAL"] = "1" if info.get("coverage_experimental") else "0"
        env["AUT_BENCHMARK_COMPARABLE"] = "1" if info.get("benchmark_comparable", True) else "0"
        env["DISABLE_AUTO_COVERAGE_DETECTION"] = "1" if info.get("coverage_experimental") else "0"

        if "coverage_port" in info and not info.get("coverage_experimental"):
            env["ISTANBUL_COVERAGE_URL"] = f"http://localhost:{info['coverage_port']}"
        auth_bootstrap = info.get("auth_bootstrap")
        if auth_bootstrap:
            env["AUTH_BOOTSTRAP_USERNAME"] = auth_bootstrap["username"]
            env["AUTH_BOOTSTRAP_PASSWORD"] = auth_bootstrap["password"]
            env["AUTH_BOOTSTRAP_STATE_FILE"] = f"/tmp/aiguide_auth_bootstrap_{aut_name}.env"
            auth_bootstrap_script = str(auth_bootstrap.get("script") or "").strip()
            if auth_bootstrap_script:
                env["AUTH_BOOTSTRAP_SCRIPT"] = str(SCRIPT_DIR / auth_bootstrap_script)
            if info.get("auth_bootstrap_after_reset"):
                env["AUTH_BOOTSTRAP_AFTER_RESET"] = "1"
        elif info.get("self_bootstrap_urls"):
            env["SELF_BOOTSTRAP_URLS"] = ",".join(info["self_bootstrap_urls"])

        # Always-on
        for k, v in ALWAYS_ON.items():
            env[k] = v

        # Feature toggles
        for env_var, _label, _default in FEATURES:
            env[env_var] = "1" if self.feat_vars[env_var].get() else "0"

        # The single-AUT launcher exposes role-cycle as a checkbox only.  When
        # users run a custom profile with it enabled, provide the same sane
        # defaults that the ablation runner uses so the toggle is effective.
        if env.get("ENABLE_ROLE_CYCLE_EXPLORATION") == "1":
            env.setdefault("ROLE_CYCLE_MODE", "stall")
            env.setdefault("ROLE_CYCLE_ROLES", "account,admin" if aut == "gadael" else "account")
            env.setdefault("ROLE_CYCLE_MIN_STEP", "80")
            env.setdefault("ROLE_CYCLE_MIN_STALL_STEPS", "5")
            env.setdefault("ROLE_CYCLE_MIN_ELAPSED_SECONDS", "180")
            env.setdefault("ROLE_CYCLE_MIN_DWELL_STEPS", "20")
            env.setdefault("ROLE_CYCLE_MAX_SWITCHES", "0")
            env.setdefault("ROLE_SWITCH_VALUE_THRESHOLD", "5.0")
        if (
            aut == "gadael"
            and env.get("ENABLE_ROLE_VALUE_SWITCHING") == "1"
            and env.get("ENABLE_ROLE_CYCLE_EXPLORATION") == "1"
        ):
            env["ENABLE_ROLE_BLOCKED_DONE_RECOVERY"] = "1"
            env["ROLE_BLOCKED_FRONTIER_SWITCH_MIN"] = "5"
            env["ROLE_CYCLE_MIN_ELAPSED_SECONDS"] = "300"
            env["ROLE_CYCLE_MIN_DWELL_STEPS"] = "35"
            env["BDD_WORKFLOW_NO_GAIN_COOLDOWN_STEPS"] = "120"
            env["WORKFLOW_OPPORTUNITY_NO_GAIN_COOLDOWN_STEPS"] = "120"
            env["STUCK_VIRTUAL_ROLE_WINDOW_MIN_ELAPSED_SECONDS"] = "720"
            env["STUCK_VIRTUAL_ROLE_WINDOW_MIN_STALL_STEPS"] = "6"
            env["STUCK_VIRTUAL_ROLE_WINDOW_BUDGET_SECONDS"] = "180"
            env["STUCK_VIRTUAL_ROLE_WINDOW_STOP_ON_NO_GAIN"] = "1"
            env.setdefault("CAPTURE_STEP_SCREENSHOTS", "0")
            env.setdefault("STEP_SCREENSHOT_EVERY_N", "8")
            env.setdefault("OBSERVE_NETWORKIDLE_TIMEOUT_MS", "1200")
            env.setdefault("OBSERVE_DOMCONTENTLOADED_TIMEOUT_MS", "1200")
            env.setdefault("ENABLE_MEMORY_GUARD", "1")
            env.setdefault("MEMORY_GUARD_TREE_RSS_MB", "2200")
            env.setdefault("MEMORY_GUARD_HARD_TREE_RSS_MB", "2600")
            env.setdefault("MEMORY_GUARD_MIN_ELAPSED_SECONDS", "45")
            env.setdefault("MEMORY_GUARD_CHECK_EVERY_STEPS", "1")
            env.setdefault("MEMORY_GUARD_REBUILD_COOLDOWN_STEPS", "4")
            env.setdefault("MEMORY_GUARD_MAX_REBUILDS", "4")
            env.setdefault("HISTORY_TRIM_EVERY_STEPS", "1")
            env.setdefault("STRUCTURED_OBSERVER_MAX_ELEMENTS", "60")
            env.setdefault("BROWSER_HTML_SCOPE", "body")
            env.setdefault("BROWSER_HTML_COMPACT", "1")
            env.setdefault("BROWSER_HTML_MAX_CHARS", "200000")
            env.setdefault("SNAPSHOT_VISIBLE_TEXT_MAX_CHARS", "12000")
        if env.get("ENABLE_STATE_TRANSITION_AWARENESS") == "1":
            env.setdefault("STATE_TRANSITION_STRICT_VERIFY", "1")
            env.setdefault("STATE_TRANSITION_REVISIT_ATTEMPTS", "8")
            env.setdefault("WORKFLOW_TODO_MAX_ATTEMPTS", "6")
        if env.get("ENABLE_RESOURCE_DEPENDENCY_CHAINS") == "1":
            env["ENABLE_STATE_TRANSITION_AWARENESS"] = "1"
            env["STATE_TRANSITION_STRICT_VERIFY"] = "1"
            env["STATE_TRANSITION_REVISIT_ATTEMPTS"] = "4"
            env["STATE_TRANSITION_REQUIRE_COVERAGE_OR_URL"] = "1"
            env["WORKFLOW_TODO_MAX_ATTEMPTS"] = "4"
            env.setdefault("RESOURCE_CHAIN_MIN_STEP", "120")
            env.setdefault("RESOURCE_CHAIN_MIN_STALL_STEPS", "8")

        if auth_bootstrap and env.get("ENABLE_AUTH_BOOTSTRAP", "0") == "1":
            env["ENABLE_SELF_BOOTSTRAP"] = "0"
            env.pop("SELF_BOOTSTRAP_URLS", None)
        elif info.get("self_bootstrap_urls"):
            env["SELF_BOOTSTRAP_URLS"] = ",".join(info["self_bootstrap_urls"])

        # Headed/visible browser mode
        if self.feat_vars.get("HEADED_MODE") and self.feat_vars["HEADED_MODE"].get():
            env["HEADED_MODE"] = "1"
            env["PLAYWRIGHT_HEADLESS"] = "0"
            env["PLAYWRIGHT_SLOW_MO"] = "300"
        else:
            env["HEADED_MODE"] = "0"

        # Detect profile name
        env["ABLATION_PROFILE"] = self._detect_profile()
        env["STRATEGY_NAME"] = env["ABLATION_PROFILE"]

        # Python interpreter — the env that has playwright installed
        env["PYTHON_BIN"] = _resolve_python_bin()

        # Source API key if available
        key_file = _resolve_key_file()
        if key_file is not None:
            try:
                result = subprocess.run(
                    ["bash", "-c", f"source {key_file} && env"],
                    capture_output=True, text=True, timeout=5,
                )
                for line in result.stdout.splitlines():
                    if "=" in line:
                        k, _, v = line.partition("=")
                        if "API_KEY" in k:
                            env[k] = v
            except Exception:
                pass

        # A model-specific key sourced from key.sh takes PRECEDENCE over an inherited
        # OPENAI_API_KEY: a stale key left in the starting shell would otherwise shadow
        # the fresh key.sh value and every LLM call 401s (the 07-07 contamination).
        # Prefer the key matching LLM_MODEL, then any named candidate, then the raw var.
        _model = str(env.get("LLM_MODEL", "") or "").strip().lower()
        _model_slug = re.sub(r"[^a-z0-9]+", "_", _model).strip("_")
        _candidates = []
        if _model_slug:
            _candidates.append(f"OPENAI_API_KEY_{_model_slug}")
        _candidates += ["OPENAI_API_KEY_gpt_4o_mini", "OPENAI_API_KEY_gpt_4o", "OPENAI_API_KEY_gpt_5_mini"]
        for candidate in _candidates:
            if env.get(candidate):
                env["OPENAI_API_KEY"] = env[candidate]
                break

        return env

    def _detect_profile(self) -> str:
        """Detect which preset matches current toggles."""
        # Measurement/orthogonal toggles that do not define an ablation profile — excluded
        # so flipping them (e.g. the coverage-reset switch) does not force "custom".
        _ignore = {"ISTANBUL_RESET_ON_START"}
        current = {env_var: self.feat_vars[env_var].get() for env_var, _, _ in FEATURES if env_var not in _ignore}
        defaults = {env_var: default for env_var, _, default in FEATURES if env_var not in _ignore}

        for name, overrides in PRESETS.items():
            expected = dict(defaults)
            for k, v in overrides.items():
                if k in expected:
                    expected[k] = v
            if current == expected:
                return name
        return "custom"

    def _build_cmd_display(self) -> str:
        """Build a human-readable command summary."""
        aut = self.aut_var.get()
        profile = self._detect_profile()
        info = AUTS[aut]
        lines = [
            f"# Target: {aut} (port {info['port']}, {info['coverage_tool']})",
            f"# Profile: {profile}",
            f"# Timeout: {self.timeout_var.get()}min, Max Steps: {self.maxstep_var.get()}, Deep Audit: {self.deep_audit_var.get()}min",
            f"#",
        ]
        # Show toggle states
        on_list = []
        off_list = []
        for env_var, label, _default in FEATURES:
            if self.feat_vars[env_var].get():
                on_list.append(label)
            else:
                off_list.append(label)
        lines.append(f"# ON:  {', '.join(on_list)}")
        if off_list:
            lines.append(f"# OFF: {', '.join(off_list)}")
        lines.append("")
        if profile != "custom":
            lines.append(f"bash run_ablation.sh {aut} {profile}")
        else:
            lines.append(f"# (custom profile — launching via run_aiguide_python.sh)")
            lines.append(f"bash run_aiguide_python.sh")
        return "\n".join(lines)

    def _preview(self):
        txt = self._build_cmd_display()
        self.cmd_text.config(state="normal")
        self.cmd_text.delete("1.0", "end")
        self.cmd_text.insert("1.0", txt)
        self.cmd_text.config(state="disabled")

    def _copy_cmd(self):
        self._preview()
        self.clipboard_clear()
        self.clipboard_append(self.cmd_text.get("1.0", "end").strip())

    def _check_running_on_startup(self):
        """Warn the user on startup if agent processes are already running."""
        agents = _find_running_agents()
        if not agents:
            attachable = self._find_attachable_results_dir()
            if not attachable:
                return
            attach_path = Path(attachable)
            try:
                attach_resolved = attach_path.resolve()
            except OSError:
                attach_resolved = attach_path
            if messagebox.askyesno(
                "Recent Run Found",
                "No running agent process was detected.\n\n"
                f"Found recent run data:\n  {attach_resolved.name}\n\n"
                "Attach the launcher to this latest run?",
            ):
                self._attach_to_running_results(str(attach_resolved))
            return
        lines = [f"  PID {a['pid']}  {a['cmd']}" for a in agents]
        msg = (
            f"Detected {len(agents)} running agent process(es):\n\n"
            + "\n".join(lines)
            + "\n\nYes = kill them now\nNo = keep them running and attach to the latest active results\nCancel = leave things unchanged"
        )
        decision = messagebox.askyesnocancel("Running Agents Detected", msg)
        if decision is True:
            killed = _kill_agents(agents)
            messagebox.showinfo("Cleared", f"Sent SIGTERM to {killed} process(es).")
            return
        if decision is False:
            if self._attach_to_running_results():
                messagebox.showinfo(
                    "Attached",
                    "Kept the existing agent running and attached the launcher to the latest active results.",
                )
            else:
                messagebox.showwarning(
                    "Attach Failed",
                    "Agent processes are still running, but no latest results directory could be found.",
                )

    def _early_finish(self):
        agents = _find_running_agents()
        if not agents:
            self._refresh_coverage()
            self._refresh_graph_images()
            self._status_lbl.config(text="No running agent found", foreground=self.YELLOW)
            messagebox.showinfo("Early Finish", "No running agent process was found.")
            return

        status = self._read_agent_status() or {}
        target = self.aut_var.get()
        step = status.get("step", "—")
        remaining = status.get("remaining", "—")
        confirm = messagebox.askyesno(
            "Early Finish",
            "Request early finish for the current run?\n\n"
            f"Target: {target}\n"
            f"Detected agent processes: {len(agents)}\n"
            f"Current step: {step}\n"
            f"Remaining: {remaining}\n\n"
            "This sends SIGTERM so the agent can save final coverage and logs first.",
        )
        if not confirm:
            return

        self._status_lbl.config(text="Requesting early finish…", foreground=self.YELLOW)
        self.update_idletasks()
        stats = _terminate_agents_gracefully(agents, timeout_s=20)

        # Give the agent a brief moment to flush its final snapshots to disk.
        time.sleep(1.5)
        self._refresh_coverage()
        self._refresh_graph_images()
        self._refresh_agent_stage()
        self._start_auto_refresh()

        detail = f"SIGTERM={stats['terminated']}"
        if stats["killed"]:
            detail += f", SIGKILL={stats['killed']}"
        self._status_lbl.config(text=f"Early finish requested ({detail})", foreground=self.YELLOW)
        messagebox.showinfo(
            "Early Finish Requested",
            "The launcher asked the running agent(s) to finish early.\n\n"
            f"{detail}\n"
            "Coverage and status panels have been refreshed with the latest persisted results.",
        )

    def _launch(self):
        aut = self.aut_var.get()
        profile = self._detect_profile()

        # ── Pre-flight: check for running agents ──
        agents = _find_running_agents()
        if agents:
            lines = [f"  PID {a['pid']}  {a['cmd']}" for a in agents]
            msg = (
                f"Detected {len(agents)} running agent process(es):\n\n"
                + "\n".join(lines)
                + "\n\nKill them before launching?  (Yes = kill & continue, No = abort)"
            )
            if messagebox.askyesno("Running Agents — Clear?", msg):
                killed = _kill_agents(agents)
                import time; time.sleep(1)  # brief wait for cleanup
                messagebox.showinfo("Cleared", f"Sent SIGTERM to {killed} process(es).")
            else:
                return

        confirm = messagebox.askyesno(
            "Launch Experiment",
            f"Launch ablation experiment?\n\n"
            f"  Target:  {aut}\n"
            f"  Profile: {profile}\n"
            f"  Timeout: {self.timeout_var.get()} min\n"
            f"  Steps:   {self.maxstep_var.get()}\n\n"
            f"  Failure Memory: {'On' if self.feat_vars['ENABLE_ACTION_FAILURE_MEMORY'].get() else 'Off'}\n"
            f"  Similarity Route Throttling: {'On' if self.feat_vars['ENABLE_SIMILARITY_ROUTE_THROTTLING'].get() else 'Off'}\n"
            f"  Actionability-Aware Exploration: {'On' if self.feat_vars['ENABLE_ACTIONABILITY_AWARE_EXPLORATION'].get() else 'Off'}\n"
            f"  Family-Local Exploration Mode: {'On' if self.feat_vars['ENABLE_FAMILY_LOCAL_EXPLORATION_MODE'].get() else 'Off'}\n"
            f"  Periodic Family Audit: {'On' if self.feat_vars['ENABLE_PERIODIC_FAMILY_AUDIT'].get() else 'Off'}\n"
            f"  Adaptive Exploration Profile: {'On' if self.feat_vars['ENABLE_ADAPTIVE_EXPLORATION_PROFILE'].get() else 'Off'}\n"
            f"  Stuck Form Submit Guard: {'On' if self.feat_vars['ENABLE_STUCK_FORM_SUBMIT_GUARD'].get() else 'Off'}\n"
            f"  Large-Form Submit-First: {'On' if self.feat_vars['ENABLE_LARGE_FORM_SUBMIT_FIRST'].get() else 'Off'}\n\n"
            f"This will start/restart Docker containers."
        )
        if not confirm:
            return

        env = self._build_env()

        # Determine command: run_ablation.sh only supports a subset of AUTs
        if aut in _ABLATION_AUTS and profile != "custom":
            cmd = ["bash", str(SCRIPT_DIR / "run_ablation.sh"), aut, profile]
        else:
            # For AUTs not in run_ablation.sh, start Docker compose ourselves
            # then delegate to run_aiguide_python.sh
            info = AUTS[aut]
            compose_file = str(SCRIPT_DIR / info["compose"])
            compose_up = "up -d --build" if info.get("build_on_start") else "up -d"
            pre_cmds = (
                f"echo '[Launcher] Cleaning {aut} compose state...'; "
                f"docker compose -f {compose_file} down -v --remove-orphans >/dev/null 2>&1 || true; "
                f"echo '[Launcher] Starting {aut} via docker-compose...'; "
                f"docker compose -f {compose_file} {compose_up}; "
                f"echo '[Launcher] Waiting for {aut} health check...'; "
                f"for i in $(seq 1 300); do "
                f"  curl -sf -o /dev/null {info['health']} && echo '[Launcher] {aut} ready' && break; "
                f"  sleep 1; "
                f"done; "
            )
            # Run post-startup seed command if defined (e.g. MERN user registration)
            seed_cmd = info.get("seed_cmd", "")
            if seed_cmd:
                pre_cmds += seed_cmd
            auth_bootstrap = info.get("auth_bootstrap")
            auth_bootstrap_script = str(auth_bootstrap.get("script") or "").strip() if auth_bootstrap else ""
            if auth_bootstrap_script:
                bootstrap_script = str(SCRIPT_DIR / auth_bootstrap["script"])
                pre_cmds += (
                    "if [ \"${ENABLE_AUTH_BOOTSTRAP:-0}\" = \"1\" ]; then "
                    f"bash {bootstrap_script}; "
                    "if [ -n \"${AUTH_BOOTSTRAP_STATE_FILE:-}\" ] && [ -f \"${AUTH_BOOTSTRAP_STATE_FILE}\" ]; then "
                    "set -a; . \"${AUTH_BOOTSTRAP_STATE_FILE}\"; set +a; "
                    "fi; "
                    "fi; "
                )
            cmd = ["bash", "-c", pre_cmds + f"cd {SCRIPT_DIR} && bash run_aiguide_python.sh"]

        # Launch in a new terminal window
        # Strip snap-polluted GTK vars so gnome-terminal doesn't crash
        term_env = _clean_env_for_terminal(env)
        try:
            shell_cmd = " ".join(cmd) if cmd[0] != "bash" or cmd[1] != "-c" else cmd[2]
            try:
                subprocess.Popen(
                    ["gnome-terminal", "--", "bash", "-c",
                     f"cd {SCRIPT_DIR} && {shell_cmd}; echo '\\n=== Done. Press Enter ==='; read"],
                    env=term_env,
                )
            except FileNotFoundError:
                subprocess.Popen(
                    ["xterm", "-hold", "-e",
                     f"cd {SCRIPT_DIR} && {shell_cmd}"],
                    env=term_env,
                )
            messagebox.showinfo("Launched",
                                f"Experiment launched in a new terminal.\n"
                                f"Target: {aut}, Profile: {profile}")
            # Start auto-refreshing coverage display
            self._start_auto_refresh()
        except Exception as e:
            messagebox.showerror("Launch Failed", str(e))


def main():
    app = AblationLauncher()
    app.mainloop()


if __name__ == "__main__":
    main()
