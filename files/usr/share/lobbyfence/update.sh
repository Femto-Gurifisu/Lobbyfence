#!/bin/sh
# LobbyFence package updates only. Called by the installed main script.
# No caller-supplied URL, filename, version, checksum or installer arguments.
# SPDX-License-Identifier: GPL-3.0-or-later
umask 077
export LC_ALL=C
set -f
fw="$1" installed="$2" main="$3" share="$4" run="$5"
state="$run-update"
shift 5
case "$fw" in
	nft) platform=openwrt; installer=install.sh;;
	ipt) platform=freshtomato;;
	merlin) platform=asuswrt-merlin;;
	ddwrt|unifi) platform="$fw";;
	ros) platform=mikrotik;;
	*) exit 1;;
esac
[ "$fw" = nft ] || installer="$platform/install.sh"
asset="lobbyfence-$platform.tar.gz"
repo=Femto-Gurifisu/Lobbyfence
base="https://github.com/$repo/releases/download"
job="$state/job"
cleanup() { rm -rf "$job"; }
has_space() { df -Pk "$job" | awk 'END {exit !($4+0 >= 20480)}'; }
reply() { echo "$1"; exit 0; }
record() { echo "$1" > "$state/result.new" && mv "$state/result.new" "$state/result"; }
seconds() { cut -d. -f1 /proc/uptime; }

# No .curlrc, HTTP fallback, insecure TLS or arbitrary redirect protocols.
# (Only curl: OpenWrt's own uclient-fetch goes along when an HTTPS address sends it on to a
# plain HTTP one, and can't be told not to. Without curl the page says how to get it.)
fetch() ( # URL output max-bytes timeout
	ulimit -f "$(( $3 / 512 + 1 ))" || exit 1
	curl -q -fsSL --proto '=https' --proto-redir '=https' --max-redirs 4 \
		--max-filesize "$3" --connect-timeout 5 --max-time "$4" -o "$2" "$1" &&
		[ "$(wc -c < "$2")" -le "$3" ]
)
release() {
	fetch "https://api.github.com/repos/$repo/releases/latest" "$job/latest" 131072 8 &&
		awk -v installed="$installed" -v base="$base" -v file="$asset" \
			-f "$share/release.awk" "$job/latest"
}

# ("type": FreshTomato's and Asuswrt-Merlin's shell has no "command -v" - every
# tool was missing there. Their BusyBox has no sha256sum: OpenSSL's program is)
have() { type "$1" >/dev/null 2>&1; }
sha256() { if have sha256sum; then sha256sum "$1"; else openssl dgst -sha256 -r "$1"; fi; }

read_version() { sed -n 's/^LF_VERSION="\([0-9.]*\)"$/\1/p' "$1"; }

