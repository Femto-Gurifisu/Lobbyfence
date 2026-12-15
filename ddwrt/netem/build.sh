#!/bin/sh
# Builds lf-netem: a static program with no C library at all (it makes its
# own system calls), for the router's 32-bit ARM - Cortex-A9 without a
# floating-point unit or a divide instruction, as in the Netgear R7000 - or
# for the machine it is built on (to test it).
#
#   sh build.sh arm [output]       (default output: ../bin/lf-netem)
#   sh build.sh native <output>
#
# Needs clang and lld (the shipped binary: clang 18.1.3, Ubuntu 24.04).
#
# SPDX-License-Identifier: GPL-3.0-or-later
set -e
HERE="$(cd "$(dirname "$0")" && pwd)"
case "${1:?usage: sh build.sh arm|native [output]}" in
	arm) OUT="${2:-$HERE/../bin/lf-netem}"
	     clang --target=armv7a-linux-gnueabi -mcpu=cortex-a9 -mfloat-abi=soft -marm -Os -Wall \
		-ffreestanding -nostdlib -static -fno-stack-protector -fno-builtin -fuse-ld=lld \
		-Wl,--build-id=none -Wl,-s -o "$OUT" "$HERE/lf-netem.c";;
	native) OUT="${2:?an output file}"
	     clang -O2 -Wall -ffreestanding -nostdlib -static -fno-stack-protector -fno-builtin -fuse-ld=lld \
		-o "$OUT" "$HERE/lf-netem.c";;
	*) echo "usage: sh build.sh arm|native [output]" >&2; exit 1;;
esac
echo "built $OUT"
