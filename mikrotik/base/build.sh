#!/bin/bash
# The programs LobbyFence's container on a MikroTik is made of besides LobbyFence's own scripts:
# BusyBox, curl (with mbedTLS) and lighttpd, each as one static program, and lf-ros, LobbyFence's
# link to RouterOS (../lf-ros.c). What comes out is in <arch>/ next to this file and in ../bin/;
# tools/build-mikrotik.py puts the container together from them.
#
#   usage: build.sh <work folder> [arm64|amd64|arm ...]      (all three without a name)
#
# arm is for every 32-bit ARM router: built for ARMv5 without a floating point unit, because the
# hEX refresh and the hEX S (2025) take nothing else.
#
# Needs bash, git, curl, tar, xz, bzip2, patch, make, gcc, cmake, ninja, autoconf, automake,
# libtool, pkg-config, m4, llvm (llvm-nm, llvm-strip) and zig 0.17.1 (pip install ziglang==0.17.1;
# ZIG=<its program> when it lies somewhere else). Sources and checksums: see README.md.
#
# SPDX-License-Identifier: GPL-3.0-or-later
set -eu
HERE="$(cd "$(dirname "$0")" && pwd)"
W="$(mkdir -p "$1" && cd "$1" && pwd)"; shift
[ $# -gt 0 ] || set -- arm64 amd64 arm
ZIG="${ZIG:-$(python3 -c 'import os, ziglang; print(os.path.join(os.path.dirname(ziglang.__file__), "zig"))')}"
export ZIG_GLOBAL_CACHE_DIR="$W/zig-cache"
# (the same date in every build: BusyBox writes it into its version line)
export SOURCE_DATE_EPOCH=1798502400 KBUILD_BUILD_TIMESTAMP="2026-12-29 00:00:00 UTC" TZ=UTC LC_ALL=C
# (no path of the machine it is built on in the programs: the same bytes everywhere)
CF="-Os -ffunction-sections -fdata-sections -fno-sanitize=all -ffile-prefix-map=$W=."

# ---------------------------------------------------------------- sources
src() { # file url sha256
	[ -f "$W/$1" ] || curl -fsSL -o "$W/$1" "$2"
	echo "$3  $W/$1" | sha256sum -c --quiet
}
U=http://archive.ubuntu.com/ubuntu/pool/main/b/busybox
src busybox.orig.tar.bz2 "$U/busybox_1.36.1.orig.tar.bz2" b8cc24c9574d809e7279c3be349795c5d5ceb6fdf19ca709f80cde50e47de314
src busybox.debian.tar.xz "$U/busybox_1.36.1-6ubuntu3.1.debian.tar.xz" 1c7d785cf1e1d5d09ddc22fe755e14327fb3799878a5d840fc611044ff05f022
if [ ! -d "$W/busybox" ]; then
	mkdir "$W/busybox.new"
	tar -xjf "$W/busybox.orig.tar.bz2" -C "$W/busybox.new" --strip-components=1
	tar -xJf "$W/busybox.debian.tar.xz" -C "$W/busybox.new"
	( cd "$W/busybox.new" && grep -v '^#' debian/patches/series | while read -r p; do [ -z "$p" ] || patch -s -p1 < "debian/patches/$p"; done )
	mv "$W/busybox.new" "$W/busybox"
fi
repo() { # folder url tag commit
	[ -d "$W/$1" ] || git clone -q --depth 1 -b "$3" --recurse-submodules --shallow-submodules "$2" "$W/$1"
	[ "$(git -C "$W/$1" rev-parse HEAD)" = "$4" ] || { echo "$1 is not $3 ($4)" >&2; exit 1; }
}
repo mbedtls https://github.com/Mbed-TLS/mbedtls mbedtls-3.6.8 82e69999f91126589a28b70dd75b69fbcabe2711
repo curl https://github.com/curl/curl curl-8_24_0 e84766b621302deca6061aa5687a24e73bfaabbe
repo lighttpd https://github.com/lighttpd/lighttpd1.4 lighttpd-1.4.85 4852959e67ef51ea68084984400d3264b854c97d
[ -f "$W/curl/configure" ] || ( cd "$W/curl" && autoreconf -fi ) > "$W/curl-autoreconf.log" 2>&1
[ -f "$W/lighttpd/configure" ] || ( cd "$W/lighttpd" && ./autogen.sh ) > "$W/lighttpd-autogen.log" 2>&1

# ---------------------------------------------------------------- tools: zig as cc, ar, ... for each kind of processor
tools() { # arch zig-target cpu
	local t="$W/tools/$1" x
	mkdir -p "$W/tools"
	for x in ar ranlib; do printf '#!/bin/sh\nexec "%s" %s "$@"\n' "$ZIG" "$x" > "$t-$x"; done
	printf '#!/bin/sh\nexec "%s" ld.lld "$@"\n' "$ZIG" > "$t-ld"
	printf '#!/bin/sh\nexec llvm-objcopy "$@"\n' > "$t-objcopy"
	# strip <in> <out>
	printf '#!/bin/sh\nexec llvm-strip --strip-all -o "$2" "$1"\n' > "$t-strip"
	x=""
	if [ "$1" = arm ]; then
		x="$W/tools/sync-arm.o"
		"$ZIG" cc -target "$2" -mcpu=cortex_a7 -c "$HERE/sync-arm.S" -o "$x"
	fi
	cat > "$t-cc" <<X
#!/bin/bash
# (zig's linker doesn't know these options of BusyBox's makefile; arm: see sync-arm.S)
a=(); link=1
for x in "\$@"; do
	case "\$x" in
		-Wl,--warn-common|-Wl,--verbose|-Wl,-Map,*|-Wl,--sort-common*|-Wl,--sort-section*) continue;;
		-c|-S|-E|-M|-MM|-r|--version|-dumpversion|-dumpmachine) link="";;
	esac
	a+=("\$x")
