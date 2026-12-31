# Unsigned arm64 IPA

This directory builds the unsigned arm64 Kernarium IPA for TrollStore and
other sideloaders, with `MinimumOSVersion` 15.0. The workflow is
[`.github/workflows/build-ipa.yml`](../.github/workflows/build-ipa.yml); no
Apple signing identity or provisioning profile is used anywhere.

The application and its device frameworks target iOS 15.0 on arm64. Code that
uses newer system APIs (Liquid Glass, pointer lock, Observation, the iOS 16
clocks, Metal 4 device probing) is guarded so the bundle can load on iOS 15;
the guest's hardware GPU path still needs Metal 4 on iOS 26, so iOS 15 devices
can install and run the application but not use the Metal 4 graphics stack.

## What the workflow builds

| Job | Runner | Output |
| --- | --- | --- |
| `rootfs` | `ubuntu-24.04` | `alpine-arm64.erofs`, `uml-boot-base-aarch64.cpio.gz` |
| `ipa` | `macos-15` (arm64, Xcode 26.3) | `Kernarium-unsigned-arm64.ipa` |

The `ipa` job selects `/Applications/Xcode_26.3.app` explicitly because the
`macos-15` image defaults to Xcode 16.4 while shipping Xcode 26.3 with the
iPhoneOS26.2 SDK. `macos-15` is used instead of `macos-26` because GitHub's
newer macOS arm64 pool can fail to acquire a hosted runner under capacity
pressure. When the `ipa` job is cancelled before any step runs, the
`retry-on-capacity` job automatically re-runs it (up to two extra attempts);
real build failures are not retried. If GitHub's macOS arm64 capacity stays
exhausted, use the `runner_label` input of a manual run to target a self-hosted
arm64 macOS runner (the selected Xcode must ship the iOS 26 SDK), or wait and
re-run the workflow once GitHub's arm64 pool recovers.

The `rootfs` job builds what the upstream project does not publish:

- `build-alpine-rootfs.sh` pins Alpine Linux 3.24 (minirootfs and
  apk-tools-static), unpacks the arm64 packages with `apk.static --root` and
  formats a plain EROFS image. Run it as root: the image keeps root-owned files
  and Alpine's execute-only `bbsuid`.
- `build-boot-base.py` builds the aarch64 boot base archive from Alpine's
  static BusyBox and the pinned e2fsprogs tarball, then writes its descriptor;
  `tools/rootfs/boot-ramdisk/verify_base.py` checks the archive.

The `ipa` job prepares the pinned dependency sources, builds the kernel host
tools and the iOS network and GPU dependency prefixes, then:

1. builds the arm64 Linux kernel on a case-sensitive APFS volume (the source
   is written to a sparse image mounted below `/Volumes`, because the replay
   branch needs a case-sensitive filesystem) and publishes the kernel artifact
   with `publish-artifact.py`;
2. fetches the Android kernel and the AOT artifact from the `andarium-1.4`
   release named by the checked-in descriptors;
3. records the built boot base and Linux kernel in their accepted descriptors
   with `accept-artifacts.py`, which commits both files: the packaging script
   refuses a kernel or boot base that differs from the accepted descriptor, and
   a kernel replay commit's release string changes on every build;
4. packages the device frameworks from that commit
   (`Kernarium/scripts/package-ios-frameworks.sh --sdk device`);
5. builds `Kernarium.app` unsigned with `xcodebuild`, checks the product with
   `scripts/check-no-fexcore.py`, `check-no-x86-engine.py`,
   `check-no-aot-diagnostics.py` and `check-embedded-artifacts.py`;
6. packs the IPA with `package-ipa.sh`.

## Packaging

`package-ipa.sh` copies `alpine-arm64.erofs` to the bundle root, fakesigns every
Mach-O with `ldid` (the main executable with `TrollStore.entitlements`, so
TrollStore keeps the extended-address-space and memory-limit entitlements), and
zips `Payload/Kernarium.app`. The application installs the bundled image into
Documents on launch; `Kernarium/README.md` describes the guest storage.

`accept-artifacts.py` and `build-boot-base.py` also run outside the workflow.
Both are Python 3 with no third-party modules, and `build-alpine-rootfs.sh`
needs `erofs-utils`; the boot base needs `gcc-aarch64-linux-gnu`,
`binutils-aarch64-linux-gnu` and `libc6-dev-arm64-cross`.

`package-ipa.sh` itself is POSIX shell plus `file`, `zip` and `ldid`; it also
runs on Linux against an already-built `Kernarium.app` when `ldid` is built
there from the Procursus source. Compiling the application and its device
frameworks still needs macOS: the build calls `xcrun`, `xcodebuild`, `codesign`,
`dsymutil`, `plutil`, `install_name_tool` and Apple's Metal compiler, and Swift
imports of the iOS 26 SDK require the exact Apple Swift 6.2 compiler shipped in
Xcode 26. A downloaded `iPhoneOS26.0.sdk` alone is not enough to replace those
host tools.

## Triggers

The workflow runs on `workflow_dispatch`, on pushes to `main`, and on `v*` tags.
Every run uploads the IPA as an artifact kept for 30 days and publishes it to
GitHub Releases: tag builds use the tag as the release name, while branch and
manual builds replace the `unsigned-ipa` release asset.
