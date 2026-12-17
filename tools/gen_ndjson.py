#!/usr/bin/env python3
"""Deterministic NDJSON generator for the json-parse benchmark.

Generates lines with varied string lengths, escaped quotes, arrays, and nested
metadata objects. Scores use exact quarter-integers (.00, .25, .50, .75) so
`score * 100` is exact in IEEE-754 f64 across every language.
"""
from __future__ import annotations

import argparse
import os
import sys
from pathlib import Path

REGIONS = ("eu-central", "us-east", "us-west", "ap-south", "eu-west", "sa-east")
TAGS = ("alpha", "beta", "gamma", "delta", "omega", "prod", "canary", "edge")
QUARTERS = ("00", "25", "50", "75")


def splitmix32(state: int) -> tuple[int, int]:
    state = (state + 0x9E3779B9) & 0xFFFFFFFF
    z = state
    z = ((z ^ (z >> 16)) * 0x85EBCA6B) & 0xFFFFFFFF
    z = ((z ^ (z >> 13)) * 0xC2B2AE35) & 0xFFFFFFFF
    z = (z ^ (z >> 16)) & 0xFFFFFFFF
    return state, z


def generate(out_path: Path, target_mb: float, seed: int) -> tuple[int, int, int, int]:
    out_path.parent.mkdir(parents=True, exist_ok=True)
    target_bytes = int(target_mb * 1024 * 1024)
    state = seed & 0xFFFFFFFF

    written = 0
    rec_id = 0
    match_count = 0
    sum_cents = 0
    sum_latency = 0

    buf: list[str] = []
    buf_bytes = 0
    flush_threshold = 4 * 1024 * 1024

    with out_path.open("w", encoding="utf-8", buffering=1024 * 1024) as f:
        while written + buf_bytes < target_bytes:
            rec_id += 1
            state, r1 = splitmix32(state)
            state, r2 = splitmix32(state)

            region = REGIONS[r1 % len(REGIONS)]
            active = ((r1 >> 4) & 3) != 0  # 75% true
            score_whole = (r1 >> 8) % 200
            score_q = (r1 >> 16) & 3
            score_cents = score_whole * 100 + score_q * 25
            latency_ms = (r2 & 0x1FF) + 1  # 1..512
            retries = (r2 >> 10) & 7       # 0..7
            t0 = TAGS[(r2 >> 13) & 7]
            t1 = TAGS[(r2 >> 16) & 7]
            user_num = (r2 >> 19) % 100000
            has_escape = ((r1 >> 20) & 7) == 0

            user = f'usr_\\"{user_num:05d}\\"' if has_escape else f"usr_{user_num:05d}"
            active_str = "true" if active else "false"

            # Vary key ordering slightly on odd/even records to prevent fragile offset hacks
            if (rec_id & 1) == 0:
                line = (
                    f'{{"id":{rec_id},"user":"{user}","region":"{region}",'
                    f'"active":{active_str},"score":{score_whole}.{QUARTERS[score_q]},'
                    f'"tags":["{t0}","{t1}"],"meta":{{"latency_ms":{latency_ms},"retries":{retries}}}}}\n'
                )
            else:
                line = (
                    f'{{"meta":{{"retries":{retries},"latency_ms":{latency_ms}}},'
                    f'"id":{rec_id},"active":{active_str},"tags":["{t0}","{t1}"],'
                    f'"score":{score_whole}.{QUARTERS[score_q]},"user":"{user}","region":"{region}"}}\n'
                )

            if active and region == "eu-central" and retries <= 2:
                match_count += 1
                sum_cents += score_cents
                sum_latency += latency_ms

            buf.append(line)
            buf_bytes += len(line)
            if buf_bytes >= flush_threshold:
                f.write("".join(buf))
                written += buf_bytes
                buf.clear()
                buf_bytes = 0

        if buf:
            f.write("".join(buf))
            written += buf_bytes

    return written, match_count, sum_cents, sum_latency


def main() -> int:
    ap = argparse.ArgumentParser(description="Generate deterministic NDJSON benchmark dataset")
    ap.add_argument("--out", required=True, type=Path)
    ap.add_argument("--target-mb", type=float, default=100.0)
    ap.add_argument("--seed", type=int, default=42)
    args = ap.parse_args()

    written, count, sum_cents, sum_latency = generate(args.out, args.target_mb, args.seed)
    print(f"WROTE={written} PATH={args.out}")
    print(f"EXPECTED_CHECKSUM={count}:{sum_cents}:{sum_latency}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
