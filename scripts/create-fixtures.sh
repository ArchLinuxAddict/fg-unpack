#!/usr/bin/env bash
# Create protected APK fixtures with APKEditor (dex-level 1 obfuscation).
#
# Environment variables:
#   APKEDITOR_JAR    Required. Path to APKEditor.jar
#   JAVA             Java binary (default: java)
#   FIXTURES_DIR     Default input/output directory when paths are omitted
#                    (default: $REPO/fixtures)
#
# Usage: scripts/create-fixtures.sh [--help] [-c|--confuse-zip] [-i IN.apk] [-o OUT.apk]
#   With no -i/-o, processes $FIXTURES_DIR/input.apk into
#   $FIXTURES_DIR/protected.apk (or protected_cz.apk with --confuse-zip).
#   Positional form: scripts/create-fixtures.sh [--confuse-zip] IN.apk [OUT.apk]
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="$(cd "$SCRIPT_DIR/.." && pwd)"

usage() {
    awk 'NR == 1 { next } /^#/ { sub(/^# ?/, ""); print; next } { exit }' "${BASH_SOURCE[0]}"
}

CONFUSE=0
INPUT=""
OUTPUT=""
POSITIONAL=()
while [ "$#" -gt 0 ]; do
    case "$1" in
        -c|--confuse-zip) CONFUSE=1 ;;
        -i|--input)
            [ "$#" -ge 2 ] || { echo "error: $1 requires a value" >&2; exit 2; }
            INPUT="$2"; shift ;;
        -o|--output)
            [ "$#" -ge 2 ] || { echo "error: $1 requires a value" >&2; exit 2; }
            OUTPUT="$2"; shift ;;
        -h|--help) usage; exit 0 ;;
        -*) echo "error: unknown option: $1" >&2; usage >&2; exit 2 ;;
        *) POSITIONAL+=("$1") ;;
    esac
    shift
done

if [ "${#POSITIONAL[@]}" -ge 1 ] && [ -z "$INPUT" ]; then
    INPUT="${POSITIONAL[0]}"
fi
if [ "${#POSITIONAL[@]}" -ge 2 ] && [ -z "$OUTPUT" ]; then
    OUTPUT="${POSITIONAL[1]}"
fi
if [ "${#POSITIONAL[@]}" -gt 2 ]; then
    echo "error: too many positional arguments" >&2
    usage >&2
    exit 2
fi

if [ -z "${APKEDITOR_JAR:-}" ]; then
    echo "error: APKEDITOR_JAR is not set; point it at APKEditor.jar" >&2
    exit 2
fi
if [ ! -f "$APKEDITOR_JAR" ]; then
    echo "error: APKEDITOR_JAR not found: $APKEDITOR_JAR" >&2
    exit 2
fi
JAVA_BIN="${JAVA:-java}"
if ! command -v "$JAVA_BIN" >/dev/null 2>&1; then
    echo "error: java not found (set JAVA=/path/to/java)" >&2
    exit 127
fi

FIXTURES_DIR="${FIXTURES_DIR:-$REPO/fixtures}"
if [ -z "$INPUT" ]; then
    INPUT="$FIXTURES_DIR/input.apk"
fi
if [ ! -f "$INPUT" ]; then
    echo "error: input APK not found: $INPUT" >&2
    exit 2
fi
if [ -z "$OUTPUT" ]; then
    out_dir="$(dirname "$INPUT")"
    if [ "$CONFUSE" = "1" ]; then
        OUTPUT="$out_dir/protected_cz.apk"
    else
        OUTPUT="$out_dir/protected.apk"
    fi
fi

mkdir -p "$(dirname "$OUTPUT")"
ARGS=(p -dex-level 1)
if [ "$CONFUSE" = "1" ]; then
    ARGS+=(-confuse-zip)
fi
ARGS+=(-i "$INPUT" -o "$OUTPUT")

echo "APKEditor: $APKEDITOR_JAR"
echo "input:     $INPUT"
echo "output:    $OUTPUT"
echo "args:      ${ARGS[*]}"
"$JAVA_BIN" -jar "$APKEDITOR_JAR" "${ARGS[@]}"
if [ ! -s "$OUTPUT" ]; then
    echo "error: APKEditor produced no output: $OUTPUT" >&2
    exit 1
fi
echo "created: $OUTPUT ($(stat -c '%s' "$OUTPUT") bytes)"
