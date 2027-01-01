# Changelog

All notable changes to this project are documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

## [0.1.0] - 2027-01-01

### Added

- Pure-Blood native CLI unpacker for APKs protected with REAndroid/APKEditor 1.4.9
  `p -dex-level 1`, with Blood package `fgunpack` 0.1.0 (entry `fgunpack.main`) built on
  Blood 0.0.30 and Clang 16+.
- DEX payload neutralization: walks reachable `code_item`s, replaces invalid-width
  `fill-array-data` payloads with in-place NOPs, and recomputes the Adler-32 checksum at
  `0x08` and SHA-1 signature at `0x0c` without changing offsets or `insns_size`. Trailing
  bytes beyond the declared `file_size` are truncated; `patch_dex_owned` avoids an extra full
  copy while the `patch_dex` wrapper remains.
- DEX validation: versions 035–042 accepted; unused opcodes (`0x3e..0x43`, `0x73`,
  `0x79..0x7a`, `0xe3..0xf9`) and version-gated opcodes (`0xfa..0xfd` require DEX ≥038,
  `0xfe..0xff` require ≥039) rejected; overlapping `code_item` instruction ranges rejected;
  duplicate `class_data_off` and `code_off` values deduplicated; methods and fields each
  capped at 4,000,000.
- Binary `AndroidManifest.xml` repair: removes ManifestConfuser fake chunks, unmatched
  end-namespace chunks, fake attributes, and attribute stride/padding; rebuilds compact
  start-element chunks and remaps 1-based `idIndex`/`classIndex`/`styleIndex` values (0 stays
  0; dropped or out-of-range references become 0). String-pool/header bounds and attribute
  name indexes are validated; malformed or non-binary manifests warn and are left unchanged.
- Content-gated `resources.arsc` type-name repair: restores TableConfuser renames
  (`style` → `attr`, `attr` → `id`, `id` → `mipmap`, and style-bag `plurals` → `style`) only
  when content indicators show the renames were applied. Standard Android UTF-8
  `decodeLength8` and UTF-16 string pools are decoded; collision/uniqueness and keyStrings
  ordering guards leave tables unchanged; string/style/map-entry budgets (4,000,000 /
  1,000,000 / 5,000,000) are enforced without per-string `u64` arrays; malformed tables warn
  and are skipped unchanged.
- Raw ZIP rewrite preserving entry order, raw payload bytes, timestamps, central-directory
  metadata, and normal archive comments. Output flags clear fake encryption bit 0 and
  data-descriptor bit 3 while preserving other flags; stored entries are aligned to 4 bytes
  (4096 for stored `.so` files) with `0xD935` extras; META-INF v1 signature files are stripped
  case-insensitively by default.
- CLI options `-i`/`--input`, `-o`/`--output`, `--keep-meta`, `--extract-dex DIR`,
  `--no-manifest-fix`, `--no-res-fix`, and `-h`/`--help`; exit codes 0 (success), 1
  (error), and 2 (usage). Empty `--extract-dex ""` and empty required paths are usage errors
  (exit 2). APK-only options are ignored for raw DEX input.
- Safe `--extract-dex` handling: recursively creates directories, writes extracted DEX files
  (fixed and clean) atomically before the APK output, and only accepts safe root-level names
  matching `[A-Za-z0-9._-]+\.dex`; unsafe `.dex` names are skipped with a warning.
- Duplicate handling: every matching `AndroidManifest.xml`, `resources.arsc`, and safe
  root-level `.dex` entry is processed and repaired.
- Documentation: README, architecture, format reference, verification guide, performance
  notes, contributing guide, and security policy.
- Scripts: `scripts/verify.sh` (fast quality gate), `scripts/integration.sh` (external
  fixture harness), `scripts/benchmark.sh` (timing/RSS with input validation), and
  `scripts/create-fixtures.sh`.
- Android/Termux arm64 release asset: `fg-unpack-android-arm64` is a directly usable
  Android ARM64 PIE binary (API 28+, interpreter `/system/bin/linker64`, linked only to
  `libdl.so` and `libc.so`, stripped, 473,704 bytes) produced with
  `BLOOD_CPU=generic blood build fgunpack.main --release --target android-arm64`. It runs
  directly in Termux on arm64 Android phones with no root, proot, or glibc; the host
  `fg-unpack-linux-x86_64` binary remains 496,208 bytes.
- Release assets now include `fg-unpack-linux-x86_64`, `fg-unpack-android-arm64`, and
  `SHA256SUMS.txt`; release notes are sourced from `RELEASE_NOTES.md` and include Termux
  download and usage instructions.
- CI workflow (`ci.yml`) running shell syntax checks, Clang 16+ verification, pinned Blood
  0.0.30 installation/version check, `blood check`, `blood lint`, `blood test`, release build,
  and CLI smoke tests on Linux x86-64. Release workflow (`release.yml`) validates `vX.Y.Z`
  (including prerelease) tags against `package.blood`, runs the same checks, builds both
  `fg-unpack-linux-x86_64` and `fg-unpack-android-arm64`, publishes both assets and
  `SHA256SUMS.txt`, and uses read/write-scoped jobs with `persist-credentials: false`.

### Security

- Decompression caps are enforced per entry: DEX 256 MiB, `AndroidManifest.xml` 32 MiB,
  and `resources.arsc` 128 MiB, checked against declared sizes, stored sizes, and inflate
  output; over-cap entries warn and are skipped while the original entry is preserved.
- DEX amplification guards: `MAX_METHODS` and `MAX_FIELDS` are each 4,000,000, per-class
  counts above `0x1000000` are rejected, and overlapping code-item ranges are rejected.
