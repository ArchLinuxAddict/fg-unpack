# Format reference

This document describes the byte-level artifacts produced by REAndroid APKEditor 1.4.9
`p -dex-level 1` (including the protection layers that the `p` command always applies) and
the exact repair rules implemented in `fg-unpack`.

Source modules: [`dex.blood`](../dex.blood), [`axml.blood`](../axml.blood),
[`res.blood`](../res.blood), [`zip.blood`](../zip.blood), and [`main.blood`](../main.blood).
Pipeline overview: [architecture.md](architecture.md).

## APKEditor 1.4.9 protection pipeline

The `p` (protect) command runs its confusers in this order, regardless of `-dex-level`:

1. `ManifestConfuser` — fake binary XML chunks, fake attributes, attribute stride/padding.
2. `DirectoryConfuser` — resource directory path obfuscation.
3. `FileNameConfuser` — resource file name obfuscation.
4. `TableConfuser` — resource type renames and an unknown marker chunk.
5. `DexConfuser` — at `-dex-level 1`, `DexArrayPayloadConfuser` (array-data payloads).
6. `ProtectedFileWriter` — only with `-confuse-zip`; sets fake ZIP flags.

`fg-unpack` repairs layers 1, 4 (type names only), 5, and 6. Layer 2 and 3 path obfuscation
is not reversed.

## DEX array-data payloads

### Header fields used

A DEX file starts with `magic` (`"dex\n"` + three version digits + NUL), followed by:

| Offset | Size | Field | Validation / use |
| --- | --- | --- | --- |
| `0x00` | 8 | `magic` | Must be `dex\n`, version digits `035`..`042`, NUL terminator |
| `0x08` | 4 | `checksum` | Adler-32, recomputed over bytes `0x0c..end` |
| `0x0c` | 20 | `signature` | SHA-1, recomputed over bytes `0x20..end` |
| `0x20` | 4 | `file_size` | Must be `>= header_size` and `<= buffer length`; trailing bytes beyond it are truncated; refreshed to the buffer length on repair (equal to the declared size after truncation) |
| `0x24` | 4 | `header_size` | Must be `>= 0x70` |
| `0x28` | 4 | `endian_tag` | Must be `0x12345678` (little-endian) |
| `0x60` | 4 | `class_defs_size` | Number of 32-byte `class_def_item` records |
| `0x64` | 4 | `class_defs_off` | Start of the class-definition table |

Anything outside these checks fails with exit code 1 (`not a valid dex file`,
`invalid dex version`, `invalid dex magic`, `unsupported dex version`,
`invalid dex header size`, `unsupported dex endianness`, or `invalid dex file size`).

### Walking to code items

`parse_code_offsets` iterates the class-definition table:

- Each 32-byte `class_def_item` stores `class_data_off` at `+24`. Shared identical
  `class_data_off` values are deduplicated (`seen_class_data`) so the same class data is not
  walked repeatedly.
- `class_data_item` begins with four ULEB128 counts: static fields, instance fields, direct
  methods, virtual methods. Fields are skipped (each is two ULEB128 values); each method is
  three ULEB128 values: `method_idx_diff`, `access_flags`, and `code_off`.
- Per-class field and method totals above `0x1000000` fail with `invalid class_data counts`.
  Across the file, total fields and total methods are each capped at 4,000,000
  (`MAX_FIELDS`, `MAX_METHODS`) with `too many dex fields` and `too many methods`.
- Non-zero `code_off` values are collected, sorted, and deduplicated (`seen_code`). A
  `code_off` whose header would exceed `file_size` fails with `code_off out of range`, and
  every ULEB read is bounded by `file_size`.
- Distinct `code_off` values whose instruction ranges overlap are rejected with
  `overlapping code items`; zero-length code items are not considered overlapping. A `code_off`
  whose instruction array would extend beyond `file_size` fails with `truncated code_item`.

The `code_item` layout used is:

| Offset | Size | Field |
| --- | --- | --- |
| `+0` | 2 | `registers_size` |
| `+2` | 2 | `ins_size` |
| `+4` | 2 | `outs_size` |
| `+6` | 2 | `tries_size` |
| `+8` | 4 | `debug_info_off` |
| `+12` | 4 | `insns_size` (in 16-bit code units) |
| `+16` | `2 * insns_size` | `insns` array |

Only code items with `insns_size > 0` are counted in `checked` and walked. A method is
counted as patched if at least one payload in it was neutralized.

### Instruction stream and payload framing

