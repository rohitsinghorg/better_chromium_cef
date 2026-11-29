#!/usr/bin/env python3
"""Builds the pinned CEF version from source with proprietary codecs.

Stock CEF binaries only decode royalty-free formats (VP8/VP9/AV1, Opus,
Vorbis). This script compiles the exact CEF commit better_chromium_cef pins
(native/cef_version.env) with H.264 / AAC / MP3 enabled:

    is_official_build=true proprietary_codecs=true ffmpeg_branding=Chrome

and produces a "minimal" binary distribution the package can consume through
a `better_chromium_cef.env` file in your app (see README.md next to this
script). DRM (Widevine) is NOT enabled.

Requirements (per CEF's build docs): ~150 GB free disk, 16 GB+ RAM (32 GB
recommended), many cores; 3-8 hours. macOS: Xcode + the macOS SDK. Windows:
Visual Studio 2022 with the "Desktop development with C++" workload and the
Windows 11 SDK including "Debugging Tools for Windows".

Usage:
    python3 tool/cef_codecs/build_cef_codecs.py --arch arm64   # macOS Apple Silicon
    python3 tool/cef_codecs/build_cef_codecs.py --arch x64     # macOS Intel / Windows x64
    python3 tool/cef_codecs/build_cef_codecs.py --arch arm64 --dry-run

Distributing H.264/AAC may require patent licenses (e.g. Via LA / MPEG LA)
in your jurisdiction. That is your responsibility.
"""

from __future__ import annotations

import argparse
import glob
import hashlib
import os
import platform
import re
import shutil
import subprocess
import sys
import urllib.request
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
VERSION_FILE = ROOT / "native" / "cef_version.env"

GN_DEFINES = [
    "is_official_build=true",
    "proprietary_codecs=true",
    "ffmpeg_branding=Chrome",
    # PGO profiles are not available for custom builds.
    "chrome_pgo_phase=0",
]


def read_version() -> dict[str, str]:
    values: dict[str, str] = {}
    for line in VERSION_FILE.read_text().splitlines():
        m = re.match(r"^([A-Za-z0-9_]+)=(.*)$", line.strip())
        if m:
            values[m.group(1)] = m.group(2)
    return values


def platform_name(arch: str) -> str:
    system = sys.platform
    if system == "darwin":
        return {"arm64": "macosarm64", "x64": "macosx64"}[arch]
    if system == "win32":
        if arch != "x64":
            raise SystemExit("Only Windows x64 is supported by better_chromium_cef")
        return "windows64"
    raise SystemExit(f"Unsupported host platform: {system}")


def sha1_of(path: Path) -> str:
    h = hashlib.sha1()
    with path.open("rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--arch", choices=["arm64", "x64"], default="arm64" if platform.machine() == "arm64" else "x64")
    parser.add_argument("--work-dir", default=str(Path.home() / "cef_codecs_build"),
                        help="Checkout + build directory (needs ~150 GB)")
    parser.add_argument("--out-dir", default=str(ROOT / "build" / "cef_codecs"),
                        help="Where the finished .tar.bz2 and env snippet go")
    parser.add_argument("--base-url", default="",
                        help="Public URL prefix you will upload the archive to "
                             "(otherwise the env snippet uses a file:// URL)")
    parser.add_argument("--dry-run", action="store_true",
                        help="Print what automate-git.py would do without building")
    args = parser.parse_args()

    version = read_version()
    cef_version = version["CEF_VERSION"]  # 158.0.6+g23f1736+chromium-158.0.8127.89
    m = re.match(r"^[\d.]+\+g([0-9a-f]+)\+chromium-(\d+)\.(\d+)\.(\d+)\.(\d+)$", cef_version)
    if not m:
        raise SystemExit(f"Cannot parse CEF_VERSION {cef_version}")
    commit, branch = m.group(1), m.group(4)
    plat = platform_name(args.arch)

    work = Path(args.work_dir).expanduser().resolve()
    out = Path(args.out_dir).expanduser().resolve()
    work.mkdir(parents=True, exist_ok=True)
    out.mkdir(parents=True, exist_ok=True)

    free_gb = shutil.disk_usage(work).free / 1e9
    if free_gb < 120 and not args.dry_run:
        print(f"warning: only {free_gb:.0f} GB free in {work}; a full build needs ~150 GB")

    automate = work / "automate-git.py"
    url = f"https://raw.githubusercontent.com/chromiumembedded/cef/{commit}/tools/automate/automate-git.py"
    print(f"[cef_codecs] CEF {cef_version} (branch {branch}, commit {commit}) for {plat}")
    print(f"[cef_codecs] Fetching {url}")
    urllib.request.urlretrieve(url, automate)

    env = dict(os.environ)
    env["GN_DEFINES"] = " ".join(GN_DEFINES + env.get("GN_DEFINES", "").split())
    env["CEF_ARCHIVE_FORMAT"] = "tar.bz2"
    if sys.platform == "win32":
        env["DEPOT_TOOLS_WIN_TOOLCHAIN"] = "0"
        env["GYP_MSVS_VERSION"] = "2022"

    cmd = [
        sys.executable, str(automate),
        f"--download-dir={work / 'chromium_git'}",
        f"--depot-tools-dir={work / 'depot_tools'}",
        f"--branch={branch}",
        f"--checkout={commit}",
        "--minimal-distrib-only",
        "--no-debug-build",
        "--no-distrib-docs",
        "--no-distrib-symbols",
        "--no-chromium-history",
        "--arm64-build" if args.arch == "arm64" else "--x64-build",
    ]
    print(f"[cef_codecs] GN_DEFINES={env['GN_DEFINES']}")
    print("[cef_codecs] " + " ".join(cmd))
    if args.dry_run:
        # automate-git.py's own --dry-run needs an existing checkout, so stop
        # here after validating the version, branch and download.
        print("[cef_codecs] Dry run: not building.")
        return 0
    subprocess.run(cmd, env=env, check=True)

    distrib = work / "chromium_git" / "chromium" / "src" / "cef" / "binary_distrib"
    candidates = sorted(
        glob.glob(str(distrib / f"cef_binary_*_{plat}_minimal.tar.bz2")),
        key=os.path.getmtime,
    )
    if not candidates:
        raise SystemExit(f"No {plat} minimal distribution found in {distrib}")
    built = Path(candidates[-1])
    if cef_version not in built.name:
        raise SystemExit(f"Built {built.name}, expected version {cef_version}")

    final = out / built.name.replace("_minimal.tar.bz2", "_minimal_codecs.tar.bz2")
    shutil.copy2(built, final)
    digest = sha1_of(final)
    file_url = f"{args.base_url.rstrip('/')}/{final.name}" if args.base_url else final.as_uri()
    snippet = out / f"better_chromium_cef.{plat}.env"
    snippet.write_text(
        "# CEF built with proprietary codecs (tool/cef_codecs/build_cef_codecs.py)\n"
        f"CEF_URL_{plat}={file_url}\n"
        f"CEF_SHA1_{plat}={digest}\n"
    )
    print(f"[cef_codecs] Done: {final}")
    print(f"[cef_codecs] SHA-1 {digest}")
    print(f"[cef_codecs] Add these lines to your app's "
          f"{'macos' if plat.startswith('macos') else 'windows'}/better_chromium_cef.env:\n")
    print(snippet.read_text())
    return 0


if __name__ == "__main__":
    sys.exit(main())
