#!/bin/sh
# SPDX-License-Identifier: GPL-2.0-or-later
#
# Build the Alpine Linux arm64 root filesystem image embedded in the unsigned
# IPA. The image is a plain EROFS filesystem: Kernarium's Linux runtime mounts
# it read-only as ubd0 beneath a disposable overlay, exactly like its desktop
# images, and switches root into Alpine's OpenRC init.
#
# The Alpine release, minirootfs tarball and apk-tools-static are pinned here;
# nothing else is fetched. Run on any x86_64 or arm64 Linux host with root
# privileges (apk.static --root unpacks arm64 packages without chroot).
set -eu

# shellcheck disable=SC1007 # Match the repository's CDPATH audit.
ROOT_DIR=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
OUTPUT=${1:-"$ROOT_DIR/.build/alpine/alpine-arm64.erofs"}
WORK=${ALPINE_ROOTFS_WORK:-"$ROOT_DIR/.build/alpine/work"}

ALPINE_BRANCH=v3.24
ALPINE_VERSION=3.24.4
ALPINE_MINIROOTFS="alpine-minirootfs-$ALPINE_VERSION-aarch64.tar.gz"
ALPINE_MINIROOTFS_URL="https://dl-cdn.alpinelinux.org/alpine/$ALPINE_BRANCH/releases/aarch64/$ALPINE_MINIROOTFS"
ALPINE_MINIROOTFS_SHA256=4b14c18f7e90a063b61462ea1462a5732c154bf6adad594974fe6487cd98a8de
APK_TOOLS_STATIC="apk-tools-static-3.0.15-r0.apk"
APK_TOOLS_STATIC_URL="https://dl-cdn.alpinelinux.org/alpine/$ALPINE_BRANCH/main/x86_64/$APK_TOOLS_STATIC"
APK_TOOLS_STATIC_SHA256=faa51811a01dac892d233192b8e11c56795f93aa97ddf1f7642e93146e358e99

fail() {
	printf '%s\n' "build-alpine-rootfs.sh: $*" >&2
	exit 1
}

command -v mkfs.erofs >/dev/null 2>&1 || fail "mkfs.erofs (erofs-utils) is required"
command -v tar >/dev/null 2>&1 || fail "tar is required"
command -v sha256sum >/dev/null 2>&1 || fail "sha256sum is required"

mkdir -p -- "$WORK" "$(dirname -- "$OUTPUT")"
# shellcheck disable=SC1007 # Match the repository's CDPATH audit.
WORK=$(CDPATH= cd -- "$WORK" && pwd -P)

fetch() {
	url=$1
	file=$2
	expected=$3
	if [ ! -f "$file" ]; then
		curl -fsSL --retry 5 --retry-delay 2 -o "$file.part" "$url" ||
			fail "cannot download $url"
		mv -- "$file.part" "$file"
	fi
	if [ -n "$expected" ]; then
		actual=$(sha256sum "$file" | awk '{print $1}')
		[ "$actual" = "$expected" ] ||
			fail "SHA-256 mismatch for $file: $actual, expected $expected"
	fi
}

MINIROOTFS="$WORK/$ALPINE_MINIROOTFS"
fetch "$ALPINE_MINIROOTFS_URL" "$MINIROOTFS" "$ALPINE_MINIROOTFS_SHA256"
APK_PACKAGE="$WORK/$APK_TOOLS_STATIC"
fetch "$APK_TOOLS_STATIC_URL" "$APK_PACKAGE" "$APK_TOOLS_STATIC_SHA256"

APK_DIR="$WORK/apk-tools-static"
if [ ! -x "$APK_DIR/sbin/apk.static" ]; then
	rm -rf -- "$APK_DIR"
	mkdir -p -- "$APK_DIR"
	tar -xzf "$APK_PACKAGE" -C "$APK_DIR"
fi
APK="$APK_DIR/sbin/apk.static"
[ -x "$APK" ] || fail "apk.static is missing from $APK_PACKAGE"

ROOTFS="$WORK/rootfs"
rm -rf -- "$ROOTFS"
mkdir -p -- "$ROOTFS"
tar --numeric-owner -xzf "$MINIROOTFS" -C "$ROOTFS"

cat >"$ROOTFS/etc/apk/repositories" <<REPOS
https://dl-cdn.alpinelinux.org/alpine/$ALPINE_BRANCH/main
https://dl-cdn.alpinelinux.org/alpine/$ALPINE_BRANCH/community
REPOS