Instructions are a sequence of little-endian 16-bit code units. For a normal instruction the
low byte of the first unit is the Dalvik opcode and the width comes from a 256-entry table
(`OPCODE_WIDTH`). The walker rejects:

- unused opcodes: `0x3e..0x43`, `0x73`, `0x79..0x7a`, and `0xe3..0xf9` (`unused dex opcode`);
- version-gated opcodes: `0xfa..0xfd` require DEX version ≥038, and `0xfe..0xff` require
  ≥039 (`unsupported dex opcode for version`);
- any instruction whose width would overrun the code item (`instruction width overruns code_item`).

Pseudo-instructions have a zero opcode byte; the high byte identifies the payload:

| High byte | Payload | Size in code units |
| --- | --- | --- |
| `0x01` | packed-switch | `4 + size * 2` (size at `+2`) |
| `0x02` | sparse-switch | `2 + size * 4` (size at `+2`) |
| `0x03` | fill-array-data (array-data) | `4 + ceil(element_width * size / 2)` |

For array-data, the payload layout is:

| Offset (bytes) | Size | Field |
| --- | --- | --- |
| `+0` | 2 | `ident` = `0x0300` (little-endian: bytes `00 03`) |
| `+2` | 2 | `element_width` |
| `+4` | 4 | `size` (number of elements) |
| `+8` | `element_width * size` | `data`, padded to a 2-byte boundary |

The code-unit math is:

```text
header_units = 4                         (8 bytes: ident, width, size)
data_units   = (width * size + 1) / 2    (integer division pads odd byte counts)
total_units  = header_units + data_units
total_bytes  = total_units * 2
```

The DEX format allows element widths of **1, 2, 4, and 8** only. Any other width is invalid.

### APKEditor artifact

`DexArrayPayloadConfuser.apply` skips a method if it has no instructions, or if its last
instruction is already an array-data payload with an invalid width (`width == 0`,
`width > 8`, or an odd width). Otherwise it appends a new `ARRAY_PAYLOAD` pseudo-instruction
to the method with:

- Random odd `element_width` from 3 to 19: `3 + random(0..15)`, plus 1 when even.
- Random `size` from 1 to 6: `1 + random(0..5)`.
- Random data bytes from a 31-bit Java `Random`, filled little-endian byte by byte.
- No instruction references the payload; it is dead data appended after the method's real
  instructions.

`fill-array-data` payloads are encoded with ident `0x0300`, so the invalid element width is
the marker that decompilers reject with `Invalid element width`.

### Repair rule

`patch_dex_owned` validates the header, truncates trailing bytes beyond the declared
`file_size`, then walks each collected code item via `patch_code_item_ver`. The instruction
walker starts at code unit 0. Whenever it encounters an array-data payload (opcode `0x00`, high
byte `0x03`):

1. Read `width` at payload byte `+2` and `size` at `+4`.
2. Compute `data_units = (width * size + 1) / 2`, `total_units = 4 + data_units`, and
   `total_bytes = total_units * 2`.
3. If `i + total_units > insns_size`, fail (`array-data payload overruns code_item`).
4. If `width` is **not** 1, 2, 4, or 8, overwrite all `total_bytes` bytes of the payload
   with `0x00` (NOP pairs) and count one neutralized payload. The walker continues at
   `i + total_units`.
5. If `width` is valid, leave the payload untouched and continue at `i + total_units`.

Zeroing is strictly in place: the buffer size, code-item offsets, `insns_size`, and every
branch target or debug offset stay identical. Real instructions around the payload and
APS/switch payloads are not modified. A walk that does not end exactly at `insns_size`
fails with `instruction walk desync`; truncated or overrunning switch/array payloads fail
with the corresponding message.

After the walk across all code items, if any payload was neutralized:

1. `file_size` at `0x20` is set to the buffer length (equal to the declared size after
   trailing-byte truncation).
2. SHA-1 is computed over bytes `0x20..end` and written to the 20-byte `signature` field at
   `0x0c`.
3. Adler-32 is computed over bytes `0x0c..end` and written as little-endian `u32` to
   `checksum` at `0x08`.

If zero payloads were neutralized, the DEX header is not rewritten, but trailing bytes beyond
the declared `file_size` have still been truncated from the returned buffer. The `patch_dex`
wrapper copies a slice and delegates to `patch_dex_owned`.

## AXML AndroidManifest.xml

### Chunk layout

