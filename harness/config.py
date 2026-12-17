"""Configuration, verified host toolchains, peak flags, and workload definitions."""
from __future__ import annotations

from dataclasses import dataclass, field
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
SRC_DIR = ROOT / "src"
BUILD_DIR = ROOT / "build"
DATA_DIR = ROOT / "data"
RESULTS_DIR = ROOT / "results"
TOOLS_DIR = ROOT / "tools"

# Verified peak toolchains on kleapklop
ZIG_BIN = "/home/weird/.local/opt/zig-x86_64-linux-0.17.1/zig"
GRAAL_HOME = Path("/home/weird/graalvm-25")
GRAAL_JAVA = str(GRAAL_HOME / "bin" / "java")
GRAAL_JAVAC = str(GRAAL_HOME / "bin" / "javac")
GRAAL_NATIVE_IMAGE = str(GRAAL_HOME / "bin" / "native-image")
LLVM_PROFDATA = "/usr/lib/llvm/23/bin/llvm-profdata"
LOADGEN_BIN = BUILD_DIR / "tools" / "http_loadgen"

# CPU pinning on AMD Ryzen 7 PRO 5850U (8C/16T: cores 0..7 -> (0,1)..(14,15))
PIN_SINGLE = "2"        # Physical Core 1 (away from Core 0 IRQs)
PIN_MULTI = "0-15"      # All 16 logical CPUs
PIN_HTTP_SRV = "0-11"   # 6 physical cores / 12 threads for server
PIN_HTTP_CLNT = "12-15" # 2 physical cores / 4 threads for loadgen

ALL_TARGETS = [
    "c-gcc",
    "c-clang",
    "cpp-gcc",
    "cpp-clang",
    "rust",
    "zig",
    "go",
    "java-jit",
    "java-aot",
    "node",
    "deno",
    "luajit",
]

EXTRA_TARGETS = [
    "zig-unchained",
]

ALL_WORKLOADS = [
    "cold-start",
    "nbody",
    "sieve",
    "matmul",
    "binary-trees",
    "json-parse",
    "hashmap-churn",
    "mandelbrot-mt",
    "http-echo",
]

WORKLOAD_CATEGORIES = {
    "cold-start": "Startup & CLI Latency",
    "nbody": "CPU-Bound Compute & Math",
    "sieve": "CPU-Bound Compute & Math",
    "matmul": "CPU-Bound Compute & Math",
    "binary-trees": "Memory, Allocation & Data Structures",
    "json-parse": "Memory, Allocation & Data Structures",
    "hashmap-churn": "Memory, Allocation & Data Structures",
    "mandelbrot-mt": "Concurrency & Parallelism",
    "http-echo": "Concurrency & Parallelism",
}

JAVA_CLASS_MAP = {
    "cold-start": "ColdStart",
    "nbody": "NBody",
    "sieve": "Sieve",
    "matmul": "MatMul",
    "binary-trees": "BinaryTrees",
    "json-parse": "JsonParse",
    "hashmap-churn": "HashMapChurn",
    "mandelbrot-mt": "MandelbrotMt",
    "http-echo": "HttpEcho",
}

BIN_NAME_MAP = {
    "cold-start": "cold_start",
    "nbody": "nbody",
    "sieve": "sieve",
    "matmul": "matmul",
    "binary-trees": "binary_trees",
    "json-parse": "json_parse",
    "hashmap-churn": "hashmap_churn",
    "mandelbrot-mt": "mandelbrot_mt",
    "http-echo": "http_echo",
}


@dataclass(frozen=True)
class WorkloadSpec:
    name: str
    category: str
    pin_cpus: str
    kind: str  # "cold_start" | "steady" | "http"
    multi_core: bool
    checksum_mode: str  # "exact" | "fp_pair" | "http"
    quick_args: list[str] = field(default_factory=list)
    full_args: list[str] = field(default_factory=list)
    pgo_args: list[str] = field(default_factory=list)
    perf_args: list[str] = field(default_factory=list)
    cold_runs_quick: int = 20
    cold_runs_full: int = 100
    http_conns_quick: list[int] = field(default_factory=lambda: [256])
    http_conns_full: list[int] = field(default_factory=lambda: [512, 2048])
    http_warmup_quick: int = 1
    http_duration_quick: int = 3
    http_warmup_full: int = 3
    http_duration_full: int = 10