- ARSC amplification guards: string count 4,000,000, style count 1,000,000, and map-entry
  budget 5,000,000; string pools are validated in place without per-string `u64` arrays.
- Strict ZIP validation: rejects ambiguous or multiple valid EOCD records, multi-disk
  archives, trailing garbage, entry-count mismatches, duplicate local-header offsets,
  local/central name mismatches, cumulative compressed-size overflow, and ZIP64 sentinel
  fields with `zip64 archive requires fallback`; alignment padding and output growth are each
  capped at 16 MiB. Archive comments containing EOCD/zip64 signatures are dropped with a
  warning; normal comments are preserved.
- Extraction path safety: only safe root-level `.dex` names (no separators, `..`, control
  characters, or non-ASCII bytes) are extracted, after DEX magic validation. Extraction
  failures leave existing output/in-place input untouched; partial extracted files can remain
  if a later extraction or APK write fails because Blood's standard library has no remove API.
- Output is built in memory and the APK is written atomically, including safe in-place
  operation (`-i x -o x`).
- META-INF v1 signature files are stripped by default because the rewrite invalidates them;
  `--keep-meta` is an explicit opt-in to retain the files. Any APK Signing Block (v2/v3
  signatures) is always dropped by the raw rewrite, so output is always unsigned.
- ZIP flag bit 0 is treated as APKEditor `-confuse-zip` fake encryption metadata and cleared
  without decrypting; genuinely encrypted entries are not supported.
- Malformed DEX and ZIP validation failures exit 1 without writing output; malformed or
  non-binary manifests and malformed resource tables warn on stderr, keep the original entry,
  and exit 0. Unsupported compression methods and unsupported/over-cap entries are skipped
  with warnings.
- No network access, subprocesses, target APK/DEX execution, or external dependencies; pure
  Blood standard library only.

### Fixed

- Repaired behavior and documentation mismatches: all duplicate manifest/resource entries
  are repaired (not just the first), warning strings match stderr exactly, caps are documented
  as 256/32/128 MiB, and test counts/binary size/benchmark figures are current.
- Lowercase and mixed-case `META-INF/` signature stripping now contributes to the stripped
  count and re-sign note, matching the writer's case-insensitive filtering.
- Extraction ordering: extracted DEX files are written before the APK output so an extraction
  failure does not replace the output or an in-place input; partial-extraction behavior is
  documented as best effort.
- AXML start-element `idIndex`/`classIndex`/`styleIndex` are remapped after attribute
  compaction (dropped/out-of-range references become 0), and invalid attribute name indexes
  and oversized root headers are rejected as malformed.
- ARSC UTF-8/UTF-16 string length handling now supports real standard encodings and long
  strings; collision and keyStrings-ordering cases return unchanged instead of producing a
  corrupt pool.
- DEX trailing bytes are truncated to the declared `file_size`; overlapping code items and
  version-unsupported opcodes are rejected.
- ZIP comment/EOCD handling rejects ambiguous multi-EOCD spoofing, duplicate local headers,
  LFH/CD name mismatches, trailing garbage, and multi-disk inputs; oversized local extras are
  dropped to fit alignment instead of aborting; `--extract-dex ""` is a usage error.

### Tested

- 65 Blood unit tests passing (main 8, dex 13, axml 12, res 10, zip 22); `blood check`
  passes and `blood lint` reports 0 findings.
- `scripts/verify.sh`: `PASS=6 FAIL=0`.
- Integration harness: `58 PASS / 0 FAIL / 0 SKIP` with fixtures, oracle, and jadx;
  `54 PASS / 0 FAIL / 4 SKIP` without jadx (one jadx check skipped per fixture).
- Integration covers `protected.apk`, `protected_cz.apk`, `multidex_protected.apk`,
  `clean_copy.apk`, an in-place run, and a malformed DEX case.
- Fixed DEX bytes are byte-identical to the development-time Python oracle for all
  fixtures: 59 payloads each in the single-dex fixtures and 76,209 payloads across two DEX
  files in the 59.5 MB multidex fixture.
- Output validated with `zipalign -c -p 4`, apktool 3.0.3 (smali count, no
  `Invalid element width`, 0 `Invalid plurals`), baksmali 3.0.3, and jadx 1.5.7 (known
  upstream multidex decompiler errors documented in
  [docs/verification.md](docs/verification.md)).
- Benchmarks on warm cache (3 warmups, 7 iterations) with the 496,208-byte release binary:
  `protected.apk` 9.5 ms median / 8.3 ms best / 27.1 MiB peak RSS; `protected_cz.apk`
  9.5 ms / 8.5 ms / 27.3 MiB; `multidex_protected.apk` 430.3 ms / 370.9 ms / 154.5 MiB
  (~177k payloads/s median); `clean_copy.apk` 10.9 ms / 10.4 ms / 24.0 MiB; raw 18 KB DEX
  0.62 ms / 0.57 ms / 12.1 MiB. Timings vary with machine load; see
  [docs/performance.md](docs/performance.md).
- Android arm64 cross-build verified locally with Android NDK r27d: 473,704-byte ELF 64-bit
  LSB PIE executable, ARM aarch64, interpreter `/system/bin/linker64`, dynamically linked
  only to `libdl.so` and `libc.so`, stripped. CI validates the asset format and dependencies
  without executing it on a device.

[Unreleased]: https://github.com/ArchLinuxAddict/fg-unpack/compare/v0.1.0...HEAD
[0.1.0]: https://github.com/ArchLinuxAddict/fg-unpack/releases/tag/v0.1.0
