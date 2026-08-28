#!/usr/bin/env python
"""gadael 單一 120 分鐘 run（2026-08-14）：server-source scope 在 60 分鐘後仍在爬。

左：server-source 覆蓋率的 120 分鐘曲線（每 2 分鐘取樣 /coverage/object）。
右：每 30 分鐘區段的增益 —— 60–90 分的假平台與 90–120 分的再突破。
"""
from __future__ import annotations

import json
from pathlib import Path

import matplotlib
matplotlib.use("Agg")
import matplotlib.pyplot as plt
from matplotlib import font_manager

BASE = Path(__file__).resolve().parents[2]
TIMELINE = BASE / "docs/experiments/data/gadael_120min_scope_timeline.jsonl"
OUT = BASE / "docs/figures/gadael_120min_still_climbing.png"

# 先前最佳 server-source（60 分鐘 run），作為對照線
PREV_BEST = 45.34
PREV_BEST_LABEL = "先前最佳 45.34%（60 分鐘 run）"

BLUE, ORANGE, AQUA = "#2a78d6", "#eb6834", "#1baf7a"
INK, INK2, INK3 = "#0b0b0b", "#52514e", "#8a8880"
GRID, SURFACE = "#e3e2dd", "#fcfcfb"

for name in ("WenQuanYi Zen Hei", "Noto Sans CJK JP"):
    if any(f.name == name for f in font_manager.fontManager.ttflist):
        plt.rcParams["font.sans-serif"] = [name, "DejaVu Sans"]
        break
plt.rcParams["axes.unicode_minus"] = False

rows = [json.loads(l) for l in open(TIMELINE) if l.strip()]
rows = [r for r in rows if "error" not in r]
t = [r["elapsed_s"] / 60 for r in rows]
y = [r["server_line_pct"] for r in rows]


def at(minute: float) -> float:
    c = [r for r in rows if r["elapsed_s"] <= minute * 60]
    return (c[-1] if c else rows[0])["server_line_pct"]


fig, (ax, bx) = plt.subplots(
    1, 2, figsize=(13.5, 5.6), gridspec_kw={"width_ratios": [1.9, 1]}, facecolor=SURFACE
)

# ---------------------------------------------------------------- 左：曲線
ax.set_facecolor(SURFACE)
X0 = 30  # 前 30 分鐘是初期填充（+28pp，見右圖），放大後半段才看得見關鍵證據
ax.axvspan(60, t[-1], color="#000000", alpha=0.028, lw=0)
ax.axvline(60, color=INK3, lw=1, ls=(0, (4, 3)), zorder=2)
ax.text(58.5, 43.06, "60 分鐘\n（以往 run 在此結束）", fontsize=9, color=INK2, ha="right", va="bottom")

ax.axhline(PREV_BEST, color=INK3, lw=1, ls=(0, (2, 3)), zorder=2)
ax.text(X0 + 1.5, PREV_BEST + 0.06, PREV_BEST_LABEL, fontsize=9, color=INK2, ha="left", va="bottom")

zt = [a for a, b in zip(t, y) if a >= X0]
zy = [b for a, b in zip(t, y) if a >= X0]
ax.plot(zt, zy, color=ORANGE, lw=2.2, zorder=4)
ax.plot([t[-1]], [y[-1]], marker="o", ms=9, color=ORANGE, mec=SURFACE, mew=2, zorder=5)

ax.annotate(
    f"{y[-1]:.2f}%  歷史新高", (t[-1], y[-1]), textcoords="offset points", xytext=(-12, 8),
    ha="right", va="bottom", fontsize=10.5, fontweight="bold", color=INK,
)
ax.annotate(
    f"{at(60):.2f}%", (60, at(60)), textcoords="offset points", xytext=(-8, 7),
    ha="right", fontsize=10.5, fontweight="bold", color=INK,
)

