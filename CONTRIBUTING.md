# Contributing to fg-unpack

Thanks for your interest in improving `fg-unpack`. This document covers prerequisites,
layout, coding conventions, tests, and the quality gate.

## Prerequisites

| Tool | Needed for | Notes |
| --- | --- | --- |
| [Blood](https://github.com/anomalyco/blood) 0.0.30 | Building, checking, testing | The package targets this toolchain version |
| Clang 16+ | Compiling the native binary | Blood invokes Clang; `$BLOOD_CC` can override it |
| `make`, `bash`, coreutils, `python3` | Scripts and quality gate | `python3` is used by the benchmark timing wrapper |
| APKEditor 1.4.9 (`APKEditor.jar`) | Creating integration fixtures | Optional; not needed for `make verify` |
| apktool 3.0.3, baksmali 3.0.3, `zipalign` | Integration validation | Optional; missing tools are reported as `SKIP` |
| jadx 1.5.7 | Integration validation | Optional; set `SKIP_JADX=1` to disable |
| Android NDK (API 28+) | Cross-building `fg-unpack-android-arm64` | Optional; tested with NDK r27d, set `ANDROID_NDK_HOME` |

Install Blood and put it on `PATH`, pinning the version:

```sh
curl -fsSL https://raw.githubusercontent.com/anomalyco/blood/HEAD/tools/install/install.sh | sh -s -- --version 0.0.30
export PATH="$HOME/.blood/bin:$PATH"
blood --version   # expect blood 0.0.30
```

Linux x86-64 with Clang 16+ is the primary tested platform, and CI and the documented
verification results cover Linux x86-64. Blood also supports cross-compiling
`--target android-arm64` (`aarch64-unknown-linux-android28`) with the Android NDK (API 28+);
the release workflow builds and publishes both the Linux x86-64 and Android arm64 assets.

## Repository layout

| Path | Purpose |
| --- | --- |
| `package.blood` | Blood package manifest: name `fgunpack`, version `0.1.0`, entry `fgunpack.main` |
| `main.blood` | CLI parsing, input dispatch (raw DEX vs APK), orchestration, caps, extraction order, atomic output |
| `dex.blood` | DEX header validation, class/method walk, payload neutralization, checksum repair |
| `axml.blood` | Binary AndroidManifest parser and start-element/chunk sanitizer |
| `res.blood` | `resources.arsc` parser, content detection, type-name restoration |
| `zip.blood` | Strict ZIP parser/writer, flag clearing, alignment extras, META-INF stripping |
| `scripts/verify.sh` | Fast quality gate with no external fixtures |
| `scripts/integration.sh` | Fixture-based integration harness and tool validation |
| `scripts/benchmark.sh` | Warm-cache timing and peak-RSS benchmark |
| `scripts/create-fixtures.sh` | Wrapper around APKEditor for producing protected fixtures |
| `Makefile` | Convenience targets: `build`, `dev`, `check`, `lint`, `test`, `verify`, `integration`, `benchmark`, `clean` (a `build-android` target may wrap the NDK cross-build) |
| `docs/` | Architecture, format reference, verification, and performance documentation |

The source files are the API: keep functions small and reuse existing helpers instead of
duplicating binary parsing logic. Shared little-endian/byte helpers (`u16_le`, `u32_le`,
`bytes_eq`, `copy_vec`) live in `dex.blood` and are available to every module because all files
are in namespace `fgunpack`; `read_uleb128` and `opcode_width` are used by the DEX walker.

## Getting started

```sh
git clone https://github.com/ArchLinuxAddict/fg-unpack.git
cd fg-unpack
make check
make test
make build          # release binary at ./fg-unpack
./fg-unpack --help
```

`make dev` builds a debug binary with the same output path. Blood build caches and generated
artifacts (`.blood/`, `dist/`, `out/`) are ignored by git.

### Android cross-build

Cross-compiling the Android arm64 release binary requires the Android NDK (API 28+) with
`ANDROID_NDK_HOME` pointing at the NDK installation and `BLOOD_CPU=generic` for broad arm64
device compatibility (tested locally with NDK r27d):

```sh
ANDROID_NDK_HOME=/path/to/ndk BLOOD_CPU=generic \
    blood build fgunpack.main --release --target android-arm64 -o fg-unpack-android-arm64
```

The command may be wrapped by a `make build-android` convenience target; the direct `blood
build` invocation above is the canonical form. The output is an ELF 64-bit LSB PIE executable
for ARM aarch64 with interpreter `/system/bin/linker64`, linked only to Android's `libdl.so`
and `libc.so`, targeting Android 9+ (API 28+). It runs directly in Termux on arm64 devices
with no root, proot, or glibc. The release size is 473,704 bytes (the host Linux x86-64
release remains 496,208 bytes). CI validates the Android asset's ELF format, interpreter, and
dynamic dependencies; it does not execute the binary on a device.

## Coding guidelines

Follow the existing Blood style in the `.blood` files:

- Match the surrounding file's visibility style: most modules declare `pub`/`priv`
  explicitly, while `res.blood` helpers use file-private declarations without a keyword.
- Bindings are immutable (`let`); mutate through `mut` function parameters and indexed
  assignment. There is no `let mut`.
- Use `fails { Error }` with `?` for fallible parsing, `try`/`catch` where a repair is
  optional (for example, keeping an original manifest when sanitizing fails), and
  `Option` for absent data.
- Use `for` ranges over indices rather than hand-rolled pointer arithmetic, and check
  bounds before indexing `[u8]`; `[i]` traps on out-of-range access.
- Keep binary-format walks explicit and in little-endian read helpers.
- Comments are used sparingly for non-obvious rationale or safety notes (for example, the
  decompression cap explanation in `main.blood`). Add a `//` comment only where a
  binary-format rule or safety check is genuinely non-obvious; never use `/* */`, which Blood
  rejects.
- Keep the tool self-contained: no network, no subprocesses, no target/APK execution, and no
  new dependencies unless discussed in an issue first.
- Preserve failure behavior: malformed DEX input (raw or nested in an APK) must produce a
  non-zero exit (1) and no output APK; malformed manifest or resource tables should warn and
  fall back to the original entry rather than silently producing a broken one. Unsupported
  compression methods and over-cap entries are skipped with warnings and the original entry is
  kept.
- Preserve decompression caps and amplification guards: DEX 256 MiB, manifest 32 MiB, ARSC
  128 MiB (declared and actual/stored), DEX `MAX_METHODS`/`MAX_FIELDS` 4,000,000 each, ARSC
  string/style/map budgets, ZIP alignment padding and output growth caps.
- Follow `.editorconfig`: UTF-8, LF, final newline, no trailing whitespace, 4 spaces for
  `.blood` and shell, 2 spaces for YAML/JSON, tabs in the `Makefile`.

## Tests

### Unit tests

Blood tests live beside the code in the same file using `test "descriptive name" { ... }`.
Keep test names distinct from function names in the shared `fn` namespace. There are **65**
tests at v0.1.0:

- `dex.blood` (13): little-endian reads, ULEB128 decoding, opcode widths and version gating,
  `bytes_eq` bounds, class-data/code-offset deduplication, truncated instructions, valid
  synthetic patch, max-field cap, overlapping and zero-length code items, trailing-byte
  truncation, and `patch_dex_owned` vs `patch_dex` parity.
- `axml.blood` (12): pass-through for non-manifest/clean input, fake chunks/attributes dropped
  and start element rebuilt, UTF-8 pool repair, malformed structures rejected (pool/header/
  strings/start element/root header), 1-based index remapping, and invalid attribute name
  index rejection.
- `res.blood` (10): no-indicator pass-through, UTF-8 and UTF-16 roundtrips, long string items
  and two-byte UTF-8 length roundtrip, malformed pool size, duplicate names left unchanged,
  style count preserved, huge string count rejected without allocation, and multi-package
  repair.
- `zip.blood` (22): extra-field stripping and trailing bytes/truncated tail preservation,
  alignment math and stored `.so` alignment, empty/stored roundtrips, flag clearing and
  case-insensitive META-INF stripping, replacement payload recomputation, ZIP64 rejection and
  sentinel variants, EOCD inside comments and zeros, ambiguous nested EOCD, trailing garbage,
  duplicate local-header reference, cumulative compressed-size overflow, multi-disk, excessive
  alignment padding, dropping oversized local extras, and local-header name mismatch.
- `main.blood` (8): usage exit code 2, stored inflate cap, unsafe root DEX name rejection,
  lowercase META-INF signature counting, empty `--extract-dex` path rejection, recursive
  directory creation, duplicate manifest repair, and EOCD signature detection in comments.

When adding a parser rule, add a synthetic in-memory test in the matching module using the
existing `*_test_*` builders where possible. Tests must not require external fixtures or
network access.

Run a focused and then the full suite:

```sh
blood test -k axml
blood test
blood lint
blood check
```

### Integration tests

Integration uses generated APK fixtures because none are committed to the repository
(binary APKs and DEX files are ignored by `.gitignore`; fixtures and oracle outputs live under
ignored `fixtures/`/`oracle/` paths or outside the repository). Create fixtures with APKEditor:

```sh
mkdir -p fixtures
cp /path/to/base.apk fixtures/input.apk
APKEDITOR_JAR=/path/to/APKEditor-1.4.9.jar scripts/create-fixtures.sh
APKEDITOR_JAR=/path/to/APKEditor-1.4.9.jar scripts/create-fixtures.sh --confuse-zip
APKEDITOR_JAR=/path/to/APKEditor-1.4.9.jar \
    scripts/create-fixtures.sh -i /path/to/multidex.apk -o fixtures/multidex_protected.apk
cp /path/to/clean.apk fixtures/clean_copy.apk
```

See [docs/verification.md](docs/verification.md#creating-fixtures) for the full fixture and
oracle layout. Run the harness with:

```sh
FIXTURES_DIR=./fixtures EXPECTED_DIR=./oracle scripts/integration.sh
STRICT_INTEGRATION=1 SKIP_JADX=1 scripts/integration.sh   # fail on skipped checks
JADX=/path/to/jadx FIXTURES_DIR=./fixtures EXPECTED_DIR=./oracle scripts/integration.sh
```

With fixtures, oracle directories, and jadx available, the recorded result is 58 PASS / 0 FAIL
/ 0 SKIP; without jadx it is 54 PASS / 0 FAIL / 4 SKIP (one skipped jadx check per fixture).
Add checks to `scripts/integration.sh` when a change affects CLI behavior, output validity, or
a repair stage. Update the expected payload counts and fixture documentation if you add a new
fixture.

### Benchmarks

Run benchmarks only when a change can affect performance:

```sh
ITERATIONS=7 WARMUPS=3 scripts/benchmark.sh fixtures/protected.apk fixtures/multidex_protected.apk
PYTHON_ORACLE=/path/to/apk_dex_unpack_reference.py scripts/benchmark.sh \
    fixtures/protected.apk fixtures/multidex_protected.apk
```

Benchmark methodology, variance, and recorded numbers are in
[docs/performance.md](docs/performance.md).

## Quality gate

Before opening a pull request, run:

```sh
make check
make lint          # must report 0 findings
make test          # 65 tests expected at v0.1.0
make verify        # check + lint + test + release build + CLI smoke tests
bash -n scripts/*.sh
```

`make verify` runs `scripts/verify.sh`, which needs no fixtures. If you have fixtures and
validation tools installed, also run `make integration`. CI runs `bash -n scripts/*.sh`, checks
or installs Clang 16+, installs the pinned Blood 0.0.30 toolchain, verifies the Blood version,
runs `blood check`, `blood lint`, `blood test`, a release build, and CLI smoke tests (`--help`
exits 0, no arguments exits 2, missing input exits 1) on Ubuntu 24.04. The release workflow
validates that a `vX.Y.Z` (or prerelease) tag matches `package.blood`, builds
`fg-unpack-linux-x86_64`, smoke-tests it, builds `fg-unpack-android-arm64` with the Android
NDK, creates `SHA256SUMS.txt` covering both assets, and publishes the release assets with
notes from `RELEASE_NOTES.md`.

## Releases

1. Update `package.blood` and `CHANGELOG.md`, and update `RELEASE_NOTES.md`; the release body
   is taken from `RELEASE_NOTES.md` and includes Termux instructions.
2. Optionally verify the Android cross-build locally with the NDK command in
   [Android cross-build](#android-cross-build).
3. Tag the release with `vX.Y.Z` matching the version in `package.blood` and push the tag.
   Prerelease tags (`vX.Y.Z-<suffix>`) are accepted.
4. The release workflow runs the checks, builds `fg-unpack-linux-x86_64` and
   `fg-unpack-android-arm64`, smoke-tests the host binary, generates `SHA256SUMS.txt`, and
   publishes the GitHub Release with both binaries and the checksum file.

Do not weaken or skip the quality gate in a pull request. If a tool is unavailable
locally, note which checks were skipped and why.

## Commits and pull requests

- Keep commits focused and use a short imperative subject line, optionally with a body
  explaining the format-level reason for the change.
- Reference related issues (`Fixes #123`) and describe the user-visible behavior change.
- Fill in the pull request template, including the testing checklist and your Blood, Clang,
  and platform versions.
- Add or update unit tests for parser changes and update `docs/` or `CHANGELOG.md` when
  behavior or output changes.
- Never commit generated binaries (`fg-unpack`, `dist/`, `out/`), `.blood/` caches, APKs,
  DEX files, logs, signing keys, or test fixtures. Keep fixtures and oracle output outside
  the repository or under ignored paths.
- Do not attach private or third-party APKs, DEX files, or signing material to issues or
  pull requests. Use a minimal synthetic reproducer or describe the structure.
- Report security issues privately as described in [SECURITY.md](SECURITY.md), not in a
  public pull request.

## License

By contributing, you agree that your contributions are licensed under the MIT License, as
described in [LICENSE](LICENSE).
