#!/bin/sh
# Build the LobbyFence release packages:
#   dist/lobbyfence-openwrt.tar.gz
#   dist/lobbyfence-freshtomato.tar.gz
#   dist/lobbyfence-asuswrt-merlin.tar.gz
#   dist/lobbyfence-ddwrt.tar.gz
#   dist/lobbyfence-unifi.tar.gz
#   dist/lobbyfence-mikrotik.tar.gz        (what LobbyFence's page on a MikroTik updates itself with)
# and for the installation on a MikroTik (mikrotik/README.md) - containers instead of packages:
#   dist/lobbyfence-mikrotik-arm64.tar, -arm.tar, -x86.tar
#   dist/lobbyfence.rsc, dist/lobbyfence-remove.rsc
#
# Each package unpacks to a folder named lobbyfence-install - not "lobbyfence",
# which is the name of the folder a running LobbyFence keeps its memory files
# in (/tmp/lobbyfence). The files in a package are the ones its installer
# copies (the FILES list in the installer), the installer itself, the
# defaults and, for the kernel modules and programs LobbyFence brings, what
# they were built from.
#
#   sh tools/build-packages.sh [output folder]      (default: dist)
#
# SPDX-License-Identifier: GPL-3.0-or-later

set -eu
cd "$(dirname "$0")/.."
OUT="${1:-dist}"
TOP=lobbyfence-install
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

# the source paths an installer copies: the first field of its FILES lines
installer_files() { # installer
	awk '/^FILES="$/ { on = 1; next } on && /^"$/ { exit } on && NF { split($0, f, ":"); print f[1] }' "$1"
}

list() { # platform -> the package's files, one per line
	echo LICENSE
	echo README.md
	case "$1" in
		openwrt)
			echo install.sh
			installer_files install.sh
			echo files/etc/config/lobbyfence;;
		freshtomato)
			echo freshtomato/install.sh
			installer_files freshtomato/install.sh
			echo freshtomato/lobbyfence.conf
			echo freshtomato/modules/build-netem.sh
			for d in freshtomato/modules/*/; do
				[ -f "$d/sch_netem.ko" ] || continue
				echo "${d}sch_netem.ko"
			done;;
		asuswrt-merlin)
			echo asuswrt-merlin/install.sh
			installer_files asuswrt-merlin/install.sh
			echo asuswrt-merlin/shell-test.sh
			echo freshtomato/lobbyfence.conf
			echo asuswrt-merlin/lagd/lf-lagd.c
			echo asuswrt-merlin/lagd/build.sh
			echo asuswrt-merlin/netem/README.md
			echo asuswrt-merlin/netem/dwarf_layouts.py
			echo asuswrt-merlin/netem/kernel_options.py
			for d in asuswrt-merlin/netem/*/; do
				[ -f "$d/sch_netem.ko" ] || continue
				echo "${d}sch_netem.ko"
				echo "${d}SHA256SUMS"
				echo "${d}kernel-config.gz"
				echo "${d}kernel-options.gz"
			done;;
		ddwrt)
			echo ddwrt/install.sh
			installer_files ddwrt/install.sh
			echo freshtomato/lobbyfence.conf
			# (lf-lagd, the lag where netem can't be used: what it is built from)
			echo asuswrt-merlin/lagd/lf-lagd.c
			echo asuswrt-merlin/lagd/build.sh
			# (lf-netem, netem where the firmware's tc can't set it up: its source)
			echo ddwrt/netem/lf-netem.c
			echo ddwrt/netem/build.sh;;
		unifi)
			echo unifi/install.sh
			installer_files unifi/install.sh
			echo freshtomato/lobbyfence.conf
			# (lf-lagd, the lag - UniFi OS has no netem: what it is built from)
			echo asuswrt-merlin/lagd/lf-lagd.c
			echo asuswrt-merlin/lagd/build.sh;;
		mikrotik)
			echo mikrotik/install.sh
			installer_files mikrotik/install.sh
			# (lf-ros, the link to RouterOS, for each kind of processor, and what it is built from)
			for a in arm64 arm amd64; do echo "mikrotik/bin/lf-ros-$a"; done
			echo mikrotik/lf-ros.c
			echo mikrotik/base/build.sh
			echo mikrotik/base/sync-arm.S;;
	esac
}