Binary XML is a root chunk followed by child chunks. All chunks share the 8-byte header:
`type` (u16), `header_size` (u16), `size` (u32), followed by type-specific fields.

| Type | Name | fg-unpack handling |
| --- | --- | --- |
| `0x0003` | XML root | Header size `>= 8`; `header_size` must fit the buffer and declared size; `size` bounds the file when non-zero and smaller than the buffer; bytes `8..header_size` are preserved |
| `0x0001` | String pool | First pool is validated and parsed for attribute-name inspection; additional string-pool chunks are copied verbatim; kept verbatim |
| `0x0180` | Resource map | Kept verbatim |
| `0x0100` | Start namespace | Requires `header_size == 16`, `size == 24`; increments namespace depth; malformed fails |
| `0x0101` | End namespace | Only a matched chunk with `header_size == 16`, `size == 24` is kept and decrements depth; unmatched or nonstandard chunks are fake and dropped |
| `0x0102` | Start element | Attributes filtered; chunk rebuilt if layout, contents, or indices change |
| `0x0103` | End element | Requires `header_size == 16`, `size == 24`; kept verbatim; malformed fails |
| `0x0104` | CDATA | Kept verbatim |
| any other | Unknown / fake | Dropped and counted as a fake chunk |

Start-element layout (chunk start):

| Offset | Size | Field |
| --- | --- | --- |
| `+0` | 2 | type = `0x0102` |
| `+2` | 2 | header size = 16 |
| `+4` | 4 | chunk size |
| `+8` | 8 | line number (u32) + comment index (u32), copied from input |
| `+16` | 4 | namespace string index |
| `+20` | 4 | element name string index |
| `+24` | 2 | `attributeStart` (relative to `+16`) |
| `+26` | 2 | `attributeSize` (stride in bytes) |
| `+28` | 2 | `attributeCount` |
| `+30` | 2 | `idIndex` |
| `+32` | 2 | `classIndex` |
| `+34` | 2 | `styleIndex` |

Attributes begin at `chunk_start + 16 + attributeStart`. Each is 20 bytes: namespace u32,
name u32 (string index at record `+4`), raw value u32, then an 8-byte typed value.
`idIndex`, `classIndex`, and `styleIndex` are 1-based indices into the attribute array
(0 means absent).

String pool entries are stored with a UTF-16 length prefix and (for UTF-8 pools) a UTF-8 byte
length prefix; both one- and two-byte prefixes are supported. The parser validates the pool
header (`header_size >= 28` and within the chunk), string/style offset arrays, and
`stringsStart` bounds. `string_is_fake` decodes those lengths for both UTF-8 and UTF-16 pools
and checks the attribute name string for `0x0A`, `0x0D`, `0x3C` (`<`), or `0x3E` (`>`); an
attribute name index beyond the string-pool count fails as malformed.

### ManifestConfuser artifacts

`ManifestConfuser` does three things:

1. **Fake top-level chunks.** It serializes a random XML string-pool document (20–25 random
   entries, random UTF-8/UTF-16 pool, random strings) and overwrites the resulting chunk header
   type with `XML_END_NAMESPACE` (`0x0101`) or `PACKAGE` (`0x0200`). The two resulting nodes
   are moved to the start of the manifest's node list. They therefore appear as
   string-pool-sized chunks with unknown/mismatched types, not as valid namespace or package
   chunks.
2. **Fake attributes.** For every element it inserts one extra attribute whose name string is
   built as ` >\n  </<elementName>>\n  android:name` (containing a newline and angle
   brackets) with a boolean `false` value.
3. **Attribute stride and padding.** It sets each element's attribute unit size to
   `20 + 1 + random(0..5)` = 21–26 bytes, then resets the root `<manifest>` element to 20 and
   appends padding bytes (`0xFF`) after each element's attribute array.

The fake string pool entries remain in the string pool after repair; `fg-unpack` does not
prune the pool.

### Repair rules

`sanitize_manifest` validates the root header and walks top-level chunks until the limit
(`xml_size` if non-zero and within the buffer, else buffer length). Chunks are emitted into a
new byte buffer:

- **String pool / resource map / CDATA**: copied verbatim. The first string pool is parsed into
  a `StringPool` descriptor (flags, offsets base, strings base, count); any later string pool
  is copied without parsing. A start element seen before any string pool fails.
- **Start namespace**: must be exactly 16/24 bytes or the manifest is malformed; increments
  namespace depth and is copied.
