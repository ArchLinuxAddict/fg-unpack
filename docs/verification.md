# Verification

This page records how `fg-unpack` 0.1.0 was verified, how to reproduce the fixtures and
checks, and what to expect from malformed inputs.

## Test matrix

### Layer 1 — Blood unit tests

`blood test` runs **65** tests embedded in the source modules. No external fixtures or tools
are needed.

| Module | Tests | Coverage |
| --- | --- | --- |
| `main.blood` | 8 | Missing-argument exit 2, stored inflate cap, unsafe root DEX name rejection (separators, `..`, control/non-ASCII), lowercase META-INF signature counting, empty `--extract-dex` path rejection, recursive directory creation, duplicate manifest repair, EOCD-signature detection in comments |
| `dex.blood` | 13 | Little-endian reads, ULEB128 decoding, opcode widths and version gating, `bytes_eq` bounds, class-data/code-offset deduplication, truncated instructions, valid synthetic patch, max-fields early failure, overlapping and zero-length code items, trailing-byte truncation, `patch_dex_owned`/`patch_dex` parity |
| `axml.blood` | 12 | Non-manifest and clean pass-through, fake chunks + attributes dropped and start element rebuilt, UTF-8 string pool repair, malformed structures rejected (pool header/strings start/strings bounds/start element/root header), 1-based attribute index remapping, invalid attribute name index rejection |
| `res.blood` | 10 | No-indicator pass-through, UTF-8 and UTF-16 roundtrips, long string items and two-byte UTF-8 length roundtrip, malformed pool size no trap, duplicate names unchanged, style count preserved, huge string count rejected without allocation, multi-package repair |
| `zip.blood` | 22 | `0xD935` stripping and truncated-tail/trailing-byte preservation, alignment math and stored `.so` alignment, empty/stored roundtrips, flag clearing + case-insensitive META-INF stripping, replacement payload recomputation, ZIP64 rejection/sentinel variants, EOCD inside comments and zeros, ambiguous nested EOCD, trailing garbage, duplicate local-header reference, cumulative csize overflow, multi-disk archive, excessive alignment padding, dropping oversized local extras, local-header name mismatch |

### Layer 2 — Repository quality gate

`scripts/verify.sh` (also `make verify`) needs only Blood and Clang and runs six checks:

| Check | Expected |
| --- | --- |
| `blood check` | Exit 0 |
| `blood lint` | Exit 0, 0 findings |
| `blood test` | 65 passed, 0 failed |
| `blood build fgunpack.main --release -o <BIN>` | Exit 0, executable produced (release binary 496,208 bytes) |
| `--help` | Exit 0, non-empty usage |
| No arguments | Exit 2 |
| `RUN_INTEGRATION=1` (optional) | Runs `scripts/integration.sh` with the built `BIN` and counts it as an additional check |

Environment variables: `BLOOD`, `DIST_DIR` (default `dist/`), `BIN`, `BLOOD_PROFILE`
(`release` or `dev`), `RUN_INTEGRATION=1`, `KEEP_TMP=1`.

### Layer 3 — Integration with fixtures

`scripts/integration.sh` (also `make integration`) builds the binary, runs `blood check`,
`blood lint`, and `blood test`, then processes each fixture and validates the outputs. It
requires generated fixtures and optionally external validation tools. Fixtures and validation
tools are not committed.

| Fixture | Payloads | Unique checks |
| --- | --- | --- |
| `protected.apk` | 59 (59 methods) | Single-DEX output, extracted DEX oracle byte match, zipalign, apktool, baksmali, jadx |
| `protected_cz.apk` | 59 (59 methods) | `-confuse-zip` input; same validation as `protected.apk` (flag bit clearing is covered by unit tests) |
| `multidex_protected.apk` | 76,209 across 2 DEX files | 59.5 MB input, both DEX files oracle-matched, baksmali, jadx known-upstream case |
| `clean_copy.apk` | 0 | Pass-through behavior, output validity, extracted DEX oracle match (DEX bytes are compared; the APK itself is checked for validity rather than raw byte identity) |
| In-place copy of `protected.apk` | 59 | `-i x -o x` exits 0, zipalign passes, apktool decodes |
| Malformed DEX | — | Exit code 1 and no output file |

For each fixture the harness:

