# The programs in LobbyFence's container

A MikroTik runs LobbyFence in a container that is made from nothing: no Linux distribution, only
the programs below, each a single static file, and LobbyFence's own scripts.

| Program | Version | Source | License |
|---|---|---|---|
| BusyBox | 1.36.1, with Ubuntu's security fixes (1:1.36.1-6ubuntu3.1) | [archive.ubuntu.com/ubuntu/pool/main/b/busybox](http://archive.ubuntu.com/ubuntu/pool/main/b/busybox/) | GPL-2.0 |
| curl | 8.24.0 | [github.com/curl/curl](https://github.com/curl/curl), tag `curl-8_24_0` | curl |
| Mbed TLS (in curl) | 3.6.8 | [github.com/Mbed-TLS/mbedtls](https://github.com/Mbed-TLS/mbedtls), tag `mbedtls-3.6.8` | Apache-2.0 or GPL-2.0-or-later |
| lighttpd | 1.4.85 | [github.com/lighttpd/lighttpd1.4](https://github.com/lighttpd/lighttpd1.4), tag `lighttpd-1.4.85` | BSD-3-Clause |
| musl, compiler-rt (in all of them) | as in zig 0.17.1 | [ziglang.org](https://ziglang.org) | MIT |
| `ca.pem` | Mozilla's certificate authorities, from Python's certifi | [github.com/certifi/python-certifi](https://github.com/certifi/python-certifi) | MPL-2.0 |

`build.sh <work folder>` fetches these sources, checks them (checksums and commits are in the
script), builds the programs for arm64, amd64 and arm, and writes `SHA256SUMS`. BusyBox's options
are in `busybox.options`. Nothing in the sources is changed, apart from Ubuntu's patches.
