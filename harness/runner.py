"""Benchmark execution engine: taskset pinning, wait4 Peak RSS, k10temp, and HTTP runner."""
from __future__ import annotations

import json
import os
import resource
import socket
import statistics
import subprocess
import time
from dataclasses import asdict, dataclass, field
from pathlib import Path

from .config import (
    LOADGEN_BIN,
    PIN_HTTP_CLNT,
    PIN_HTTP_SRV,
    WorkloadSpec,
    command_for,
)
from .perf_probe import PerfMetrics, run_perf_probe


def find_k10temp_path() -> Path | None:
    hwmon = Path("/sys/class/hwmon")
    if not hwmon.exists():
        return None
    for d in sorted(hwmon.glob("hwmon*")):
        name_f = d / "name"
        if name_f.exists() and name_f.read_text().strip() == "k10temp":
            t1 = d / "temp1_input"
            if t1.exists():
                return t1
    return None


_K10TEMP = find_k10temp_path()


def read_cpu_temp_c() -> float | None:
    if _K10TEMP is None:
        return None
    try:
        return int(_K10TEMP.read_text().strip()) / 1000.0
    except OSError:
        return None


def read_cpu_freq_mhz(cpu: int = 2) -> float | None:
    p = Path(f"/sys/devices/system/cpu/cpu{cpu}/cpufreq/scaling_cur_freq")
    try:
        return int(p.read_text().strip()) / 1000.0
    except OSError:
        return None


def thermal_cooldown(seconds: float, max_temp_c: float = 75.0) -> None:
    if seconds > 0:
        time.sleep(seconds)
    deadline = time.monotonic() + 20.0
    while time.monotonic() < deadline:
        t = read_cpu_temp_c()
        if t is None or t <= max_temp_c:
            break
        time.sleep(1.0)


def _raise_nofile() -> None:
    soft, hard = resource.getrlimit(resource.RLIMIT_NOFILE)
    if soft < hard:
        try:
            resource.setrlimit(resource.RLIMIT_NOFILE, (hard, hard))
        except OSError:
            pass


def _exec_with_maxrss(cmd: list[str], env: dict[str, str]) -> tuple[int, str, str, int, float]:
    """Run command via Popen + os.wait4 to capture exact child ru_maxrss (KiB) and wall time (ns)."""
    t0 = time.monotonic_ns()
    proc = subprocess.Popen(
        cmd,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        text=True,
        env=env,
        preexec_fn=_raise_nofile,
    )
    # Wait via wait4 on exact child PID after reading pipes cleanly
    out_chunks: list[str] = []
    err_chunks: list[str] = []
    # Read stdout/stderr first (small outputs: CHECKSUM/WARMUP_NS/ITER_NS)
    if proc.stdout:
        out_chunks.append(proc.stdout.read())
        proc.stdout.close()
    if proc.stderr:
        err_chunks.append(proc.stderr.read())
        proc.stderr.close()
    _, status, rusage = os.wait4(proc.pid, 0)
    t1 = time.monotonic_ns()
    proc.returncode = os.waitstatus_to_exitcode(status)
    return proc.returncode, "".join(out_chunks), "".join(err_chunks), int(rusage.ru_maxrss), float(t1 - t0)


def _percentile(sorted_vals: list[float], p: float) -> float:
    if not sorted_vals:
        return 0.0
    idx = (len(sorted_vals) - 1) * p
    lo = int(idx)
    hi = min(lo + 1, len(sorted_vals) - 1)
    frac = idx - lo
    return sorted_vals[lo] * (1.0 - frac) + sorted_vals[hi] * frac


@dataclass
class RunResult:
    target: str
    workload: str
    ok: bool
    checksum: str = ""
    samples_ms: list[float] = field(default_factory=list)
    median_ms: float = 0.0
    iqr_ms: float = 0.0
    p95_ms: float = 0.0
    p99_ms: float = 0.0
    max_rss_mb: float = 0.0
    temp_before_c: float | None = None
    temp_after_c: float | None = None
    freq_after_mhz: float | None = None
    perf: dict | None = None
    http_tiers: dict[str, dict] = field(default_factory=dict)
    error: str = ""


def _parse_kv_output(stdout: str) -> tuple[str, list[float]]:
    checksum = ""
    iters_ms: list[float] = []
    for line in stdout.splitlines():
        line = line.strip()
        if line.startswith("CHECKSUM="):
            checksum = line.split("=", 1)[1].strip()
        elif line.startswith("ITER_NS="):
            raw = line.split("=", 1)[1].strip()
            if raw:
                iters_ms = [int(x) / 1e6 for x in raw.split(",") if x]
    return checksum, iters_ms


