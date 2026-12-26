#!/bin/sh
# Offline test. Use only harmless synthetic installers and a fake curl.
# Run in the isolated Linux test environment as root: sh tests/update_test.sh
# With BB=<a router's BusyBox> (and APPLETS=<file with its commands>, when the
# binary has more of them) the update sees that router's own commands only - its
# shell too, as /bin/sh in a mount namespace - and OpenSSL's program: FreshTomato's
# and Asuswrt-Merlin's BusyBox has no sha256sum, and their shell no "command -v"
# SPDX-License-Identifier: GPL-3.0-or-later
set -eu
[ -z "${BB:-}" ] || [ -n "${LF_NS:-}" ] || LF_NS=1 exec unshare -m sh "$0"
repo="$(cd "$(dirname "$0")/.." && pwd)"
W="$(mktemp -d)"
trap 'rm -rf "$W"' EXIT
export W LF_FUNCTIONS="$repo/freshtomato/functions.sh" LF_SHARE="$repo/files/usr/share/lobbyfence"
export LF_RUN="$W/run" LF_FW=nft
mkdir "$W/bin"
cat > "$W/bin/curl" <<'EOF'
#!/bin/sh
case " $* " in *" -q -fsSL --proto =https --proto-redir =https "*) ;; *) exit 1;; esac
while [ "$1" != -o ]; do shift; done
echo "$3" > "$W/requests"
case "$3" in
	https://api.github.com/repos/Femto-Gurifisu/Lobbyfence/releases/latest) cp "$W/json" "$2";;
	https://github.com/Femto-Gurifisu/Lobbyfence/releases/download/v1.10.0/"$asset") cp "$W/archive" "$2";;
	*) exit 1;;
esac
EOF
# Keep the fake network environment on hosts that have systemd.
cat > "$W/bin/systemd-run" <<'EOF'
#!/bin/sh
shift 2
"$@" &
EOF
chmod +x "$W/bin/curl" "$W/bin/systemd-run"
if [ -n "${BB:-}" ]; then
	mkdir "$W/only"
	for t in $(if [ -n "${APPLETS:-}" ]; then cat "$APPLETS"; else "$BB" --list; fi); do ln -sf "$BB" "$W/only/$t"; done
	ln -sf "$W/bin/curl" "$W/bin/systemd-run" "$(command -v openssl)" "$W/only/"
	mount --bind "$BB" "$(readlink -f /bin/sh)"
	echo "the update's own commands: $(ls "$W/only" | wc -l), sha256sum $([ -e "$W/only/sha256sum" ] && echo "among them" || echo "not among them")"
fi
export PATH="$W/bin:$PATH"
ROUTER_PATH="$([ -n "${BB:-}" ] && echo "$W/only" || echo "$PATH")"
cd "$W"
fail() { echo "FAIL: $*"; exit 1; }
pass() { echo "PASS: $*"; }
update() ( PATH="$ROUTER_PATH"; sh "$W/main" update "$@" )
expect() { a="$1"; shift; b="$(update "$@")"; [ "$b" = "$a" ] || fail "$* expected $a got $b"; }
check() {
	set -- $(update check)
	[ "$#" = 7 ] && [ "$1 $2 $3 $4" = "offer 1.5.3 1.10.0 $asset" ] && [ "$5" = "$hash" ] && [ "${#7}" = 32 ] || fail "offer $*"
	token="$7"
}
wait_job() {
	n=0
	while [ -d "$W/run-update/job" ]; do
		n=$((n+1)); [ "$n" -lt 200 ] || fail timeout
		sleep 0.1
	done
	expect "$1" status
}
meta() {
	hash="$(sha256sum archive | cut -d' ' -f1)"
	cat > json <<EOF
{"tag_name":"v1.10.0","draft":false,"prerelease":false,"body":"release notes \"tag_name\":\"v8.0.0\"","assets":[
{"name":"other","digest":"bad"},{"name":"$asset","size":$(wc -c < archive),"state":"uploaded","uploader":{"name":"skip"},"digest":"sha256:$hash","browser_download_url":"https://github.com/Femto-Gurifisu/Lobbyfence/releases/download/v1.10.0/$asset"}]}
EOF
}
fixture() {
	export LF_FW="$1" asset="lobbyfence-$2.tar.gz"
	cp "$repo/files/usr/sbin/lobbyfence" main
	root=lobbyfence-install
	rm -rf "$root"
	mkdir -p "$root/files/usr/sbin" "$root/$3"
	sed 's/^LF_VERSION=.*/LF_VERSION="1.10.0"/' main > "$root/files/usr/sbin/lobbyfence"
	printf 'FILES="\nfiles/usr/sbin/lobbyfence:main:755\n"\n' > "$root/$3/install.sh"
	printf 'echo "%s" >> "%s/ran"\ncp files/usr/sbin/lobbyfence "%s/main"\n' "$2" "$W" "$W" >> "$root/$3/install.sh"
	tar -czf archive "$root"
	meta
}

