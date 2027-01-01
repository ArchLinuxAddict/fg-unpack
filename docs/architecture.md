# Architecture

`fg-unpack` is a single-package Blood program (`fgunpack`, version `0.1.0`) that repairs
APKEditor 1.4.9 `p -dex-level 1` artifacts without rebuilding DEX code or re-archiving the
APK from decoded resources. It uses only the Blood standard library: filesystem and stdio,
raw and zlib deflate, SHA-1, Adler-32, and CRC-32. It makes no network calls, spawns no
subprocesses, and performs no FFI.

The byte-level rules are documented in [formats.md](formats.md). This page describes how the
modules fit together and why the pipeline is shaped this way.

## Module map

| Module | Responsibility | Key entry points |
| --- | --- | --- |
| [`main.blood`](../main.blood) | Argument parsing, input type detection, ZIP entry orchestration, decompression caps, statistics, progress/warning output, extraction ordering, atomic write | `main`, `run`, `process_dex_input`, `inflate_entry`, `inflate_entry_warned`, `safe_root_dex_name` |
| [`dex.blood`](../dex.blood) | DEX header validation, class-data walk to `code_item`s, overlapping-range checks, instruction/payload walk, version-gated opcode checks, in-place payload zeroing, Adler-32/SHA-1 update, little-endian and ULEB128 helpers | `validate_dex_header`, `parse_code_offsets`, `patch_code_item_ver`, `patch_dex_owned`, `patch_dex` |
| [`axml.blood`](../axml.blood) | Binary XML chunk walk for AndroidManifest.xml, string-pool inspection, fake attribute detection, compact start-element rebuild with 1-based index remapping, namespace balancing | `sanitize_manifest`, `rebuild_start_element`, `string_is_fake` |
| [`res.blood`](../res.blood) | `resources.arsc` table/package/type walk, content flag collection, amplification budgets, collision/key-order guards, type string pool rebuild | `fix_resource_types`, `arsc_repair_package`, `arsc_scan_types`, `arsc_rebuild_pool` |
| [`zip.blood`](../zip.blood) | Strict EOCD/central-directory/local-header parsing, raw entry copy or replacement, flag clearing, `0xD935` alignment extra management, META-INF filtering, archive rebuild | `parse_zip`, `write_zip`, `find_eocd`, `align_extra`, `strip_extra_field` |
| [`package.blood`](../package.blood) | Blood package metadata: name `fgunpack`, version `0.1.0`, entry `fgunpack.main` | — |

The shared helpers `u16_le`, `u32_le`, `bytes_eq`, and `copy_vec` live in `dex.blood` and
are used across modules (all files are in namespace `fgunpack`). `read_uleb128` and
`opcode_width` are used inside `dex.blood`.

## Data pipeline

```mermaid
flowchart TD
    A[Read input file fully into memory] --> B{Magic is "dex\\n"?}
    B -- Yes --> C[patch_dex_owned (ignores APK-only options)]
    C --> D[Write repaired DEX atomically]
    D --> E[Exit 0]
    B -- No --> F[parse_zip: strict EOCD, central directory, local headers]
    F --> G[Iterate entries in original order]
    G --> H{Safe root-level .dex?}
    H -- Yes --> I[Inflate with 256 MiB cap, validate and patch DEX]
    I --> J{Payloads neutralized?}
    J -- Yes --> K[Mark entry for replacement; optionally collect for --extract-dex]
    J -- No --> L[Optionally collect clean DEX for --extract-dex; keep original bytes]
    H -- Unsafe .dex name --> H2[Warn and keep original]
    H -- No --> L2[Keep original entry]
    L --> M{AndroidManifest.xml and repair enabled?}
    L2 --> M
    H2 --> M
    K --> M
    M -- Yes, every match --> N[sanitize_manifest; replace only if changed]
    M -- No --> O{resources.arsc and repair enabled?}
    N --> O
    O -- Yes, every match --> P[fix_resource_types; replace only if changed]
    O -- No --> Q[Sanitize comment; write_zip: strip 0xD935, align, clear bits 0/3, strip META-INF, rebuild]
    P --> Q
    Q --> X{--extract-dex requested?}
    X -- Yes --> Y[Create directories and write extracted DEX atomically]
    X -- No --> R[Write output APK atomically]
    Y --> R
    R --> E
```

### Input dispatch

`main.blood` reads the entire input into memory and checks whether it begins with the DEX
magic (`dex\n`, bytes `0x64 0x65 0x78 0x0a`). A raw DEX is patched with `patch_dex_owned`
directly and written to the output path; APK-only options (`--extract-dex`, `--keep-meta`,
`--no-manifest-fix`, `--no-res-fix`) are ignored in raw DEX mode. Anything else is treated as
a ZIP archive.

