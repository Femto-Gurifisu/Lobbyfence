# Security

LobbyFence runs as root on your router and changes its firewall, so security
problems matter. Thank you for reporting them privately.

## Reporting a vulnerability

Please **don't open a public issue**. Use GitHub's private reporting instead:
the repository's **Security** tab → **Report a vulnerability**. Include the
firmware (OpenWrt, GL.iNet's, FreshTomato, Tomato64, Asuswrt-Merlin, DD-WRT, UniFi OS
or RouterOS) and its version,
the LobbyFence version, and the steps to reproduce. A debug report
(*Debug* on the map page) helps; it hides passwords and API keys, but look
through it before you attach it.

Security fixes go into the latest version.

## How the web pages are protected

| Firmware | Who can use the page | Against other web sites (CSRF) |
| --- | --- | --- |
| OpenWrt, GL.iNet's | LuCI's login; LuCI's access rules allow only LobbyFence's own commands (`luci-app-lobbyfence.json`) | LuCI's session token |
| FreshTomato, Tomato64 | the router's login | the router's per-session token (`http_id`) on every request |
| Asuswrt-Merlin | the router's login | requests go through the router's own add-on API |
| DD-WRT | a 128-bit random token that only *Status → My Page* (behind DD-WRT's login) hands out | the token, kept in the browser and never sent in an address |
| UniFi OS | behind UniFi's sign-in (`/proxy/network/lobbyfence/`): whoever may use UniFi Network, checked by UniFi's own web server; LobbyFence's own address (port 8055, LAN only): a 128-bit random token that `lobbyfence url` shows over SSH | UniFi's CSRF token on every request; on its own address, the token |
| MikroTik (RouterOS) | a 128-bit random token: it is in the address the installer shows, which also stands in the comment of LobbyFence's container, for whoever is signed in to the router | the token, kept in the browser and never sent in an address |

On every firmware the router checks each request itself: only a fixed list of
commands is accepted, zone names and addresses are checked before use, and
text from outside (device names from DHCP, places from the address search,
zone names) is shown as text, never as HTML. DD-WRT's page and UniFi OS's own
address listen on the LAN address only, a MikroTik's on the private address of LobbyFence's
container. All three send `Content-Security-Policy`, `X-Frame-Options: DENY`,
`X-Content-Type-Options: nosniff` and `Referrer-Policy: no-referrer`.

On a MikroTik LobbyFence asks RouterOS's API for its rules. It signs in with an account of
its own: read, write and api, from its container's address only, with a random password that
is kept in the container.

The map library (MapLibre GL JS) is loaded from a CDN and checked against a
SHA-256 hash before it runs. LobbyFence's own files, for an installation or an update,
are downloaded over `https://` only, and an update also has to match GitHub's SHA-256
digest.
