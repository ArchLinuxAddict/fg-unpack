#!/usr/bin/env bash
# Benchmark the Blood unpacker on APK fixtures (or a raw .dex file).
#
# Environment variables:
#   BIN              Binary to benchmark (default: $DIST_DIR/fg-unpack)
#   DIST_DIR         Output directory for builds (default: $REPO/dist)
#   BLOOD            Path to blood toolchain (default: PATH, ~/.blood/bin/blood,
#                    ~/.local/blood/blood)
#   BUILD=1          Rebuild the release binary even if it already exists
#   FIXTURES_DIR     Directory scanned for *.apk when no arguments are given
#                    (default: $REPO/fixtures)
#   ITERATIONS       Measured iterations per input (default: 5)
#   WARMUPS          Warmup runs per input (default: 1)
#   PYTHON_ORACLE    Optional path to the Python reference implementation;
#                    adds reference timing columns when set
#   REF_ITERATIONS   Reference measured iterations (default: 1)
#   REF_WARMUPS      Reference warmup runs (default: 0)
#   KEEP_TMP=1       Keep the temporary output directory
#
# Usage: scripts/benchmark.sh [--help] [APK|DEX ...]
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="$(cd "$SCRIPT_DIR/.." && pwd)"

usage() {
    awk 'NR == 1 { next } /^#/ { sub(/^# ?/, ""); print; next } { exit }' "${BASH_SOURCE[0]}"
}

for arg in "$@"; do
    case "$arg" in
        -h|--help) usage; exit 0 ;;
    esac
done

locate_blood() {
    local candidate
    if [ -n "${BLOOD:-}" ]; then
        candidate="$BLOOD"
        if command -v "$candidate" >/dev/null 2>&1; then
            command -v "$candidate"
            return 0
        fi
        if [ -x "$candidate" ]; then
            printf '%s\n' "$candidate"
            return 0
        fi
        echo "error: BLOOD is set but not executable: $candidate" >&2
        return 1
    fi
    if command -v blood >/dev/null 2>&1; then
        command -v blood
        return 0
    fi
    for candidate in "$HOME/.blood/bin/blood" "$HOME/.local/blood/blood"; do
        if [ -x "$candidate" ]; then
            printf '%s\n' "$candidate"
            return 0
        fi
    done
    echo "error: blood toolchain not found; install it or set BLOOD=/path/to/blood" >&2
    return 1
}