fixture nft openwrt .
for cmd in 'worker' 'check extra' 'status extra' 'install' 'install https://example.org' 'install 00000000000000000000000000000000 extra'; do
	if update $cmd; then fail "$cmd"; fi
done
[ ! -e requests ] || fail "contacted server"
pass "private worker, URLs, missing and extra arguments denied before any request"
# Exercise the actual page gateways. No live router, release or installer.
(
	export LF_HOME="$W/home" LF_MAIN="$W/main" LF_CUSTOM_SETTINGS="$W/custom" LF_TOKEN_FILE="$W/key"
	mkdir "$LF_HOME"
	echo localtest > "$LF_TOKEN_FILE"
	cgi() { printf '%s\nexec update %s\n' "$1" "$2" | sh "$repo/freshtomato/www/lobbyfence.cgi"; }
	cgi invalid check | grep -q '"signin":true' || fail "unauthenticated CGI"
	for router in freshtomato ddwrt unifi; do
		fixture nft "$router" "$router"
		cp "$repo/$router/lobbyfence" "$LF_HOME/lobbyfence"
		cgi localtest check | grep -q "offer 1.5.3 1.10.0 $asset" || fail "$router CGI check"
		cgi localtest status | grep -q '"stdout":"idle"' || fail "$router CGI status"
		cgi localtest 'install 00000000000000000000000000000000' | grep -q expired || fail "$router CGI install"
		cgi localtest 'install https://example.org' | grep -q 'not allowed' || fail "$router CGI URL"
		cgi localtest worker | grep -q 'not allowed' || fail "$router CGI worker"
		pass "$router authenticated CGI and platform wrapper"
	done
	fixture merlin asuswrt-merlin asuswrt-merlin
	merlin() { # (an id of its own for each request, like the page: one is done only once)
		id="t$(od -An -N6 -tx1 /dev/urandom | tr -d ' \n')"
		echo "lobbyfence_cmd $id 1/1 update $1" > "$LF_CUSTOM_SETTINGS"
		sh "$repo/asuswrt-merlin/lobbyfence" web-cmd
		cat "$LF_RUN/web/res-$id.json"
	}
	merlin check | grep -q "offer 1.5.3 1.10.0 $asset" || fail "Merlin check"
	merlin status | grep -q '"stdout":"idle"' || fail "Merlin status"
	merlin 'install 00000000000000000000000000000000' | grep -q expired || fail "Merlin install"
	merlin worker | grep -q 'not allowed' || fail "Merlin worker"
	merlin 'install https://example.org' | grep -q 'not allowed' || fail "Merlin URL"
	pass "Merlin add-on web command validation"
)

