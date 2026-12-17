"""Peak build orchestrator: Meson+LTO+2-pass PGO (C/C++), Cargo+LLVM23 PGO (Rust),
Zig 0.17.1 ReleaseFast+LTO, Go 1.27 archsimd+GreenTeaGC+2-pass PGO,
GraalVM 25 JIT+AppCDS, and GraalVM 25 native-image 2-pass PGO.
"""
from __future__ import annotations

import glob
import os
import shutil
import socket
import subprocess
import time
from pathlib import Path

from .config import (
    ALL_WORKLOADS,
    BIN_NAME_MAP,
    BUILD_DIR,
    DATA_DIR,
    GRAAL_JAVA,
    GRAAL_JAVAC,
    GRAAL_NATIVE_IMAGE,
    JAVA_CLASS_MAP,
    LLVM_PROFDATA,
    LOADGEN_BIN,
    ROOT,
    SRC_DIR,
    TOOLS_DIR,
    ZIG_BIN,
    get_workloads,
)


def _run(cmd: list[str], cwd: Path | None = None, env: dict[str, str] | None = None, check: bool = True) -> subprocess.CompletedProcess:
    full_env = os.environ.copy()
    if env:
        full_env.update(env)
    print(f"  $ {' '.join(cmd)}")
    return subprocess.run(cmd, cwd=str(cwd) if cwd else None, env=full_env, check=check)


def ensure_datasets() -> None:
    DATA_DIR.mkdir(parents=True, exist_ok=True)
    smoke = DATA_DIR / "events_smoke.ndjson"
    full = DATA_DIR / "events_100mb.ndjson"
    gen = str(TOOLS_DIR / "gen_ndjson.py")
    if not smoke.exists():
        print("[DATA] Generating 1 MB smoke NDJSON dataset...")
        _run(["python3", gen, "--out", str(smoke), "--target-mb", "1.0", "--seed", "42"])
    if not full.exists():
        print("[DATA] Generating 100 MB full NDJSON dataset...")
        _run(["python3", gen, "--out", str(full), "--target-mb", "100.0", "--seed", "42"])


def build_loadgen() -> Path:
    src = TOOLS_DIR / "http_loadgen"
    bdir = BUILD_DIR / "tools" / "http_loadgen_meson"
    out_dir = BUILD_DIR / "tools"
    out_dir.mkdir(parents=True, exist_ok=True)
    if not (bdir / "build.ninja").exists():
        _run(["meson", "setup", str(bdir), str(src), "--wipe"] if bdir.exists() else ["meson", "setup", str(bdir), str(src)])
    _run(["ninja", "-C", str(bdir)])
    shutil.copy2(bdir / "http_loadgen", LOADGEN_BIN)
    return LOADGEN_BIN


def _free_port() -> int:
    with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as s:
        s.bind(("127.0.0.1", 0))
        return s.getsockname()[1]


def _train_http_server(cmd: list[str], env: dict[str, str] | None = None) -> None:
    if not LOADGEN_BIN.exists():
        build_loadgen()
    port = _free_port()
    full_env = os.environ.copy()
    if env:
        full_env.update(env)
    proc = subprocess.Popen(
        [*cmd, "--port", str(port), "--threads", "4"],
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        text=True,
        env=full_env,
    )
    try:
        # Wait for READY line
        deadline = time.monotonic() + 10.0
        ready = False
        while time.monotonic() < deadline:
            if proc.poll() is not None:
                break
            line = proc.stdout.readline() if proc.stdout else ""
            if "READY" in line:
                ready = True
                break
        if ready:
            subprocess.run(
                [str(LOADGEN_BIN), "--host", "127.0.0.1", "--port", str(port), "--conns", "64", "--threads", "2", "--warmup", "1", "--duration", "2"],
                capture_output=True,
                check=False,
            )
    finally:
        proc.terminate()
        try:
            proc.wait(timeout=3)
        except subprocess.TimeoutExpired:
            proc.kill()
            proc.wait()


def _run_pgo_training(bin_dir: Path, workloads: list[str], env: dict[str, str] | None = None) -> None:
    specs = get_workloads()
    full_env = os.environ.copy()
    if env:
        full_env.update(env)
    for w in workloads:
        exe = bin_dir / BIN_NAME_MAP[w]
        if not exe.exists():
            continue
        spec = specs[w]
        if spec.kind == "http":
            _train_http_server([str(exe)], env=env)
        else:
            subprocess.run([str(exe), *spec.pgo_args], env=full_env, capture_output=True, check=False)