DIST_DIR="${DIST_DIR:-$REPO/dist}"
case "$DIST_DIR" in
    /*) ;;
    *) DIST_DIR="$REPO/$DIST_DIR" ;;
esac
BIN="${BIN:-$DIST_DIR/fg-unpack}"
case "$BIN" in
    /*) ;;
    *) BIN="$REPO/$BIN" ;;
esac

ITERATIONS="${ITERATIONS:-5}"
WARMUPS="${WARMUPS:-1}"
REF_ITERATIONS="${REF_ITERATIONS:-1}"
REF_WARMUPS="${REF_WARMUPS:-0}"

require_uint() {
    local name="$1" value="$2" minimum="$3"
    case "$value" in
        ''|*[!0-9]*)
            echo "error: $name must be a non-negative integer (got '$value')" >&2
            exit 2
            ;;
    esac
    if [ "$value" -lt "$minimum" ]; then
        echo "error: $name must be >= $minimum (got '$value')" >&2
        exit 2
    fi
}

require_uint ITERATIONS "$ITERATIONS" 1
require_uint WARMUPS "$WARMUPS" 0
require_uint REF_ITERATIONS "$REF_ITERATIONS" 1
require_uint REF_WARMUPS "$REF_WARMUPS" 0

if [ ! -x "$BIN" ] || [ "${BUILD:-0}" = "1" ]; then
    BLOOD_BIN="$(locate_blood)"
    mkdir -p "$(dirname "$BIN")"
    echo "Building release binary: $BIN"
    RC=0
    (cd "$REPO" && "$BLOOD_BIN" build fgunpack.main --release -o "$BIN") > "${TMPDIR:-/tmp}/fg-unpack-build.$$.log" 2>&1 || RC=$?
    if [ "$RC" -ne 0 ] || [ ! -x "$BIN" ]; then
        echo "error: blood build failed (exit $RC)" >&2
        tail -n 40 "${TMPDIR:-/tmp}/fg-unpack-build.$$.log" >&2 || true
        rm -f "${TMPDIR:-/tmp}/fg-unpack-build.$$.log"
        exit 1
    fi
    rm -f "${TMPDIR:-/tmp}/fg-unpack-build.$$.log"
fi

FILES=()
if [ "$#" -gt 0 ]; then
    for arg in "$@"; do
        if [ ! -f "$arg" ]; then
            echo "error: input not found: $arg" >&2
            exit 2
        fi
        FILES+=("$arg")
    done
else
    FIXTURES_DIR="${FIXTURES_DIR:-$REPO/fixtures}"
    if [ -d "$FIXTURES_DIR" ]; then
        shopt -s nullglob
        for f in "$FIXTURES_DIR"/*.apk; do
            FILES+=("$f")
        done
        shopt -u nullglob
    fi
    if [ "${#FILES[@]}" -eq 0 ]; then
        echo "SKIP: no APK files found in $FIXTURES_DIR (pass APK/DEX files as arguments)"
        echo "RESULT: PASS"
        exit 0
    fi
fi

if command -v python3 >/dev/null 2>&1; then
    HAVE_PY_WRAPPER=1
else
    HAVE_PY_WRAPPER=0
fi

RUN_DIR="$(mktemp -d "${TMPDIR:-/tmp}/fg-unpack-bench.XXXXXX")"
cleanup() {
    if [ "${KEEP_TMP:-0}" = "1" ]; then
        echo "INFO: kept temp dir $RUN_DIR"
    else
        rm -rf "$RUN_DIR"
    fi
}
trap cleanup EXIT

MEASURED_MS="0.000"
MEASURED_RSS=""

measure_once() {
    local out
    out="$1"
    shift
    MEASURED_MS="0.000"
    MEASURED_RSS=""
    if [ "$HAVE_PY_WRAPPER" = "1" ]; then
        local line ms rss rc
        line="$(python3 - "$@" <<'PY'
import resource
import subprocess
import sys
import time

start = time.perf_counter()
proc = subprocess.run(sys.argv[1:], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
elapsed_ms = (time.perf_counter() - start) * 1000.0
rss_kb = resource.getrusage(resource.RUSAGE_CHILDREN).ru_maxrss
print(f"{elapsed_ms:.3f} {rss_kb} {proc.returncode}")
PY
        )"
        read -r ms rss rc <<< "$line"
        MEASURED_MS="$ms"
        MEASURED_RSS="$rss"
        return "$rc"
    fi
    local start end rc=0 ns
    start="$(date +%s%N)"
    "$@" > /dev/null 2>&1 || rc=$?
    end="$(date +%s%N)"
    ns=$((end - start))
    MEASURED_MS="$(printf '%d.%03d' $((ns / 1000000)) $(((ns % 1000000) / 1000)))"
    MEASURED_RSS=""
    return "$rc"
}

median_of() {
    printf '%s\n' "$@" | sort -n | awk '
        { a[NR] = $1 }
        END {
            if (NR == 0) { printf "0.000"; exit }
            if (NR % 2 == 1) printf "%.3f", a[(NR + 1) / 2]
            else printf "%.3f", (a[NR / 2] + a[NR / 2 + 1]) / 2
        }'
}

best_of() {
    printf '%s\n' "$@" | sort -n | head -n 1 | awk '{ printf "%.3f", $1 }'
}

run_bench() {
    # run_bench <label> <input> <warmups> <iterations> <measure|ref>
    local label="$1" input="$2" warmups="$3" iterations="$4" mode="$5"
    local ext out i rc
    ext="${input##*.}"
    out="$RUN_DIR/out_${label}.${ext}"
    if [ "$mode" = "ref" ]; then
        out="$RUN_DIR/ref_${label}.${ext}"
    fi

    for ((i = 0; i < warmups; i++)); do
        rm -f "$out"
        rc=0
        if [ "$mode" = "ref" ]; then
            measure_once "$out" python3 "$PYTHON_ORACLE" -i "$input" -o "$out" || rc=$?
        else
            measure_once "$out" "$BIN" -i "$input" -o "$out" || rc=$?
        fi
        if [ "$rc" -ne 0 ]; then
            echo "error: $label warmup failed (exit $rc)" >&2
            return "$rc"
        fi
    done

    BENCH_TIMES=()
    BENCH_RSS=0
    for ((i = 0; i < iterations; i++)); do
        rm -f "$out"
        rc=0
        if [ "$mode" = "ref" ]; then
            measure_once "$out" python3 "$PYTHON_ORACLE" -i "$input" -o "$out" || rc=$?
        else
            measure_once "$out" "$BIN" -i "$input" -o "$out" || rc=$?
        fi
        if [ "$rc" -ne 0 ]; then
            echo "error: $label run $((i + 1)) failed (exit $rc)" >&2
            return "$rc"
        fi
        BENCH_TIMES+=("$MEASURED_MS")
        if [ -n "$MEASURED_RSS" ] && [ "$MEASURED_RSS" -gt "$BENCH_RSS" ]; then
            BENCH_RSS="$MEASURED_RSS"
        fi
    done
    rm -f "$out"
    BENCH_BEST="$(best_of "${BENCH_TIMES[@]}")"
    BENCH_MEDIAN="$(median_of "${BENCH_TIMES[@]}")"
    return 0
}

USE_REF=0
if [ -n "${PYTHON_ORACLE:-}" ]; then
    if [ ! -f "$PYTHON_ORACLE" ]; then
        echo "error: PYTHON_ORACLE not found: $PYTHON_ORACLE" >&2
        exit 2
    fi
    USE_REF=1
fi

echo "Benchmarking $BIN (warmups=$WARMUPS, iterations=$ITERATIONS)"
if [ "$USE_REF" = "1" ]; then
    echo "Reference: $PYTHON_ORACLE (warmups=$REF_WARMUPS, iterations=$REF_ITERATIONS)"
fi

if [ "$USE_REF" = "1" ]; then
    printf '| %-30s | %11s | %11s | %12s | %5s | %14s | %8s |\n' \
        "Fixture" "Best (ms)" "Median (ms)" "Peak RSS" "Runs" "Ref median (ms)" "Speedup"
    printf '| %-30s | %11s | %11s | %12s | %5s | %14s | %8s |\n' \
        "------------------------------" "-----------" "-----------" "------------" "-----" "--------------" "--------"
else
    printf '| %-30s | %11s | %11s | %12s | %5s |\n' \
        "Fixture" "Best (ms)" "Median (ms)" "Peak RSS" "Runs"
    printf '| %-30s | %11s | %11s | %12s | %5s |\n' \
        "------------------------------" "-----------" "-----------" "------------" "-----"
fi

OVERALL_FAIL=0
idx=0
for f in "${FILES[@]}"; do
    idx=$((idx + 1))
    label="$(basename "$f")"
    rc=0
    run_bench "blood_${idx}" "$f" "$WARMUPS" "$ITERATIONS" "blood" || rc=$?
    if [ "$rc" -ne 0 ]; then
        OVERALL_FAIL=1
        continue
    fi
    BLOOD_BEST="$BENCH_BEST"
    BLOOD_MEDIAN="$BENCH_MEDIAN"
    BLOOD_RSS="$BENCH_RSS"
    rss_display="n/a"
    if [ "$BLOOD_RSS" -gt 0 ]; then
        rss_display="${BLOOD_RSS} KB"
    fi
    if [ "$USE_REF" = "1" ]; then
        rc=0
        run_bench "ref_${idx}" "$f" "$REF_WARMUPS" "$REF_ITERATIONS" "ref" || rc=$?
        if [ "$rc" -ne 0 ]; then
            OVERALL_FAIL=1
            continue
        fi
        REF_MEDIAN="$BENCH_MEDIAN"
        speedup="$(printf '%s\n' "$BLOOD_MEDIAN" "$REF_MEDIAN" | awk 'NR==1{b=$1} NR==2{r=$1} END { if (b > 0) printf "%.2fx", r / b; else printf "n/a" }')"
        printf '| %-30s | %11s | %11s | %12s | %5s | %14s | %8s |\n' \
            "$label" "$BLOOD_BEST" "$BLOOD_MEDIAN" "$rss_display" "$ITERATIONS" "$REF_MEDIAN" "$speedup"
    else
        printf '| %-30s | %11s | %11s | %12s | %5s |\n' \
            "$label" "$BLOOD_BEST" "$BLOOD_MEDIAN" "$rss_display" "$ITERATIONS"
    fi
done

if [ "$OVERALL_FAIL" -ne 0 ]; then
    echo "RESULT: FAIL"
    exit 1
fi
echo "RESULT: PASS"
exit 0