# a router without sha256sum: OpenSSL's program does it - without either it says so, and nothing is asked
if [ -n "${BB:-}" ] && [ ! -e "$W/only/sha256sum" ]; then
	fixture nft openwrt .
	mv "$W/only/openssl" "$W/openssl.away"
	: > requests
	expect requirements check
	[ ! -s requests ] || fail "asked GitHub without a checksum program"
	mv "$W/openssl.away" "$W/only/openssl"
	check
	pass "no sha256sum here: OpenSSL's program is used, without either the check says so"
fi

fixture nft openwrt .
cp json good
for v in 1.5.3 1.5.2 1.5.1 1.4.99; do
	sed "s/v1.10.0/v$v/g" good > json
	expect current check
done
pass "same version and downgrade have no install offer"
for p in 's/1.10.0/1.10.0-beta/g' 's/1.10.0/1.010.0/g' 's/false/true/g' 's/"prerelease":false/"prerelease":true/' \
	's/openwrt/ddwrt/g' 's/sha256:/md5:/' 's/github.com/fake.test/' 's/uploaded/new/' 's/"size":[0-9]*/"size":99999999/' 's/]}$//'; do
	sed "$p" good > json
	expect failed check
done
pass "malformed metadata, draft, prerelease, oversized, incomplete and wrong-platform releases blocked"
cp good json
check
first="$token"
check
expect expired install "$first"
sed -i 's/ [0-9]* / 999999999 /' run-update/offer
expect expired install "$token"
[ ! -e ran ] && ! grep -q 'releases/download' requests || fail "download on check"
pass "superseded or expired checks cannot install, checks download no packages"
check
sed 's/1.10.0/1.11.0/g' good > json
expect working install "$token"
expect busy install "$token"
wait_job failed
expect expired install "$token"
[ ! -e ran ] || fail "changed release"
pass "changed release rejected, duplicate clicks blocked and token consumed"
cp good json
check
printf X | dd of=archive conv=notrunc 2>/dev/null
expect working install "$token"
wait_job failed
[ ! -e ran ] || fail checksum
pass "same-length bad checksum stopped before extraction"
fixture nft openwrt .
ln -s /tmp "$root/link"
tar -czf archive "$root"
meta
check
expect working install "$token"
wait_job failed
[ ! -e ran ] || fail links
pass "archive with link rejected"
fixture nft openwrt .
echo 'LF_VERSION="1.1.0"' > "$root/files/usr/sbin/lobbyfence"
tar -czf archive "$root"
meta
check
expect working install "$token"
wait_job failed
[ ! -e ran ] || fail version
pass "incorrect packaged version blocked"
fixture nft openwrt .
sed -i 's|files/usr/sbin/lobbyfence:|missing:|' "$root/install.sh"
tar -czf archive "$root"
meta
check
expect working install "$token"
wait_job failed
[ ! -e ran ] || fail incomplete
pass "missing installer input blocked before running installer"
fixture nft openwrt .
sed -i '4i exit 1' "$root/install.sh"
tar -czf archive "$root"
meta
check
expect working install "$token"
wait_job install-error
pass "installer failure reported separately"
fixture nft openwrt .
sed -i '4i echo "lobbyfence: could not write the new files - is the flash full (12 KB free)? Nothing was changed" >&2; exit 1' "$root/install.sh"
tar -czf archive "$root"
meta
check
expect working install "$token"
wait_job install-space
pass "...and a flash too full for the update as well"
for pair in nft:openwrt ipt:freshtomato merlin:asuswrt-merlin ddwrt:ddwrt unifi:unifi; do
	platform="${pair#*:}"; dir="$platform"
	[ "$dir" != openwrt ] || dir=.
	fixture "${pair%:*}" "$platform" "$dir"
	check
	expect working install "$token"
	wait_job 'done 1.10.0'
	[ "$(tail -n1 ran)" = "$platform" ] || fail "wrong installer"
	pass "$platform verified and ran only its synthetic installer"
done
[ "$(wc -l < ran)" -eq 5 ] || fail duplicates
echo "ALL UPDATE TESTS PASSED"