def _clang_supports_pgo() -> bool:
    import tempfile
    with tempfile.TemporaryDirectory() as td:
        src = Path(td) / "t.c"
        out = Path(td) / "t"
        src.write_text("int main(void){return 0;}\n")
        res = subprocess.run(
            ["clang", "-fprofile-generate", "-fuse-ld=lld", str(src), "-o", str(out)],
            capture_output=True,
            check=False,
        )
        return res.returncode == 0


def build_meson_target(target: str, workloads: list[str], use_pgo: bool = True) -> None:
    is_cpp = target.startswith("cpp-")
    is_clang = target.endswith("-clang")
    src = SRC_DIR / ("cpp" if is_cpp else "c")
    if not (src / "meson.build").exists():
        print(f"[SKIP] {target}: {src / 'meson.build'} not found yet")
        return

    effective_pgo = use_pgo
    if is_clang and effective_pgo and not _clang_supports_pgo():
        print(f"[INFO:{target}] libclang_rt.profile.a not installed on host; building with Clang Full LTO + lld")
        effective_pgo = False

    bdir = BUILD_DIR / f"_meson_{target}"
    out_dir = BUILD_DIR / target
    out_dir.mkdir(parents=True, exist_ok=True)
    if bdir.exists():
        shutil.rmtree(bdir)

    env: dict[str, str] = {}
    if is_clang:
        env["CC"] = "clang"
        env["CXX"] = "clang++"
    else:
        env["CC"] = "gcc"
        env["CXX"] = "g++"

    setup_cmd = [
        "meson", "setup", str(bdir), str(src),
        "-Dbuildtype=release",
        "-Doptimization=3",
        "-Db_lto=true",
        "-Db_ndebug=true",
        f"-Duse_clang={'true' if is_clang else 'false'}",
    ]
    if is_clang:
        setup_cmd.append("-Db_lto_mode=default")

    if effective_pgo:
        print(f"[BUILD:{target}] Pass 1/2: Meson LTO + PGO generate")
        _run([*setup_cmd, "-Db_pgo=generate"], env=env)
        _run(["ninja", "-C", str(bdir)], env=env)

        prof_env = env.copy()
        if is_clang:
            prof_env["LLVM_PROFILE_FILE"] = str(bdir / "pgo_%p_%m.profraw")
        print(f"[BUILD:{target}] Running PGO training workloads...")
        _run_pgo_training(bdir, workloads, env=prof_env)

        if is_clang:
            raws = glob.glob(str(bdir / "pgo_*.profraw"))
            if raws:
                _run([LLVM_PROFDATA, "merge", "-output", str(bdir / "default.profdata"), *raws])
                _run(["meson", "configure", str(bdir), "-Db_pgo=use"], env=env)
            else:
                print(f"[WARN:{target}] No profraw files generated; falling back to non-PGO LTO")
                _run(["meson", "configure", str(bdir), "-Db_pgo=off"], env=env)
        else:
            _run(["meson", "configure", str(bdir), "-Db_pgo=use"], env=env)

        print(f"[BUILD:{target}] Pass 2/2: Meson LTO + PGO use")
        _run(["ninja", "-C", str(bdir)], env=env)
    else:
        print(f"[BUILD:{target}] Meson Full LTO (no PGO)")
        _run(setup_cmd, env=env)
        _run(["ninja", "-C", str(bdir)], env=env)

    for w in workloads:
        bname = BIN_NAME_MAP[w]
        src_bin = bdir / bname
        if src_bin.exists():
            shutil.copy2(src_bin, out_dir / bname)


