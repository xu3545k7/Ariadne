#!/usr/bin/env python
"""gadael 兩輪連續執行 (2026-08-12 15:15 / 16:16) 的覆蓋率圖。

左：兩小時連續時間軸上的行覆蓋率，full-app 與 server-source 兩個 scope 並陳。
右：第二輪多出來的覆蓋行數落在哪個 scope。
"""
from __future__ import annotations

import json
from pathlib import Path

import matplotlib
matplotlib.use("Agg")
import matplotlib.pyplot as plt
from matplotlib import font_manager

BASE = Path(__file__).resolve().parents[2]
R1 = BASE / "results/20260812/gadael/20260812_1515_gadael_online-attention"
R2 = BASE / "results/20260812/gadael/20260812_1616_gadael_online-attention"
OUT = BASE / "docs/figures/gadael_two_rounds_coverage.png"

# 參考色盤 slot 1/2/3（light mode，固定順序）
BLUE, ORANGE, AQUA = "#2a78d6", "#eb6834", "#1baf7a"
INK, INK2, INK3 = "#0b0b0b", "#52514e", "#8a8880"
GRID = "#e3e2dd"
SURFACE = "#fcfcfb"

for name in ("WenQuanYi Zen Hei", "Noto Sans CJK JP"):
    if any(f.name == name for f in font_manager.fontManager.ttflist):
        plt.rcParams["font.sans-serif"] = [name, "DejaVu Sans"]
        break
plt.rcParams["axes.unicode_minus"] = False


def load(run: Path) -> tuple[list[dict], dict]:
    hist = json.load(open(run / "logs/coverage_history.json"))
    status = json.load(open(run / "logs/agent_status.json"))
    return hist, status


h1, s1 = load(R1)
h2, s2 = load(R2)

# 第二輪相對於第一輪起點的時間位移（用實際 epoch，不假設剛好 60 分）
offset_s = s2["started_at_epoch"] - s1["started_at_epoch"]
gap_s = s2["started_at_epoch"] - s1["status_written_at_epoch"]

t1 = [p["elapsed_s"] / 60 for p in h1]
y1 = [p["line_pct"] for p in h1]
t2 = [(p["elapsed_s"] + offset_s) / 60 for p in h2]
y2 = [p["line_pct"] for p in h2]

# 兩輪最終 coverage.json 的雙 scope 數字
def final(tag: str) -> dict:
    p = BASE / f"output_runs/{tag}_run001_gadael_online-attention_r1/coverage.json"
    s = json.load(open(p))["summary"]
    srv = s["server_source_scope"]
    return {
        "full_pct": s["line_coverage_rate"],
        "full_cov": s["covered_lines"],
        "full_tot": s["total_lines"],
        "srv_pct": srv["line_coverage_rate"],
        "srv_cov": srv["covered_lines"],
        "srv_tot": srv["total_lines"],
    }


f1, f2 = final("gdf_gadael_r1"), final("gdf_gadael_r2")
srv_t = [t1[-1], t2[-1]]
srv_y = [f1["srv_pct"], f2["srv_pct"]]

fig, (ax, bx) = plt.subplots(
    1, 2, figsize=(13.5, 5.6), gridspec_kw={"width_ratios": [1.85, 1]}, facecolor=SURFACE
)

# ---------------------------------------------------------------- 左：時間軸
ax.set_facecolor(SURFACE)
boundary = offset_s / 60
ax.axvspan(boundary, t2[-1], color="#000000", alpha=0.028, lw=0)
ax.axvline(boundary, color=INK3, lw=1, ls=(0, (4, 3)), zorder=2)
ax.text(
    boundary + 1.2, 20.5,
    f"第二輪開始\n（同容器未重啟，間隔 {gap_s:.0f} 秒）",
    fontsize=9, color=INK2, va="bottom", ha="left",
)

ax.plot(t1, y1, color=BLUE, lw=2, zorder=4)
ax.plot(t2, y2, color=BLUE, lw=2, zorder=4)
ax.plot(
    srv_t, srv_y, color=ORANGE, lw=2, ls=(0, (5, 2.5)),
    marker="o", ms=9, mec=SURFACE, mew=2, zorder=5,
)

ax.annotate(
    f"{y1[-1]:.2f}%", (t1[-1], y1[-1]), textcoords="offset points", xytext=(-6, 9),
    ha="right", fontsize=10.5, fontweight="bold", color=INK,
)
ax.annotate(
    f"{y2[-1]:.2f}%", (t2[-1], y2[-1]), textcoords="offset points", xytext=(-4, 9),
    ha="right", fontsize=10.5, fontweight="bold", color=INK,
)
for t, v, dy in zip(srv_t, srv_y, (-20, -20)):
    ax.annotate(
        f"{v:.2f}%", (t, v), textcoords="offset points", xytext=(-4, dy),
        ha="right", fontsize=10.5, fontweight="bold", color=INK,
    )

