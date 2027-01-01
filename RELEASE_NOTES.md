# fg-unpack v0.1.0

`fg-unpack` is a native CLI that repairs APKs protected with REAndroid/APKEditor 1.4.9
`p -dex-level 1` and can also unpack raw DEX files. It repairs invalid DEX payloads in place,
strips fake manifest chunks and attributes, restores renamed resource type names when content
matches, and rewrites tampered ZIP metadata. The result is an unsigned, zipaligned APK that
apktool, baksmali, and jadx can open without the `Invalid element width` failures caused by
APKEditor's payload confuser.

## Download assets

| Asset | Platform | Requirements |
| --- | --- | --- |
| [`fg-unpack-linux-x86_64`](https://github.com/ArchLinuxAddict/fg-unpack/releases/download/v0.1.0/fg-unpack-linux-x86_64) | Linux x86-64 (glibc) | glibc 2.27+, x86-64 CPU with Haswell (AVX2) support |
| [`fg-unpack-android-arm64`](https://github.com/ArchLinuxAddict/fg-unpack/releases/download/v0.1.0/fg-unpack-android-arm64) | Android / Termux arm64 | Android 9+ (API 28+), aarch64; Termux (F-Droid/GitHub) or native Android shell |
| [`SHA256SUMS.txt`](https://github.com/ArchLinuxAddict/fg-unpack/releases/download/v0.1.0/SHA256SUMS.txt) | Checksums | SHA-256 checksums for both release binaries |

## Android / Termux quick start (arm64)

Runs natively on arm64 Android devices with **no root, no proot, and no runtime
dependencies**. Install Termux from [F-Droid](https://f-droid.org/packages/com.termux/) or the
[Termux GitHub releases](https://github.com/termux/termux-app/releases) (not the Play Store
build), then run:

```sh
termux-setup-storage
cd ~/storage/downloads
curl -fLO https://github.com/ArchLinuxAddict/fg-unpack/releases/latest/download/fg-unpack-android-arm64
curl -fLO https://github.com/ArchLinuxAddict/fg-unpack/releases/latest/download/SHA256SUMS.txt
sha256sum -c SHA256SUMS.txt --ignore-missing
chmod +x fg-unpack-android-arm64
./fg-unpack-android-arm64 -i protected.apk -o unpacked.apk
```

The Android binary is an aarch64 PIE for Android API 28+ with interpreter
`/system/bin/linker64`; it links only against `libc.so` and `libdl.so`. It runs as a normal
Termux process and does not execute the target APK.

The output APK is unsigned, so re-sign it before installing:

```sh
apksigner sign --ks my-release.keystore unpacked.apk
```

## Linux quick start

```sh
curl -fLO https://github.com/ArchLinuxAddict/fg-unpack/releases/latest/download/fg-unpack-linux-x86_64
curl -fLO https://github.com/ArchLinuxAddict/fg-unpack/releases/latest/download/SHA256SUMS.txt
sha256sum -c SHA256SUMS.txt --ignore-missing
chmod +x fg-unpack-linux-x86_64
./fg-unpack-linux-x86_64 -i protected.apk -o unpacked.apk
```

The Linux binary requires x86-64 with Haswell (AVX2) support and glibc 2.27+. Re-sign the
unsigned output APK before installing. The CLI also accepts raw `.dex` input and options such
as `--extract-dex`, `--keep-meta`, `--no-manifest-fix`, and `--no-res-fix`; run `--help` for
details.

## Verification

- **65 Blood unit tests** pass (`blood test`); `blood check` passes and `blood lint` reports 0
  findings.
- **Integration harness: 58/58 PASS** (0 fail, 0 skip) with fixtures, oracle, and jadx; 54
  pass / 4 skip without jadx. Fixed DEX output is byte-identical to the oracle, and outputs
  were validated with `zipalign`, apktool, baksmali, and jadx.
- **CI** runs the Linux x86-64 tests, release build, and CLI smoke checks, plus an Android
  arm64 cross-build that validates the ELF format, `/system/bin/linker64` interpreter, and
  allowed Android `NEEDED` libraries.

## Requirements and limitations

- **Android/Termux**: arm64 (aarch64), Android 9+ (API 28+); Termux from F-Droid or GitHub, or
  a native Android shell. No root or proot required; only `libc.so` and `libdl.so` are linked.
- **Linux**: x86-64 CPU with Haswell (AVX2) support and glibc 2.27+.
- **Re-signing required**: output is always unsigned. META-INF v1 signature files are stripped
  by default and any v2/v3 APK Signing Block is always dropped; re-sign before installing.
  `--keep-meta` retains stale v1 files, which will not verify.
- **No ZIP64**: the strict ZIP parser rejects ZIP64 archives (`zip64 archive requires
  fallback` on read, `zip64 not supported` on write), along with multi-disk and malformed
  archives.
- **Path obfuscation is not reversed**: TableConfuser type names are restored only when content
  indicators match, but DirectoryConfuser/FileNameConfuser resource path and file-name
  obfuscation remains.
- **Fake encryption only**: ZIP flag bit 0 is assumed to be APKEditor `-confuse-zip` metadata
  and is cleared without decrypting; genuinely encrypted entries are not supported.
- **Size caps**: DEX 256 MiB, `AndroidManifest.xml` 32 MiB, and `resources.arsc` 128 MiB;
  over-cap or unsupported entries are skipped with a warning while the original entry is kept.

Full release history and details: [CHANGELOG.md](https://github.com/ArchLinuxAddict/fg-unpack/blob/v0.1.0/CHANGELOG.md).