- **End namespace**: kept only when namespace depth is greater than zero **and**
  `header_size == 16` and `size == 24`; then depth is decremented and the chunk is copied.
  Unmatched chunks and chunks with any other header/size are fake and dropped; this catches
  ManifestConfuser's type-confused string-pool chunk.
- **Start element**: `rebuild_start_element` validates `attributeStart >= 20`,
  `attributeSize >= 20`, attribute array bounds, attribute name string indices, and each
  attribute record's 20 bytes. It keeps every attribute whose name string does not contain the
  fake-name byte set and drops the rest. The chunk is rebuilt if any attribute was dropped, or
  if `attributeStart != 20`, `attributeSize != 20`, the recomputed size (`36 + kept * 20`)
  differs from the input chunk size, or any of `idIndex`/`classIndex`/`styleIndex` changes.
  During compaction, 1-based indices are remapped to the kept attribute's new 1-based
  position; 0 stays 0, and a reference to a dropped or out-of-range attribute becomes 0. The
  rebuilt chunk writes header 16, namespace/name/IDs, `attributeStart = 20`,
  `attributeSize = 20`, the kept count, remapped indices, and the raw 20-byte kept attribute
  records.
- **End element**: must be 16/24 bytes, copied.
- **Anything else**: dropped as a fake chunk.

After the walk, if anything changed, the root chunk is rewritten with type `0x0003`, the
original `header_size`, the new total size (`header_size + sum(child sizes)`), the preserved
root header bytes `8..header_size`, and the rebuilt child chunk list. Counters report removed
fake chunks and fake attributes. If no change was needed, the original manifest bytes are
returned unchanged. Invalid root/chunk sizes, trailing bytes, truncated structures, a start
element before the string pool, or an invalid attribute name index return an error; the caller
logs `warning: AndroidManifest.xml: skipped (malformed manifest)` and keeps the original entry.
A payload that is not binary XML is left unchanged with
`warning: AndroidManifest.xml is not binary XML; left unchanged`.

## ARSC resource type names

### Table, package, and type chunks

`resources.arsc` is a table chunk with nested chunks:

| Chunk | Type | Header | Notes |
| --- | --- | --- | --- |
| Table | `0x0002` | `>= 12` bytes; size at `+4` | Header bytes preserved; table size updated if packages change |
| String pool | `0x0001` | `>= 28` bytes | Used for the package type string pool |
| Package | `0x0200` | `>= 288` bytes | `typeStrings` offset at package `+268`; `keyStrings` offset at `+276` |
| Type | `0x0201` | `>= 20` bytes | `id` at `+8`, `flags` at `+9`, `entryCount` at `+12`, `entriesStart` at `+16` |

String pools support standard Android UTF-8 `decodeLength8` strings (a 1- or 2-byte UTF-16
character length prefix followed by a 1- or 2-byte UTF-8 byte length prefix) and UTF-16
strings (a 1- or 2-word character length prefix). Lengths, offsets, terminators, and string
spans are bounds-checked. Amplification budgets are enforced: string count at most
4,000,000, style count at most 1,000,000, and map entries at most 5,000,000 per package scan.
Validation walks string spans directly and does not allocate per-string `u64` arrays.

Type chunk flags:

- `0x01` — sparse entries. Unsupported: repair fails with `sparse type chunk unsupported`
  and the original table is kept after a warning.
- `0x02` — `offset16`: entry offset array uses 2-byte values multiplied by 4 instead of
  4-byte values. Both forms are parsed.
- Entry offset `0xFFFFFFFF` (wide) or `0xFFFF` (`offset16`) means "no entry".

An entry at `chunk + entriesStart + offset` starts with `size` (u16) and `flags` (u16). If
`flags & 1` is set, the entry is a **bag** (`ResTable_map_entry`): `parent` is at entry `+8`,
`mapCount` at `+12`, and map records follow at `entry + entry_size`. Each map record is
12 bytes starting with a `name` u32 (attribute or plural quantity resource id). Duplicate
entry offsets in one type are processed once; map counts are checked against the type chunk
and the 5,000,000 map-entry budget (`map entry budget exceeded`).

### TableConfuser artifacts

`TableConfuser` does two things:

1. **Unknown marker chunk.** It inserts an `UnknownChunk` into the table's first spare block
   container.
   The chunk's header extra bytes hold a 256-byte fixed-length string set to the APKEditor
   repository string, and its body holds a 256-byte fixed-length string set to the ARSCLib
   repository string. `fg-unpack` does not use this marker for detection and copies the chunk
   through unchanged.