done
[ -z "\$link" ] || a+=($x)
exec "$ZIG" cc -target $2 -mcpu=$3 "\${a[@]}"
X
	chmod 755 "$t"-*
}

# ---------------------------------------------------------------- the programs
busybox() { # arch
	local o="$W/b/$1/busybox" t="$W/tools/$1" x
	mkdir -p "$o"; cp -a "$W/busybox/." "$o/"; cd "$o"
	make allnoconfig > /dev/null 2>&1
	for x in $(grep -v '^#' "$HERE/busybox.options"); do sed -i "s/^# CONFIG_$x is not set/CONFIG_$x=y/" .config; done
	sed -i "s|^CONFIG_CROSS_COMPILER_PREFIX=.*|CONFIG_CROSS_COMPILER_PREFIX=\"$t-\"|
		s|^CONFIG_EXTRA_CFLAGS=.*|CONFIG_EXTRA_CFLAGS=\"-Os -fno-sanitize=all -ffile-prefix-map=$W=. -Wno-everything -DBB_GLOBAL_CONST=\"|" .config
	# (BB_GLOBAL_CONST: awk crashed on arm64 without it - clang keeps a pointer it takes for a constant)
	(yes "" || true) | make oldconfig > /dev/null 2>&1
	for x in $(grep -v '^#' "$HERE/busybox.options"); do grep -q "^CONFIG_$x=y" .config || { echo "BusyBox: no option $x" >&2; exit 1; }; done
	make -j"$(nproc)" HOSTCC=gcc CC="$t-cc" LD="$t-ld" AR="$t-ar" RANLIB="$t-ranlib" OBJCOPY="$t-objcopy" STRIP="$t-strip" NM=llvm-nm SKIP_STRIP=y busybox_unstripped > build.log 2>&1 || { tail -30 build.log; exit 1; }
	"$t-strip" busybox_unstripped "$HERE/$1/busybox"
}
curl_() { # arch host
	local o="$W/b/$1" t="$W/tools/$1"
	mkdir -p "$o/mbedtls" "$o/curl"; cd "$o/mbedtls"
	cmake "$W/mbedtls" -G Ninja -DCMAKE_SYSTEM_NAME=Linux -DCMAKE_C_COMPILER="$t-cc" -DCMAKE_AR="$t-ar" -DCMAKE_RANLIB="$t-ranlib" -DCMAKE_TRY_COMPILE_TARGET_TYPE=STATIC_LIBRARY \
		-DENABLE_PROGRAMS=OFF -DENABLE_TESTING=OFF -DMBEDTLS_FATAL_WARNINGS=OFF -DCMAKE_BUILD_TYPE=MinSizeRel -DCMAKE_C_FLAGS="$CF" -DCMAKE_INSTALL_PREFIX="$o/inst" > cfg.log 2>&1 && ninja install > make.log 2>&1 || { tail -20 cfg.log make.log; exit 1; }
	cd "$o/curl"
	"$W/curl/configure" --host="$2" CC="$t-cc" AR="$t-ar" RANLIB="$t-ranlib" NM=llvm-nm STRIP="$t-strip" CFLAGS="$CF" LDFLAGS="-static -Wl,--gc-sections" \
		--with-mbedtls="$o/inst" --with-ca-bundle=/etc/ssl/ca.pem --disable-shared --enable-static --disable-ldap --disable-ldaps --disable-rtsp --disable-dict --disable-telnet --disable-tftp \
		--disable-pop3 --disable-imap --disable-smb --disable-smtp --disable-gopher --disable-mqtt --disable-ftp --disable-file --disable-manual --disable-docs --disable-libcurl-option --disable-ntlm \
		--disable-negotiate-auth --disable-aws --disable-tls-srp --disable-unix-sockets --disable-alt-svc --disable-hsts --disable-websockets --disable-ipfs --disable-netrc --disable-dnsshuffle \
		--disable-progress-meter --without-libpsl --without-zlib --without-brotli --without-zstd --without-nghttp2 --without-libidn2 --without-libssh2 --without-librtmp --enable-threaded-resolver --enable-ipv6 > cfg.log 2>&1 || { tail -20 cfg.log; exit 1; }
	make -j"$(nproc)" > make.log 2>&1 || { tail -30 make.log; exit 1; }
	"$t-strip" src/curl "$HERE/$1/curl"
}
lighttpd_() { # arch host
	local o="$W/b/$1/lighttpd" t="$W/tools/$1"
	mkdir -p "$o"; cd "$o"
	LIGHTTPD_STATIC=yes "$W/lighttpd/configure" --host="$2" --build=x86_64-pc-linux-gnu CC="$t-cc" AR="$t-ar" RANLIB="$t-ranlib" NM=llvm-nm STRIP="$t-strip" LD="$t-ld" \
		CFLAGS="$CF" CPPFLAGS="-DLIGHTTPD_STATIC" LDFLAGS="-static -Wl,--gc-sections" --enable-static --disable-shared --enable-ipv6 --without-pcre2 --without-zlib --without-bzip2 --without-libxml \
		--without-lua --without-pam --without-openssl --without-nettle --without-attr --without-fam --without-dbi --without-ldap --without-krb5 --without-mysql --without-pgsql --without-sasl \
		--without-maxminddb --without-libev --without-libunwind --without-xxhash > cfg.log 2>&1 || { tail -20 cfg.log; exit 1; }
	# (only the modules LobbyFence's page needs)
	printf 'PLUGIN_INIT(%s)\n' mod_indexfile mod_staticfile mod_cgi mod_setenv > src/plugin-static.h
	printf '#define REPO_VERSION ""\n' > src/versionstamp.h
	{ make -C src parsers && make -j"$(nproc)" -C src lighttpd; } > make.log 2>&1 || { tail -30 make.log; exit 1; }
	"$t-strip" src/lighttpd "$HERE/$1/lighttpd"
}

for a in "$@"; do
	case "$a" in
		arm64) z=aarch64-linux-musl; c=generic; h=aarch64-linux-musl;;
		amd64) z=x86_64-linux-musl; c=x86_64; h=x86_64-linux-musl;;
		arm) z=arm-linux-musleabi; c=arm926ej_s; h=arm-linux-musleabi;;
		*) echo "arm64, amd64 or arm" >&2; exit 1;;
	esac
	tools "$a" "$z" "$c"
	mkdir -p "$HERE/$a" "$HERE/../bin"
	busybox "$a"
	curl_ "$a" "$h"
	lighttpd_ "$a" "$h"
	"$W/tools/$a-cc" $CF -Wall -Wextra -static -s -Wl,--gc-sections "$HERE/../lf-ros.c" -o "$HERE/../bin/lf-ros-$a"
	chmod 755 "$HERE/$a"/* "$HERE/../bin/lf-ros-$a"
	ls -l "$HERE/$a" "$HERE/../bin/lf-ros-$a"
done
( cd "$HERE" && sha256sum */busybox */curl */lighttpd ../bin/lf-ros-* > SHA256SUMS )
