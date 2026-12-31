#!/bin/sh
# SPDX-License-Identifier: GPL-2.0-or-later
#
# Turn the unsigned arm64 Kernarium.app into a TrollStore-installable IPA:
# inject the embedded Alpine root filesystem, fakesign every Mach-O with ldid
# (the application binary with the entitlements TrollStore preserves), and
# zip Payload/Kernarium.app. No Apple signing identity or provisioning profile
# is used anywhere.
set -eu

usage() {
	cat <<'USAGE'
usage: package-ipa.sh --app PATH --alpine PATH --ldid PATH --entitlements PATH --output PATH
USAGE
}

APP=
ALPINE=
LDID=
ENTITLEMENTS=
OUTPUT=
while [ "$#" -gt 0 ]; do
	case "$1" in
	--app)
		APP=$2
		shift 2
		;;
	--alpine)
		ALPINE=$2
		shift 2
		;;
	--ldid)
		LDID=$2
		shift 2
		;;
	--entitlements)
		ENTITLEMENTS=$2
		shift 2
		;;
	--output)
		OUTPUT=$2
		shift 2
		;;
	-h | --help)
		usage
		exit 0
		;;
	*)
		printf '%s\n' "package-ipa.sh: unknown argument: $1" >&2
		usage >&2
		exit 2
		;;
	esac
done
if [ -z "$APP" ] || [ ! -d "$APP" ]; then
	printf '%s\n' "package-ipa.sh: --app is not a directory" >&2
	exit 1
fi
if [ -z "$ALPINE" ] || [ ! -f "$ALPINE" ]; then
	printf '%s\n' "package-ipa.sh: --alpine is missing" >&2
	exit 1
fi
if [ -z "$LDID" ] || [ ! -x "$LDID" ]; then
	printf '%s\n' "package-ipa.sh: --ldid is not executable" >&2
	exit 1
fi
if [ -z "$ENTITLEMENTS" ] || [ ! -f "$ENTITLEMENTS" ]; then
	printf '%s\n' "package-ipa.sh: --entitlements is missing" >&2
	exit 1
fi
if [ -z "$OUTPUT" ]; then
	printf '%s\n' "package-ipa.sh: --output is required" >&2
	exit 1
fi

APP_NAME=${APP##*/}
[ "$APP_NAME" = "Kernarium.app" ] || {
	printf '%s\n' "package-ipa.sh: expected Kernarium.app, got $APP_NAME" >&2
	exit 1
}

# The application looks for alpine-arm64.erofs at its bundle root.
cp -f "$ALPINE" "$APP/alpine-arm64.erofs"

STAGE=$(mktemp -d "${TMPDIR:-/tmp}/kernarium-ipa.XXXXXX")
LIST="$STAGE/macho.txt"
cleanup() {
	rm -rf "$STAGE"
}
trap cleanup EXIT HUP INT TERM

# Fakesign every Mach-O in the bundle. The main executable carries the
# TrollStore-preserved entitlements; frameworks and dylibs are fakesigned
# without entitlements so their signatures match their identifiers.
find "$APP" -type f -print >"$LIST"
signed=0
while IFS= read -r candidate; do
	if file -b "$candidate" | grep -q "Mach-O"; then
		case "$candidate" in
		"$APP/Kernarium")
			"$LDID" -S"$ENTITLEMENTS" "$candidate"
			;;
		*)
			"$LDID" -S "$candidate"
			;;
		esac
		signed=$((signed + 1))
	fi
done <"$LIST"
printf '%s\n' "fakesigned $signed Mach-O files"

OUTPUT_DIR=${OUTPUT%/*}
[ "$OUTPUT_DIR" != "$OUTPUT" ] || OUTPUT_DIR=.
mkdir -p "$OUTPUT_DIR"
# shellcheck disable=SC1007 # Match the repository's CDPATH audit.
OUTPUT_DIR=$(CDPATH= cd "$OUTPUT_DIR" && pwd -P)
OUTPUT="$OUTPUT_DIR/${OUTPUT##*/}"
mkdir -p "$STAGE/Payload"
cp -R "$APP" "$STAGE/Payload/"
rm -f "$OUTPUT"
# shellcheck disable=SC1007 # Match the repository's CDPATH audit.
(CDPATH= cd "$STAGE" && zip -qry "$OUTPUT" Payload)
printf '%s\n' "wrote $OUTPUT"
