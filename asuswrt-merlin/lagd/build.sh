#!/bin/sh
# Builds lf-lagd: a static program with no C library at all (it makes its
# own system calls), for 32-bit ARM - Cortex-A9 without a floating-point
# unit or a divide instruction, as in the Netgear R7000; it also runs on
# ARMv8 routers that run 32-bit programs (Asus HND, UniFi OS) - or for the
# machine it is built on (to test it).
#
#   sh build.sh arm [output]       (default output: ../bin/lf-lagd)
#   sh build.sh native <output>
#
# Needs clang and lld (the shipped binary: clang 18.1.3, Ubuntu 24.04).
# (Before 1.5.0 it was built with a C library, FreshTomato's uClibc gcc.)
#
# SPDX-License-Identifier: GPL-3.0-or-later
set -e
HERE="$(cd "$(dirname "$0")" && pwd)"
case "${1:?usage: sh build.sh arm|native [output]}" in
	arm) OUT="${2:-$HERE/../bin/lf-lagd}"
	     clang --target=armv7a-linux-gnueabi -mcpu=cortex-a9 -mfloat-abi=soft -marm -Os -Wall \
		-ffreestanding -nostdlib -static -fno-stack-protector -fno-builtin -fuse-ld=lld \
		-Wl,--build-id=none -Wl,-s -o "$OUT" "$HERE/lf-lagd.c";;
	native|gcc|cc) OUT="${2:?an output file}"
	     clang -O2 -Wall -ffreestanding -nostdlib -static -fno-stack-protector -fno-builtin -fuse-ld=lld \
		-o "$OUT" "$HERE/lf-lagd.c";;
	*) echo "usage: sh build.sh arm|native [output]" >&2; exit 1;;
esac
echo "built $OUT"
