#!/usr/bin/env python3
"""Time pysam on a BAM file this library already wrote.

Usage: pysam_bench.py PATH JOB ITERATIONS WARMUP

JOB is "stream" or "region". stream counts every record. region counts
chr1 positions [0, 200), the same half-open interval BAM.read/3 uses.
Prints one JSON object. Exits with status 2 when pysam is not installed.
"""

import sys
import time


def main() -> None:
    try:
        import pysam
    except ImportError:
        print("pysam: not run", file=sys.stderr)
        sys.exit(2)

    path, job, iterations, warmup = sys.argv[1:5]
    iterations = int(iterations)
    warmup = int(warmup)
    function = stream_count if job == "stream" else region_count

    count = None
    for _ in range(warmup):
        count = function(path)

    started = time.perf_counter()
    for _ in range(iterations):
        count = function(path)
    mean_ms = (time.perf_counter() - started) / iterations * 1000

    print(f"count: {count}")
    print(f"mean_ms: {mean_ms:.3f}")
    print(f"pysam: {pysam.__version__}")
    print(f"python: {sys.version.split()[0]}")


def stream_count(path: str) -> int:
    import pysam

    with pysam.AlignmentFile(path, "rb") as bam:
        return sum(1 for _ in bam.fetch(until_eof=True))


def region_count(path: str) -> int:
    import pysam

    with pysam.AlignmentFile(path, "rb") as bam:
        return sum(1 for _ in bam.fetch("chr1", 0, 200))


if __name__ == "__main__":
    main()