2. **Type renames.** For every package type string, `getReplacement` maps:

   | Original type | Protected type |
   | --- | --- |
   | `attr` | `style` |
   | `style` | `plurals` |
   | `id` | `attr` |
   | `mipmap` | `id` |

   Types listed in APKEditor's keep set are left untouched. The inverse mapping is what
   `fg-unpack` restores.

### Content indicators and ambiguity resolution

Because a clean resource table can legitimately contain `style`, `attr`, `id`, or `plurals`
type names, restoration is gated on structural evidence. `arsc_scan_types` walks every type
chunk in a package and records three flags per type id (1-based):

- **simple** — the type has at least one entry that is not a bag (`flags & 1 == 0`).
- **style-bag** — the type has at least one bag with `parent != 0`, or at least one map name
  `>= 0x01000010`.
- **plural-bag** — the type has at least one bag with `mapCount > 0` whose map names are all
  in `0x01000000..=0x0100000F` (the plural quantity id range).

Resource id ranges that make this unambiguous:

| Range | Meaning |
| --- | --- |
| `0x01000000` | `zero` plural quantity |
| `0x01000001` | `one` |
| `0x01000002` | `two` |
| `0x01000003` | `few` |
| `0x01000004` | `many` |
| `0x01000005` | `other` |
| `0x01000000..=0x0100000F` | Plural quantity id range (reserved entries above `other`) |
| `>= 0x01000010` | Style attribute ids |

A bag is classified as style-bag content when its `parent` is non-zero **or** any map name is
`>= 0x01000010`. A bag is classified as plural-bag content only when it has at least one map
and every map name is in `0x01000000..=0x0100000F`.

The package is repaired only if the **content gate** passes:

```text
(simple type with name "style")
OR (style-bag type with name "plurals")
```

The first pattern is TableConfuser's `attr` → `style` rename; the second is `style` →
`plurals`. If neither is present, the package is returned copy-for-copy unchanged.

When the gate passes, each type string is restored as follows (`tid = string index + 1`):

| Name in protected table | Restored name | Condition |
| --- | --- | --- |
| `style` | `attr` | package gate passed |
| `attr` | `id` | package gate passed |
| `id` | `mipmap` | package gate passed |
| `plurals` | `style` | package gate passed **and** that type id has style-bag content |

This resolves the `plurals` ambiguity: a real plural type has a plural bag (map names only in
`0x01000000..=0x0100000F` and typically no parent), so its style-bag flag is zero and it keeps
its name. Only a renamed style type has style-bag content and is restored to `style`. A
second pass over repaired output finds no gate condition and does not change it (idempotent).

Two safety guards run before rebuilding:

- **Collision/uniqueness guard**: if two restored names map to the same destination name, or a
  restored name collides with an unchanged type name in the package, the package is returned
  unchanged (the table reports clean rather than risk duplicate type names).
- **keyStrings ordering guard**: `keyStrings` must be strictly after the type string pool and
  fit within the package; otherwise the package is returned unchanged.

### Type string pool rebuild

Only the package's type string pool is rewritten; entry names in the key string pool and all
resource values are untouched.

- Strings matching a restore rule are re-encoded as `attr`, `id`, `mipmap`, or `style` in the
  pool's original encoding: UTF-8 uses a UTF-16 length prefix, a UTF-8 byte length prefix, the
  bytes, and a NUL; UTF-16 uses a length prefix, UTF-16LE code units, and a NUL code unit.
- Non-matching strings are copied verbatim from the original pool using each item's recorded
  start and length (including long two-byte-length UTF-8 and UTF-16 strings), so no
  re-encoding drift occurs for unrelated names.
- String offsets are recomputed from zero; the string data is padded to 4 bytes; style offset
  array and style data (if `styleCount > 0`) are copied unchanged; the `SORTED_FLAG`
  (`0x1`) is cleared; header fields `size`, `stringsStart`, and `stylesStart` are updated.
- The package chunk size is updated; the package's `keyStrings` offset (at `+276`) is shifted
  by the pool size delta when it follows the type pool; the table size is updated; trailing
  bytes after the table and other packages are preserved.

Malformed pools, truncated chunks, overlapping offset arrays, over-limit string/style/map
counts, or bad entry sizes fail the repair; the caller logs
`warning: resources.arsc: skipped (malformed resource table)` and keeps the original
`resources.arsc` entry. Collision, keyStrings-order, and no-gate cases return the original
table unchanged without a warning and print `resources.arsc: clean`.