def get_workloads() -> dict[str, WorkloadSpec]:
    smoke_json = str(DATA_DIR / "events_smoke.ndjson")
    full_json = str(DATA_DIR / "events_100mb.ndjson")
    return {
        "cold-start": WorkloadSpec(
            name="cold-start",
            category=WORKLOAD_CATEGORIES["cold-start"],
            pin_cpus=PIN_SINGLE,
            kind="cold_start",
            multi_core=False,
            checksum_mode="exact",
            quick_args=["42"],
            full_args=["42"],
            pgo_args=["1337"],
            perf_args=["42"],
        ),
        "nbody": WorkloadSpec(
            name="nbody",
            category=WORKLOAD_CATEGORIES["nbody"],
            pin_cpus=PIN_SINGLE,
            kind="steady",
            multi_core=False,
            checksum_mode="exact",
            quick_args=["--warmup", "1", "--iters", "2", "--steps", "1000000"],
            full_args=["--warmup", "3", "--iters", "10", "--steps", "50000000"],
            pgo_args=["--warmup", "0", "--iters", "1", "--steps", "5000000"],
            perf_args=["--warmup", "1", "--iters", "2", "--steps", "20000000"],
        ),
        "sieve": WorkloadSpec(
            name="sieve",
            category=WORKLOAD_CATEGORIES["sieve"],
            pin_cpus=PIN_SINGLE,
            kind="steady",
            multi_core=False,
            checksum_mode="exact",
            quick_args=["--warmup", "1", "--iters", "2", "--limit", "10000000"],
            full_args=["--warmup", "2", "--iters", "7", "--limit", "1000000000"],
            pgo_args=["--warmup", "0", "--iters", "1", "--limit", "50000000"],
            perf_args=["--warmup", "1", "--iters", "2", "--limit", "250000000"],
        ),
        "matmul": WorkloadSpec(
            name="matmul",
            category=WORKLOAD_CATEGORIES["matmul"],
            pin_cpus=PIN_MULTI,
            kind="steady",
            multi_core=True,
            checksum_mode="fp_pair",
            quick_args=["--warmup", "1", "--iters", "2", "--size", "256", "--seed", "42", "--threads", "16"],
            full_args=["--warmup", "2", "--iters", "5", "--size", "2048", "--seed", "42", "--threads", "16"],
            pgo_args=["--warmup", "0", "--iters", "1", "--size", "512", "--seed", "1337", "--threads", "16"],
            perf_args=["--warmup", "1", "--iters", "1", "--size", "1024", "--seed", "42", "--threads", "16"],
        ),
        "binary-trees": WorkloadSpec(
            name="binary-trees",
            category=WORKLOAD_CATEGORIES["binary-trees"],
            pin_cpus=PIN_SINGLE,
            kind="steady",
            multi_core=False,
            checksum_mode="exact",
            quick_args=["--warmup", "1", "--iters", "2", "--depth", "14"],
            full_args=["--warmup", "2", "--iters", "5", "--depth", "21"],
            pgo_args=["--warmup", "0", "--iters", "1", "--depth", "16"],
            perf_args=["--warmup", "1", "--iters", "1", "--depth", "19"],
        ),
        "json-parse": WorkloadSpec(
            name="json-parse",
            category=WORKLOAD_CATEGORIES["json-parse"],
            pin_cpus=PIN_SINGLE,
            kind="steady",
            multi_core=False,
            checksum_mode="exact",
            quick_args=["--warmup", "1", "--iters", "2", "--file", smoke_json],
            full_args=["--warmup", "2", "--iters", "5", "--file", full_json],
            pgo_args=["--warmup", "0", "--iters", "1", "--file", smoke_json],
            perf_args=["--warmup", "1", "--iters", "1", "--file", full_json],
        ),
        "hashmap-churn": WorkloadSpec(
            name="hashmap-churn",
            category=WORKLOAD_CATEGORIES["hashmap-churn"],
            pin_cpus=PIN_SINGLE,
            kind="steady",
            multi_core=False,
            checksum_mode="exact",
            quick_args=["--warmup", "1", "--iters", "2", "--ops", "200000", "--seed", "42"],
            full_args=["--warmup", "2", "--iters", "5", "--ops", "10000000", "--seed", "42"],
            pgo_args=["--warmup", "0", "--iters", "1", "--ops", "1000000", "--seed", "1337"],
            perf_args=["--warmup", "1", "--iters", "1", "--ops", "5000000", "--seed", "42"],
        ),
        "mandelbrot-mt": WorkloadSpec(
            name="mandelbrot-mt",
            category=WORKLOAD_CATEGORIES["mandelbrot-mt"],
            pin_cpus=PIN_MULTI,
            kind="steady",
            multi_core=True,
            checksum_mode="mandelbrot_dual",
            quick_args=["--warmup", "1", "--iters", "2", "--size", "2000", "--threads", "16"],
            full_args=["--warmup", "2", "--iters", "5", "--size", "16000", "--threads", "16"],
            pgo_args=["--warmup", "0", "--iters", "1", "--size", "4000", "--threads", "16"],
            perf_args=["--warmup", "1", "--iters", "1", "--size", "8000", "--threads", "16"],
        ),
        "http-echo": WorkloadSpec(
            name="http-echo",
            category=WORKLOAD_CATEGORIES["http-echo"],
            pin_cpus=PIN_HTTP_SRV,
            kind="http",
            multi_core=True,
            checksum_mode="http",
            quick_args=["--threads", "12"],
            full_args=["--threads", "12"],
            pgo_args=["--threads", "4"],
            perf_args=[],
        ),
    }