def build_rust(workloads: list[str], use_pgo: bool = True) -> None:
    src = SRC_DIR / "rust"
    if not (src / "Cargo.toml").exists():
        print("[SKIP] rust: Cargo.toml not found yet")
        return

    out_dir = BUILD_DIR / "rust"
    out_dir.mkdir(parents=True, exist_ok=True)
    prof_dir = BUILD_DIR / "_pgo_rust"
    base_flags = (
        "-C target-cpu=native "
        "-C target-feature=+avx2,+fma,+bmi2,+popcnt "
        "-C link-arg=-fuse-ld=lld"
    )
    bins = [BIN_NAME_MAP[w] for w in workloads if (src / "src" / "bin" / f"{BIN_NAME_MAP[w]}.rs").exists()]
    if not bins:
        return
    bin_args: list[str] = []
    for b in bins:
        bin_args.extend(["--bin", b])

    if use_pgo:
        if prof_dir.exists():
            shutil.rmtree(prof_dir)
        prof_dir.mkdir(parents=True, exist_ok=True)
        print("[BUILD:rust] Pass 1/2: Cargo Fat LTO + LLVM 23 PGO generate")
        _run(
            ["cargo", "build", "--release", *bin_args],
            cwd=src,
            env={"RUSTFLAGS": f"{base_flags} -C profile-generate={prof_dir}"},
        )
        print("[BUILD:rust] Running PGO training workloads...")
        _run_pgo_training(src / "target" / "release", workloads)
        raws = glob.glob(str(prof_dir / "*.profraw"))
        if raws:
            merged = prof_dir / "merged.profdata"
            _run([LLVM_PROFDATA, "merge", "-o", str(merged), *raws])
            print("[BUILD:rust] Pass 2/2: Cargo Fat LTO + LLVM 23 PGO use")
            _run(
                ["cargo", "build", "--release", *bin_args],
                cwd=src,
                env={"RUSTFLAGS": f"{base_flags} -C profile-use={merged} -C llvm-args=-pgo-warn-missing-function=false"},
            )
        else:
            print("[WARN:rust] No profraw generated; building without PGO")
            _run(["cargo", "build", "--release", *bin_args], cwd=src, env={"RUSTFLAGS": base_flags})
    else:
        print("[BUILD:rust] Cargo Fat LTO (no PGO)")
        _run(["cargo", "build", "--release", *bin_args], cwd=src, env={"RUSTFLAGS": base_flags})

    for b in bins:
        shutil.copy2(src / "target" / "release" / b, out_dir / b)


def build_zig(workloads: list[str], target: str = "zig") -> None:
    src = SRC_DIR / target
    if not (src / "build.zig").exists():
        print(f"[SKIP] {target}: build.zig not found yet")
        return
    out_dir = BUILD_DIR / target
    out_dir.mkdir(parents=True, exist_ok=True)
    print(f"[BUILD:{target}] Building with Zig 0.17.1 ({ZIG_BIN}) ReleaseFast + native + LTO")
    _run([ZIG_BIN, "build", "-Doptimize=ReleaseFast"], cwd=src)
    zig_bin_dir = src / "zig-out" / "bin"
    for w in workloads:
        bname = BIN_NAME_MAP[w]
        cand = zig_bin_dir / bname
        if cand.exists():
            shutil.copy2(cand, out_dir / bname)


def build_go(workloads: list[str], use_pgo: bool = True) -> None:
    src = SRC_DIR / "go"
    if not (src / "go.mod").exists():
        print("[SKIP] go: go.mod not found yet")
        return
    out_dir = BUILD_DIR / "go"
    out_dir.mkdir(parents=True, exist_ok=True)
    pgo_dir = BUILD_DIR / "_pgo_go"
    pgo_dir.mkdir(parents=True, exist_ok=True)
    go_env = {
        "GOAMD64": "v3",
        "GOEXPERIMENT": "greenteagc,simd",
    }
    specs = get_workloads()

    for w in workloads:
        bname = BIN_NAME_MAP[w]
        pkg_dir = src / "cmd" / bname
        if not pkg_dir.exists():
            continue
        out_bin = out_dir / bname
        print(f"[BUILD:go] Building {bname} (GOAMD64=v3 GOEXPERIMENT=greenteagc,simd)")
        _run(["go", "build", "-ldflags=-s -w", "-o", str(out_bin), f"./cmd/{bname}"], cwd=src, env=go_env)

        if use_pgo and w not in ("cold-start", "http-echo"):
            prof_file = pgo_dir / f"{bname}.pgo"
            spec = specs[w]
            print(f"[BUILD:go] Capturing PGO profile for {bname}...")
            subprocess.run(
                [str(out_bin), "--cpuprofile", str(prof_file), *spec.pgo_args],
                capture_output=True,
                check=False,
            )
            if prof_file.exists() and prof_file.stat().st_size > 0:
                _run(
                    ["go", "build", f"-pgo={prof_file}", "-ldflags=-s -w", "-o", str(out_bin), f"./cmd/{bname}"],
                    cwd=src,
                    env=go_env,
                )


