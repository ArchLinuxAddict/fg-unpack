# Security Policy

## Supported versions

| Version | Supported |
| --- | --- |
| 0.1.x | Yes |
| < 0.1.0 | No (pre-release development snapshots) |

Only the latest release on `main` receives security fixes. If you build from source,
test against the current `main` branch before reporting.

## Reporting a vulnerability

Report vulnerabilities privately through GitHub Security Advisories:

**https://github.com/ArchLinuxAddict/fg-unpack/security/advisories/new**

You can also open the repository's **Security** tab and choose **Report a vulnerability**.
Do not open a public issue, pull request, or discussion for a security problem.

Please include:

- Affected version, release tag, or commit SHA, plus your `blood --version` and
  `clang --version`.
- Operating system and architecture.
- A minimal reproducer (input bytes or fixture recipe) or a precise description of the
  input structure if you cannot share the file.
- The observed behavior: exit code, stderr, crash/trap output, or corrupted output.

Do not send private, third-party, or otherwise sensitive APKs, DEX files, signing keys, or
account data. A synthetic minimal file or a description of the malformed fields is enough.

Maintainers will acknowledge the report, investigate, and coordinate a fix and advisory
through GitHub. Please allow time for a fix and release before public disclosure.

## Scope

`fg-unpack` is an offline command-line tool that parses untrusted APK and DEX input. It
performs no network access, makes no subprocess calls, does not install or execute input
APKs/DEX files or target code, and ships no telemetry or auto-update mechanism. Its attack
surface is the binary parsers, the optional DEX extraction writer, and the final file write.

In scope:

- Input-driven memory errors, out-of-bounds reads, integer-overflow mistakes, or
  excessive resource consumption (CPU, memory, output size) on crafted input.
- Traps, hangs, or unexpected exit codes on malformed DEX, AXML, ARSC, or ZIP data where
  validation should have reported an error.
- Incorrect validation that causes silent corruption, unintended file writes, or unsafe
  paths when using `--extract-dex`.
- Logic errors that leave fake encryption, invalid DEX payloads, or fake manifest/resource
  artifacts behind after a successful run.

Out of scope:

- Vulnerabilities in Blood itself or in the Blood standard library. Report those to the
  Blood project (https://github.com/anomalyco/blood). If a Blood runtime issue is exposed
  by a malformed input to `fg-unpack`, a report here is still useful so the tool can add a
  guard.
- Vulnerabilities in APKEditor, apktool, baksmali, jadx, or `zipalign`.
- Re-signing, installing, or running an unpacked APK, and behavior of Android or third-party
  apps after installation.
- Genuinely encrypted ZIP archives (see the fake-encryption assumption below), resource path
  deobfuscation, ZIP64 support, or other features explicitly listed as unsupported in
  [README.md](README.md#limitations).

## Hardening notes

- **Bounds-checked parsing.** DEX headers/sections/instructions, AXML chunks and string pools,
  ARSC chunks/offset arrays/map entries, and ZIP EOCD/central-directory/local-header/data
  ranges are validated before use. Malformed DEX (raw or nested in an APK) and ZIP validation
  failures abort with exit code 1 and write no output; malformed or non-binary
  `AndroidManifest.xml` and malformed `resources.arsc` entries warn on stderr and keep the
  original entry with exit 0. Unsupported compression methods and over-cap entries are skipped
  with warnings and the original entry is kept.
- **Decompression caps (per entry).** DEX entries are capped at **256 MiB**, `AndroidManifest.xml`
  at **32 MiB**, and `resources.arsc` at **128 MiB**. Declared `usize` values are checked before
  inflation, stored-entry sizes are checked, and inflate output is bounded; exceeding a cap
  warns and skips repair for that entry. Caps are per entry, not a cumulative archive budget,
  and there is no whole-input file-size cap: the input, replacement buffers, and output are
  held in memory.
- **DEX/ARSC amplification guards.** DEX processing caps total distinct methods at 4,000,000
  and total fields at 4,000,000 (`too many methods`/`too many dex fields`), rejects per-class
  counts above `0x1000000`, and rejects overlapping `code_item` instruction ranges. ARSC
  parsing caps string count at 4,000,000, style count at 1,000,000, and map entries at
  5,000,000 per package scan; it validates string spans without per-string `u64` arrays.
- **Strict ZIP validation.** The parser enumerates EOCD candidates and rejects ambiguous or
  multiple valid EOCD records, multi-disk archives, trailing garbage, entry-count mismatches,
  duplicate local-header offsets, local/central name mismatches, duplicate/overlapping local
  header references, cumulative compressed-size bounds exceeding the input, and ZIP64 sentinel
  fields with a clear `zip64 archive requires fallback` error. ZIP64 limits on write report
  `zip64 not supported`. A single valid archive comment containing an EOCD or zip64 signature
  (`PK\x05\x06`, `PK\x06\x06`, `PK\x06\x07`) is dropped with a warning.
- **Output size limits.** ZIP alignment padding and total output growth are each capped at
  16 MiB (`MAX_ALIGN_PADDING`, `MAX_OUTPUT_GROWTH`). Oversized local extra fields are dropped
  when needed to fit alignment; if still too large the run fails. Flags clear bit 0 and bit 3
  while preserving other bits.
- **Atomic output and extraction order.** The APK is built fully in memory and published with
  an atomic write. `--extract-dex` writes extracted DEX files **before** the APK output, so an
  extraction failure leaves an existing output file (and an in-place input) untouched.
  Previously extracted files or created directories can remain if a later extraction write or
  the final APK write fails, because Blood's standard library has no remove API. Treat
  extracted files as best-effort until the command exits 0.
- **Safe `--extract-dex` paths.** Only root-level entries whose names match
  `[A-Za-z0-9._-]+\.dex` (no `/`, `\`, `..`, control characters, or non-ASCII bytes) are
  considered, and only after the DEX magic validates. Unsafe `.dex` names are skipped with a
  warning. Destination directories are created recursively and existing path components that
  are neither directories nor symlinks cause an I/O error before the APK output is written.
- **Signature and encryption assumptions.** META-INF v1 signature files (`.RSA`, `.DSA`,
  `.EC`, `.SF`, `.MF`) are stripped by default, case-insensitively; `--keep-meta` retains them.
  The archive is rewritten from local headers, central directory, and EOCD only, so any APK
  Signing Block (v2/v3 signatures) is always dropped, even with `--keep-meta`; output is
  always unsigned. ZIP flag bit 0 is assumed to be APKEditor `-confuse-zip` fake encryption
  metadata and is cleared without decryption; genuinely encrypted entries are unsupported and
  their bytes are not decrypted.

## Pre-alpha runtime caveat

Blood is a pre-alpha language runtime, and `fg-unpack` does not claim to be a hardened
parser for arbitrary adversarial input. Tested malformed-input matrices pass without traps in
the tested cases; malformed inputs fail gracefully where the code validates them (exit 1 for
DEX/ZIP validation failures, warning plus original entry for manifest/resource repair).
Extreme malformed inputs may still trap. Reports with minimal reproducers are welcome and are
treated as in-scope hardening bugs.
