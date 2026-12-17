"""Dedicated perf stat hardware PMU probe (5 simultaneous Zen 3 user-space events)."""
from __future__ import annotations

import os
import subprocess
from dataclasses import dataclass

PERF_EVENTS = "cycles:u,instructions:u,cache-references:u,cache-misses:u,branch-misses:u"


@dataclass
class PerfMetrics:
    cycles: int = 0
    instructions: int = 0
    ipc: float = 0.0
    cache_references: int = 0
    cache_misses: int = 0
    cache_miss_pct: float = 0.0
    branch_misses: int = 0


def run_perf_probe(cmd: list[str], pin_cpus: str, extra_env: dict[str, str] | None = None) -> PerfMetrics:
    full_env = os.environ.copy()
    if extra_env:
        full_env.update(extra_env)
    full_cmd = ["taskset", "-c", pin_cpus, "perf", "stat", "-x,", "-e", PERF_EVENTS, "--", *cmd]
    proc = subprocess.run(full_cmd, capture_output=True, text=True, env=full_env, check=False)
    m = PerfMetrics()
    for line in proc.stderr.splitlines():
        parts = line.split(",")
        if len(parts) < 3:
            continue
        raw_val, _, ev = parts[0].strip(), parts[1], parts[2].strip()
        try:
            val = int(raw_val)
        except ValueError:
            continue
        if ev.startswith("cycles"):
            m.cycles = val
        elif ev.startswith("instructions"):
            m.instructions = val
        elif ev.startswith("cache-references"):
            m.cache_references = val
        elif ev.startswith("cache-misses"):
            m.cache_misses = val
        elif ev.startswith("branch-misses"):
            m.branch_misses = val

    if m.cycles > 0:
        m.ipc = m.instructions / m.cycles
    if m.cache_references > 0:
        m.cache_miss_pct = (m.cache_misses / m.cache_references) * 100.0
    return m