1. Runs `<bin> -i <fixture> -o <out.apk> --extract-dex <dir>` and checks exit code 0 and a
   non-empty output.
2. Reports the observed `payloads_neutralized` total against the expected count (mismatches
   are reported as informational warnings in the log; the oracle byte comparison is the
   pass/fail check).
3. Runs `zipalign -c -p 4 <out.apk>` (when `zipalign` is available).
4. Decodes with apktool and checks: exit 0, a non-empty `.smali` count, zero occurrences of
   `Invalid element width`, and `Invalid plurals` count at most `MAX_INVALID_PLURALS`
   (default 10; the recorded runs had 0).
5. Compares extracted DEX file names and bytes against the oracle directory
   `<stem>_dex/*.dex` when present.
6. Disassembles every extracted DEX with baksmali 3.0.3 (when the classpath is available) and
   checks exit 0, smali output, and no `Invalid element width`.
7. Decompiles the extracted DEX directory with jadx 1.5.7 (when available), with the
   known-upstream exception described below.
8. Runs the in-place test and the malformed DEX test once.

Environment variables: `FIXTURES_DIR`/`WORK` (default `fixtures/`), `EXPECTED_DIR`/`EXPECTED`
(default `<fixtures>/oracle`), `BIN` (default `dist/fg-unpack`), `BLOOD`, `BLOOD_PROFILE`,
`APKTOOL`, `ZIPALIGN`, `JADX`, `JADX_HOME`, `SKIP_JADX=1`, `BAKSMALI_CP`, `SMALI_BASE`,
`JCOMMANDER_JAR`, `RES_REPAIR` (`auto`/`1`/`0`), `MAX_INVALID_PLURALS` (default 10),
`STRICT_LINT=1`, `STRICT_INTEGRATION=1`, `JADX_TIMEOUT` (default 600 seconds), `KEEP_TMP=1`,
plus `--release`/`--dev` arguments.

Missing tools or missing oracle directories produce `SKIP` lines instead of failures. With
fixtures, oracle directories, and no jadx available (or `SKIP_JADX=1`), four jadx checks are
skipped, one per fixture. Use `STRICT_INTEGRATION=1` to fail if any check was skipped.

## Recorded results

Recorded on 2027-01-01 with Blood 0.0.30 (`#b47e811c`, store vintage `#0a10e4f8`), Clang
23.1.7, Linux x86-64, the release binary (496,208 bytes), and the fixtures listed below.
Android arm64 cross-build checks used Android NDK r27d:

| Check | Result |
| --- | --- |
| `blood check` | Pass (`ok: check`) |
| `blood lint` | 0 findings |
| `blood test` | 65 passed, 0 failed |
| `scripts/verify.sh` | **PASS=6 FAIL=0** |
| `scripts/integration.sh` (fixtures + oracle + jadx) | **58 PASS / 0 FAIL / 0 SKIP** |
| `scripts/integration.sh` without jadx (`SKIP_JADX=1`) | **54 PASS / 0 FAIL / 4 SKIP** |
| DEX oracle comparison | Byte-identical on `protected.apk`, `protected_cz.apk`, `multidex_protected.apk`, and `clean_copy.apk` |
| Payload counts | 59 / 59 / 76,209 / 0 (expected 59 / 59 / 76,209 / 0) |
| `zipalign -c -p 4` | Pass on every fixture output and the in-place output |
| apktool 3.0.3 | Decode exit 0 on every fixture; smali output present; no `Invalid element width`; 0 `Invalid plurals` |
| baksmali 3.0.3 | Disassembles every extracted DEX with exit 0 |
| jadx 1.5.7 | Single-DEX fixtures exit 0; multidex fixture exit 3 with 637 errors (known upstream; see below) |
| In-place run | Exit 0, output non-empty, zipalign and apktool pass |
| Malformed DEX | Exit 1, no output file created |
| Android arm64 cross-build (local, NDK r27d) | 473,704-byte ELF 64-bit LSB PIE ARM aarch64, interpreter `/system/bin/linker64`, only `libdl.so` and `libc.so`, stripped |

Validation tool versions used: apktool 3.0.3, baksmali 3.0.3, jadx 1.5.7, Android SDK
`zipalign`, APKEditor 1.4.9.