def build_java_jit(workloads: list[str]) -> None:
    src = SRC_DIR / "java"
    java_files = sorted(src.glob("*.java"))
    if not java_files:
        print("[SKIP] java-jit: no .java files found yet")
        return
    cls_dir = BUILD_DIR / "java-jit" / "classes"
    cls_dir.mkdir(parents=True, exist_ok=True)
    print("[BUILD:java-jit] Compiling with Oracle GraalVM 25 javac (+ jdk.incubator.vector)")
    _run([
        GRAAL_JAVAC,
        "--add-modules", "jdk.incubator.vector",
        "-d", str(cls_dir),
        *[str(f) for f in java_files],
    ])
    # Generate AppCDS archive for cold-start (requires JAR on classpath in JDK 25)
    if "cold-start" in workloads and (cls_dir / "ColdStart.class").exists():
        jar = BUILD_DIR / "java-jit" / "cold_start.jar"
        jsa = BUILD_DIR / "java-jit" / "cold_start.jsa"
        jar_bin = str(Path(GRAAL_JAVA).parent / "jar")
        _run([jar_bin, "cf", str(jar), "-C", str(cls_dir), "ColdStart.class"])
        if jsa.exists():
            jsa.unlink()
        print("[BUILD:java-jit] Creating AppCDS archive for ColdStart...")
        subprocess.run(
            [
                GRAAL_JAVA,
                f"-XX:ArchiveClassesAtExit={jsa}",
                "-XX:TieredStopAtLevel=1",
                "-XX:+UseSerialGC",
                "-Xms16m",
                "-Xmx64m",
                "-cp",
                str(jar),
                "ColdStart",
                "1337",
            ],
            capture_output=True,
            check=False,
        )


def build_java_aot(workloads: list[str], use_pgo: bool = True) -> None:
    cls_dir = BUILD_DIR / "java-jit" / "classes"
    if not cls_dir.exists():
        build_java_jit(workloads)
    out_dir = BUILD_DIR / "java-aot"
    out_dir.mkdir(parents=True, exist_ok=True)
    pgo_dir = BUILD_DIR / "_pgo_java_aot"
    pgo_dir.mkdir(parents=True, exist_ok=True)
    specs = get_workloads()

    for w in workloads:
        cls = JAVA_CLASS_MAP[w]
        if not (cls_dir / f"{cls}.class").exists():
            continue
        bname = BIN_NAME_MAP[w]
        out_bin = out_dir / bname
        gc_flag = "--gc=serial" if w == "cold-start" else "--gc=G1"
        base_cmd = [
            GRAAL_NATIVE_IMAGE,
            "-O3",
            "-march=native",
            gc_flag,
            "--no-fallback",
            "-cp",
            str(cls_dir),
        ]
        # Pass incubator vector module to native-image where used
        if w in ("nbody", "matmul", "mandelbrot-mt"):
            base_cmd.extend(["-J--add-modules=jdk.incubator.vector"])

        if use_pgo:
            inst_bin = pgo_dir / f"{bname}_inst"
            iprof = pgo_dir / f"{bname}.iprof"
            if iprof.exists():
                iprof.unlink()
            print(f"[BUILD:java-aot] Pass 1/2 ({bname}): native-image --pgo-instrument")
            res = _run([*base_cmd, "--pgo-instrument", cls, str(inst_bin)], check=False)
            if res.returncode != 0:
                print(f"[WARN:java-aot] PGO instrument failed for {bname}; retrying without PGO")
                _run([*base_cmd, cls, str(out_bin)])
                continue
            spec = specs[w]
            print(f"[BUILD:java-aot] Training {bname} for .iprof...")
            if spec.kind == "http":
                _train_http_server([str(inst_bin), f"-XX:ProfilesDumpFile={iprof}"])
            else:
                subprocess.run(
                    [str(inst_bin), f"-XX:ProfilesDumpFile={iprof}", *spec.pgo_args],
                    capture_output=True,
                    check=False,
                )
            if iprof.exists() and iprof.stat().st_size > 0:
                print(f"[BUILD:java-aot] Pass 2/2 ({bname}): native-image --pgo={iprof.name}")
                _run([*base_cmd, f"--pgo={iprof}", cls, str(out_bin)])
            else:
                print(f"[WARN:java-aot] Missing {iprof}; building without PGO")
                _run([*base_cmd, cls, str(out_bin)])
        else:
            print(f"[BUILD:java-aot] Building {bname} (-O3 -march=native {gc_flag})")
            _run([*base_cmd, cls, str(out_bin)])


def build_targets(targets: list[str], workloads: list[str], use_pgo: bool = True) -> None:
    ensure_datasets()
    if "http-echo" in workloads:
        build_loadgen()
    for t in targets:
        if t in ("c-gcc", "c-clang", "cpp-gcc", "cpp-clang"):
            build_meson_target(t, workloads, use_pgo=use_pgo)
        elif t == "rust":
            build_rust(workloads, use_pgo=use_pgo)
        elif t in ("zig", "zig-unchained"):
            build_zig(workloads, target=t)
        elif t == "go":
            build_go(workloads, use_pgo=use_pgo)
        elif t == "java-jit":
            build_java_jit(workloads)
        elif t == "java-aot":
            build_java_aot(workloads, use_pgo=use_pgo)
        elif t in ("node", "deno", "luajit"):
            print(f"[BUILD:{t}] JIT runtime target — no ahead-of-time build step required")
