# CEF with proprietary codecs (H.264 / AAC / MP3)

The CEF binaries better_chromium_cef downloads by default are Spotify's
standard builds. They decode VP8/VP9/AV1, Opus and Vorbis only, so YouTube
works but many sites that serve only H.264/AAC (some news players, Twitter/X
video, many self-hosted MP4s) don't.

This folder builds **the same CEF version and commit** the package pins
(`native/cef_version.env`) from source with:

```
is_official_build=true proprietary_codecs=true ffmpeg_branding=Chrome chrome_pgo_phase=0
```

DRM (Widevine, for Netflix and Spotify) is **not** included.

> **Licensing:** distributing H.264/AAC decoders can require patent licences
> (for example from Via LA / MPEG LA) depending on where and how you ship.
> Check before distributing builds made this way.

## 1. Build

Per target, on a machine with ~150 GB free disk, 16–32 GB RAM and many cores.
Expect 3–8 hours.

| Target | Host | Command |
| --- | --- | --- |
| macOS Apple Silicon | macOS + Xcode | `python3 tool/cef_codecs/build_cef_codecs.py --arch arm64` |
| macOS Intel | macOS + Xcode (cross-compiles from Apple Silicon) | `python3 tool/cef_codecs/build_cef_codecs.py --arch x64` |
| Windows x64 | Windows + VS 2022 (C++ workload, Windows 11 SDK with Debugging Tools) | `py tool\cef_codecs\build_cef_codecs.py --arch x64` |

`--dry-run` checks the pinned version and prints the exact build command without checking out ~100 GB of Chromium.
`--work-dir` moves the checkout, and `--base-url https://your.cdn/cef` writes
an env snippet pointing at your host instead of a local `file://` URL.

You can also run `.github/workflows/cef-codecs.yml` (manual dispatch) on
self-hosted or large GitHub runners. Standard hosted runners don't have
enough disk.

## 2. Use it in your app

The script prints and writes `build/cef_codecs/better_chromium_cef.<platform>.env`:

```
CEF_URL_macosarm64=https://your.cdn/cef/cef_binary_158.0.6+g23f1736+chromium-158.0.8127.89_macosarm64_minimal_codecs.tar.bz2
CEF_SHA1_macosarm64=…
```

Put those lines in your app at:

* `macos/better_chromium_cef.env` (next to the Podfile)
* `windows/better_chromium_cef.env` (next to `windows/CMakeLists.txt`)

The next build downloads the archive, verifies the SHA-1, and caches it
separately from the stock build. Delete the file to go back to stock CEF.
`file://` URLs work for local builds.

## 3. Check it worked

Open <https://www.html5test.co/> or run in DevTools:

```js
document.createElement('video').canPlayType('video/mp4; codecs="avc1.42E01E, mp4a.40.2"')
// "probably" with codecs, "" with stock CEF
```