`blood test` output at v0.1.0 reports `picked=65 executed=<n> passed=65 failed=0 skipped=0
refused=0 cached=<m>`; the recorded run reported `executed=4 cached=61` (executed/cached
counts vary with Blood's build cache). Test counts are 8 + 13 + 12 + 10 + 22 = 65.

### Release asset validation

Each `v*` release publishes three assets: `fg-unpack-linux-x86_64` (host Linux x86-64),
`fg-unpack-android-arm64` (Android arm64, API 28+), and `SHA256SUMS.txt` (checksums for both
binaries). Release bodies are generated from `RELEASE_NOTES.md` and include Termux
instructions.

The automated checks do not execute the Android binary on a device:

| Asset | Automated validation | Local verification |
| --- | --- | --- |
| `fg-unpack-linux-x86_64` | `--help` exits 0, no arguments exits 2, missing input exits 1; 496,208 bytes on the recorded build | Benchmarks and integration runs on Linux x86-64 |
| `fg-unpack-android-arm64` | ELF format and dependency validation only | Cross-built with Android NDK r27d (`ANDROID_NDK_HOME`, `BLOOD_CPU=generic`, `--target android-arm64`); Termux usage tested manually on arm64 Android |
| `SHA256SUMS.txt` | Checksums cover both release binaries | `sha256sum -c --ignore-missing SHA256SUMS.txt` |

The local Android arm64 build was inspected as an ELF 64-bit LSB PIE executable for ARM
aarch64, interpreter `/system/bin/linker64`, Android 9+ (API 28+) target
(`aarch64-unknown-linux-android28`), dynamically linked only to `libdl.so` and `libc.so`,
stripped, 473,704 bytes. CI has no Android device or emulator; device execution and performance
on phone hardware are not part of the automated verification.

Termux usage verification notes:

- Install Termux from F-Droid or GitHub, not the outdated Play Store build.
- `termux-setup-storage` is required before accessing shared storage such as
  `~/storage/downloads`; the binary itself needs no `pkg install` dependencies (`pkg install
  curl` only if `curl` is missing).
- Download `fg-unpack-android-arm64` directly from Releases (or copy it into `Downloads` via a
  browser/file manager), run `chmod +x fg-unpack-android-arm64`, then invoke it with
  `~/storage/downloads/...` input, output, and `--extract-dex` paths.
- Requires an arm64/aarch64 device and Android 9+ (API 28+); 32-bit arm and x86 devices are
  not supported. The output APK is unsigned and must be re-signed before installing.

### jadx known-upstream note

When jadx 1.5.7 decompiles the multidex fixture's DEX files, it finishes with exit code 3 and
637 errors on the obfuscated bytecode (jadx overflow/runtime/stack-overflow limits). The
development-time Python oracle's output produces the same exit code and the same 637 errors,
and the fixed DEX bytes are byte-identical between the Blood and Python outputs. This is a
known upstream decompiler limitation on this obfuscated multi-DEX code, not a repair failure.

In the recorded verification run, the **original protected APK** produced 345,937 jadx
errors, including 204,070 `FILL_ARRAY_DATA_PAYLOAD` decode failures (recorded external-tool
observation). The integration harness accepts the multidex jadx result only when all of the
following hold: exit code is 3, the fixture is multi-DEX, the extracted DEX files match the
oracle byte-for-byte, and jadx reported a positive error count. Otherwise it fails.

Single-DEX fixtures decompile cleanly with jadx 1.5.7.

## Creating fixtures

Fixtures are generated locally and are never committed (`.gitignore` excludes `*.apk`,
`*.dex`, and `fixtures/`/`oracle/` output directories). They need:

- A base single-DEX APK and a base multidex APK that you are authorized to analyze.
- A clean copy of an APK for the pass-through fixture.
- APKEditor 1.4.9 (`APKEditor.jar`) and a Java runtime.
- The development-time Python oracle (`apk_dex_unpack_reference.py`) if you want independent
  DEX byte comparison; otherwise the harness compares extracted DEX files only when oracle
  directories are supplied.

### Manual APKEditor commands

APKEditor's `p` command protects an APK:

```sh
# Single-DEX protected fixture
java -jar APKEditor.jar p -dex-level 1 -i input.apk -o protected.apk

# Same, with ZIP flag confusion
java -jar APKEditor.jar p -dex-level 1 -confuse-zip \
    -i input.apk -o protected_cz.apk

# Multidex protected fixture
java -jar APKEditor.jar p -dex-level 1 \
    -i multidex.apk -o multidex_protected.apk

# Clean pass-through fixture
cp clean.apk clean_copy.apk
```

### Using the helper script

`scripts/create-fixtures.sh` wraps the same APKEditor invocation:

```sh
export APKEDITOR_JAR=/path/to/APKEditor-1.4.9.jar
mkdir -p fixtures
cp base.apk fixtures/input.apk

# fixtures/input.apk -> fixtures/protected.apk
scripts/create-fixtures.sh

# fixtures/input.apk -> fixtures/protected_cz.apk
scripts/create-fixtures.sh --confuse-zip

# Explicit input/output
scripts/create-fixtures.sh -i /path/to/multidex.apk \
    -o fixtures/multidex_protected.apk
```

### Suggested fixture directory layout

```text
fixtures/
├── input.apk                     # base single-DEX APK used to create protected fixtures
├── protected.apk                 # p -dex-level 1
├── protected_cz.apk              # p -dex-level 1 -confuse-zip
├── multidex_protected.apk        # p -dex-level 1 on a multidex APK
├── clean_copy.apk                # unmodified clean APK
└── oracle/
    ├── protected_dex/classes.dex
    ├── protected_cz_dex/classes.dex
    ├── multidex_protected_dex/classes.dex
    ├── multidex_protected_dex/classes2.dex
    └── clean_copy_dex/classes.dex
```

The oracle directories contain the expected repaired DEX files named `<fixture stem>_dex`.
They can be produced by the legacy Python oracle or by running `fg-unpack` itself with
`--extract-dex` (the latter checks the Blood implementation against itself, so keep an
independent oracle when validating a new repair rule). Point the harness at another location
with `EXPECTED_DIR=/path/to/oracle`.

The recorded verification run used an external work directory and oracle directory outside
the repository; the default layout above mirrors that structure under `fixtures/` and
`oracle/`.

## Running the checks

From the repository root:

```sh
# Fast gate (no fixtures): check, lint, test, release build, CLI smoke tests
scripts/verify.sh

# Full integration (requires fixtures; tools auto-detected)
FIXTURES_DIR=./fixtures EXPECTED_DIR=./oracle scripts/integration.sh

# Strict run: fail on skips, fail on lint warnings
STRICT_LINT=1 STRICT_INTEGRATION=1 FIXTURES_DIR=./fixtures EXPECTED_DIR=./oracle \
    scripts/integration.sh

# Integration using a dev build
scripts/integration.sh --dev

# Explicit jadx path and fixtures in a custom location
FIXTURES_DIR=./fixtures EXPECTED_DIR=./oracle JADX=/path/to/jadx scripts/integration.sh
```

Individual unit checks:

```sh
blood check
blood lint
blood test
blood test -k axml
```

Validation tools used by the integration harness are looked up in this order:

- **apktool**: `$APKTOOL` (executable path or command name) or `apktool` on `PATH`.
- **zipalign**: `$ZIPALIGN` (executable path or command name) or `zipalign` on `PATH`.
- **baksmali 3.0.3**: `$BAKSMALI_CP`; else `<fixtures>/cp3.txt` when it lists
  `smali-baksmali-3.0.3.jar`; else a classpath built from `$SMALI_BASE` (default derived from
  `$ANDROID_HOME`/`$ANDROID_SDK_ROOT`, or an Android SDK location under the user's home) with
  the 3.0.3 smali-baksmali, smali-dexlib2, and smali-util jars, plus `$JCOMMANDER_JAR` when
  set and the newest Guava jar from the local Gradle cache when present. `java` and every
  classpath entry must exist.
- **jadx**: `$JADX`, then `jadx` on `PATH`, then `$JADX_HOME/bin/jadx` (when `JADX_HOME` is
  set), then `/opt/jadx/bin/jadx`, then `$HOME/.local/bin/jadx`. Disable with `SKIP_JADX=1`.

## Malformed and unsupported input expectations

| Input | Expected behavior |
| --- | --- |
| Raw DEX with valid magic but truncated/zeroed header (`dex\n035\0` + zeros) | Exit 1 with `error: ...`; no output file written |
| DEX with unsupported version, bad endian tag, or out-of-range sections | Exit 1 with a descriptive error; no output |
| DEX with an unused opcode, version-gated opcode too old for the file version, overrunning instruction width, truncated payload, walk desync, overlapping `code_item`s, or too many methods/fields | Exit 1 with a descriptive error; no output |
| Raw DEX with trailing bytes beyond declared `file_size` | Accepted; output is truncated to the declared `file_size` (header checksum/signature recomputed only if a payload was neutralized) |
| Malformed DEX nested inside an APK | The DEX error propagates, the run exits 1, and no output APK or extracted DEX files are written |
| Malformed `AndroidManifest.xml` | Warning `warning: AndroidManifest.xml: skipped (malformed manifest)`; original manifest entry kept; exit 0 |
| Non-binary XML `AndroidManifest.xml` | Warning `warning: AndroidManifest.xml is not binary XML; left unchanged`; original entry kept; exit 0 |
| Malformed `resources.arsc` (including malformed pools, sparse type chunks, over-limit counts/maps) | Warning `warning: resources.arsc: skipped (malformed resource table)`; original resource entry kept; exit 0 |
| ARSC collision or keyStrings-ordering guard | Table left unchanged (`resources.arsc: clean`); exit 0 |
| Non-ZIP input that is not DEX | Exit 1 with `error: not a zip archive` |
| ZIP with invalid central directory, local header, truncated data, trailing garbage, entry-count mismatch, duplicate local-header reference, local/central name mismatch, cumulative compressed-size overflow, or ambiguous/multiple EOCD records | Exit 1 with a descriptive ZIP validation error; no output |
| Multi-disk ZIP | Exit 1 with `multi-disk archive not supported`; no output |
| ZIP64 archive (sentinel entry count/sizes/offsets) | Exit 1 with `error: zip64 archive requires fallback`; no output |
| ZIP archive comment containing `PK\x05\x06`, `PK\x06\x06`, or `PK\x06\x07` (single valid EOCD) | Warning `warning: zip archive comment contains an EOCD signature; dropping comment`; comment dropped; exit 0; output written |
| Target DEX/manifest/resource entry with unsupported compression method (for example method 12) | Warning `warning: <name>: skipped (unsupported compression method <N>)`; original entry passed through; exit 0 |
| Unsupported compression method on an unchanged non-target entry | Entry passed through unchanged; exit 0 |
| Declared size over cap | Warning `warning: <name>: skipped (declared size <usize> exceeds cap <max_out>)`; original entry kept; exit 0 |
| Stored entry over cap | Warning `warning: <name>: skipped (stored size <csize> exceeds cap <max_out>)`; original entry kept; exit 0 |
| Deflate failure or inflate output over cap | Warning `warning: <name>: skipped (inflate failed or exceeded cap <max_out>)`; original entry kept; exit 0 |
| Safe root DEX name with non-DEX payload | Warning `warning: <name>: skipped (not a DEX file)`; original entry kept; exit 0 |
| `.dex` entry with unsafe root name (separator, `..`, control/non-ASCII byte) | Warning `warning: skipped unsafe dex entry name`; entry kept; not extracted; exit 0 |
| Duplicate `AndroidManifest.xml` or `resources.arsc` entries | Every matching entry is repaired |
| `--extract-dex` destination failure (for example path component is a regular file or read-only) | Exit 1 (`error: I/O failure: <path>`); output APK/in-place input not written or replaced; previously extracted files may remain if a later write fails |
| `--extract-dex ""` | Usage printed; exit 2 |
| Unknown CLI argument | `error: unknown argument: <arg>` on stderr and usage printed; exit 2 |
| Missing option value or empty required input/output path | Usage printed; exit 2 |
| `--help` / `-h` | Usage printed; exit 0 |
| Nonexistent input path | Exit 1 (`error: I/O failure: <path>`) |

Normal output is written atomically and only after the full result has been built and any
requested DEX extraction has succeeded; extraction failures therefore do not replace an
existing output file. If a later extraction write or the final APK write fails, partially
extracted files/directories can remain because Blood's standard library has no remove API.

### Malformed-input test posture

Tested malformed-input matrices pass without traps in the tested cases. Where the parsers
validate structures, malformed input fails cleanly (exit 1) or warns and keeps the original
entry as listed above. Blood is pre-alpha; extreme malformed or adversarial inputs may still
trap in the runtime. Reports with a minimal reproducer are welcome as hardening bugs; see
[SECURITY.md](../SECURITY.md).