def run_cold_start(target: str, spec: WorkloadSpec, quick: bool, run_perf: bool) -> RunResult:
    cmd_prefix, extra_env = command_for(target, spec.name)
    args = spec.quick_args if quick else spec.full_args
    runs = spec.cold_runs_quick if quick else spec.cold_runs_full
    env = os.environ.copy()
    env.update(extra_env)
    full_cmd = ["taskset", "-c", spec.pin_cpus, *cmd_prefix, *args]

    temp_before = read_cpu_temp_c()
    # 5 unmeasured OS warmup spawns to populate disk/linker caches identically
    for _ in range(5):
        rc, out, err, _, _ = _exec_with_maxrss(full_cmd, env)
        if rc != 0:
            return RunResult(target=target, workload=spec.name, ok=False, error=f"rc={rc}: {err.strip()}")

    samples_ms: list[float] = []
    max_rss_kib = 0
    checksum = ""
    for _ in range(runs):
        rc, out, err, rss, elapsed_ns = _exec_with_maxrss(full_cmd, env)
        if rc != 0:
            return RunResult(target=target, workload=spec.name, ok=False, error=f"rc={rc}: {err.strip()}")
        chk, _ = _parse_kv_output(out)
        if not checksum:
            checksum = chk
        elif chk != checksum:
            return RunResult(target=target, workload=spec.name, ok=False, error=f"checksum drift: {checksum} vs {chk}")
        samples_ms.append(elapsed_ns / 1e6)
        if rss > max_rss_kib:
            max_rss_kib = rss

    s = sorted(samples_ms)
    perf_dict = None
    if run_perf:
        pm = run_perf_probe([*cmd_prefix, *spec.perf_args], spec.pin_cpus, extra_env)
        perf_dict = asdict(pm)

    return RunResult(
        target=target,
        workload=spec.name,
        ok=True,
        checksum=checksum,
        samples_ms=samples_ms,
        median_ms=statistics.median(s),
        iqr_ms=_percentile(s, 0.75) - _percentile(s, 0.25),
        p95_ms=_percentile(s, 0.95),
        p99_ms=_percentile(s, 0.99),
        max_rss_mb=max_rss_kib / 1024.0,
        temp_before_c=temp_before,
        temp_after_c=read_cpu_temp_c(),
        freq_after_mhz=read_cpu_freq_mhz(2),
        perf=perf_dict,
    )


def run_steady(target: str, spec: WorkloadSpec, quick: bool, run_perf: bool) -> RunResult:
    cmd_prefix, extra_env = command_for(target, spec.name)
    args = spec.quick_args if quick else spec.full_args
    env = os.environ.copy()
    env.update(extra_env)
    full_cmd = ["taskset", "-c", spec.pin_cpus, *cmd_prefix, *args]

    temp_before = read_cpu_temp_c()
    rc, out, err, rss_kib, _ = _exec_with_maxrss(full_cmd, env)
    if rc != 0:
        return RunResult(target=target, workload=spec.name, ok=False, error=f"rc={rc}: {err.strip()[:400]}")

    checksum, samples_ms = _parse_kv_output(out)
    if not checksum or not samples_ms:
        return RunResult(target=target, workload=spec.name, ok=False, error=f"malformed output: {out[:200]}")

    s = sorted(samples_ms)
    perf_dict = None
    if run_perf and spec.perf_args:
        pm = run_perf_probe([*cmd_prefix, *spec.perf_args], spec.pin_cpus, extra_env)
        perf_dict = asdict(pm)

    return RunResult(
        target=target,
        workload=spec.name,
        ok=True,
        checksum=checksum,
        samples_ms=samples_ms,
        median_ms=statistics.median(s),
        iqr_ms=_percentile(s, 0.75) - _percentile(s, 0.25),
        p95_ms=_percentile(s, 0.95),
        p99_ms=_percentile(s, 0.99),
        max_rss_mb=rss_kib / 1024.0,
        temp_before_c=temp_before,
        temp_after_c=read_cpu_temp_c(),
        freq_after_mhz=read_cpu_freq_mhz(2),
        perf=perf_dict,
    )


def _free_port() -> int:
    with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as s:
        s.bind(("127.0.0.1", 0))
        return s.getsockname()[1]


def _read_rss_tree_mb(pid: int) -> float:
    """Sum VmRSS across parent + child worker processes (handles cluster/fork servers accurately)."""
    total_kib = 0
    pids = {pid}
    try:
        out = subprocess.check_output(["pgrep", "-P", str(pid)], text=True, stderr=subprocess.DEVNULL)
        for line in out.splitlines():
            if line.strip().isdigit():
                pids.add(int(line.strip()))
    except subprocess.CalledProcessError:
        pass
    for p in pids:
        try:
            for line in Path(f"/proc/{p}/status").read_text().splitlines():
                if line.startswith("VmRSS:"):
                    total_kib += int(line.split()[1])
                    break
        except OSError:
            pass
    return total_kib / 1024.0