ax.text(
    64, 59.2, "full-app scope（含 public/ 前端 JS）",
    fontsize=9.5, color=BLUE, ha="left", va="top",
)
ax.text(
    64, 40.6, "server-source scope（TEMAC 可比）",
    fontsize=9.5, color=ORANGE, ha="left", va="top",
)

ax.set_xlim(-2, t2[-1] + 4)
ax.set_ylim(18, 62)
ax.set_xticks([0, 20, 40, 60, 80, 100, 120])
ax.set_xlabel("自第一輪開始的累積時間（分鐘）", fontsize=10.5, color=INK2)
ax.set_ylabel("行覆蓋率（%）", fontsize=10.5, color=INK2)
ax.set_title(
    "（a）兩輪連續執行的行覆蓋率：server-source 未隨之上升",
    fontsize=12, fontweight="bold", color=INK, pad=12, loc="left",
)

# ---------------------------------------------------------------- 右：增益來源
bx.set_facecolor(SURFACE)
srv_cov = [f1["srv_cov"], f2["srv_cov"]]
cli_cov = [f1["full_cov"] - f1["srv_cov"], f2["full_cov"] - f2["srv_cov"]]
xs = [0, 1]

bx.bar(xs, srv_cov, width=0.52, color=ORANGE, zorder=3)
bx.bar(xs, cli_cov, width=0.52, bottom=[v + 90 for v in srv_cov], color=AQUA, zorder=3)

for x, s, c in zip(xs, srv_cov, cli_cov):
    bx.text(x, s / 2, f"{s:,}", ha="center", va="center", fontsize=10,
            fontweight="bold", color="#ffffff")
    bx.text(x, s + 90 + c / 2, f"{c:,}", ha="center", va="center", fontsize=10,
            fontweight="bold", color="#ffffff")
    bx.text(x, s + c + 700, f"合計 {s + c:,}", ha="center", fontsize=10, color=INK)

bx.annotate(
    f"server-source\n{srv_cov[1] - srv_cov[0]:+,} 行",
    (1, srv_cov[1] / 2), textcoords="offset points", xytext=(46, 0),
    ha="left", va="center", fontsize=10, color=ORANGE, fontweight="bold",
)
bx.annotate(
    f"public/ 前端\n{cli_cov[1] - cli_cov[0]:+,} 行",
    (1, srv_cov[1] + cli_cov[1] / 2), textcoords="offset points", xytext=(46, 0),
    ha="left", va="center", fontsize=10, color=AQUA, fontweight="bold",
)

bx.set_xlim(-0.55, 2.05)
bx.set_ylim(0, 21500)
bx.set_xticks(xs)
bx.set_xticklabels(["第一輪\n（15:15–16:16）", "第二輪\n（16:16–17:16）"], fontsize=10, color=INK2)
bx.set_ylabel("已覆蓋行數", fontsize=10.5, color=INK2)
bx.set_title(
    "（b）第二輪的增益全部落在前端",
    fontsize=12, fontweight="bold", color=INK, pad=12, loc="left",
)

# ---------------------------------------------------------------- 共同樣式
handles = [
    plt.Line2D([], [], color=BLUE, lw=2, label="full-app scope（33,361 行）"),
    plt.Line2D([], [], color=ORANGE, lw=2, ls=(0, (5, 2.5)), marker="o", ms=8,
               mec=SURFACE, mew=1.5, label="server-source scope（9,305 行）"),
    plt.Line2D([], [], color=AQUA, lw=6, label="public/ 前端 JS（24,056 行）"),
]
fig.legend(
    handles=handles, loc="lower center", ncol=3, frameon=False, fontsize=10,
    bbox_to_anchor=(0.5, 0.005), labelcolor=INK2,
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
    "gadael 連續兩輪各 60 分鐘：full-app 的 +10.34pp 全來自前端 JS",
    fontsize=14.5, fontweight="bold", color=INK, x=0.045, ha="left", y=0.968,
)
fig.text(
    0.045, 0.905,
    "2026-08-12，同一容器連續執行（--no-stop-existing），第二輪繼承了第一輪的覆蓋；"
    "server 端反而少了 42 行，故 55.53% 不可作為 gadael 的成績引用。"
    "「多給時間是否還會爬」由 2026-08-14 的單一 120 分鐘 run 回答（答案為是）。",
    fontsize=10, color=INK2, ha="left",
)

fig.tight_layout(rect=(0.005, 0.055, 0.995, 0.875))
OUT.parent.mkdir(parents=True, exist_ok=True)
fig.savefig(OUT, dpi=200, facecolor=SURFACE)
print(f"wrote {OUT}")
print(f"offset={offset_s:.1f}s gap={gap_s:.1f}s")
print(f"r1 full={f1['full_pct']} srv={f1['srv_pct']} | r2 full={f2['full_pct']} srv={f2['srv_pct']}")