def command_for(target: str, workload: str) -> tuple[list[str], dict[str, str]]:
    """Return (argv_prefix, extra_env) for running (target, workload) at peak tuning."""
    bname = BIN_NAME_MAP[workload]
    env: dict[str, str] = {}

    if target in ("c-gcc", "c-clang", "cpp-gcc", "cpp-clang", "rust", "zig", "zig-unchained", "go", "java-aot"):
        exe = str(BUILD_DIR / target / bname)
        cmd = [exe]
        if target == "go":
            env["GOMAXPROCS"] = "12" if workload == "http-echo" else ("16" if workload in ("matmul", "mandelbrot-mt") else "1")
            if workload in ("nbody", "sieve", "matmul", "mandelbrot-mt"):
                env["GOGC"] = "400"
            elif workload != "cold-start":
                env["GOGC"] = "200"
        elif target == "java-aot" and workload != "cold-start":
            cmd.extend(["-XX:MinHeapSize=2g", "-XX:MaxHeapSize=4g"])
        elif target in ("c-gcc", "c-clang", "cpp-gcc", "cpp-clang"):
            if workload in ("matmul", "mandelbrot-mt"):
                env["OMP_NUM_THREADS"] = "16"
                env["OMP_PROC_BIND"] = "true"
                env["OMP_PLACES"] = "threads"
        return cmd, env

    if target == "java-jit":
        cls_dir = str(BUILD_DIR / "java-jit" / "classes")
        cls = JAVA_CLASS_MAP[workload]
        if workload == "cold-start":
            jar = BUILD_DIR / "java-jit" / "cold_start.jar"
            jsa = BUILD_DIR / "java-jit" / "cold_start.jsa"
            cmd = [GRAAL_JAVA, "-XX:TieredStopAtLevel=1", "-XX:+UseSerialGC", "-Xms16m", "-Xmx64m"]
            if jsa.exists():
                cmd.extend(["-Xshare:on", f"-XX:SharedArchiveFile={jsa}"])
            cmd.extend(["-cp", str(jar) if jar.exists() else cls_dir, cls])
            return cmd, env
        if workload == "http-echo":
            return [
                GRAAL_JAVA,
                "-server",
                "-XX:+UseZGC",
                "-XX:+AlwaysPreTouch",
                "-XX:+UseTransparentHugePages",
                "-Xms4g",
                "-Xmx4g",
                "-cp",
                cls_dir,
                cls,
            ], env
        return [
            GRAAL_JAVA,
            "-server",
            "-XX:+UseParallelGC",
            "-XX:+AlwaysPreTouch",
            "-XX:+UseTransparentHugePages",
            "-Xms4g",
            "-Xmx4g",
            "-XX:NewRatio=1",
            "-XX:+UnlockExperimentalVMOptions",
            "--add-modules",
            "jdk.incubator.vector",
            "-cp",
            cls_dir,
            cls,
        ], env

    if target == "node":
        script = str(SRC_DIR / "js" / f"{bname}.mjs")
        if workload == "http-echo":
            script = str(SRC_DIR / "js" / "http_echo_node.mjs")
        elif workload in ("matmul", "mandelbrot-mt"):
            script = str(SRC_DIR / "js" / f"{bname}_node.mjs")
        if workload == "cold-start":
            return ["node", script], env
        return [
            "node",
            "--max-old-space-size=4096",
            "--max-semi-space-size=256",
            "--no-lazy",
            script,
        ], env

    if target == "deno":
        script = str(SRC_DIR / "js" / f"{bname}.mjs")
        if workload == "http-echo":
            script = str(SRC_DIR / "js" / "http_echo_deno.mjs")
        elif workload in ("matmul", "mandelbrot-mt"):
            script = str(SRC_DIR / "js" / f"{bname}_deno.mjs")
        if workload == "cold-start":
            return ["deno", "run", "--no-check", script], env
        return [
            "deno",
            "run",
            "--no-check",
            "--allow-read",
            "--allow-net",
            "--unstable-net",
            "--v8-flags=--max-old-space-size=4096,--max-semi-space-size=256,--no-lazy",
            script,
        ], env

    if target == "luajit":
        script = str(SRC_DIR / "luajit" / f"{bname}.lua")
        if workload == "cold-start":
            return ["luajit", "-joff", script], env
        return [
            "luajit",
            "-O3",
            "-Omaxtrace=8000",
            "-Omaxrecord=16000",
            "-Omaxmcode=8192",
            "-Oloopunroll=60",
            "-Ohotloop=20",
            script,
        ], env

    raise ValueError(f"Unknown target: {target}")
