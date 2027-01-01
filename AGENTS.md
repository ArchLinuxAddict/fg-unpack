# fg-unpack agent guide

This repository is a Blood package (`package.blood` + `*.blood`) implementing
`fg-unpack`, a native CLI that repairs APKs protected by
`APKEditor p -dex-level 1` and can unpack raw DEX files. Target toolchain:
Blood 0.0.30 on Linux x86-64 with Clang 16+ (cross-builds to Android arm64 API 28+ with the Android NDK).

## Layout

- `main.blood` — CLI parsing, orchestration, manifest/resource repair, atomic output.
- `axml.blood` — Android binary XML (AXML) parser/repair.
- `res.blood` — `resources.arsc` parser/repair.
- `dex.blood` — DEX parser, payload neutralization, and method repair.
- `zip.blood` — ZIP reader/writer, alignment, and signature stripping.
- `docs/` — architecture, formats, verification, performance notes.
- `scripts/` — `verify.sh`, `integration.sh`, `benchmark.sh`, `create-fixtures.sh`.
- `package.blood` — package metadata; keep its version in sync with release tags.

## Commands

Run with the Blood toolchain on `PATH` (for example
`export PATH="$HOME/.blood/bin:$PATH"`):

```sh
blood check                 # typecheck (also: make check)
blood lint                  # lint (make lint)
blood test                  # unit tests (make test)
blood test -k axml          # run a subset by name filter
blood build fgunpack.main --release -o fg-unpack   # make build
ANDROID_NDK_HOME=/path/to/ndk BLOOD_CPU=generic blood build fgunpack.main --release --target android-arm64 -o fg-unpack-android-arm64  # make build-android
scripts/verify.sh           # check + lint + test + release build + CLI smoke (make verify)
scripts/integration.sh      # external-fixture harness (make integration)
scripts/benchmark.sh        # timing/RSS benchmark (make benchmark)
bash -n scripts/*.sh        # shell syntax check after script edits
```

Run `blood guide`, `blood guide std`, and `blood guide list` for language and
stdlib reference. `blood check`/`blood test` auto-sync source from disk.

## Fixtures and integration

Binary fixtures, oracle DEX directories, APKs, signing keys, and env files are not
committed (see `.gitignore`). `scripts/integration.sh` expects four APK fixtures
(`protected.apk`, `protected_cz.apk`, `multidex_protected.apk`, `clean_copy.apk`)
in `FIXTURES_DIR` (or `WORK`, default `fixtures/`) and optional `<stem>_dex`
oracle dirs in `EXPECTED_DIR` (or `EXPECTED`, default `$WORK/oracle`). Use

```sh
FIXTURES_DIR=/path/to/fixtures EXPECTED_DIR=/path/to/oracle scripts/integration.sh
```

Validation tool overrides: `APKTOOL`, `ZIPALIGN`, `JADX`, `JADX_HOME`,
`JCOMMANDER_JAR`, `BAKSMALI_CP`, `SMALI_BASE`, `SKIP_JADX=1`,
`RES_REPAIR=auto|1|0`, `MAX_INVALID_PLURALS`, `STRICT_LINT=1`,
`STRICT_INTEGRATION=1`, `KEEP_TMP=1`. Create fixtures with
`scripts/create-fixtures.sh` (requires `APKEDITOR_JAR`).

## Invariants and expectations

- Exit codes: `0` success/help, `1` runtime/I/O/malformed input, `2` usage errors.
- Add unit tests in `*_blood` test builders; do not commit binary fixtures.
- Preserve explicit decompression caps in `main.blood`, warning-only fallbacks for
  malformed manifest/resource tables, and deterministic ZIP/DEX output.
- Keep `README.md`, `docs/`, `CHANGELOG.md`, and script assertions in sync when
  behavior, caps, or output messages change.