# No absolute paths, parents, links, special files or repeated names.
unpack() {
	(ulimit -f 16384 && gzip -dc "$job/download" > "$job/package.tar") || return 1
	[ "$(wc -c < "$job/package.tar")" -le 8388608 ] || return 1
	rm -f "$job/download"
	tar -tf "$job/package.tar" > "$job/list" &&
		awk 'NR > 512 || !/^lobbyfence-install\// || /[^A-Za-z0-9_.+\/-]/ ||
		     /\/[.][.]?(\/|$)/ || /\/\// || seen[$0]++ {exit 1}
		     END {if (!NR) exit 1}' "$job/list" || return 1
	tar -tvf "$job/package.tar" > "$job/types" &&
		awk '!/^[-d]/ {exit 1}' "$job/types" || return 1
	mkdir "$job/tree" && tar -xf "$job/package.tar" -C "$job/tree" || return 1
	rm -f "$job/package.tar"
	[ -f "$root/$installer" ] &&
		[ "$(read_version "$root/files/usr/sbin/lobbyfence")" = "$version" ] || return 1
	# Check the package manifest before an installer stops the running copy.
	awk -F: '/^FILES="$/ {on=1; next} on && /^"$/ {done=1; exit}
		on && NF {print $1; n++} END {if (!done || !n) exit 1}' "$root/$installer" > "$job/files" || return 1
	while IFS= read -r src; do
		case "$src" in /*|*..*|*[!A-Za-z0-9_./+-]*) return 1;; esac
		[ -f "$root/$src" ] || return 1
	done < "$job/files"
}

worker() {
	trap cleanup EXIT
	trap '' HUP
	sleep 1  # let the web server finish its answer before a service restart
	has_space || return 1
	expected="$(cat "$job/expected")" || return 1
	actual="$(release)" || return 1
	[ "$actual" = "$expected" ] && [ "$actual" != current ] || return 1
	set -- $actual
	[ "$#" = 4 ] && [ "$2" = "$asset" ] || return 1
	version="$1" hash="$3" size="$4"
	root="$job/tree/lobbyfence-install"
	fetch "$base/v$version/$asset" "$job/download" "$size" 90 || return 1
	[ "$(wc -c < "$job/download")" -eq "$size" ] || return 1
	got="$(sha256 "$job/download")" && [ "${got%% *}" = "$hash" ] || return 1
	unpack || return 1
	# A concurrent manual install must not turn this into a downgrade.
	[ "$(read_version "$main")" = "$installed" ] || return 1
	record installing || return 1
	# The release's normal upgrade path preserves the config. Don't inherit
	# CGI variables, LF_SOURCE, any test overrides, or a request's stdin.
	(umask 022 && cd "$root" &&
		env -i PATH="$PATH" HOME=/root /bin/sh "$installer") > "$state/install.log" 2>&1 &&
		[ "$(read_version "$main")" = "$version" ] || {
			# (with too little room on the flash the installer changes nothing)
			if grep -q "is the flash full" "$state/install.log"; then record install-space; else record install-error; fi
			return 0
		}
	record "done $version"
}

# Separate from the public status files and from the installer's stop/start.
mkdir "$state" 2>/dev/null || [ "$(ls -ldn "$state" 2>/dev/null | awk '{print $1,$3}')" = "drwx------ 0" ] || exit 1
case "$1" in
	worker) worker || record failed; exit;;
	status) cat "$state/result" 2>/dev/null || echo idle; exit;;
	check|install) ;;
	*) exit 1;;
esac
mkdir "$job" 2>/dev/null || reply busy
trap cleanup EXIT
if [ "$1" = check ]; then
	rm -f "$state/offer"
	for tool in curl gzip tar awk; do
		have "$tool" || reply requirements
	done
	have sha256sum || have openssl || reply requirements
	result="$(release)" || reply failed
	[ "$result" != current ] || reply current
	has_space || reply space
	token="$(tr -d '-' < /proc/sys/kernel/random/uuid)"
	case "$token" in *[!0-9a-f]*) exit 1;; esac
	[ "${#token}" = 32 ] || exit 1
	echo "$token $(seconds) $installed $result" > "$state/offer" || exit 1
	reply "offer $installed $result $token"
fi

# Only the latest check is valid. Consume it before handing off the job.
[ -f "$state/offer" ] && read -r token start from expected < "$state/offer" &&
	[ "$token" = "$2" ] && [ "$installed" = "$from" ] || reply expired
rm -f "$state/offer" || exit 1
age=$(( $(seconds) - start ))
[ "$age" -ge 0 ] && [ "$age" -le 300 ] || reply expired
echo "$expected" > "$job/expected" && record working || exit 1
# A copy stays intact while the installer replaces LobbyFence itself.
cp "$0" "$job/run" || { record failed; reply failed; }
set -- /bin/sh "$job/run" "$fw" "$installed" "$main" "$share" "$run" worker
if [ "$fw" = unifi ] && [ -d /run/systemd/system ]; then
	# The installer stops the unit containing UniFi's CGI server.
	systemd-run --quiet --collect "$@" </dev/null >/dev/null 2>&1 || { record failed; reply failed; }
else
	(trap '' HUP; exec "$@") </dev/null >/dev/null 2>&1 &
fi
trap - EXIT
reply working
