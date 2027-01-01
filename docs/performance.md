# Performance

`fg-unpack` is designed to repair APKEditor-protected APKs at disk-copy speed by avoiding DEX
rebuilds and unnecessary recompression. This page records the methodology, environment, and
measured results for version 0.1.0.

## Methodology

- **Binary**: release build of `fgunpack.main` (`blood build fgunpack.main --release -o fg-unpack`),
  **496,208 bytes**, standalone executable on Linux x86-64. The Android arm64 release asset
  (`--target android-arm64`, `BLOOD_CPU=generic`) is **473,704 bytes**. All benchmarks below
  were run with the host Linux x86-64 binary; phone performance was not benchmarked.
- **Warm cache**: input files, the binary, and the filesystem page cache were warm before
  measurement. Each measurement runs the CLI as a subprocess with a fresh output path
  (`-i <fixture> -o <temp output>`), so process startup, input read, repair, and output write
  are all included.
- **Timing**: wall-clock elapsed time measured around the subprocess invocation; median and
  best (minimum) are reported. The recorded run used 3 warmups and 7 measured iterations per
  input (`ITERATIONS=7 WARMUPS=3`). Warm-cache timings still vary between runs with machine
  load, CPU frequency scaling, and filesystem state; peak RSS is much more stable.
- **Peak RSS**: maximum resident set size of the child process reported by
  `resource.getrusage(resource.RUSAGE_CHILDREN).ru_maxrss` on Linux, converted to MiB
  (1 MiB = 1024 KiB).
