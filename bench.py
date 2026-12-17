#!/usr/bin/env python3
"""Peak-optimized multi-language benchmark suite orchestrator CLI."""
from __future__ import annotations

import argparse
import sys
from pathlib import Path

from harness.builder import build_targets, ensure_datasets
from harness.config import ALL_TARGETS, ALL_WORKLOADS, EXTRA_TARGETS, get_workloads
from harness.report import write_reports
from harness.runner import RunResult, run_benchmark, thermal_cooldown
from harness.validator import run_aa_noise_check, verify_checksums


def _parse_list(vals: list[str] | None, allowed: list[str], all_flag: bool) -> list[str]:
    if all_flag or not vals:
        return list(allowed)
    out: list[str] = []
    for v in vals:
        for item in v.split(","):
            item = item.strip()
            if item not in allowed:
                raise SystemExit(f"Invalid item {item!r}; allowed: {allowed}")
            if item not in out:
                out.append(item)
    return out


def cmd_build(args: argparse.Namespace) -> int:
    targets = _parse_list(args.target, ALL_TARGETS + EXTRA_TARGETS, args.all)
    if args.all:
        targets = list(ALL_TARGETS)
    workloads = _parse_list(args.workload, ALL_WORKLOADS, not args.workload)
    build_targets(targets, workloads, use_pgo=not args.no_pgo)
    return 0


def cmd_verify(args: argparse.Namespace) -> int:
    targets = _parse_list(args.target, ALL_TARGETS + EXTRA_TARGETS, args.all)
    if args.all:
        targets = list(ALL_TARGETS)
    workloads = _parse_list(args.workload, ALL_WORKLOADS, not args.workload)
    ensure_datasets()
    specs = get_workloads()
    conns_ov = [args.conns] if args.conns else None
    all_ok = True

    for w in workloads:
        spec = specs[w]
        print(f"\n=== VERIFY {w} ({'quick' if args.quick else 'full'}) ===")
        w_results: list[RunResult] = []
        for t in targets:
            r = run_benchmark(t, spec, quick=args.quick, run_perf=False, conns_override=conns_ov, duration_override=args.duration)
            status = "OK" if r.ok else f"FAIL ({r.error})"
            print(f"  {t:10s} -> median={r.median_ms:9.3f} ms  rss={r.max_rss_mb:6.1f} MB  chk={r.checksum}  [{status}]")
            w_results.append(r)
        ok, errs = verify_checksums(spec, w_results)
        if not ok:
            all_ok = False
            for e in errs:
                print(f"  [ERROR] {e}")
        else:
            print(f"  [PASS] All {len(w_results)} targets matched checksum exactly.")
    return 0 if all_ok else 1


def cmd_aa_check(args: argparse.Namespace) -> int:
    workloads = _parse_list(args.workload, ["cold-start", "nbody", "sieve"], not args.workload)
    specs = get_workloads()
    all_ok = True
    for w in workloads:
        ok, drift, ra, rb = run_aa_noise_check(specs[w], target=args.target, max_drift_pct=args.max_drift)
        tag = "PASS" if ok else "FAIL"
        print(f"[AA:{tag}] {w:12s} ({args.target}) runA={ra.median_ms:.3f}ms runB={rb.median_ms:.3f}ms drift={drift:.2f}% (limit {args.max_drift:.1f}%)")
        all_ok &= ok
    return 0 if all_ok else 1


def cmd_run(args: argparse.Namespace) -> int:
    targets = _parse_list(args.target, ALL_TARGETS + EXTRA_TARGETS, args.all)
    if args.all:
        targets = list(ALL_TARGETS)
    workloads = _parse_list(args.workload, ALL_WORKLOADS, not args.workload)
    ensure_datasets()
    specs = get_workloads()
    all_results: list[RunResult] = []
    all_ok = True

    for w in workloads:
        spec = specs[w]
        print(f"\n=== BENCHMARK {w} ({'quick' if args.quick else 'full'}) ===")
        w_results: list[RunResult] = []
        for t in targets:
            r = run_benchmark(t, spec, quick=args.quick, run_perf=not args.no_perf)
            ipc_str = f"IPC={r.perf['ipc']:.2f}" if r.perf else ""
            temp_str = f"{r.temp_after_c:.1f}C" if r.temp_after_c is not None else ""
            print(f"  {t:10s} -> median={r.median_ms:9.3f} ms  iqr={r.iqr_ms:7.3f}  rss={r.max_rss_mb:6.1f} MB  {ipc_str:8s} {temp_str}  chk={r.checksum}")
            w_results.append(r)
            all_results.append(r)
            if spec.multi_core and not args.quick:
                thermal_cooldown(args.cooldown)
        ok, errs = verify_checksums(spec, w_results)
        if not ok:
            all_ok = False
            for e in errs:
                print(f"  [ERROR] {e}")

    out_dir = write_reports(
        all_results,
        meta={"mode": "quick" if args.quick else "full", "pgo": not args.no_pgo, "targets": targets, "workloads": workloads},
    )
    print(f"\nReport written to: {out_dir / 'report.md'}")
    return 0 if all_ok else 1


def main() -> int:
    ap = argparse.ArgumentParser(description="Peak-optimized language benchmark suite")
    sub = ap.add_subparsers(dest="cmd", required=True)

    p_b = sub.add_parser("build")
    p_b.add_argument("--all", action="store_true")
    p_b.add_argument("--target", action="append")
    p_b.add_argument("--workload", action="append")
    p_b.add_argument("--no-pgo", action="store_true")
    p_b.set_defaults(func=cmd_build)

    p_v = sub.add_parser("verify")
    p_v.add_argument("--all", action="store_true")
    p_v.add_argument("--target", action="append")
    p_v.add_argument("--workload", action="append")
    p_v.add_argument("--quick", action="store_true", default=True)
    p_v.add_argument("--full", dest="quick", action="store_false")
    p_v.add_argument("--conns", type=int)
    p_v.add_argument("--duration", type=int)
    p_v.set_defaults(func=cmd_verify)

    p_a = sub.add_parser("aa-check")
    p_a.add_argument("--workload", action="append")
    p_a.add_argument("--target", default="c-gcc")
    p_a.add_argument("--max-drift", type=float, default=1.5)
    p_a.set_defaults(func=cmd_aa_check)

    p_r = sub.add_parser("run")
    p_r.add_argument("--all", action="store_true")
    p_r.add_argument("--target", action="append")
    p_r.add_argument("--workload", action="append")
    p_r.add_argument("--quick", action="store_true")
    p_r.add_argument("--full", dest="quick", action="store_false")
    p_r.add_argument("--no-perf", action="store_true")
    p_r.add_argument("--no-pgo", action="store_true")
    p_r.add_argument("--cooldown", type=float, default=5.0)
    p_r.set_defaults(func=cmd_run)

    args = ap.parse_args()
    return args.func(args)


if __name__ == "__main__":
    sys.exit(main())
