#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""Build the aarch64 guest boot base archive for the unsigned IPA workflow.

The archive follows tools/rootfs/boot-ramdisk/README.md: a single gzip member
holding a newc cpio archive with static BusyBox (from Alpine's busybox-static
package) and static e2fsprogs tools (built from the pinned upstream tarball
with an aarch64 cross compiler), plus the fail-loud stub /init. Every entry,
mode, owner and device number matches tools/rootfs/boot-ramdisk/verify_base.py.
"""

from __future__ import annotations

import argparse
import gzip
import hashlib
import os
import shutil
import struct
import subprocess
import sys
import tarfile
import urllib.request
from pathlib import Path

ALPINE_BRANCH = "v3.24"
BUSYBOX_STATIC_PACKAGE = "busybox-static-1.37.0-r35"
BUSYBOX_STATIC_URL = (
    f"https://dl-cdn.alpinelinux.org/alpine/{ALPINE_BRANCH}/main/aarch64/"
    f"{BUSYBOX_STATIC_PACKAGE}.apk"
)
BUSYBOX_STATIC_SHA256 = "dccb891593802ade9f50584c5f88f1e7f3899e34bb13b4c5d9c56ee37441b0f8"

E2FSPROGS_VERSION = "1.47.4"
E2FSPROGS_URL = (
    "https://mirrors.edge.kernel.org/pub/linux/kernel/people/tytso/e2fsprogs/"
    f"v{E2FSPROGS_VERSION}/e2fsprogs-{E2FSPROGS_VERSION}.tar.gz"
)
E2FSPROGS_SHA256 = "da274408bebbfd13a5a2fc3cfc66e3ffff17c48534673aa67f88d49b99123b96"

INIT_SCRIPT = b"""#!/bin/sh
# SPDX-License-Identifier: GPL-2.0-or-later
# The base archive never boots a guest by itself. Every launcher appends a
# per-run archive whose /init replaces this file, so reaching it means that
# archive is missing or could not be unpacked. Stop here, loudly, rather than
# guess at a root device: exiting PID 1 panics the kernel.
echo "UML_BOOT_BASE_ERROR:no per-run /init followed the base archive"
exit 1
"""

PASSWD = b"root:x:0:0:root:/root:/bin/sh\n"
SHADOW = b"root::0:0:99999:7:::\n"

DIRECTORY = 0o040000
REGULAR = 0o100000
SYMLINK = 0o120000
CHARACTER = 0o020000

DIRS = {
    ".": DIRECTORY | 0o700,
    "bin": DIRECTORY | 0o755,
    "dev": DIRECTORY | 0o755,
    "etc": DIRECTORY | 0o755,
    "etc/network": DIRECTORY | 0o777,
    "etc/network/if-down.d": DIRECTORY | 0o755,
    "etc/network/if-post-down.d": DIRECTORY | 0o755,
    "etc/network/if-pre-up.d": DIRECTORY | 0o755,
    "etc/network/if-up.d": DIRECTORY | 0o755,
    "newroot": DIRECTORY | 0o755,
    "proc": DIRECTORY | 0o755,
    "root": DIRECTORY | 0o700,
    "sbin": DIRECTORY | 0o755,
    "sys": DIRECTORY | 0o755,
    "tmp": DIRECTORY | 0o1777,
    "var": DIRECTORY | 0o777,
    "var/www": DIRECTORY | 0o755,
}

LINKS = {
    "bin/[": "busybox",
    "bin/cp": "busybox",
    "bin/echo": "busybox",
    "bin/mkdir": "busybox",
    "bin/mount": "busybox",
    "bin/printf": "busybox",
    "bin/sh": "busybox",
    "bin/sleep": "busybox",
    "bin/sync": "busybox",
    "bin/umount": "busybox",
    "etc/mtab": "../proc/mounts",
    "sbin/blkid": "../bin/busybox",
    "sbin/mkfs.ext4": "mke2fs",
    "sbin/switch_root": "../bin/busybox",
}

PROGRAMS = ("dumpe2fs", "e2fsck", "mke2fs", "resize2fs")


def fail(message: str) -> None:
    print(f"build-boot-base: {message}", file=sys.stderr)
    raise SystemExit(1)


def download(url: str, path: Path, expected: str) -> None:
    if not path.exists():
        print(f"fetching {url}", flush=True)
        part = path.with_suffix(path.suffix + ".part")
        with urllib.request.urlopen(url, timeout=120) as response, open(part, "wb") as stream:
            shutil.copyfileobj(response, stream)
        part.rename(path)
    if expected:
        digest = hashlib.sha256(path.read_bytes()).hexdigest()
        if digest != expected:
            fail(f"SHA-256 mismatch for {path}: {digest}, expected {expected}")


def run(*command: str, cwd: Path | None = None) -> None:
    print("+", " ".join(command), flush=True)
    subprocess.run(command, cwd=cwd, check=True)


def build_e2fsprogs(work: Path) -> dict[str, bytes]:
    source = work / f"e2fsprogs-{E2FSPROGS_VERSION}"
    if not (source / "configure").exists():
        with tarfile.open(work / f"e2fsprogs-{E2FSPROGS_VERSION}.tar.gz") as archive:
            archive.extractall(work)
    build = work / "e2fsprogs-build"
    if not (build / "misc" / "mke2fs").exists():
        shutil.rmtree(build, ignore_errors=True)
        build.mkdir(parents=True)
        run(
            str(source / "configure"),
            "--host=aarch64-linux-gnu",
            "--disable-nls",
            "--disable-elf-shlibs",
            "--disable-uuidd",
            "--disable-fsck",
            "--disable-e2initrd-helper",
            "--enable-libuuid",
            "--enable-libblkid",
            "--enable-shared=no",
            "CFLAGS=-O2",
            "LDFLAGS=-static -Wl,--build-id=none",
            cwd=build,
        )
        run("make", "-j", str(os.cpu_count() or 2), cwd=build)
    produced = {
        "dumpe2fs": build / "misc" / "dumpe2fs",
        "e2fsck": build / "e2fsck" / "e2fsck",
        "mke2fs": build / "misc" / "mke2fs",
        "resize2fs": build / "resize" / "resize2fs",
    }
    stripped = work / "stripped"
    stripped.mkdir(exist_ok=True)
    result = {}
    for name, path in produced.items():
        target = stripped / name
        shutil.copy2(path, target)
        run("aarch64-linux-gnu-strip", "--strip-all", str(target))
        result[name] = target.read_bytes()
    return result


def build_busybox(work: Path) -> bytes:
    package = work / f"{BUSYBOX_STATIC_PACKAGE}.apk"
    download(BUSYBOX_STATIC_URL, package, BUSYBOX_STATIC_SHA256)
    extract = work / "busybox-static"
    shutil.rmtree(extract, ignore_errors=True)
    extract.mkdir()
    with tarfile.open(package, "r:gz") as archive:
        archive.extractall(extract)
    binary = extract / "bin" / "busybox.static"
    if not binary.is_file():
        fail(f"busybox.static is missing from {package}")
    return binary.read_bytes()


def newc_entry(
    name: str,
    mode: int,
    uid: int,
    gid: int,
    nlink: int,
    rdev: tuple[int, int],
    contents: bytes,
    inode: int,
) -> bytes:
    encoded = name.encode() + b"\0"
    header = struct.pack(
        "<6s" + "8s" * 13,
        b"070701",
        f"{inode:08x}".encode(),
        f"{mode:08x}".encode(),
        f"{uid:08x}".encode(),
        f"{gid:08x}".encode(),
        f"{nlink:08x}".encode(),
        b"00000000",
        f"{len(contents):08x}".encode(),
        b"00000000",
        b"00000000",
        f"{rdev[0]:08x}".encode(),
        f"{rdev[1]:08x}".encode(),
        f"{len(encoded):08x}".encode(),
        b"00000000",
    )
    blob = header + encoded
    blob += b"\0" * ((-len(blob)) % 4)
    blob += contents
    blob += b"\0" * ((-len(contents)) % 4)
    return blob


def build_archive(busybox: bytes, programs: dict[str, bytes]) -> bytes:
    entries: list[tuple[str, int, int, int, int, tuple[int, int], bytes]] = []
    for name, mode in DIRS.items():
        owner = 33 if name == "var/www" else 0
        nlink = 1 if name == "." else 2
        entries.append((name, mode, owner, owner, nlink, (0, 0), b""))
    entries.append(("dev/console", CHARACTER | 0o622, 0, 0, 1, (5, 1), b""))
    entries.append(("etc/passwd", REGULAR | 0o644, 0, 0, 1, (0, 0), PASSWD))
    entries.append(("etc/shadow", REGULAR | 0o600, 0, 0, 1, (0, 0), SHADOW))
    entries.append(("init", REGULAR | 0o755, 0, 0, 1, (0, 0), INIT_SCRIPT))
    entries.append(("usr", REGULAR | 0o644, 0, 0, 1, (0, 0), b""))
    entries.append(("bin/busybox", REGULAR | 0o4755, 0, 0, 1, (0, 0), busybox))
    for name in PROGRAMS:
        entries.append((f"sbin/{name}", REGULAR | 0o755, 0, 0, 1, (0, 0), programs[name]))
    for name, target in LINKS.items():
        entries.append((name, SYMLINK | 0o777, 0, 0, 1, (0, 0), target.encode()))
    out = bytearray()
    for inode, (name, mode, uid, gid, nlink, rdev, contents) in enumerate(entries, start=1):
        out += newc_entry(name, mode, uid, gid, nlink, rdev, contents, inode)
    out += newc_entry("TRAILER!!!", 0, 0, 0, 1, (0, 0), b"", 0)
    return bytes(out)


def write_descriptor(path: Path, release: str, archive: Path) -> None:
    data = archive.read_bytes()
    path.write_text(
        "# SPDX-License-Identifier: GPL-2.0-or-later\n"
        "UML_BOOT_BASE_SCHEMA=1\n"
        f"UML_BOOT_BASE_RELEASE='{release}'\n"
        "UML_BOOT_BASE_FILE='uml-boot-base-aarch64.cpio.gz'\n"
        "UML_BOOT_BASE_ARCHITECTURE='aarch64'\n"
        f"UML_BOOT_BASE_SIZE={len(data)}\n"
        f"UML_BOOT_BASE_SHA256='{hashlib.sha256(data).hexdigest()}'\n",
        encoding="utf-8",
    )


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--work", type=Path, default=Path(".build/boot-base-work"))
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--descriptor", type=Path, help="rewrite accepted-aarch64.env")
    parser.add_argument("--release", default="ci-alpine-arm64-r1")
    args = parser.parse_args()

    work = args.work.resolve()
    work.mkdir(parents=True, exist_ok=True)
    download(E2FSPROGS_URL, work / f"e2fsprogs-{E2FSPROGS_VERSION}.tar.gz", E2FSPROGS_SHA256)
    busybox = build_busybox(work)
    programs = build_e2fsprogs(work)
    archive = build_archive(busybox, programs)
    args.output.parent.mkdir(parents=True, exist_ok=True)
    with open(args.output, "wb") as raw:
        with gzip.GzipFile(fileobj=raw, mode="wb", mtime=0, compresslevel=9) as stream:
            stream.write(archive)
    print(
        f"built {args.output}: {args.output.stat().st_size} bytes, "
        f"sha256 {hashlib.sha256(args.output.read_bytes()).hexdigest()}",
        flush=True,
    )
    if args.descriptor:
        write_descriptor(args.descriptor, args.release, args.output)


if __name__ == "__main__":
    main()