- **Fixture creation**: APKEditor 1.4.9 `p -dex-level 1` (with and without `-confuse-zip`)
  on base APKs. Fixtures are not committed; see
  [verification.md](verification.md#creating-fixtures) for the recipe and sizes.
- **Python reference**: the development-time oracle
  (`apk_dex_unpack_reference.py`) implementing the same repair rules, invoked as
  `python3 <oracle> -i <fixture> -o <out>`. The original development-time record used one
  measurement per fixture; a fresh paired rerun for this page used 1 warmup and 3 measured
  iterations per fixture to reduce noise.

`scripts/benchmark.sh` reproduces the timing methodology:

```sh
# Time all APKs in fixtures/ (default: 1 warmup, 5 measured iterations)
scripts/benchmark.sh

# Time specific fixtures with the recorded iteration counts
ITERATIONS=7 WARMUPS=3 scripts/benchmark.sh \
    fixtures/protected.apk \
    fixtures/protected_cz.apk \
    fixtures/multidex_protected.apk \
    fixtures/clean_copy.apk

# Add Python reference timing columns and speedup
PYTHON_ORACLE=/path/to/apk_dex_unpack_reference.py \
    ITERATIONS=7 WARMUPS=3 \
    scripts/benchmark.sh fixtures/protected.apk fixtures/multidex_protected.apk
```

Environment variables: `BIN`, `DIST_DIR`, `BLOOD`, `BUILD=1` (force rebuild), `FIXTURES_DIR`,
`ITERATIONS` (default 5), `WARMUPS` (default 1), `PYTHON_ORACLE`, `REF_ITERATIONS` (default 1),
`REF_WARMUPS` (default 0), `KEEP_TMP=1`. `ITERATIONS` must be ≥1 and `WARMUPS` ≥0; numeric
settings are validated before running. The script prints a Markdown table with best time,
median time, peak RSS, run count, and optional reference median and speedup, ending with
`RESULT: PASS` or `RESULT: FAIL`. If no inputs/fixtures are found it prints a `SKIP` line and
exits 0 with `RESULT: PASS`.

## Environment

| Component | Value |
| --- | --- |
| CPU | 11th Gen Intel Core i7-1165G7 @ 2.80 GHz (8 logical CPUs) |
| Memory | 31 GiB RAM |
| OS / kernel | CachyOS, Linux 7.3.9-1-cachyos, x86-64 |
| Blood | 0.0.30 (`#b47e811c`, store vintage `#0a10e4f8`) |
| Clang | 23.1.7 (project minimum is 16+) |
| Binary | 496,208 bytes, release profile (Android arm64 asset: 473,704 bytes) |
| Timing harness | `scripts/benchmark.sh` (Python wrapper + `resource.getrusage`) |

Results are from one desktop-class x86-64 machine and are intended as a comparison baseline,
not a guarantee for other hardware or load conditions. The Android arm64 binary is
cross-compiled with `BLOOD_CPU=generic` for broad arm64 device compatibility (Android NDK
API 28+, tested with NDK r27d); its runtime performance on Android phones or Termux has not
been benchmarked, and the table below does not apply to it quantitatively.

## Results

Recorded warm-cache run with 3 warmups and 7 measured iterations per fixture:

| Fixture | Input size | Payloads | Median | Best | Peak RSS | Throughput |
| --- | --- | ---: | ---: | ---: | ---: | --- |
| `protected.apk` (single DEX) | 11.23 MB | 59 | 9.5 ms | 8.3 ms | 27.1 MiB | ~1.18 GB/s input |
| `protected_cz.apk` (`-confuse-zip`) | 11.23 MB | 59 | 9.5 ms | 8.5 ms | 27.3 MiB | ~1.18 GB/s input |
| `multidex_protected.apk` (2 DEX) | 59.5 MB | 76,209 | 430.3 ms | 370.9 ms | 154.5 MiB | ~177k payloads/s, ~138 MB/s |
| `clean_copy.apk` (pass-through) | 11.17 MB | 0 | 10.9 ms | 10.4 ms | 24.0 MiB | ~1.02 GB/s input |
| Raw single DEX | 18 KB | — | 0.62 ms | 0.57 ms | 12.1 MiB | — |

Raw timing figures: `protected.apk` 9.513 ms median / 8.260 ms best / 27,792 KB peak RSS;
`protected_cz.apk` 9.509 ms / 8.475 ms / 27,968 KB; `multidex_protected.apk` 430.309 ms /
370.865 ms / 158,208 KB; `clean_copy.apk` 10.924 ms / 10.351 ms / 24,544 KB; raw
`classes.dex` 0.617 ms / 0.567 ms / 12,352 KB.

Derived numbers (median-based):

- **Multidex throughput**: `76,209 payloads / 0.4303 s ≈ 177,000 payloads/s` (reported as
  ~177k payloads/s). End-to-end input throughput: `59.5 MB / 0.4303 s ≈ 138 MB/s`. Best-case
  throughput is ~205k payloads/s and ~160 MB/s.
- **Single-DEX throughput**: `11.23 MB / 0.00951 s ≈ 1.18 GB/s` (best ~1.36 GB/s).
- **Clean pass-through throughput**: `11.17 MB / 0.01092 s ≈ 1.02 GB/s`.
- **Startup floor**: the 18 KB DEX completes in 0.62 ms median (0.57 ms best), dominated by
  process startup and file I/O rather than parsing; its 12.1 MiB peak RSS is mostly process
  baseline.

Run-to-run variance: repeated runs on the same machine can shift medians by roughly 10–30%
under background load, while peak RSS stays within a few percent. Use the benchmark script on
an idle machine when comparing code changes.

### Python reference comparison

| Fixture | Python reference median | fg-unpack median (paired run) | Speedup |
| --- | ---: | ---: | ---: |
| `protected.apk` (11.23 MB, single DEX) | 69.9 ms | 9.9 ms | ~7.1× |
| `multidex_protected.apk` (59.5 MB, 2 DEX) | 2,375.4 ms | 528.5 ms | ~4.5× |

The paired rerun used 3 measured iterations per fixture in the same environment with the
same fixtures. The original development-time Python record measured 97 ms / 1,802 ms (with
speedups recorded at ~7.6× / ~4.5×); absolute times vary with load, but the speedup class is
consistent. The single-DEX speedup is
larger because Python's fixed interpreter startup and per-byte Python loop overhead dominate
the smaller workload; the multidex speedup is lower because zip decompression and output
writing (shared costs) take a larger share of the total.

## Memory analysis

Peak RSS is roughly 2.3–2.7× the input APK size for these fixtures:

| Fixture | Input | Peak RSS | Ratio |
| --- | ---: | ---: | ---: |
| `protected.apk` | 11.23 MB (10.71 MiB) | 27.1 MiB | ~2.5× |
| `protected_cz.apk` | 11.23 MB (10.71 MiB) | 27.3 MiB | ~2.5× |
| `multidex_protected.apk` | 59.5 MB (56.75 MiB) | 154.5 MiB | ~2.7× |
| `clean_copy.apk` | 11.17 MB (10.66 MiB) | 24.0 MiB | ~2.3× |

The memory profile follows from the pipeline in [architecture.md](architecture.md):

- The input APK is read fully into memory (`data`), and ZIP metadata for every entry is
  copied into `ZipEntry` structs. There is no whole-input file-size cap.
- Root-level DEX entries (the largest compressible content in an APK) are inflated to memory
  so they can be validated and patched. Only one DEX at a time is inflated, but fixed DEX
  bytes are retained as entry replacements until the archive is written; duplicate entries
  each get a fresh per-entry cap.
- The output archive is built in memory: untouched entries push their raw compressed bytes
  from the input slice without a per-entry payload copy, and replaced DEX/manifest/resource
  entries add their rebuilt buffers. `write_atomic` temporarily holds both the result buffer
  and the new file image.
- Per-entry decompression caps (256 MiB DEX, 32 MiB manifest, 128 MiB `resources.arsc`)
  bound each inflate; they are per entry rather than a cumulative archive budget. DEX
  method/field caps (4,000,000 each), ARSC string/style/map budgets, and ZIP alignment/output
  growth caps (16 MiB each) bound adversarial expansion. The peak is dominated by the sum of
  input, in-flight inflate buffer, replacement buffers, and output buffer. Memory is released
  when the process exits; there is no cache or persistent state.

The raw DEX path uses `patch_dex_owned` on the already-owned input buffer (avoiding an extra
full copy in the `patch_dex` wrapper) and never loads a ZIP container, so its footprint is
proportional to the DEX size plus the output write; at 18 KB the measured 12.1 MiB is process
baseline. The Python reference has a higher constant memory and time overhead due to
interpreter objects and per-instruction Python loops.

## Why it is fast

1. **In-place zeroing instead of DEX rebuilding.** DEX rebuild/shrink tools decode and
   re-encode the entire file, recompute offset tables, and change bytes everywhere. `fg-unpack`
   only overwrites invalid payload bytes with `0x00` and recomputes two header hashes over the
   buffer. The DEX file layout and all offsets remain identical, and ASCII-level byte copies
   dominate.
2. **Single linear instruction walk.** Each method is walked once using a fixed 256-entry
   opcode width table and direct little-endian loads. Only safe root-level DEX files are
   processed; class data and code offsets are deduplicated, and overlapping code ranges and
   amplification counts are rejected early.
3. **Raw compressed passthrough.** Unchanged ZIP entries are copied as compressed bytes
   without a per-entry payload copy; no inflate/deflate or CRC recomputation is performed for
   resources, native libraries, assets, or unchanged DEX files. Only changed entries (fixed
   DEX, repaired manifest, repaired resource table) are recompressed.
4. **No resource decoding.** The resource repair rewrites only the type string pool of
   `resources.arsc`; it does not parse or rebuild resource entries, XML resources, or APK
   paths, and Directory/FileName obfuscation is intentionally left alone.
5. **No external tooling.** The binary performs all parsing, compression, hashing, and file
   writing in-process using Blood `std`; there are no subprocesses, temporary directories, or
   library copies.
6. **Native compilation.** Blood compiles the program ahead-of-time via Clang to a standalone
   executable with no JVM, Python runtime, or interpreter startup cost (496,208 bytes for
   Linux x86-64; 473,704 bytes for the generic-CPU Android arm64 cross-build). The 0.62 ms
   raw-DEX run shows the near-floor cost of launching a small native process.
7. **Minimal I/O.** One read of the input and one atomic write of the output; no temporary
   extraction of APK contents unless `--extract-dex` is requested, and extracted DEX files are
   written before the APK output.

The `-confuse-zip` variant has the same median as the plain single-DEX fixture in the recorded
run (9.5 ms vs 9.5 ms, within measurement noise); flag clearing is done during the same ZIP
rebuild pass and adds no extra compression work.

## Reproducing

```sh
# Build release binary if missing
scripts/benchmark.sh fixtures/protected.apk

# Recorded full set with reference comparison
PYTHON_ORACLE=/path/to/apk_dex_unpack_reference.py \
    ITERATIONS=7 WARMUPS=3 \
    scripts/benchmark.sh \
        fixtures/protected.apk \
        fixtures/protected_cz.apk \
        fixtures/multidex_protected.apk \
        fixtures/clean_copy.apk
```

Use `BUILD=1` to force a fresh release build, `BIN=/path/to/fg-unpack` to benchmark another
binary, and `KEEP_TMP=1` to keep the temporary output directory for inspection.