## ZIP container

### Parsed structures

`find_eocd` scans the last 65,557 bytes for End of Central Directory records
(`PK\x05\x06`). A candidate is accepted when its comment length exactly reaches the end of
the input and its central directory ends at the EOCD position, or when it carries ZIP64
sentinel fields (so `parse_zip` can report the clear ZIP64 error). Multiple valid candidates
or a valid candidate alongside a conflicting non-ZIP64 candidate fail with
`ambiguous zip archive (multiple EOCD records)`; no valid candidate fails with
`not a zip archive`. Trailing garbage after the declared comment is therefore rejected.

`parse_zip` then validates:

- multi-disk fields (`disk != 0` or `cd_disk != 0` fail as `multi-disk archive not supported`);
- entry-count consistency (`entries_disk == entries_total` and the central directory walk
  consumes exactly `cd_size`, else `invalid central directory entry count`);
- ZIP64 sentinels in the EOCD (`entries_total`/`entries_disk == 0xFFFF`,
  `cd_offset`/`cd_size == 0xFFFFFFFF`) and in each central entry (`csize`, `usize`, or
  `lfh_offset == 0xFFFFFFFF`) fail as `zip64 archive requires fallback`;
- central-directory bounds, entry signatures, comment length, and entry field bounds;
- local-header bounds/signature, filename length and bytes matching the central directory
  (`local header name mismatch`), local extra bounds, and data range bounds
  (`truncated entry data`);
- duplicate local-header offsets (`duplicate local header reference`);
- cumulative compressed sizes across entries bounded by the input length
  (`overlapping entry data`). This is a cumulative-size bound, not a pairwise interval test
  between distinct local headers.

For each entry it retains: name bytes (and a lossy UTF-8 view for matching), versions, flags,
method, time/date, CRC, compressed and uncompressed sizes, central and local extra fields,
central comment, local data offset, internal/external attributes, and the local header
offset. Local and central extra/comment contents are preserved where described below.

### Flags and `-confuse-zip`

APKEditor's `-confuse-zip` uses `ProtectedFileWriter`, which sets ZIP flag bit 0
(`0x0001`, "encrypted") on protected entries and tampers with local headers. The payload is
not actually encrypted, so the entry data remains readable. `fg-unpack` assumes bit 0 is this
fake metadata and clears it without decryption; genuinely encrypted entries are unsupported.

`fg-unpack` writes output flags as:

```text
out_flags = in_flags & 0xFFF6
```

This clears **bit 0** (encrypted, `0x0001`) and **bit 3** (data descriptor, `0x0008`) while
preserving every other flag (for example `0x0800`, UTF-8 file names). The same flags word is
written to both the local header and the central-directory record. Because the local header
is rebuilt with the CRC and sizes from the central directory (or the replacement payload),
entries that originally relied on data descriptors are normalized to a plain local header.

If the input contained entries with flag bit 0 set, the tool prints
`zip: cleared fake encryption bit on N entries` (N counts parsed input entries with bit 0 set).

### Alignment extras (`0xD935`)

Stored entries (`method == 0`) are aligned by their data offset:

- Default alignment: **4 bytes**.
- Entries whose name ends in `.so`: **4096 bytes** (APK page alignment, matching
  `zipalign -p`).

Alignment is implemented with an extra field using header id **`0xD935`** (the Android
alignment extra field). The local extra field is processed as follows:

1. Remove any existing `0xD935` field from the local extra, preserving all other fields in
   order. A malformed/truncated trailing field is kept as-is. The central-directory extra is
   copied unchanged.
2. Compute `base = local_header_offset + 30 + name_length + stripped_local_extra_length`,
   the offset where data would start without a new alignment field.
3. `need0 = (alignment - (base % alignment)) % alignment`. If zero, add no field.
4. Otherwise `need = need0` if `need0 >= 4`, else `need0 + alignment`, and
   `data_len = need - 4`. The minimum field is 4 bytes because the extra header itself
   (id u16 + data size u16) occupies 4 bytes. The payload length is variable (`data_len`), and
   data starts at `base + need`, an aligned offset.
5. Append `0xD935`, little-endian `data_len`, and `data_len` zero bytes.

