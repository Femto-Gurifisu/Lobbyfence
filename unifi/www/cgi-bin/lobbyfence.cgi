#!/bin/sh
# LobbyFence for UniFi OS - the web page's link to the gateway, as LobbyFence's
# web server (lighttpd) runs it: the answer's header, then the same CGI as on
# FreshTomato (share/lobbyfence-cgi.sh).
#
# Two ways in:
#  - LobbyFence's own address (http://<LAN>:8055/): the token from LobbyFence's
#    file ("lobbyfence url" shows it) on the first line of every request.
#  - UniFi's address, https://<gateway>/proxy/network/lobbyfence/: UniFi's web server
#    checked that whoever sent it is signed in to UniFi (UniFi's auth.conf, as
#    for UniFi Network's pages) and passed it on to 127.0.0.1 with LobbyFence's
#    proxy key, the UniFi user and UniFi's two CSRF tokens. Only UniFi's web
#    server, on this gateway, can send from 127.0.0.1 with that key; nothing
#    from the network gets here with those headers (LobbyFence's server takes
#    127.0.0.1 only from the gateway itself). The CSRF tokens must match:
#    another web site open in the same browser can't send anything this way.
# SPDX-License-Identifier: GPL-3.0-or-later
LF_HOME="${LF_HOME:-@LFHOME@}"
printf 'Content-Type: application/json\r\nCache-Control: no-store\r\n\r\n'
[ "$REQUEST_METHOD" = POST ] || { echo '{"error":"POST only"}'; exit 0; }
LF_TRUSTED=""
key="$(cat "$LF_HOME/.proxykey" 2>/dev/null)"
if [ "${REMOTE_ADDR:-}" = 127.0.0.1 ] && [ -n "${HTTP_X_LF_PROXY_KEY:-}" ]; then
	if [ -z "$key" ] || [ "$HTTP_X_LF_PROXY_KEY" != "$key" ]; then
		echo '{"error":"not signed in - open LobbyFence from UniFi'"'"'s sidebar again","signin":true}'; exit 0
	fi
	if [ -z "${HTTP_X_USERID:-}" ]; then
		echo '{"error":"not signed in to UniFi - sign in to UniFi and open LobbyFence again","signin":true}'; exit 0
	fi
	if [ -z "${HTTP_X_EXPECTED_CSRF_TOKEN:-}" ] || [ "${HTTP_X_PROVIDED_CSRF_TOKEN:-}" != "$HTTP_X_EXPECTED_CSRF_TOKEN" ]; then
		echo '{"error":"UniFi'"'"'s sign-in check failed - reload the page","signin":true}'; exit 0
	fi
	LF_TRUSTED="unifi:$HTTP_X_USERID"
fi
export LF_HOME LF_TOKEN_FILE="$LF_HOME/.webtoken" LF_RUN="${LF_RUN:-/tmp/lobbyfence}" LF_TRUSTED
export PATH="$PATH:/usr/sbin:/sbin:/usr/bin:/bin"
exec /bin/sh "$LF_HOME/share/lobbyfence-cgi.sh"