ax.annotate(
    "第二小時 +1.29pp，結束前 4 分鐘仍在上升",
    xy=(107, at(107)), xytext=(65, 45.62), textcoords="data",
    ha="left", va="center", fontsize=10, color=ORANGE, fontweight="bold",
    arrowprops=dict(arrowstyle="->", color=ORANGE, lw=1.4,
                    connectionstyle="arc3,rad=-0.25", shrinkA=6, shrinkB=6),
)
ax.annotate(
    "60–90 分：假平台（+0.26pp）",
    xy=(80, at(80)), xytext=(88, 43.66), textcoords="data",
    ha="center", va="top", fontsize=9.5, color=INK2,
    arrowprops=dict(arrowstyle="->", color=INK3, lw=1.1,
                    connectionstyle="arc3,rad=0.2", shrinkA=4, shrinkB=5),
)

ax.set_xlim(X0 - 2, t[-1] + 6)
ax.set_ylim(43.0, 46.0)
ax.set_xticks([30, 45, 60, 75, 90, 105, 120])
ax.set_xlabel("執行時間（分鐘）", fontsize=10.5, color=INK2)
ax.set_ylabel("server-source 行覆蓋率（%）", fontsize=10.5, color=INK2)
ax.set_title(
    "（a）放大 30 分鐘後的區段：60 分後仍在爬",
    fontsize=12, fontweight="bold", color=INK, pad=12, loc="left",
)

# ---------------------------------------------------------------- 右：分段增益
bx.set_facecolor(SURFACE)
segs = [(0, 30), (30, 60), (60, 90), (90, 120)]
gains = [at(b) - at(a) for a, b in segs]
labels = [f"{a}–{b}" for a, b in segs]
colors = [INK3, ORANGE, "#f5b79a", ORANGE]

bars = bx.bar(range(len(segs)), gains, width=0.6, color=colors, zorder=3)
for i, (bar, g) in enumerate(zip(bars, gains)):
    bx.text(
        bar.get_x() + bar.get_width() / 2, g + 0.7,
        f"+{g:.2f}" if i else f"+{g:.1f}", ha="center", fontsize=10.5,
        fontweight="bold", color=INK,
    )

bx.text(
    0, gains[0] / 2, "初期填充", ha="center", va="center",
    fontsize=9.5, color="#ffffff", fontweight="bold", rotation=90,
)
bx.annotate(
    "假平台", (2, gains[2]), textcoords="offset points", xytext=(0, 26),
    ha="center", fontsize=9.5, color=INK2,
)
bx.annotate(
    "再突破", (3, gains[3]), textcoords="offset points", xytext=(0, 26),
    ha="center", fontsize=9.5, color=ORANGE, fontweight="bold",
)

bx.set_xticks(range(len(segs)))
bx.set_xticklabels(labels, fontsize=10, color=INK2)
bx.set_ylim(0, 33)
bx.set_xlabel("時間區段（分鐘）", fontsize=10.5, color=INK2)
bx.set_ylabel("該區段 server-source 增益（pp）", fontsize=10.5, color=INK2)
bx.set_title(
    "（b）增益不是單調衰減",
    fontsize=12, fontweight="bold", color=INK, pad=12, loc="left",
)

for a in (ax, bx):
    a.grid(axis="y", color=GRID, lw=1, zorder=0)
    a.set_axisbelow(True)
    for side in ("top", "right"):
        a.spines[side].set_visible(False)
    for side in ("left", "bottom"):
        a.spines[side].set_color(GRID)
    a.tick_params(colors=INK2, labelsize=9.5, length=0)

fig.suptitle(
    "gadael 單一 120 分鐘 run：60 分鐘的平台是假的，多給時間確實還會再爬",
    fontsize=14.5, fontweight="bold", color=INK, x=0.045, ha="left", y=0.968,
)
fig.text(
    0.045, 0.905,
    "2026-08-14，全新容器單跑 120 分鐘；server-source scope（9,305 行，TEMAC 可比）"
    "每 2 分鐘取樣自 /coverage/object。第二小時 44.19% → 45.48%，刷新歷史最佳。",
    fontsize=10, color=INK2, ha="left",
)

fig.tight_layout(rect=(0.005, 0.02, 0.995, 0.875))
OUT.parent.mkdir(parents=True, exist_ok=True)
fig.savefig(OUT, dpi=200, facecolor=SURFACE)
print(f"wrote {OUT}")
print(f"samples={len(rows)} 60min={at(60):.2f} end={y[-1]:.2f} gain={y[-1]-at(60):+.2f}pp")