mkdir -p "$OUT"
for p in openwrt freshtomato asuswrt-merlin ddwrt unifi mikrotik; do
	rm -rf "$WORK/$TOP"
	mkdir -p "$WORK/$TOP"
	list "$p" | LC_ALL=C sort -u > "$WORK/$p.list"
	while read -r f; do
		[ -f "$f" ] || { echo "$p: $f is missing" >&2; exit 1; }
		mkdir -p "$WORK/$TOP/$(dirname "$f")"
		cp -p "$f" "$WORK/$TOP/$f"
	done < "$WORK/$p.list"
	# the same file modes for everyone: scripts and programs executable, the rest not
	find "$WORK/$TOP" -type d -exec chmod 755 {} +
	find "$WORK/$TOP" -type f -exec chmod 644 {} +
	for x in install.sh freshtomato/install.sh asuswrt-merlin/install.sh ddwrt/install.sh unifi/install.sh unifi/lobbyfence \
		files/usr/sbin/lobbyfence files/etc/init.d/lobbyfence freshtomato/lobbyfence asuswrt-merlin/lobbyfence \
		ddwrt/lobbyfence ddwrt/mypage.sh freshtomato/www/lobbyfence.cgi ddwrt/www/cgi-bin/lobbyfence.cgi \
		asuswrt-merlin/bin/lf-lagd freshtomato/modules/build-netem.sh asuswrt-merlin/lagd/build.sh \
		ddwrt/bin/lf-netem ddwrt/netem/build.sh mikrotik/install.sh mikrotik/lobbyfence mikrotik/init mikrotik/www/cgi-bin/lobbyfence.cgi \
		mikrotik/bin/lf-ros-arm64 mikrotik/bin/lf-ros-arm mikrotik/bin/lf-ros-amd64 mikrotik/base/build.sh; do
		[ ! -f "$WORK/$TOP/$x" ] || chmod 755 "$WORK/$TOP/$x"
	done
	( cd "$WORK" && LC_ALL=C tar -cf - --owner=0 --group=0 --numeric-owner --mtime=@0 --sort=name "$TOP" ) | gzip -9n > "$OUT/lobbyfence-$p.tar.gz"
	# what came out: every file of the list, nothing else
	n="$(tar -tzf "$OUT/lobbyfence-$p.tar.gz" | grep -v '/$' | wc -l)"
	[ "$n" -eq "$(wc -l < "$WORK/$p.list")" ] || { echo "$p: $n files in the package, $(wc -l < "$WORK/$p.list") expected" >&2; exit 1; }
	printf '%-44s %4s files %8s bytes\n' "$OUT/lobbyfence-$p.tar.gz" "$n" "$(wc -c < "$OUT/lobbyfence-$p.tar.gz")"
done
# the MikroTik's containers, and the scripts that put them on the router
SOURCE_DATE_EPOCH="${SOURCE_DATE_EPOCH:-$(git log -1 --format=%ct 2>/dev/null || date +%s)}"
export SOURCE_DATE_EPOCH
for a in arm64 arm x86; do
	b="$a"; [ "$a" = x86 ] && b=amd64
	python3 tools/build-mikrotik.py mikrotik/base "$b" "$OUT/lobbyfence-mikrotik-$a.tar"
done
# (the installer downloads the container of the release it belongs to)
V="$(sed -n 's/^LF_VERSION="\([0-9.]*\)".*/\1/p' files/usr/sbin/lobbyfence)"
sed "s#^\(:local from \".*/releases\)/latest/download/\"\$#\1/download/v$V/\"#" mikrotik/lobbyfence.rsc > "$OUT/lobbyfence.rsc"
grep -q "^:local from \".*/releases/download/v[0-9][0-9.]*/\"\$" "$OUT/lobbyfence.rsc" || { echo "lobbyfence.rsc: the release's address is not in it" >&2; exit 1; }
cp mikrotik/lobbyfence-remove.rsc "$OUT/"
( cd "$OUT" && sha256sum lobbyfence-*.tar.gz lobbyfence-mikrotik-*.tar lobbyfence*.rsc > SHA256SUMS )
echo "checksums: $OUT/SHA256SUMS"
