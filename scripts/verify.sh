#!/usr/bin/env bash
# Fast repository quality gate. No external fixtures or validation tools needed.
#
# Environment variables:
#   BLOOD            Path to blood toolchain (default: PATH, ~/.blood/bin/blood,
#                    ~/.local/blood/blood)
#   DIST_DIR         Output directory (default: $REPO/dist)
#   BIN              Output binary path (default: $DIST_DIR/fg-unpack)
#   BLOOD_PROFILE    release (default) or dev
#   RUN_INTEGRATION=1 Also run scripts/integration.sh if executable
#   KEEP_TMP=1       Keep the temporary log directory
#
# Usage: scripts/verify.sh [--help]
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="$(cd "$SCRIPT_DIR/.." && pwd)"

usage() {
    awk 'NR == 1 { next } /^#/ { sub(/^# ?/, ""); print; next } { exit }' "${BASH_SOURCE[0]}"
}

for arg in "$@"; do
    case "$arg" in
        -h|--help) usage; exit 0 ;;
        *) echo "error: unknown argument: $arg" >&2; usage >&2; exit 2 ;;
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

BLOOD_BIN="$(locate_blood)"

PROFILE_FLAG="--release"
if [ -n "${BLOOD_PROFILE:-}" ]; then
    case "$BLOOD_PROFILE" in
        dev) PROFILE_FLAG="--dev" ;;
        release) PROFILE_FLAG="--release" ;;
        *) echo "error: BLOOD_PROFILE must be 'dev' or 'release' (got '$BLOOD_PROFILE')" >&2; exit 2 ;;
    esac
fi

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

RUN_DIR="$(mktemp -d "${TMPDIR:-/tmp}/fg-unpack-verify.XXXXXX")"
cleanup() {
    if [ "${KEEP_TMP:-0}" = "1" ]; then
        echo "INFO: kept log dir $RUN_DIR"
    else
        rm -rf "$RUN_DIR"
    fi
}
trap cleanup EXIT

PASS=0
FAIL=0

pass() { PASS=$((PASS + 1)); printf 'PASS: %s\n' "$*"; }
fail() { FAIL=$((FAIL + 1)); printf 'FAIL: %s\n' "$*"; }
show_log() {
    if [ -f "$1" ]; then
        echo "--- $1 (tail) ---"
        tail -n "${2:-30}" "$1"
        echo "--- end $1 ---"
    fi
}

echo "project: $REPO"
echo "blood:   $BLOOD_BIN"
echo "binary:  $BIN"

RC=0
(cd "$REPO" && "$BLOOD_BIN" check) > "$RUN_DIR/check.log" 2>&1 || RC=$?
if [ "$RC" -eq 0 ]; then
    pass "blood check"
else
    fail "blood check (exit $RC)"
    show_log "$RUN_DIR/check.log" 40
fi

RC=0
(cd "$REPO" && "$BLOOD_BIN" lint) > "$RUN_DIR/lint.log" 2>&1 || RC=$?
if [ "$RC" -eq 0 ]; then
    pass "blood lint"
else
    fail "blood lint (exit $RC)"
    show_log "$RUN_DIR/lint.log" 30
fi

RC=0
(cd "$REPO" && "$BLOOD_BIN" test) > "$RUN_DIR/test.log" 2>&1 || RC=$?
if [ "$RC" -eq 0 ]; then
    pass "blood test"
else
    fail "blood test (exit $RC)"
    show_log "$RUN_DIR/test.log" 40
fi

mkdir -p "$(dirname "$BIN")"
rm -f "$BIN"
RC=0
(cd "$REPO" && "$BLOOD_BIN" build fgunpack.main "$PROFILE_FLAG" -o "$BIN") > "$RUN_DIR/build.log" 2>&1 || RC=$?
if [ "$RC" -eq 0 ] && [ -x "$BIN" ]; then
    pass "blood build $PROFILE_FLAG -> $BIN"
else
    fail "blood build (exit $RC, binary ${BIN} missing or not executable)"
    show_log "$RUN_DIR/build.log" 50
fi

if [ -x "$BIN" ]; then
    RC=0
    "$BIN" --help > "$RUN_DIR/help.log" 2>&1 || RC=$?
    if [ "$RC" -eq 0 ] && [ -s "$RUN_DIR/help.log" ]; then
        pass "--help exits 0 and prints usage"
    else
        fail "--help (exit $RC, output $( [ -s "$RUN_DIR/help.log" ] && echo present || echo empty ))"
        show_log "$RUN_DIR/help.log" 20
    fi

    RC=0
    "$BIN" > "$RUN_DIR/noargs.log" 2>&1 || RC=$?
    if [ "$RC" -eq 2 ]; then
        pass "no arguments exits 2"
    else
        fail "no arguments exit $RC (expected 2)"
        show_log "$RUN_DIR/noargs.log" 20
    fi
else
    fail "--help skipped (binary missing)"
    fail "usage error skipped (binary missing)"
fi

if [ "${RUN_INTEGRATION:-0}" = "1" ] && [ -x "$SCRIPT_DIR/integration.sh" ]; then
    RC=0
    BIN="$BIN" BLOOD="$BLOOD_BIN" "$SCRIPT_DIR/integration.sh" || RC=$?
    if [ "$RC" -eq 0 ]; then
        pass "integration.sh"
    else
        fail "integration.sh (exit $RC)"
    fi
fi

printf '\nPASS=%d FAIL=%d\n' "$PASS" "$FAIL"
if [ "$FAIL" -gt 0 ]; then
    echo "RESULT: FAIL"
    exit 1
fi
echo "RESULT: PASS"
exit 0
