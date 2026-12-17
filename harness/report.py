"""Statistical aggregation and Markdown/CSV/JSON report generation."""
from __future__ import annotations

import csv
import json
import math
from dataclasses import asdict
from datetime import datetime
from pathlib import Path

from .config import ALL_TARGETS, ALL_WORKLOADS, EXTRA_TARGETS, RESULTS_DIR, WORKLOAD_CATEGORIES
from .runner import RunResult


def write_reports(results: list[RunResult], meta: dict, out_dir: Path | None = None) -> Path:
    if out_dir is None:
        ts = datetime.now().strftime("%Y%m%d-%H%M%S")
        out_dir = RESULTS_DIR / ts
    out_dir.mkdir(parents=True, exist_ok=True)
    report_targets = [t for t in (ALL_TARGETS + EXTRA_TARGETS) if any(r.target == t for r in results)]

    # 1. Raw JSON
    payload = {
        "meta": meta,
        "results": [asdict(r) for r in results],
    }
    (out_dir / "results.json").write_text(json.dumps(payload, indent=2))

    # Index by (workload, target)
    by_wt: dict[tuple[str, str], RunResult] = {(r.workload, r.target): r for r in results}

    # Fastest C baseline per workload
    c_baseline: dict[str, float] = {}
    for w in ALL_WORKLOADS:
        cands = []
        for ct in ("c-gcc", "c-clang"):
            r = by_wt.get((w, ct))
            if r and r.ok:
                if w == "http-echo":
                    tiers = r.http_tiers
                    if tiers:
                        top_k = str(max(int(k) for k in tiers.keys()))
                        cands.append(float(tiers[top_k]["rps"]))
                elif r.median_ms > 0:
                    cands.append(r.median_ms)
        if cands:
            c_baseline[w] = max(cands) if w == "http-echo" else min(cands)

    # 2. CSV summary
    with (out_dir / "summary.csv").open("w", newline="") as f:
        wtr = csv.writer(f)
        wtr.writerow([
            "category", "workload", "target", "ok", "median_ms", "iqr_ms",
            "p95_ms", "p99_ms", "vs_c_x", "max_rss_mb", "ipc",
            "cache_miss_pct", "temp_after_c", "http_rps", "checksum",
        ])
        for w in ALL_WORKLOADS:
            for t in report_targets:
                r = by_wt.get((w, t))
                if not r:
                    continue
                http_rps = ""
                vs_c = ""
                if r.ok:
                    if w == "http-echo" and r.http_tiers:
                        top_k = str(max(int(k) for k in r.http_tiers.keys()))
                        rps = float(r.http_tiers[top_k]["rps"])
                        http_rps = f"{rps:.1f}"
                        if w in c_baseline and rps > 0:
                            vs_c = f"{c_baseline[w] / rps:.2f}x"
                    elif w in c_baseline and c_baseline[w] > 0:
                        vs_c = f"{r.median_ms / c_baseline[w]:.2f}x"
                ipc = f"{r.perf['ipc']:.2f}" if r.perf else ""
                cm = f"{r.perf['cache_miss_pct']:.2f}" if r.perf else ""
                wtr.writerow([
                    WORKLOAD_CATEGORIES[w], w, t, r.ok,
                    f"{r.median_ms:.3f}", f"{r.iqr_ms:.3f}",
                    f"{r.p95_ms:.3f}", f"{r.p99_ms:.3f}",
                    vs_c, f"{r.max_rss_mb:.2f}", ipc, cm,
                    f"{r.temp_after_c:.1f}" if r.temp_after_c is not None else "",
                    http_rps, r.checksum,
                ])

    # 3. Markdown Report
    lines: list[str] = [
        "# Programming Language Performance Benchmark Report (`kleapklop`)",
        "",
        f"- **Generated**: `{datetime.now().isoformat(timespec='seconds')}`",
        f"- **Host**: `AMD Ryzen 7 PRO 5850U` (8C/16T Zen 3, Gentoo Linux)",
        f"- **Mode**: `{meta.get('mode', 'full')}` | **PGO**: `{meta.get('pgo', True)}`",
        "",
    ]

    # Geometric mean leaderboard vs fastest C
    lines.append("## Overall Geometric Mean vs Fastest C (`1.00x` = Parity with Fastest C, Lower is Faster)")
    lines.append("")
    lines.append("| Rank | Target | GeoMean (Compute) | GeoMean (Memory) | GeoMean (Concurrency) | Cold-Start (`vs C`) | Overall GeoMean |")
    lines.append("| ---: | :--- | ---: | ---: | ---: | ---: | ---: |")

    def geomean(vals: list[float]) -> float | None:
        pos = [v for v in vals if v > 0]
        if not pos:
            return None
        return math.exp(sum(math.log(v) for v in pos) / len(pos))

    def ratio_for(w: str, t: str) -> float | None:
        r = by_wt.get((w, t))
        if not r or not r.ok or w not in c_baseline:
            return None
        if w == "http-echo" and r.http_tiers:
            top_k = str(max(int(k) for k in r.http_tiers.keys()))
            rps = float(r.http_tiers[top_k]["rps"])
            return (c_baseline[w] / rps) if rps > 0 else None
        return (r.median_ms / c_baseline[w]) if c_baseline[w] > 0 else None

    board = []
    for t in report_targets:
        g_comp = geomean([v for w in ("nbody", "sieve", "matmul") if (v := ratio_for(w, t)) is not None])
        g_mem = geomean([v for w in ("binary-trees", "json-parse", "hashmap-churn") if (v := ratio_for(w, t)) is not None])
        g_conc = geomean([v for w in ("mandelbrot-mt", "http-echo") if (v := ratio_for(w, t)) is not None])
        g_cold = ratio_for("cold-start", t)
        g_all = geomean([v for w in ALL_WORKLOADS if (v := ratio_for(w, t)) is not None])
        board.append((g_all if g_all is not None else 9999.0, t, g_comp, g_mem, g_conc, g_cold, g_all))
    board.sort(key=lambda x: x[0])

    fmt = lambda v: f"{v:.2f}x" if v is not None else "—"
    for idx, (_, t, gc, gm, gco, gcs, ga) in enumerate(board, 1):
        if ga is None:
            continue
        lines.append(f"| {idx} | `{t}` | {fmt(gc)} | {fmt(gm)} | {fmt(gco)} | {fmt(gcs)} | **{fmt(ga)}** |")
    lines.append("")

    # Per-workload tables
    for w in ALL_WORKLOADS:
        w_res = [by_wt[(w, t)] for t in report_targets if (w, t) in by_wt]
        if not w_res:
            continue
        lines.append(f"## `{w}` ({WORKLOAD_CATEGORIES[w]})")
        lines.append("")
        if w == "http-echo":
            lines.append("| Target | Tier Conns | RPS | vs C | P50 (µs) | P95 (µs) | P99 (µs) | Peak RSS (MB) | Temp (°C) |")
            lines.append("| :--- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |")
            for r in sorted(
                w_res,
                key=lambda x: -(float(x.http_tiers[str(max(int(k) for k in x.http_tiers))]["rps"]) if (x.ok and x.http_tiers) else -1.0),
            ):
                if not r.ok:
                    lines.append(f"| `{r.target}` | — | FAIL | — | — | — | — | — | — |")
                    continue
                for k in sorted(r.http_tiers.keys(), key=int):
                    td = r.http_tiers[k]
                    rps = float(td["rps"])
                    vs = f"{c_baseline[w] / rps:.2f}x" if (w in c_baseline and rps > 0) else "—"
                    tc = f"{r.temp_after_c:.1f}" if r.temp_after_c is not None else "—"
                    lines.append(
                        f"| `{r.target}` | {k} | {rps:,.1f} | {vs} | {td['p50_us']} | {td['p95_us']} | {td['p99_us']} | {r.max_rss_mb:.1f} | {tc} |"
                    )
        else:
            lines.append("| Target | Median (ms) | IQR (ms) | P95 (ms) | vs C | Peak RSS (MB) | IPC | Cache Miss % | Temp (°C) | Status |")
            lines.append("| :--- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | :--- |")
            for r in sorted(w_res, key=lambda x: x.median_ms if x.ok else 1e18):
                if not r.ok:
                    lines.append(f"| `{r.target}` | — | — | — | — | — | — | — | — | FAIL: {r.error[:60]} |")
                    continue
                vs = f"{r.median_ms / c_baseline[w]:.2f}x" if (w in c_baseline and c_baseline[w] > 0) else "—"
                ipc = f"{r.perf['ipc']:.2f}" if r.perf else "—"
                cm = f"{r.perf['cache_miss_pct']:.2f}%" if r.perf else "—"
                tc = f"{r.temp_after_c:.1f}" if r.temp_after_c is not None else "—"
                lines.append(
                    f"| `{r.target}` | {r.median_ms:.3f} | {r.iqr_ms:.3f} | {r.p95_ms:.3f} | {vs} | {r.max_rss_mb:.1f} | {ipc} | {cm} | {tc} | OK |"
                )
        lines.append("")

    (out_dir / "report.md").write_text("\n".join(lines) + "\n")
    return out_dir
