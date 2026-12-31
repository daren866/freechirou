#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""Record the CI-built boot base and Linux kernel in their accepted descriptors.

A kernel replay commit carries the real replay time, so the kernel release
string (6.18.67-g<commit>) differs on every build. The runtime packaging script
refuses a kernel bundle that differs from kernel/mainline-6.18/artifacts/
accepted-4k.env, and the boot base must match tools/rootfs/boot-ramdisk/
accepted-aarch64.env, so the workflow commits both descriptors before it
packages the runtimes.
"""

from __future__ import annotations

import argparse
import hashlib
import json
import re
import subprocess
import sys
from pathlib import Path


def fail(message: str) -> None:
    print(f"accept-artifacts: {message}", file=sys.stderr)
    raise SystemExit(1)


def replace_assignment(path: Path, key: str, value: str) -> bool:
    text = path.read_text(encoding="utf-8")
    pattern = re.compile(rf"^{re.escape(key)}=.*$", re.MULTILINE)
    if pattern.search(text) is None:
        fail(f"{path} has no {key} assignment")
    updated = pattern.sub(f"{key}='{value}'", text, count=1)
    if updated != text:
        path.write_text(updated, encoding="utf-8")
        return True
    return False


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--boot-base", type=Path, required=True)
    parser.add_argument("--boot-base-release", default="ci-alpine-arm64-r1")
    parser.add_argument("--kernel-artifact", type=Path, required=True)
    parser.add_argument(
        "--boot-descriptor",
        type=Path,
        default=Path("tools/rootfs/boot-ramdisk/accepted-aarch64.env"),
    )
    parser.add_argument(
        "--kernel-descriptor",
        type=Path,
        default=Path("kernel/mainline-6.18/artifacts/accepted-4k.env"),
    )
    parser.add_argument("--no-commit", action="store_true")
    args = parser.parse_args()

    archive = args.boot_base.read_bytes()
    changed = []
    changed.append(
        replace_assignment(args.boot_descriptor, "UML_BOOT_BASE_RELEASE", args.boot_base_release)
    )
    changed.append(
        replace_assignment(args.boot_descriptor, "UML_BOOT_BASE_SIZE", str(len(archive)))
    )
    changed.append(
        replace_assignment(
            args.boot_descriptor, "UML_BOOT_BASE_SHA256", hashlib.sha256(archive).hexdigest()
        )
    )

    manifest_path = args.kernel_artifact / "kernel-artifact.json"
    if not manifest_path.is_file():
        fail(f"kernel artifact manifest is missing: {manifest_path}")
    manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
    release = manifest["release"]
    changed.append(
        replace_assignment(args.kernel_descriptor, "UML_KERNEL_ARTIFACT_RELEASE", release)
    )
    print(f"accepted boot base {args.boot_base_release} and kernel release {release}")

    if not args.no_commit and any(changed):
        subprocess.run(
            ["git", "add", str(args.boot_descriptor), str(args.kernel_descriptor)], check=True
        )
        subprocess.run(
            [
                "git",
                "-c",
                "user.name=Kernarium CI",
                "-c",
                "user.email=kernarium-ci@users.noreply.github.com",
                "commit",
                "-m",
                "ci: accept the boot base and kernel built by this run",
            ],
            check=True,
        )


if __name__ == "__main__":
    main()