A failed read or write is an `IoError`, reported as `error: I/O failure: <path>` with exit
code 1. Argument errors print usage and exit 2, including an empty `--extract-dex` value.

### ZIP orchestration

For an APK, `parse_zip` loads every entry descriptor (name, flags, compression method, CRCs,
sizes, local and central extras, comments, and data offset), plus the archive comment. Parsing
is strict (see [ZIP rewrite](#zip-rewrite)). The loop in `main.blood` then performs four kinds
of work, each gated by entry name, processing every matching duplicate:

1. **DEX entries** — entries whose name is a safe root-level name (`[A-Za-z0-9._-]+\.dex`,
   with no `/`, `\`, `..`, control, or non-ASCII bytes). The entry is inflated with a 256 MiB
   cap and processed with `patch_dex_owned` if it begins with the DEX magic. If at least one
   payload was neutralized, the fixed bytes replace the entry payload; otherwise the original
   compressed bytes are kept. A `.dex` entry whose payload is not a DEX file warns and is
   skipped; an unsafe `.dex` name warns and is kept; a malformed DEX inside an APK propagates
   its error and aborts the run before any output or extraction is written.
   `--extract-dex` collects every valid root-level DEX, including clean ones, for inspection
   and oracle comparison.
2. **AndroidManifest.xml** — every entry with that exact name, if manifest repair is
   enabled. The entry is inflated with a 32 MiB cap and passed to `sanitize_manifest`.
   Non-binary XML warns and is left unchanged; malformed manifest structures cause a warning
   and keep the original entry. A clean manifest is kept byte-for-byte; a repaired manifest
   replaces the entry payload.
3. **resources.arsc** — every entry with that exact name, if resource repair is enabled. The
   entry is inflated with a 128 MiB cap and passed to `fix_resource_types`. Malformed tables
   warn and keep the original entry. Only a changed table replaces the payload.
4. **Everything else** — passed through untouched, including entries with compression
   methods other than 0 or 8.

Inflate failures (unsupported method, malformed stream, output too large, declared/stored
size over cap) are reported as warnings and cause the entry to be skipped for repair rather
than aborting the run; the ZIP flags are still repaired by `write_zip`, and the original
entry passes through. The writer's `unsupported compression method` failure is an internal
invariant: replacements are only produced after a method 0/8 inflate, so the CLI cannot reach
it.

After the loop, `main.blood` drops an archive comment containing an EOCD or zip64 signature
with a warning, builds the archive with `write_zip`, writes any collected extracted DEX files
(creating directories recursively) before publishing the APK, and finally calls
`std.sys.Fs.write_atomic` for the output.

## Binary repair notes

### DEX payload neutralization

`patch_dex_owned` mutates an owned buffer without an extra full copy (`patch_dex` copies a
slice and delegates to it for API callers). It validates the DEX header (versions 035–042,
header size, endian tag, and declared `file_size` bounded by the buffer), truncates trailing
bytes beyond the declared `file_size`, collects `code_item` offsets by walking `class_def` →
`class_data_item` → direct and virtual methods, sorts and deduplicates offsets, and walks
each non-empty instruction stream:

- Shared `class_data_off` values and duplicate `code_off` values are deduplicated. Per-class
  field/method counts above `0x1000000` are rejected, and total fields and methods are each
  capped at 4,000,000 (`MAX_FIELDS`, `MAX_METHODS`).
- Distinct `code_item` instruction ranges that overlap an earlier item are rejected
  (`overlapping code items`); zero-length code items do not overlap.
- The walk decodes one 16-bit code unit at a time, taking the opcode from the low byte and
  advancing by the Dalvik instruction width from `OPCODE_WIDTH`. Unused opcodes
  (`0x3e..0x43`, `0x73`, `0x79..0x7a`, `0xe3..0xf9`) are rejected, and version-gated
  opcodes are rejected when the file's version is too old (`0xfa..0xfd` require DEX ≥038,
  `0xfe..0xff` require ≥039). Width overruns and walk desync fail the DEX.
- Pseudo-instruction payloads (opcode `0x00`) are skipped by their computed size:
  packed-switch, sparse-switch, and array-data payloads.
- For an array-data payload (`0x0300`) whose element width is not 1, 2, 4, or 8, the entire
  payload (8-byte header plus padded data) is overwritten with zero bytes, which decode as
  `NOP` pairs. The instruction stream length is unchanged, so every offset, branch target,
  and `insns_size` stays valid.
- If any payload changed, the header's `file_size` at `0x20` is set to the buffer length
  (equal to the declared size after trailing-byte truncation), the SHA-1 signature over bytes
  `0x20..` is written at `0x0c`, and the Adler-32 checksum over bytes `0x0c..` is written at
  `0x08`. When no payload changed, the header is not rewritten, but trailing bytes beyond the
  declared `file_size` still have been truncated.

Details, including code-unit math and header field offsets, are in
[formats.md](formats.md#dex-array-data-payloads).

### AXML manifest repair

`sanitize_manifest` parses the root XML chunk and walks top-level chunks in order. It validates
root header size against the buffer and declared size, validates string-pool headers and
bounds, keeps the first string pool (additional string-pool chunks are copied verbatim) and
resource map, validates namespace and element chunks, drops unknown chunk types (such as
ManifestConfuser's fake `PACKAGE` chunk), drops unmatched or malformed end-namespace chunks,
and rebuilds start-element chunks when their attribute layout, contents, or index references
are non-standard:

- Every attribute is inspected by its name string index. An out-of-range attribute name index
  is a malformed manifest. If the string contains `0x0A`, `0x0D`, `<` (`0x3C`), or `>` (`0x3E`),
  the attribute is treated as a fake attribute and dropped. This works for both UTF-8 and
  UTF-16 string pools, including two-byte UTF-8 length prefixes.
- Attribute start and stride are normalized to 20 bytes. Kept attributes are copied as raw
  20-byte records; the new chunk is `36 + kept_count * 20` bytes.
- The 1-based `idIndex`, `classIndex`, and `styleIndex` fields are remapped after compaction:
  a reference to a kept attribute becomes its new 1-based position, 0 stays 0, and a reference
  to a dropped or out-of-range attribute becomes 0. A remap alone can trigger a rebuild.
- The XML root chunk's total size is recomputed. The string pool is not pruned, so unused
  fake strings remain; this is harmless and avoids rewriting string offsets.

If nothing needed changing, the original bytes are returned. If parsing fails (for example
bad chunk sizes, trailing bytes, start element before pool, oversized root header, invalid
attribute name index), the error is caught in `main.blood` and the original manifest is
preserved with `warning: AndroidManifest.xml: skipped (malformed manifest)`. A manifest that
is not binary XML is left unchanged with
`warning: AndroidManifest.xml is not binary XML; left unchanged`.

### ARSC type-name repair

`fix_resource_types` walks the top-level table chunks and only modifies `0x0200` package
chunks. For each package it:

1. Locates the type string pool via the package header's `typeStrings` offset (at `+268`) and
   validates headers, offset arrays, and every string span (standard Android UTF-8
   `decodeLength8` and UTF-16 length decoding, including two-byte lengths).
2. Enforces budgets: string count at most 4,000,000, style count at most 1,000,000, and map
   entries at most 5,000,000 per package type scan. No per-string `u64` arrays are allocated.
3. Scans all `0x0201` type chunks and their entries/maps to record, per type id, whether the
   type contains plain entries, style-bag content (a bag with a parent or any map attribute id
   `>= 0x01000010`), or plural-bag content (a bag whose map ids all fall in
   `0x01000000..=0x0100000F`). Sparse type chunks are rejected.
4. Checks the content gate: the package is only repaired if a simple type named `style` exists
   or a style-bag type named `plurals` exists. These patterns indicate TableConfuser renamed
   `attr` → `style` or `style` → `plurals`.
5. If gated in, rebuilds the type string pool with restored names: `style` → `attr`,
   `attr` → `id`, `id` → `mipmap`, and `plurals` → `style` only for style-bag types. Genuine
   plural types (map ids only in the plural quantity range, no parent) keep their names.
6. Applies collision/uniqueness and keyStrings-ordering guards: if two restored names collide
   with each other or with an unchanged type name, or `keyStrings` is not strictly after the
   type pool within the package, the package is returned unchanged instead of risking a
   corrupt table.
7. Re-encodes the pool in its original encoding (UTF-8 or UTF-16), clears the sorted flag,
   recomputes offsets and header fields, adjusts the package size and `keyStrings` offset, and
   updates the table size. Trailing bytes after the table and multi-package tables are
   preserved.

The repair is idempotent: on the repaired table, the content gate no longer matches and the
input is returned unchanged. Malformed tables or pools fail the repair and the caller warns
`warning: resources.arsc: skipped (malformed resource table)` and keeps the original entry;
safety pass-through guards report the table as clean/unchanged.

### ZIP rewrite

`parse_zip` and `write_zip` operate on the raw archive, not a decoded resource tree. Parsing
strictly validates the EOCD candidate set (comment to EOF and central directory immediately
before EOCD, or a ZIP64 sentinel candidate that yields the clear ZIP64 error), rejects
ambiguous/multiple valid EOCD records, multi-disk archives, trailing garbage, entry-count
mismatches, duplicate local-header offsets, local/central name mismatches, truncated headers
or data, and cumulative compressed sizes above the input length (`overlapping entry data`).
ZIP64 sentinel values fail with `zip64 archive requires fallback`. Untouched entries push
`data[data_off .. data_off + csize]` directly into the output, so compressed streams, ordering,
and central-directory metadata survive without a per-entry payload copy. Only entries with a
replacement payload (changed DEX, manifest, or resource table) are recompressed: stored
payloads are written raw, deflated payloads are recompressed at level 9, and CRC-32 plus both
size fields are recomputed.

For every emitted entry, the local header is rebuilt:

- Output flags are `input_flags & 0xfff6`, clearing bit 0 (fake encryption) and bit 3 (data
  descriptor) while preserving all other flags (for example, `0x0800` for UTF-8 names).
  Genuine encryption is not decrypted.
- The local extra field strips any previous `0xD935` field, preserving other fields and any
  malformed/truncated trailing bytes. Stored entries (method 0) get a fresh `0xD935` alignment
  field so the data starts on a 4-byte boundary, or a 4096-byte boundary for `.so` files.
  Deflated entries are not aligned. If adding alignment would push the local extra past
  `0xFFFF` bytes, previously stripped local extras are dropped and alignment is retried on an
  empty extra; if it still does not fit, the run fails. Alignment padding and output growth
  are each capped at 16 MiB.
- CRC and sizes in the local header come from the central directory (or from the replacement).
  This also normalizes entries that originally used data descriptors. Central-directory
  internal attributes, external attributes, names, versions, DOS time/date, central extras,
  entry comments, and disk-number zeroing in the EOCD are preserved as appropriate.

META-INF v1 signature files are skipped when stripping is enabled (default): names whose
ASCII-lowercased form starts with `meta-inf/` and ends in `.rsa`, `.dsa`, `.ec`, `.sf`, or
`.mf`. Other META-INF entries are retained; `--keep-meta` retains all META-INF entries. The
writer emits only local headers, central directory, and EOCD, so any APK Signing Block (v2/v3
signatures) is always dropped and output is unsigned.

ZIP64 is rejected at every boundary: sentinel values in the EOCD or central directory
(`0xFFFF` entry count, `0xFFFFFFFF` sizes/offsets) fail on parse with
`zip64 archive requires fallback`; values that would overflow 32 or 16 bits during rebuild,
and oversize names/extras/comments, fail with `zip64 not supported`. A local extra still too
large after adding alignment fails as `local extra too large after alignment`; an alignment
field payload above `0xFFFF` fails as `alignment padding too large`.

## Safety and atomicity

- **Whole-file validation before write.** For APKs, every repair happens in memory before
  `write_zip`; extracted DEX files are written next, and the APK output is published with
  `std.sys.Fs.write_atomic` last. For raw DEX input, `write_atomic` is called only after
  `patch_dex_owned` succeeds. Malformed DEX or ZIP validation failures therefore write no
  output and preserve an existing output or in-place input.
- **Extraction ordering.** Extracted DEX files are written before the APK output so a failure
  during extraction leaves the output (and any in-place input) untouched. Blood's standard
  library has no remove API, so if a later extraction write or the final APK write fails,
  previously extracted files and created directories can remain; extraction is documented as
  best effort.
- **Safe in-place operation.** Because the input is read fully before the output path is
  opened, `-i x -o x` reads and writes the same path safely through the atomic replacement.
- **Bounds-checked parsing.** DEX header fields (`header_size`, `file_size`, `class_defs`
  range, `code_off` range, payload lengths, instruction widths), AXML chunk sizes and attribute
  ranges, ARSC chunk sizes and pool offsets, and ZIP directory/header offsets are validated
  before use. Malformed structures fail with descriptive messages where detected.
- **Bounded memory.** Every matching root-level DEX file, `AndroidManifest.xml`, and
  `resources.arsc` is inflated with a per-entry output cap (256 MiB, 32 MiB, 128 MiB).
  ZIP passthrough entries are never inflated, payloads pass through without per-entry copies,
  and DEX/ARSC amplification guards and ZIP alignment/output-growth caps bound adversarial
  expansion. Caps are per entry, not cumulative; there is no whole-input file-size cap.
- **No external effects.** No network, no child processes, no temporary files outside the
  final atomic write, and no target APK/DEX execution. `--extract-dex` only writes root-level
  entries matching `[A-Za-z0-9._-]+\.dex` after DEX magic validation, and creates the
  destination directory recursively; existing non-directory path components that are neither
  directories nor symlinks fail before the APK write.
- **No silent destructive fallback.** A malformed or non-binary manifest or malformed
  resource table keeps the original entry (with a warning), because the ZIP-level repair can
  still make the APK inspectable and the original bytes are safer than a half-repaired table.
  A malformed DEX aborts the run, because partial DEX repair cannot be safely published.
  Unsupported compression methods and over-cap entries skip only that repair and keep the
  original entry with a warning.

## Design decisions

**Neutralize payloads in place instead of rebuilding DEX.** DEX rebuild tools recompute string
ids, offsets, and code layouts, which changes bytes, breaks relative references, and is far
slower. APKEditor's payloads are unreferenced tail pseudo-instructions. Zeroing them preserves
all offsets, method layouts, and real bytecode, so the only DEX header fields that need
updating are `file_size` (to the buffer length, equal to the declared size after trailing
bytes are truncated) and the checksum/signature. This is also what makes the fixed DEX bytes
match the development-time Python oracle exactly.

**Copy compressed ZIP bytes for untouched entries.** Decoding and re-encoding every entry
would change compression output, timestamps, and potentially entry order. Passing raw
compressed bytes through keeps the rewrite lossless for resources, native libraries, and DEX
files that did not change, and avoids inflating most of the APK. The output writer pushes the
input slice directly rather than copying each payload.

**Content-gate resource type restoration.** TableConfuser is only one of several layers and
may be disabled or partially applied. Restoring names solely by looking for `style`, `attr`,
`id`, or `plurals` could corrupt a legitimate resource table. Requiring structural evidence
(`style` on a simple type or `plurals` on a style-bag type) before renaming keeps clean APKs
untouched and resolves the plural/style ambiguity: a real `plurals` type is a plural bag, not
a style bag. Collision and keyStrings-order guards pass the table through unchanged if the
rewrite would be ambiguous.

**Do not reverse resource path obfuscation.** DirectoryConfuser and FileNameConfuser rename
ZIP paths and do not keep a recoverable mapping in the archive. Guessing paths would produce
inconsistent resource references. `fg-unpack` restores only the table's type names and leaves
paths as they are; this limitation is called out in the README.

**Fail closed on ZIP64 and ambiguous archives.** ZIP64 requires different extra fields and
64-bit offset bookkeeping in both local headers and the central directory. The raw writer is
intentionally a 32-bit classic ZIP writer; rejecting ZIP64 with a clear error is safer than
emitting a malformed archive. Likewise, multiple self-consistent EOCD records or comments
pointing at forged central directories are rejected as ambiguous rather than guessing which
entry set was intended.

**Strip stale signatures by default.** Any byte-level rewrite invalidates v1 signatures, and
leaving `META-INF/*.RSA` in place misleads installers and verification tools. Stripping them
is the honest default; `--keep-meta` exists for tooling that needs the old files for
comparison. The raw rebuild cannot preserve an APK Signing Block, so v2/v3 signatures are
always dropped and the output is always unsigned.

**Warn and keep on manifest/resource parse errors, abort on DEX errors.** Manifest and table
repair are enhancements layered on top of the core DEX repair, and the original entry is
still a valid input artifact. DEX repair is the core operation; publishing an APK with a
broken DEX that silently differs from what was requested would be worse than failing.
Unsupported compression methods and over-cap entries warn and keep the original entry because
their payloads cannot be safely inspected for repair.

## Runtime and toolchain

The package depends only on `std` modules available in Blood 0.0.30:

- `std.compress.deflate` (raw inflate, deflate level 9, Adler-32)
- `std.crypto.sha1`
- `std.hash.crc32`
- `std.sys.Fs`, `std.sys.Stdio`, `std.sys.Env`
- `std.os.args`, `std.bytes`, `std.text`

There are no package dependencies and no generated code. The release build is a
496,208-byte standalone executable on Linux x86-64; the Android arm64 release asset
(`--target android-arm64`, `BLOOD_CPU=generic`, API 28+) is 473,704 bytes and links only to
Android's `libdl.so` and `libc.so`.