Deflated entries get no alignment field; only their old `0xD935` field is stripped. If the
aligned local extra would exceed `0xFFFF` bytes, previously stripped local extras are dropped
and alignment is retried with an empty extra base (`align_extra(b"", ...)`); if that still
exceeds `0xFFFF`, the run fails with `local extra too large after alignment`. An alignment
payload (`data_len`) above `0xFFFF` fails with `alignment padding too large`. Cumulative
alignment padding and total output growth beyond the input are each capped at 16 MiB
(`MAX_ALIGN_PADDING`, `MAX_OUTPUT_GROWTH`), failing with `alignment padding exceeds limit` or
`output size exceeds limit`.

### Entry payloads, metadata, and META-INF

- **Untouched entries** copy the original compressed bytes directly (the input slice is
  pushed into the output without a per-entry payload copy) and keep the original CRC,
  compressed size, and uncompressed size from the central directory.
- **Replaced entries** (changed DEX, manifest, or resource table): stored entries copy the
  replacement bytes; deflated entries are recompressed at zlib level 9; CRC-32 is recomputed
  over the replacement bytes; both sizes are updated. Any other compression method fails with
  `unsupported compression method`; this is an internal writer invariant because the CLI skips
  unsupported-method entries for repair with a warning before a replacement can be set.
- **Preserved metadata**: entry order, entry names, versions, DOS time/date, central extra
  and comment, central-directory internal attributes (`int_attr`) and external attributes,
  and local extra fields other than `0xD935`/alignment. Disk numbers in the EOCD are written
  as zero. The archive comment is preserved, except that a comment containing any of
  `PK\x05\x06`, `PK\x06\x06`, or `PK\x06\x07` is dropped with
  `warning: zip archive comment contains an EOCD signature; dropping comment`.
- **META-INF stripping** (default, `--keep-meta` disables): an entry is skipped when its
  ASCII-lowercased name starts with `meta-inf/` **and** ends with `.rsa`, `.dsa`, `.ec`,
  `.sf`, or `.mf`. The prefix and extension are both case-insensitive. Other `META-INF/`
  entries are kept. Skipped entries are removed from the rebuilt archive and do not appear in
  the new central directory. The output is always unsigned; any APK Signing Block (v2/v3
  signatures) is not copied by the writer and is always dropped, even with `--keep-meta`. The
  `note: META-INF signatures stripped; re-sign the APK before installing` line is printed only
  when at least one signature entry was actually stripped.

### ZIP64 rejection

The writer is a classic 32-bit ZIP writer and rejects ZIP64 explicitly instead of guessing:

- On parse: `entries_total == 0xFFFF`, `entries_disk == 0xFFFF`, `cd_offset == 0xFFFFFFFF`,
  `cd_size == 0xFFFFFFFF`, or any entry with `csize`, `usize`, or `lfh_offset` equal to
  `0xFFFFFFFF` fails with `zip64 archive requires fallback`.
- On write: any name, extra, or comment longer than `0xFFFF` bytes, any entry count above
  `0xFFFF`, any compressed/uncompressed size above `0xFFFFFFFF`, or any local-header/central
  offset above `0xFFFFFFFF` fails with `zip64 not supported`. An alignment extra whose data
  length would exceed `0xFFFF` fails with `alignment padding too large`; a local extra still
  too large after alignment fails with `local extra too large after alignment`.

### Raw DEX input path

A file that begins with the DEX magic is not treated as a ZIP. `main.blood` calls
`patch_dex_owned` directly and writes the repaired buffer atomically. On success it prints
`checked=<n> patched_methods=<n> payloads_neutralized=<n> -> <output>`. Malformed DEX input
fails with exit code 1 and writes no output file. APK-only options (`--extract-dex`,
`--keep-meta`, `--no-manifest-fix`, `--no-res-fix`) are ignored for raw DEX input, and an
empty `--extract-dex ""` is a usage error (exit 2).

### Output and extraction behavior

The APK is built fully in memory and written atomically only after repairs. If
`--extract-dex DIR` is requested, every valid safe root-level DEX entry (fixed or clean) is
collected; after `write_zip` builds the APK bytes, the destination directory is created
recursively and extracted DEX files are written atomically **before** the APK output. An
extraction failure therefore leaves an existing output file (and any in-place input)
untouched. Previously extracted files or created directories can remain if a later extraction
write or the final APK write fails, because Blood's standard library has no remove API.
Duplicate root DEX names overwrite earlier extracted files at the destination (last entry
wins), while the output APK preserves all entries.

## Resource caps and limits

Decompression caps are enforced per entry during APK processing:

