# fg-unpack

**Pure-Blood native CLI unpacker for APKs protected with REAndroid/APKEditor `p -dex-level 1`.**

[![CI](https://github.com/ArchLinuxAddict/fg-unpack/actions/workflows/ci.yml/badge.svg?branch=main)](https://github.com/ArchLinuxAddict/fg-unpack/actions/workflows/ci.yml)

`fg-unpack` reverses the artifacts that APKEditor 1.4.9's protect command writes into an APK:
invalid `fill-array-data` payloads in DEX methods, fake manifest chunks and attributes, renamed
resource-table type names, and tampered ZIP metadata. It produces an unsigned, zipaligned APK
that apktool, baksmali, and jadx can open without the `Invalid element width` failures caused
by APKEditor's payload confuser.

## Why

`APKEditor p -dex-level 1` does not encrypt code or add a real packer. It appends malformed
dead payloads to eligible DEX methods and injects fake XML chunks, resource type renames, and
ZIP header tampering that strict parsers reject. `fg-unpack` repairs each artifact directly in
its binary format: DEX payloads are zeroed in place instead of rebuilding DEX files, untouched
ZIP entry payloads are passed through without recompression, and only artifacts that need
repair are touched. The result is fast, deterministic, and byte-faithful everywhere else.

## What it does

| Stage | Repair |
| --- | --- |
| DEX payloads | Walks every reachable `code_item` in safe root-level `.dex` entries, replaces invalid-width array-data payloads with NOPs in place, and recomputes the DEX Adler-32 checksum and SHA-1 signature. Offsets, `insns_size`, and runtime bytecode are preserved. Version-gated and unused opcodes are rejected, overlapping `code_item` instruction ranges are rejected, and trailing bytes beyond the declared `file_size` are truncated. |
| AndroidManifest.xml | Strips ManifestConfuser fake top-level chunks, fake attributes (names containing newlines or `<`/`>`), and randomized attribute stride/padding; rebuilds compact start-element chunks with standard 20-byte attributes and remaps 1-based `idIndex`/`classIndex`/`styleIndex` values after attributes are dropped. |
| resources.arsc | Content-gated restoration of TableConfuser type names: `style` → `attr`, `attr` → `id`, `id` → `mipmap`, and style-bag `plurals` → `style`. Runs only when content indicators prove the renames were applied; collision and key-string ordering guards leave tables unchanged. |
| ZIP container | Raw rewrite preserving entry order, raw payload bytes (stored data and compressed streams), timestamps, and central-directory metadata. Strictly validates EOCD, central directory, local headers, and data bounds; clears the fake encryption bit (bit 0) and data-descriptor bit (bit 3); aligns stored entries to 4 bytes (4096 for stored `.so` files); strips META-INF v1 signature files case-insensitively by default. Archive comments containing EOCD/zip64 signatures are dropped with a warning. |
| Output | Builds the complete result in memory and writes atomically. `--extract-dex` files are written before the output APK, so an extraction failure leaves the output (or in-place input) untouched; previously extracted files can remain if a later extraction or APK write fails, because Blood's standard library has no remove API. |

`fg-unpack` also accepts a raw `.dex` file and writes the repaired DEX directly. APK-only
options (`--extract-dex`, `--keep-meta`, `--no-manifest-fix`, `--no-res-fix`) are ignored for
raw DEX input.

## How APKEditor dex-level 1 protection works

At `-dex-level 1`, APKEditor runs `DexArrayPayloadConfuser` on eligible DEX methods. For each
method with instructions that do not already end in an invalid-width array payload, it appends
an unreferenced `fill-array-data` payload pseudo-instruction:

- The payload has valid Dalvik framing (ident `0x0300`) but an **odd element width** chosen
  randomly from 3 to 19. The DEX format only permits widths 1, 2, 4, or 8.
- The element count is random (1–6) and the data bytes are random. Nothing references the
  payload, so it is never executed; the method's real bytecode is untouched.
- Decompilers that validate payloads fail with `Invalid element width` or decode garbage.

The same `p` command always applies other layers, independent of `-dex-level`:

- **ManifestConfuser** inserts fake top-level chunks (a bogus `PACKAGE` chunk and a type-confused
  `END_NAMESPACE` chunk), adds a fake attribute per element whose name contains newlines and
  `</>`, and randomizes attribute stride (21–26 bytes) with padding.
- **TableConfuser** renames resource types (`attr` → `style`, `style` → `plurals`,
  `id` → `attr`, `mipmap` → `id`) and inserts an unknown marker chunk.
- **DirectoryConfuser / FileNameConfuser** obfuscate resource paths and file names (not
  reversed by `fg-unpack`; see [Limitations](#limitations)).
- **`-confuse-zip`** sets ZIP flag bit 0 (encrypted) on protected entries and manipulates local
  headers. Nothing is actually encrypted, so clearing the bit restores the entry. `fg-unpack`
  treats bit 0 as this fake APKEditor flag and does not decrypt; genuinely encrypted entries are
  not supported.

Byte-level artifact and repair rules are in [docs/formats.md](docs/formats.md).

## Installation

### Prebuilt binaries

Release builds are published on the
[GitHub Releases](https://github.com/ArchLinuxAddict/fg-unpack/releases) page (v0.1.0 and
future `v*` releases). Each release includes:

| Asset | Platform | Requirements |
| --- | --- | --- |
| `fg-unpack-linux-x86_64` | Linux x86-64 | glibc 2.27+, Haswell/Zen or newer CPU; built against Ubuntu 24.04 |
| `fg-unpack-android-arm64` | Android arm64 (Termux or native) | Android 9+ (API 28+), arm64/aarch64 device |
| `SHA256SUMS.txt` | Checksums for all release assets | Verify with `sha256sum -c --ignore-missing SHA256SUMS.txt` |

Release bodies are generated from `RELEASE_NOTES.md` and include Termux instructions. The
release workflow validates that a `vX.Y.Z` tag matches `package.blood` before building both
release assets.

Linux x86-64 usage:

```sh
sha256sum -c --ignore-missing SHA256SUMS.txt
chmod +x fg-unpack-linux-x86_64
./fg-unpack-linux-x86_64 --help
```

The prebuilt Linux binary targets Ubuntu 24.04 x86-64. For other platforms, build from
source or use the Android arm64 asset below.

### Android / Termux (arm64)

`fg-unpack-android-arm64` is a directly usable Android ARM64 binary and runs on arm64 Android
phones in Termux with no root, no proot, and no glibc. It is an ELF 64-bit LSB PIE executable
for ARM aarch64 (Android 9+/API 28+, interpreter `/system/bin/linker64`), dynamically linked
only to Android's own `libdl.so` and `libc.so`, and stripped. It is built with
`BLOOD_CPU=generic` for broad arm64 device compatibility.

1. Install Termux from [F-Droid](https://f-droid.org/en/packages/com.termux/) or GitHub, not
   the outdated Play Store build.
2. Download `fg-unpack-android-arm64` from
   [Releases](https://github.com/ArchLinuxAddict/fg-unpack/releases/latest/download/fg-unpack-android-arm64)
   and run it:

   ```sh
   termux-setup-storage
   cd ~/storage/downloads
   curl -LO https://github.com/ArchLinuxAddict/fg-unpack/releases/latest/download/fg-unpack-android-arm64
   chmod +x fg-unpack-android-arm64
   ./fg-unpack-android-arm64 -i protected.apk -o unpacked.apk
   ```

   You can also download the binary with a browser or file manager into `Downloads` instead
   of using `curl`. `termux-setup-storage` grants Termux access to shared storage. The binary
   has no package dependencies, so no `pkg install` is needed; install `curl` with
   `pkg install curl` only if it is missing.

3. Input and output paths may point directly at shared storage, and `--extract-dex` also works
   with phone paths:

   ```sh
   ./fg-unpack-android-arm64 -i ~/storage/downloads/protected.apk \
       -o ~/storage/downloads/unpacked.apk \
       --extract-dex ~/storage/downloads/fixed-dex/
   ```

Requirements: an arm64/aarch64 device and Android 9+ (API 28+). 32-bit arm (`armeabi-v7a`) and
x86 devices are not supported; use the host Linux binary elsewhere. The output APK is unsigned
and must be re-signed before installing.

### Build from source

Requirements: **Blood 0.0.30** and **Clang 16+** (Blood compiles to native code through
Clang). The tested platform is Linux x86-64; Android arm64 can be cross-compiled with the
Android NDK (API 28+).

Install Blood from the official repository (https://github.com/anomalyco/blood), pinning the
version:

```sh
curl -fsSL https://raw.githubusercontent.com/anomalyco/blood/HEAD/tools/install/install.sh | sh -s -- --version 0.0.30
export PATH="$HOME/.blood/bin:$PATH"
blood --version   # expect blood 0.0.30
```

Then clone and build (the release binary is 496,208 bytes, about 496 KB):

```sh
git clone https://github.com/ArchLinuxAddict/fg-unpack.git
cd fg-unpack
blood build fgunpack.main --release -o fg-unpack
./fg-unpack --help
```

For a development build, use `blood build fgunpack.main --dev -o fg-unpack` or `make dev`.

Android arm64 cross-build (Android NDK API 28+, tested with NDK r27d):

```sh
ANDROID_NDK_HOME=/path/to/ndk BLOOD_CPU=generic \
    blood build fgunpack.main --release --target android-arm64 -o fg-unpack-android-arm64
```

The resulting binary is 473,704 bytes (Linux x86-64 release remains 496,208 bytes). See
[CONTRIBUTING.md](CONTRIBUTING.md#android-cross-build) for prerequisites and release steps.

## Usage

```text
fg-unpack -i <input.apk|input.dex> -o <output>
```

```sh
fg-unpack -i protected.apk -o unpacked.apk
fg-unpack -i protected.apk -o unpacked.apk --extract-dex fixed-dex/   # also save fixed DEX files
fg-unpack -i classes.dex -o classes.dex.fixed                        # raw DEX input
fg-unpack -i protected.apk -o protected.apk                          # safe in-place rewrite
fg-unpack -i protected.apk -o unpacked.apk --keep-meta               # keep stale META-INF signatures
```

| Option | Description |
| --- | --- |
| `-i`, `--input FILE` | Input APK or raw DEX file. Required. |
| `-o`, `--output FILE` | Output file. Required. Written atomically on success. |
| `--keep-meta` | Keep META-INF v1 signature files (`.RSA`, `.DSA`, `.EC`, `.SF`, `.MF`). Stripped by default (case-insensitive). Output is still unsigned; v2/v3 signing blocks are always dropped. |
| `--extract-dex DIR` | APK-only. Also write every safe root-level repaired DEX file into `DIR` (created recursively): fixed DEX files and clean DEX files are written; unsafe `.dex` names are skipped with a warning. An empty `DIR` is a usage error (exit 2). |
| `--no-manifest-fix` | APK-only. Skip AndroidManifest.xml sanitization. |
| `--no-res-fix` | APK-only. Skip resources.arsc type-name restoration. |
| `-h`, `--help` | Print usage and exit 0. |

| Exit code | Meaning |
| --- | --- |
| `0` | Success (including `--help`), including runs that skip non-DEX `.dex` payloads, unsupported or over-cap entries, and malformed manifest/resource tables with warnings. |
| `1` | Error: malformed or unsupported input where parsing aborts (DEX or ZIP validation), I/O failure, or failed repair. |
| `2` | Usage error: missing, empty, or unknown arguments. Usage is printed. |

Progress is printed to stdout per repaired artifact (DEX stats, manifest fake-chunk counts,
resource renames, cleared ZIP flags), followed by a `Total:` line. Warnings go to stderr and
the original entry is kept while the run continues, for example:

```text
warning: AndroidManifest.xml: skipped (malformed manifest)
warning: resources.arsc: skipped (malformed resource table)
warning: AndroidManifest.xml is not binary XML; left unchanged
warning: <name>: skipped (unsupported compression method <N>)
warning: <name>: skipped (declared size <usize> exceeds cap <max_out>)
warning: <name>: skipped (stored size <csize> exceeds cap <max_out>)
warning: <name>: skipped (inflate failed or exceeded cap <max_out>)
warning: <name>: skipped (not a DEX file)
warning: skipped unsafe dex entry name
warning: zip archive comment contains an EOCD signature; dropping comment
```

A malformed DEX inside an APK aborts with exit 1 instead of warning. The `note: META-INF
signatures stripped; re-sign the APK before installing` message is printed only when at least
one signature entry was actually stripped.

## Verification and performance

Full details, fixture recipes, and environment notes: [docs/verification.md](docs/verification.md)
and [docs/performance.md](docs/performance.md).

| Check | Result |
| --- | --- |
| `blood check` | Pass |
| `blood lint` | 0 findings |
| `blood test` | 65 passed, 0 failed |
| `scripts/verify.sh` | Pass (`PASS=6 FAIL=0`: check, lint, test, release build, `--help`, no-args exit 2) |
| `scripts/integration.sh` | **58 PASS / 0 FAIL / 0 SKIP** with fixtures, oracle, and jadx; **54 PASS / 0 FAIL / 4 SKIP** without jadx |
| `zipalign -c -p 4` | Pass on all fixture outputs and the in-place output |
| apktool 3.0.3 | Decode pass on all fixtures; no `Invalid element width`; 0 `Invalid plurals` |
| baksmali 3.0.3 | Disassembles every fixed DEX |
| jadx 1.5.7 | Clean on single-DEX fixtures; known upstream errors on multidex (below) |
| Python oracle | All fixed DEX bytes byte-identical to the development-time oracle |
| Malformed DEX | Exit 1, no output file written |

Fixtures: `protected.apk` (11.23 MB, 59 payloads/59 methods), `protected_cz.apk` (11.23 MB,
59 payloads, `-confuse-zip`), `multidex_protected.apk` (59.5 MB, 76,209 payloads across two DEX
files), and `clean_copy.apk` (11.17 MB, 0 payloads).

jadx note: on the multidex fixture, jadx 1.5.7 reports decompiler errors (exit 3, 637 errors on
obfuscated bytecode). The Python oracle's output produces the same errors and the fixed DEX
bytes are identical; this is a known upstream decompiler limitation. In the recorded run, the
original protected APK produced 345,937 jadx errors, including 204,070
`FILL_ARRAY_DATA_PAYLOAD` decode failures (recorded external-tool output).

Performance (one warm-cache run, 3 warmups and 7 measured iterations, release binary 496,208
bytes, Linux x86-64). Timing varies with machine load; best and median are from the recorded
run:

| Workload | Size | Median | Best | Peak RSS |
| --- | --- | --- | --- | --- |
| Single-DEX APK (`protected.apk`) | 11.23 MB | 9.5 ms | 8.3 ms | 27.1 MiB |
| Single-DEX APK with `-confuse-zip` | 11.23 MB | 9.5 ms | 8.5 ms | 27.3 MiB |
| Multidex APK | 59.5 MB | 430.3 ms | 370.9 ms | 154.5 MiB |
| Clean pass-through (`clean_copy.apk`) | 11.17 MB | 10.9 ms | 10.4 ms | 24.0 MiB |
| Raw single DEX | 18 KB | 0.62 ms | 0.57 ms | 12.1 MiB |

The multidex run processed ~177k payloads/s (~138 MB/s input) at the median; the single-DEX
run is ~1.18 GB/s input. The development-time Python reference was originally recorded at
97 ms for the single-DEX APK and 1,802 ms for the multidex APK; a fresh paired rerun measured
69.9 ms and 2,375.4 ms, respectively, giving roughly 7× and 4.5× speedups. See
[docs/performance.md](docs/performance.md) for methodology, variance, and memory analysis.

## Limitations

- **Strict ZIP parser, no ZIP64.** Ambiguous or multiple valid EOCD records, multi-disk
  archives, trailing garbage, entry-count mismatches, duplicate local-header offsets, local/
  central name mismatches, duplicate local-header offsets, cumulative compressed-size
  overflow, and ZIP64 sentinel fields or limits are rejected with clear errors (ZIP64
  reports `zip64 archive requires fallback` on parse and `zip64 not supported` on write). Archive comments containing EOCD or
  zip64 signatures (`PK\x05\x06`, `PK\x06\x06`, `PK\x06\x07`) are dropped with a warning.
- **Unsigned output.** Any rewrite invalidates APK signatures. META-INF v1 signature files are
  stripped by default; re-sign before installing. `--keep-meta` retains the old v1 files, but
  they will not verify. The writer rebuilds the archive from local headers, central directory,
  and EOCD only, so any APK Signing Block (v2/v3 signatures) is always dropped even with
  `--keep-meta`. No signing is performed.
- **Fake encryption assumption.** ZIP flag bit 0 is assumed to be APKEditor `-confuse-zip`
  metadata and is cleared without decrypting. Genuinely encrypted ZIP entries are not supported.
- **Resource paths stay obfuscated.** TableConfuser type names are restored, but
  DirectoryConfuser/FileNameConfuser path and file-name obfuscation is not reversed. Some
  path-obfuscated resources may still be skipped by apktool, and the TableConfuser marker chunk
  remains in `resources.arsc`.
- **Scope is APKEditor 1.4.9 `p -dex-level 1`.** Higher dex levels (string fogging) and other
  protectors or obfuscators are not repaired. Manifest and resource repairs are content-gated,
  so clean manifest/resource tables pass through unchanged.
- **Resource limits.** Per-entry decompression caps are 256 MiB for DEX, 32 MiB for
  `AndroidManifest.xml`, and 128 MiB for `resources.arsc`; declared sizes and stored/inflated
  output are checked, and over-cap entries are skipped with a warning. Caps are per entry, not
  a cumulative archive budget. DEX methods and fields are each capped at 4,000,000; ARSC string
  count at 4,000,000, style count at 1,000,000, and map entries at 5,000,000 per package scan;
  ZIP alignment padding and output growth are each capped at 16 MiB. There is no whole-input
  file-size cap; the input and output are held in memory.
- **Extraction caveat.** `--extract-dex` writes extracted DEX files before the APK output, so a
  failure during extraction leaves the output path (and any in-place input) untouched. If a
  later extraction write or the final APK write fails, earlier extracted files and created
  directories can remain because Blood's standard library has no remove API. Duplicate root DEX
  names overwrite earlier extracted files; the output APK preserves all entries.
- **Best-effort malformed-input handling.** Malformed DEX and ZIP validation errors fail with
  exit 1; malformed or non-binary manifests and malformed resource tables warn and keep the
  original entry with exit 0. Tested malformed-input matrices pass without traps in tested
  cases; extreme inputs may still trap because Blood is a pre-alpha runtime. Report reproducers
  via the issue tracker (no private APKs).
- **Independent project.** Not affiliated with or endorsed by REAndroid, the APKEditor authors,
  or the Blood project. Use only on APKs you are authorized to analyze and in accordance with
  applicable law.

## Project layout

| Path | Description |
| --- | --- |
| [`main.blood`](main.blood) | CLI parsing, input dispatch, orchestration, caps, extraction order, atomic writes |
| [`dex.blood`](dex.blood) | DEX validation, method walk, payload neutralization, checksum/signature repair |
| [`axml.blood`](axml.blood) | Binary AndroidManifest sanitizer and start-element index remapping |
| [`res.blood`](res.blood) | `resources.arsc` TableConfuser type-name repair and safety guards |
| [`zip.blood`](zip.blood) | Strict ZIP parser/writer, flag clearing, alignment, META-INF stripping |
| [`package.blood`](package.blood) | Package manifest (`fgunpack` 0.1.0, entry `fgunpack.main`) |
| [`scripts/`](scripts/) | `verify.sh`, `integration.sh`, `benchmark.sh`, `create-fixtures.sh` |
| [`.github/workflows/`](.github/workflows/) | CI (`ci.yml`) and release (`release.yml`; validates tag vs `package.blood` and publishes `fg-unpack-linux-x86_64`, `fg-unpack-android-arm64`, and `SHA256SUMS.txt`) |
| [`docs/`](docs/) | [Architecture](docs/architecture.md), [formats](docs/formats.md), [verification](docs/verification.md), [performance](docs/performance.md) |
| [`Makefile`](Makefile) | Convenience targets for build and checks |

## Development

```sh
make check          # blood check
make lint           # blood lint (0 findings expected)
make test           # blood test (65 tests)
make verify         # fast quality gate via scripts/verify.sh, no fixtures needed
make integration    # fixture harness via scripts/integration.sh
make benchmark      # warm-cache benchmark via scripts/benchmark.sh
bash -n scripts/*.sh
```

`scripts/integration.sh` needs fixtures created with APKEditor; see
[docs/verification.md](docs/verification.md#creating-fixtures) for the commands and environment
variables. `scripts/verify.sh` needs only Blood and Clang.

Contributions are welcome — read [CONTRIBUTING.md](CONTRIBUTING.md) before opening a pull
request, and report security issues privately per [SECURITY.md](SECURITY.md).

## License and credits

MIT © 2027 Eliza Pears. See [LICENSE](LICENSE).

- [Blood](https://github.com/anomalyco/blood) — the language, standard library, and toolchain
  used to build this project.
- REAndroid APKEditor and ARSCLib — define the `p -dex-level 1` protection format repaired by
  this independent implementation.
- apktool, baksmali, jadx, and Android SDK `zipalign` are used only for validation and are not
  bundled or required at runtime.