def run_http_echo(target: str, spec: WorkloadSpec, quick: bool, conns_override: list[int] | None = None, duration_override: int | None = None) -> RunResult:
    cmd_prefix, extra_env = command_for(target, spec.name)
    env = os.environ.copy()
    env.update(extra_env)

    conns_list = conns_override or (spec.http_conns_quick if quick else spec.http_conns_full)
    warmup_s = spec.http_warmup_quick if quick else spec.http_warmup_full
    duration_s = duration_override or (spec.http_duration_quick if quick else spec.http_duration_full)

    temp_before = read_cpu_temp_c()
    port = _free_port()
    srv_cmd = ["taskset", "-c", PIN_HTTP_SRV, *cmd_prefix, "--port", str(port), "--threads", "12"]
    srv = subprocess.Popen(
        srv_cmd,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        text=True,
        env=env,
        preexec_fn=_raise_nofile,
    )

    tiers: dict[str, dict] = {}
    peak_rss_mb = 0.0
    try:
        deadline = time.monotonic() + 15.0
        ready = False
        while time.monotonic() < deadline:
            if srv.poll() is not None:
                err = srv.stderr.read() if srv.stderr else ""
                return RunResult(target=target, workload=spec.name, ok=False, error=f"server exited early rc={srv.returncode}: {err[:300]}")
            line = srv.stdout.readline() if srv.stdout else ""
            if "READY" in line:
                ready = True
                break
        if not ready:
            return RunResult(target=target, workload=spec.name, ok=False, error="server did not emit READY within 15s")

        for c in conns_list:
            lg_cmd = [
                "taskset", "-c", PIN_HTTP_CLNT,
                str(LOADGEN_BIN),
                "--host", "127.0.0.1",
                "--port", str(port),
                "--conns", str(c),
                "--threads", "4",
                "--warmup", str(warmup_s),
                "--duration", str(duration_s),
            ]
            lg = subprocess.run(lg_cmd, capture_output=True, text=True, check=False)
            rss_now = _read_rss_tree_mb(srv.pid)
            if rss_now > peak_rss_mb:
                peak_rss_mb = rss_now
            try:
                data = json.loads(lg.stdout.strip())
            except json.JSONDecodeError:
                return RunResult(target=target, workload=spec.name, ok=False, error=f"loadgen parse error: {lg.stdout} {lg.stderr}")
            tiers[str(c)] = data
            if data.get("errors", 1) != 0 or data.get("checksum_mismatch", 1) != 0 or data.get("total_requests", 0) == 0:
                return RunResult(
                    target=target,
                    workload=spec.name,
                    ok=False,
                    http_tiers=tiers,
                    error=f"tier {c} failed: errors={data.get('errors')} mismatch={data.get('checksum_mismatch')} reqs={data.get('total_requests')}",
                )
    finally:
        # Terminate entire process group / children
        try:
            subprocess.run(["pkill", "-TERM", "-P", str(srv.pid)], capture_output=True, check=False)
        except OSError:
            pass
        srv.terminate()
        try:
            srv.wait(timeout=3)
        except subprocess.TimeoutExpired:
            srv.kill()
            srv.wait()

    primary_tier = tiers[str(conns_list[-1])]
    # For uniform sorting/table compatibility, store latency per request in ms (1000 / rps) as median_ms
    rps = float(primary_tier["rps"])
    return RunResult(
        target=target,
        workload=spec.name,
        ok=True,
        checksum=f"OK(0_errors,rps={rps:.1f})",
        median_ms=(1000.0 / rps) if rps > 0 else 0.0,
        p95_ms=float(primary_tier["p95_us"]) / 1000.0,
        p99_ms=float(primary_tier["p99_us"]) / 1000.0,
        max_rss_mb=peak_rss_mb,
        temp_before_c=temp_before,
        temp_after_c=read_cpu_temp_c(),
        freq_after_mhz=read_cpu_freq_mhz(2),
        http_tiers=tiers,
    )


def run_benchmark(target: str, spec: WorkloadSpec, quick: bool = False, run_perf: bool = True, conns_override: list[int] | None = None, duration_override: int | None = None) -> RunResult:
    if spec.kind == "cold_start":
        return run_cold_start(target, spec, quick=quick, run_perf=run_perf)
    if spec.kind == "http":
        return run_http_echo(target, spec, quick=quick, conns_override=conns_override, duration_override=duration_override)
    return run_steady(target, spec, quick=quick, run_perf=run_perf)