| Target | Cap | Enforcement |
| --- | ---: | --- |
| Safe root-level `.dex` entry | 256 MiB (`268435456`) | Declared `usize` precheck, stored-size check, and inflate output limit |
| `AndroidManifest.xml` | 32 MiB (`33554432`) | Declared `usize` precheck, stored-size check, and inflate output limit |
| `resources.arsc` | 128 MiB (`134217728`) | Declared `usize` precheck, stored-size check, and inflate output limit |

Over-cap entries emit the matching warning and keep their original payload; caps are per
entry, not a cumulative archive budget, and there is no whole-input file-size cap. DEX
method/field limits, ARSC string/style/map budgets, and ZIP alignment/output-growth caps are
described in their sections above.

## Warnings and exit behavior

Warnings go to stderr and the original entry is kept; the run continues and exits 0 unless a
DEX or ZIP validation error aborts it (exit 1, no output written). Exact warning messages:

| Condition | Message |
| --- | --- |
| Unsupported compression method on a target DEX/manifest/resource entry | `warning: <name>: skipped (unsupported compression method <N>)` |
| Declared `usize` over cap | `warning: <name>: skipped (declared size <usize> exceeds cap <max_out>)` |
| Stored entry size over cap | `warning: <name>: skipped (stored size <csize> exceeds cap <max_out>)` |
| Deflate failure or cap exceeded during inflate | `warning: <name>: skipped (inflate failed or exceeded cap <max_out>)` |
| `.dex` entry with unsafe root name | `warning: skipped unsafe dex entry name` |
| `.dex` entry payload without DEX magic | `warning: <name>: skipped (not a DEX file)` |
| Non-binary XML manifest | `warning: AndroidManifest.xml is not binary XML; left unchanged` |
| Malformed binary manifest | `warning: AndroidManifest.xml: skipped (malformed manifest)` |
| Malformed resource table | `warning: resources.arsc: skipped (malformed resource table)` |
| Archive comment with EOCD/zip64 signature | `warning: zip archive comment contains an EOCD signature; dropping comment` |

A malformed DEX inside an APK or raw malformed DEX propagates an error and exits 1 without
writing the APK output or extracted files. Over-cap and unsupported entries keep their
original payloads. The META-INF re-sign note is printed only when at least one signature entry
was stripped.

## Repair summary

Every matching duplicate entry is processed: all `AndroidManifest.xml`, `resources.arsc`, and
safe root-level `.dex` entries are repaired, not only the first occurrence.

| Artifact | Detection | Repair |
| --- | --- | --- |
| DEX array-data payload | Opcode `0x00`, ident high byte `0x03`, `element_width` not in `{1,2,4,8}` | Overwrite entire payload with NOPs in place; recompute Adler-32 and SHA-1; trailing bytes beyond `file_size` truncated; version-gated/unused opcodes and overlapping code items rejected |
| Manifest fake chunks | Unknown top-level chunk type, or `0x0101` that is unmatched or not 16/24 bytes | Drop chunk; rebuild XML size |
| Manifest fake attributes | Attribute name string contains `0x0A`, `0x0D`, `<`, or `>` | Drop attribute; rebuild start-element chunk with 20-byte stride and remap 1-based index fields |
| Manifest stride/padding | `attributeStart != 20`, `attributeSize != 20`, or chunk size mismatch | Rebuild start-element chunk with normalized 20-byte attributes |
| ARSC type names | Package gate: simple `style` or style-bag `plurals` | Restore `style`→`attr`, `attr`→`id`, `id`→`mipmap`, style-bag `plurals`→`style`; collision/key-order guards pass through unchanged |
| ZIP container | EOCD/central directory/local header validation | Strict parsing rejects ambiguous/multi-disk/trailing/duplicate/name-mismatch/ZIP64 inputs; copy raw payloads; clear bits 0 and 3 |
| ZIP fake encryption | Flag bit 0 set | Clear bit 0 and bit 3 in local and central flags; never decrypt |
| ZIP alignment | Stored entry not aligned | Strip old `0xD935`; add variable-length `0xD935` field aligned to 4 or 4096 bytes; drop oversized local extras to fit; cap padding/growth at 16 MiB |
| META-INF signatures | `meta-inf/` (case-insensitive) + `.rsa/.dsa/.ec/.sf/.mf` | Drop entry unless `--keep-meta`; output still unsigned and v2/v3 signing blocks always dropped |
| Archive comment | Comment contains `PK\x05\x06`, `PK\x06\x06`, or `PK\x06\x07` | Drop comment with warning; preserve normal comments |