"$APK" --root "$ROOTFS" --arch aarch64 --no-scripts --no-cache --allow-untrusted \
	add alpine-base ifupdown-ng mdevd mdevd-openrc ca-certificates \
	>/dev/null

# OpenRC run levels. The kernel and Kernarium's boot ramdisk already mount
# devtmpfs, proc and sysfs before switch_root; the OpenRC scripts are no-ops
# then and keep the service graph consistent.
for level_service in \
	"devfs sysinit" "procfs sysinit" "sysfs sysinit" "mdevd sysinit" \
	"mdevd-init sysinit" "hostname boot" "bootmisc boot" \
	"networking boot" "local default" "killprocs shutdown"; do
	service=${level_service%% *}
	level=${level_service#* }
	script="$ROOTFS/etc/init.d/$service"
	[ -x "$script" ] || continue
	mkdir -p -- "$ROOTFS/etc/runlevels/$level"
	ln -sf "/etc/init.d/$service" "$ROOTFS/etc/runlevels/$level/$service"
done

# The console. ttyS0 is the serial console Kernarium mirrors into its terminal
# view; tty1 is the framebuffer console. Both give root a shell without a
# password, which is the whole point of a test guest.
cat >"$ROOTFS/sbin/autologin-root" <<'AUTOLOGIN'
#!/bin/sh
exec /bin/login -f root
AUTOLOGIN
chmod 0755 "$ROOTFS/sbin/autologin-root"

cat >"$ROOTFS/etc/inittab" <<'INITTAB'
# /etc/inittab - Kernarium Alpine test guest
::sysinit:/sbin/openrc sysinit
::sysinit:/sbin/openrc boot
::wait:/sbin/openrc default

# Framebuffer console (virtio-gpu) and the serial console Kernarium shows.
tty1::respawn:/sbin/getty 38400 tty1
ttyS0::respawn:/sbin/getty -n -l /sbin/autologin-root 115200 ttyS0 vt100

::ctrlaltdel:/sbin/reboot
::shutdown:/sbin/openrc shutdown
INITTAB

cat >"$ROOTFS/etc/network/interfaces" <<'INTERFACES'
auto lo
iface lo inet loopback

auto eth0
iface eth0 inet dhcp
INTERFACES

printf '%s\n' alpine >"$ROOTFS/etc/hostname"
cat >"$ROOTFS/etc/fstab" <<'FSTAB'
# The root filesystem is an overlay prepared by Kernarium's boot ramdisk.
proc /proc proc defaults 0 0
sysfs /sys sysfs defaults 0 0
devpts /dev/pts devpts defaults 0 0
tmpfs /tmp tmpfs defaults 0 0
FSTAB

cat >"$ROOTFS/etc/modules" <<'MODULES'
# The Kernarium kernel is monolithic; no loadable modules are needed.
MODULES

cat >"$ROOTFS/etc/motd" <<'MOTD'

Welcome to Alpine Linux (aarch64) on Kernarium.
  uname -a          kernel version
  ip addr           guest network (slirp DHCP on eth0)
  apk add ...       install packages (repositories are configured)
MOTD

# Empty root password: the serial getty logs in automatically, and a manual
# login on tty1 works too.
if [ -f "$ROOTFS/etc/shadow" ]; then
	awk -F: 'BEGIN { OFS = ":" } $1 == "root" { $2 = "" } { print }' \
		"$ROOTFS/etc/shadow" >"$ROOTFS/etc/shadow.new"
	mv -- "$ROOTFS/etc/shadow.new" "$ROOTFS/etc/shadow"
	chmod 0600 "$ROOTFS/etc/shadow"
fi

# Nothing loadable exists in the image; drop caches and runtime scratch.
rm -rf -- "$ROOTFS/var/cache/apk"/* "$ROOTFS/tmp"/* "$ROOTFS/var/tmp"/*
mkdir -p -- "$ROOTFS/tmp" "$ROOTFS/var/tmp" "$ROOTFS/root"
chmod 1777 "$ROOTFS/tmp" "$ROOTFS/var/tmp"

# A fresh machine id per boot; empty file means "generate one".
: >"$ROOTFS/etc/machine-id"

rm -f -- "$OUTPUT"
mkfs.erofs -T 0 -L alpine-arm64 "$OUTPUT" "$ROOTFS" >/dev/null
printf '%s\n' "built $OUTPUT ($(du -h -- "$OUTPUT" | cut -f1))"
