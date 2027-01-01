# LobbyFence

A geographic game-server filter for OpenWrt (GL.iNet's firmware too), FreshTomato
and Tomato64, Asuswrt-Merlin, DD-WRT, UniFi OS gateways and MikroTik (RouterOS).
LobbyFence watches which servers a game on your network talks to, looks up where
they are, and — once you switch it on — blocks connections to servers outside the
regions you allow. Regions are circles and polygons you draw on a map, country
codes, or any mix of them.
Zones filter **strictly** by default: only servers located inside your region
(or allowed by you) get through.

https://github.com/user-attachments/assets/373c5811-f2d1-493d-8e74-36845f57de1a

> **Use at your own risk.** LobbyFence runs as root on your router and changes
> its firewall. It is free software with **no warranty**: the author is not
> liable for a bricked or unreachable router, lost connections or anything
> else that happens from using it - see [Disclaimer](#disclaimer) and
> [Safety](#safety) for what it does and doesn't touch.

* Pure shell + awk + nftables: no compiled code, and nothing extra to install on a
  stock OpenWrt router but curl, for the updates (the installer adds it). (A
  MikroTik takes no add-ons: there it runs in a small container of its own, see
  [MikroTik](#mikrotik).)
* Lives in its own `inet lobbyfence` table, so firewall reloads don't touch it.
* Opens on a map (MapLibre GL JS with OpenFreeMap tiles): create a zone, draw
  circles, and watch learned servers turn green or red as you drag. A side
  panel lists allowed, blocked and not-yet-located servers, shows whether the
  service is running, and tests the geolocation API on demand.
* Click any server on the map to **always allow** or **always block** it - the
  change takes effect on the router at once, no Save & Apply needed.
* Full-screen map view. On a wide screen the map uses the whole width, and
  the side panel floats over its top-right corner (with its small print a size
  up, so it is easy to read); the tab on its edge folds it away into the corner
  and brings it back, as does the *Panel* button. Fit, zooming out and zooming
  to a shape use the part of the map the panel leaves in view, and the map's
  zoom buttons sit at the top left. On a narrower screen the panel is below the
  map. The page takes the whole window on every router - on OpenWrt too, not
  only LuCI's narrow column - and ends where the window does: no gap, nothing to
  scroll.
* Click a circle or polygon to select it, press **Delete** to remove it, or
  drag it to move it.
* **A circle around a location:** press **Add circle** and tap the map as
  always - or choose **Around a location…** in the bar on the map: type a ZIP /
  postal code, place name or street address, set the radius (500 km / about
  311 mi to start with) and press **Add circle**. Suggestions appear while you
  type (Photon by komoot), and Enter runs an exact address lookup
  (OpenStreetMap Nominatim). **New zone…** offers the same under *Region*, so
  a zone can start with its circle in place.
  - **Save as my home location** (off unless you tick it) remembers the place on
    the router: every server then shows its distance from home, and *Around
    home* puts a circle there in one tap.
  - **Show a pin here** marks home on the map. The pin is a matter of taste:
    without it the distances stay. **View → Home pin** switches it, and **View →
    Home location…** sets, changes or removes home without a circle (**Show home**
    there brings a hidden pin back).
  - Choosing the same place again changes the size of the circle already there
    instead of adding a second one. Changing or removing home leaves your
    regions alone. Press **Save & Apply** afterwards.
  - The server list can be filtered by country.
* **Whitelist / blacklist** per zone (always allowed / always blocked
  servers): add addresses, download the list as a text file, upload it again
  or share it - changes take effect on the router at once.
* The map shows only the servers in use **right now** by default (your device
  sent to them in the last 15 seconds - dots fade as a server goes quiet); switch to the last hour, last 24 hours or everything
  learned (kept for `expire_days`, 30 by default), or clear the learned
  servers.
* Several servers in one place show as one bigger dot with their number on
  it; where allowed and blocked servers share a place, their dots sit side by
  side (each with its own number) instead of on top of each other. Click
  either to see every server there.
* A server appearing on the map (newly learned, or coming into use under
  *Active now*) announces itself: its dot pulses three times over 3 seconds,
  in its own colour.
* Zones can be created and deleted right on the map (deleting also removes
  the zone's learned servers on the router).
* Map styles: Winter holidays (falling snow, a string of twinkling lights,
  names glowing like lit windows), Midnight (black & grey, the default),
  Satellite (Sentinel-2 imagery, sharp Esri close-ups, borders and place
  names), Light, Galaxy (deep-space colours with drifting nebulae, moving and
  twinkling stars and shooting stars), Galaxy (purple & blue) (a spiral galaxy
  that turns behind the map), Nebula (blue) (glowing gas that never stands still,
  twinkling stars, a shooting star now and then) - in these two the sea is
  see-through -, Antarctica (aurora) (northern and southern lights over the ends
  of the world, ice, penguins, icebergs, drifting snow), Cyberpunk (a neon city at night:
  magenta coastlines, glowing cyan names, a skyline on the horizon whose
  lights go off and on at random, a grid floor rolling towards it, neon rain,
  a scan band, glitches and a HUD frame), Storm (clouds drifting over, slanting rain, lightning now and then),
  Retro arcade (navy pixels, yellow names in capitals,
  twinkling pixel stars - and a mini game: click the drone flying across the
  map - or orbiting the world on the globe - to shoot it down; each hit scores more, and the higher the score the faster the drones fly, and
  your best score is kept), Treasure map (an old sea chart:
  parchment, a faded sea, a compass rose with its rhumb lines and burnt edges)
  and Terminal (an old green screen: glowing coastlines, names in capitals,
  scan lines, a curved dark edge and a blinking prompt). Your circles and
  polygons take each style's own colour - ice blue in winter, silver on
  Midnight, amber on Satellite, neon cyan on Cyberpunk, yellow on Storm, cyan on Retro arcade, gold on both Galaxies, Nebula and
  Antarctica, bronze on the treasure map, white on Terminal - picked to stand out from the map and from
  the server dots - and the allowed and blocked servers take each style's colours
  too (amber for blocked on Terminal, orange in the Storm). The effects
  never get in the way of clicks and stop if your system asks for reduced
  motion. The purple & blue Galaxy, the Nebula and the aurora are painted by your
  computer's graphics chip; where the browser can't use it, they are still pictures.
* **Open for server tests** (off by default): when a zone sees more than a set
  number of servers at once (a game testing data centres at login), all of
  them are let through for a few seconds, then your region applies again.
  It varies by game: **Apex Legends needs 2 or more** (it checks several data
  centres before a match), **Call of Duty should stay at 0**. Choosing a game
  in *New zone* fills in its recommendation; for other games start at 0 and
  raise it only if a game can't log in or find matches while filtering.
* Every change on the map is saved immediately - switching tabs loses
  nothing - and takes effect when you press **Save & Apply**.
* **In your router's language:** the pages follow the language set on the
  router - LuCI's (*System → System → Language and Style*), Asuswrt-Merlin's,
  DD-WRT's; FreshTomato has no language setting, so there it is the browser's.
  English, German, Spanish, French, Italian, Japanese, Korean, Portuguese,
  Russian, Turkish and Chinese (Simplified and Traditional), game names
  included; any other language shows English. See
  [Translations](#translations).
* IPv4 and IPv6.

## How it works

```
 console ──► router forward hook ──► internet
                │
                ├─ new connection on the game's ports? remember the server address
                ├─ always-allow list ............................ allow
                ├─ always-block list ............................ drop*
                ├─ located inside a circle / allowed country .... allow
                ├─ located outside .............................. drop*
                └─ not located yet ........... allow  (strict mode: drop*, unless it is
                                               in a known data centre inside the region)

 every interval:  collect new addresses → locate them (100 per request)
                  → recompute inside/outside → update nft sets atomically
 every 2 s:       a server not seen before? start that pass right away
 newly blocked:   its open connections are cut (conntrack -D)
 * monitor mode only counts these as "would block"
```

Learned servers and their locations are kept in RAM and written to
`/etc/lobbyfence` sparingly — within about 15 minutes of new servers being
found, otherwise every six hours, and on shutdown — so the flash isn't worn,
and they are restored after a reboot.

## Requirements

* A router with one of: OpenWrt 23.05 or newer, GL.iNet's own firmware 4.x
  (OpenWrt-based - the OpenWrt package), FreshTomato on an ARM
  router, Tomato64, Asuswrt-Merlin 384.15+ on an HND model, a recent DD-WRT build
  on a Broadcom ARM router, a UniFi OS gateway, or a MikroTik with RouterOS 7.23
  or newer and an arm64, arm or x86 processor (see [Install](#install))
* On OpenWrt and GL.iNet's firmware: nftables. OpenWrt 23.05 and newer comes with
  it, and so does GL.iNet's firmware on the models tested below; the installer
  checks, and stops when it is missing. The router's own firewall doesn't have to
  be the new one (fw4): on the Flint 2, GL.iNet's firmware still has OpenWrt's
  older one (fw3 / iptables), and LobbyFence runs beside it, in an nftables table
  of its own
* Internet access from the router to the geolocation service
* The gaming device needs a fixed address (a static DHCP lease) - or pick it
  by its MAC address

For devices selected by MAC address, LobbyFence also checks the router's
IPv4 neighbour cache if the ARP file has no usable local entries. A clean
empty device list gets a second read. The previous list covers one empty
learning pass. Two consecutive clean empty passes clear the old addresses.
If the reader actually fails, LobbyFence retries and keeps the last good
list when available.

### Tested on real routers

Besides the test suite's emulated routers (see [Tests](#tests)), LobbyFence
runs on these routers:

| Router | Firmware | Lag simulator |
|---|---|---|
| ASUS RT-AX82U V2 (Wi-Fi 6) | Asuswrt-Merlin (GNUton's build) | lf-lagd (this build has no netem) |
| ASUS RT-AX88U (Wi-Fi 6) | Asuswrt-Merlin | netem works |
| ASUS TUF-AX3000 V2 (Wi-Fi 6) | Asuswrt-Merlin (GNUton's build) | lf-lagd (no netem for this model) |
| ASUS TUF-AX5400 (Wi-Fi 6) | Asuswrt-Merlin (GNUton's build) | netem works |
| ASUS GT-AXE16000 (Wi-Fi 6E) | Asuswrt-Merlin | netem works |
| ASUS GT-BE98 Pro (Wi-Fi 7) | Asuswrt-Merlin | netem works |
| ASUS RT-BE58 Go (Wi-Fi 7) | Asuswrt-Merlin | netem, built for this model |
| GL.iNet GL-BE9300 (Flint 3) | GL.iNet's firmware 4.10 | not yet (this firmware comes without netem) |
| GL.iNet GL-MT3000 (Beryl AX) | GL.iNet's firmware 4.8 (op24, the one based on OpenWrt 24.10) | netem works |
| GL.iNet GL-MT6000 (Flint 2) | OpenWrt, GL.iNet's firmware 4.11, Tomato64 2026.5 | netem works on all three |
| Linksys EA8100 | Kwrt (based on OpenWrt) | netem works |
| Linksys MX2000 | Kwrt (based on OpenWrt) | netem works |
| MikroTik hAP ax³ | RouterOS 7.23.7 and 7.25.3 | none (RouterOS lets no other program delay packets) |
| Netgear R7000 | OpenWrt, FreshTomato (2026.6 too), DD-WRT | netem works on all three (DD-WRT: lf-lagd on builds whose netem doesn't) |
| UniFi Cloud Gateway Ultra | UniFi OS 6 | lf-lagd (UniFi OS has no netem) |
| UniFi Dream Machine Pro | UniFi OS 6 | lf-lagd (UniFi OS has no netem) |
| Xiaomi AX9000 | Kwrt (based on OpenWrt) | netem works |
| CHUWI UBox mini PC (x86-64, Ryzen 5 6600H) | OpenWrt 25.12 | netem works |
| GMKtec M8 mini PC (x86-64, Ryzen 5 PRO 6650H) | OpenWrt 25.12 | netem works |
| x86-64 PC (Intel Core i5-1235U) | OpenWrt 25.12 | netem works |

Running it on another model? A debug report (**Debug…** on the map page)
shows what it uses there - reports are welcome as a GitHub issue.

## Install

Download the package for your router's firmware from the
[latest release](https://github.com/Femto-Gurifisu/Lobbyfence/releases/latest):

| Firmware | Package | Logs in as | Before the first install |
|---|---|---|---|
| OpenWrt 23.05 or newer | `lobbyfence-openwrt.tar.gz` | `root` | - |
| GL.iNet's firmware 4.x | `lobbyfence-openwrt.tar.gz` | `root` (the admin panel's password) | [LuCI available](#glinet-firmware) |
| FreshTomato (ARM) | `lobbyfence-freshtomato.tar.gz` | `root` | [JFFS and SSH on](#freshtomato) |
| Tomato64 | `lobbyfence-freshtomato.tar.gz` | `root` | [SSH on](#tomato64) |
| Asuswrt-Merlin (HND, 384.15+) | `lobbyfence-asuswrt-merlin.tar.gz` | your router login (e.g. `admin`) | [JFFS and SSH on](#asuswrt-merlin) |
| DD-WRT (Broadcom ARM, e.g. R7000) | `lobbyfence-ddwrt.tar.gz` | `root` | [JFFS and SSH on](#dd-wrt) |
| UniFi OS (Cloud Gateway, Dream Machine) | `lobbyfence-unifi.tar.gz` | `root` | [SSH on](#unifi-os) |
| MikroTik (RouterOS 7.23 or newer) | nothing to download, [two lines in its Terminal](#install-mikrotik) | - | - |

Then (not for a MikroTik), on a computer on the same network, open a terminal and run the two
lines for your firmware. The first goes to your **Downloads** folder, where
your browser saved the package; the second copies the package to the router
and installs it. You are asked for the router's password once.

* **Windows:** use **Command Prompt** (not PowerShell - it can't send a file
  with `<`). **Mac / Linux:** Terminal. The same two lines work in both.
* `cd Downloads` works when the window opens in your home folder (it
  normally does). If it says there is no such folder, use
  `cd %USERPROFILE%\Downloads` (Windows) or `cd ~/Downloads` (Mac / Linux).
* Run them on your computer, **not** in a window already logged in to the
  router (a prompt like `root@DD-WRT` or `root@unknown`): the `ssh` line logs
  in by itself.
* **"The system cannot find the file specified"** (or *No such file*): the
  package isn't in that folder, or the browser renamed it because it was
  downloaded more than once. `dir lobbyfence*` (Mac / Linux: `ls lobbyfence*`)
  shows its name - e.g. `lobbyfence-ddwrt (1).tar.gz`; put that name in quotes
  at the end of the second line.

Use your router's address if it isn't the one below (ASUS routers usually use
192.168.50.1, GL.iNet's 192.168.8.1, MikroTik's 192.168.88.1, most others
192.168.1.1).

**OpenWrt**

```sh
cd Downloads
ssh root@192.168.1.1 "cat > /tmp/lf.tgz && cd /tmp && rm -rf lobbyfence-install && tar -xzf lf.tgz && sh lobbyfence-install/install.sh" < lobbyfence-openwrt.tar.gz
```

Then open LuCI: **Services > LobbyFence**. (No *Services* or no *LobbyFence* there?
LuCI keeps the menu it had when you signed in: log out and in again.)

<a id="openwrt-curl"></a>LobbyFence gets its updates through **curl** and nothing else: curl can be
told never to leave an encrypted connection, OpenWrt's own download program
can't. A standard OpenWrt comes without it, so the installer adds it from
OpenWrt's package server (about 1 MB; uninstalling LobbyFence leaves it there).
It says so when that didn't work - no internet, too little storage; then get it
yourself before you update from the map page: in LuCI **System > Software**,
press *Update lists…*, search for `curl` and install it. (Over SSH: `apk update
&& apk add curl`, on OpenWrt 24.10 and older `opkg update && opkg install curl`.)
A firmware upgrade removes added packages: LobbyFence stays, curl has to be added
again.

<a id="glinet-firmware"></a>**GL.iNet's firmware** (the OpenWrt package; GL.iNet routers use 192.168.8.1)

```sh
cd Downloads
ssh root@192.168.8.1 "cat > /tmp/lf.tgz && cd /tmp && rm -rf lobbyfence-install && tar -xzf lf.tgz && sh lobbyfence-install/install.sh" < lobbyfence-openwrt.tar.gz
```

The password is the one for GL.iNet's admin panel. LobbyFence's page is in
LuCI: in the admin panel, **SYSTEM > Advanced Settings > Go To LuCI** (or
**http://192.168.8.1:8080/cgi-bin/luci**), then **Services > LobbyFence**. If your
model offers to install LuCI there, do that first. Before firmware 4.7 the address
has no `:8080`; from 4.7 on, the page stays empty without it (*No related RPC reply*).

**FreshTomato, Tomato64**

```sh
cd Downloads
ssh root@192.168.1.1 "cat > /tmp/lf.tgz && cd /tmp && rm -rf lobbyfence-install && tar -xzf lf.tgz && sh lobbyfence-install/freshtomato/install.sh" < lobbyfence-freshtomato.tar.gz
```

Then open **http://192.168.1.1/ext/lobbyfence.asp**, or click **LobbyFence** in
FreshTomato's menu. The yellow **Open full window** button above the map shows
it on its own, as wide as your screen.

**Asuswrt-Merlin**

```sh
cd Downloads
ssh admin@192.168.50.1 "cat > /tmp/lf.tgz && cd /tmp && rm -rf lobbyfence-install && tar -xzf lf.tgz && sh lobbyfence-install/asuswrt-merlin/install.sh" < lobbyfence-asuswrt-merlin.tar.gz
```

Then open **LobbyFence** in the router's left menu, at the end (the installer
also prints the page's address).

**DD-WRT**

```sh
cd Downloads
ssh root@192.168.1.1 "cat > /tmp/lf.tgz && cd /tmp && rm -rf lobbyfence-install && tar -xzf lf.tgz && sh lobbyfence-install/ddwrt/install.sh" < lobbyfence-ddwrt.tar.gz
```

Then open the router's page, **Status > My Page** - it takes you to LobbyFence.

**UniFi OS**

```sh
cd Downloads
ssh root@192.168.1.1 "cat > /tmp/lf.tgz && cd /tmp && rm -rf lobbyfence-install && tar -xzf lf.tgz && sh lobbyfence-install/unifi/install.sh" < lobbyfence-unifi.tar.gz
```

Then open **LobbyFence** in UniFi's sidebar, or
**https://192.168.1.1/proxy/network/lobbyfence/** (signed in to UniFi).

<a id="install-mikrotik"></a>**MikroTik** (new, see [MikroTik](#mikrotik)) - in the router's own *Terminal*
(WebFig: top right, WinBox: *New Terminal*). First, once:

```
/system/device-mode/update container=yes fetch=yes
```

Then pull the router's power plug within 5 minutes and put it back in: that is MikroTik's
own safety lock. When the router is back, this line (all of it is one line):

```
/tool/fetch check-certificate=yes dst-path=lobbyfence.rsc url="https://github.com/Femto-Gurifisu/Lobbyfence/releases/latest/download/lobbyfence.rsc"; :delay 1s; /import lobbyfence.rsc
```

It ends with the address of LobbyFence's page. If it says that RouterOS's own package for
containers is missing, press **y**; the router restarts, then enter the line once more.

**Updating:** the same two lines with the new package (MikroTik: the last line
again). Settings and learned servers are kept.

The package unpacks into `/tmp/lobbyfence-install`. Don't unpack it into
`/tmp/lobbyfence` or delete that folder while LobbyFence runs: that's where it
keeps its working files.

**Uninstalling:** the installer keeps a copy of itself on the router.
`remove` / `--uninstall` keeps your settings and learned servers; `purge` /
`--purge` deletes those too and leaves the router as it was before.

| Firmware | Remove | Remove everything |
|---|---|---|
| OpenWrt | `ssh root@192.168.1.1 "sh /usr/share/lobbyfence/install.sh --uninstall"` | `... --uninstall --purge"` |
| GL.iNet's firmware | `ssh root@192.168.8.1 "sh /usr/share/lobbyfence/install.sh --uninstall"` | `... --uninstall --purge"` |
| FreshTomato, Tomato64, DD-WRT | `ssh root@192.168.1.1 "sh /jffs/lobbyfence/install.sh remove"` | `... purge"` |
| Asuswrt-Merlin | `ssh admin@192.168.50.1 "sh /jffs/addons/lobbyfence/install.sh remove"` | `... purge"` |
| UniFi OS | `ssh root@192.168.1.1 "sh /data/lobbyfence/install.sh remove"` | `... purge"` |
| MikroTik | [one line in its Terminal](mikrotik/README.md#install) (*Remove*) | then delete the folder `lobbyfence` in *Files* |

**"WARNING: REMOTE HOST IDENTIFICATION HAS CHANGED"** from `ssh` means a
different device answered on that address before - for example you swapped
routers. If you did, make your computer forget the old one and try again:
`ssh-keygen -R 192.168.1.1`. If you didn't, stop and check what is on your
network.

**OpenWrt without a computer:** LobbyFence can also install itself straight
from this repository (the latest code, over HTTPS), in an SSH session on the
router (with curl, which a standard OpenWrt [comes without](#openwrt-curl) - on
OpenWrt 24.10 and older the first line is `opkg update && opkg install curl`):

```sh
apk update && apk add curl
curl -fsSL --proto '=https' -o /tmp/lf-install.sh https://raw.githubusercontent.com/Femto-Gurifisu/Lobbyfence/main/install.sh
LF_SOURCE=https://raw.githubusercontent.com/Femto-Gurifisu/Lobbyfence/main sh /tmp/lf-install.sh
```

On a phone, the map page offers to put LobbyFence on your home screen (a tip
above the map, with the steps for your browser); the icon opens straight to
the map.

**Which build do I have?** The map's Status header, installer and
`lobbyfence version` show the installed build, such as **1.5.4 Test 2**.
The test number identifies a LobbyFence build on any of the platforms.
Use `lobbyfence version --numeric` for the release number alone.
The browser checks GitHub at most twice a day. The updater compares only
release numbers, so switching between tests of 1.5.4 uses a manual install.

For a new test build, increment `LF_TEST_BUILD` in `files/usr/sbin/lobbyfence`
before building the packages. Set it to an empty string for a regular release.
Keep `LF_VERSION` numeric.

**Updating LobbyFence from the map page**

**Do not update if you suspect GitHub, the publisher account or the LobbyFence
repository has been compromised.** The package and its SHA-256 digest both
come from GitHub. A match checks the download but cannot establish independent
trust in its publisher. The installer runs as root. Back up your settings
and keep a known-good copy of your current package before proceeding.

1. On a trusted network, sign in to LobbyFence and save and apply any pending
   changes. Open **Map → Status → Check for updates**. The router contacts the
   [GitHub releases API](https://docs.github.com/en/rest/releases/releases#get-the-latest-release)
   only on request. The browser's version link alone never installs anything.
2. Only a strictly newer, stable `vMAJOR.MINOR.PATCH` release with a matching
   platform package and digest enables an offer. Review the version, platform
   and digest. **What's new** shows the release notes (in English) of every
   version since yours; your browser gets them from GitHub. If you choose to
   proceed, acknowledge the warning and click
   **Install LobbyFence**. Cancel leaves your installation alone. A new check
   or five minutes of inactivity invalidates the offer.
3. The router rechecks the release, downloads the exact package over HTTPS,
   checks its length, digest, contents and version, then runs that platform's
   normal installer. This updates LobbyFence only. Keep the router powered on.
   Service restarts may interrupt filtering and disconnect the page. When it is
   done the page loads itself again (if not, reopen LobbyFence): check its
   version. If installation fails after it starts,
   check `/tmp/lobbyfence-update/install.log` over SSH and use the manual
   installation steps above to recover. There is no automatic rollback. (An
   update that does not fit on the router's flash changes nothing: the version
   you have goes on running.)

The updater needs curl with certificate-verified HTTPS (on OpenWrt
[the installer adds it](#openwrt-curl), on a MikroTik LobbyFence's container has it), working CA certificates,
an accurate clock, sha256sum (or the `openssl` program), gzip, tar, at least
20 MiB free in /tmp and room on the installation filesystem. UniFi OS with
systemd also needs systemd-run. If these are unavailable, use the manual
installer. Versions up to 1.5.0 - on FreshTomato and Asuswrt-Merlin 1.5.1 too -
can't be updated from the page: install a newer one by hand once. A future
official release replaces local customizations, including this updater if the
release does not include it.

**Building the packages yourself:** `sh tools/build-packages.sh` writes the
five packages, the files for MikroTik routers and their checksums to `dist/`. The `Makefile`s build proper
`lobbyfence` and `luci-app-lobbyfence` packages with the OpenWrt SDK.

## FreshTomato

LobbyFence also runs on **FreshTomato** routers with an ARM CPU (for example
RT-AC68U, RT-AC3200, R7000, R8000, EA6900). It is the same program and the
same map page; only the firewall part differs (iptables + ipset instead of
nftables).

**Before you start:** turn on JFFS under *Administration > JFFS* (tick
*Enable*, press *Format / Erase* once, *Save*). LobbyFence lives there, so it
survives reboots (and normally firmware upgrades too).

**SSH:** *Administration > Admin Access > SSH Daemon*.

**FreshTomato 2026.6** (24 December 2026) and newer need LobbyFence 1.5.2 or newer.
With an older one the map page says *LobbyFence could not start: Failed to
fetch* - the filter itself goes on. That FreshTomato runs an add-on's script only
with the id of its own pages in the address; install the newer LobbyFence by hand
once, see [Install](#install).

**Install, update, uninstall:** see [Install](#install).

What is different on FreshTomato:

* **Lag simulator** - FreshTomato's kernel has no `netem` of its own, so
  LobbyFence brings one: `sch_netem.ko`, built from FreshTomato's own GPL
  kernel source for kernel `2.6.36.4brcmarm` (ARM builds of FreshTomato
  2026.x for R7000-class routers; `freshtomato/modules/build-netem.sh` rebuilds
  it). It is loaded only when a zone has lag switched on. The kernel checks
  every symbol's version before accepting it, so on a router whose kernel
  differs it is simply refused and nothing changes - the map then says the
  lag simulator isn't available. Every boot that uses netem is guarded:
  if the router restarts while netem is in use (for example because the
  module crashed it), LobbyFence notices after the reboot and doesn't use
  netem again by itself, so a bad module - or a firmware update it no longer
  fits - can't put the router in a restart loop (delete
  `/jffs/lobbyfence/.netem-loading` to try again). Switching the lag off,
  stopping LobbyFence or shutting the router down properly ends the guard,
  so a restart after that isn't blamed on netem. It works the same as on
  OpenWrt (download, upload or both; delay, jitter, loss). **With QoS on**, *Both
  ways* puts all of the lag on the download: each side of the connection has one
  place for a queue in the router's traffic control, and QoS uses the upload's.
  Your ping goes up by the same amount, and the map says so. *Upload only* can't
  work then. The **bandwidth limiter** uses both places, so the lag simulator
  needs it off - the map says so if it is on.
* **CPU use.** The learning loop checks every 2 seconds for servers it hasn't
  seen. That check is now a quick look at a small set that holds only unknown
  servers, instead of reading the whole server list. On a 1 GHz router like
  the R7000 it uses a few percent of one core; each learning pass (every
  *interval* seconds) adds a short burst. An **open map page** costs more,
  because it asks the router for the live data every 5 seconds. That request
  only reads the zone's devices' connections from the connection table. The
  page stops asking while its tab is in the background or the screen is off,
  and asks only every 30 seconds while LobbyFence is switched off. When
  LobbyFence is switched off, its learning loop doesn't run at all.
  `tests/tomato_cpu_test.sh` measures all of this.
* The page has two tabs: **Map** (the same map as on OpenWrt) and
  **Settings** (general settings and each zone's options - what the *Zones*
  page is on OpenWrt). Changes are kept on the router as you make them and
  take effect with **Save & Apply**; **Reset** throws them away.
* Zone names (the short id, not the label) are at most 16 characters; the map
  page makes them short enough by itself.
* FreshTomato rebuilds its firewall now and then (WAN reconnect, saving
  settings). LobbyFence's rules come back within a second through FreshTomato's
  firewall event, and the learning loop checks every pass as well.
* **A reset to factory defaults** (Administration > Configuration > Restore
  Default Configuration, normal or thorough) sets FreshTomato's own settings
  back, but not JFFS, where LobbyFence keeps its program, settings and learned
  servers - they would simply come back once JFFS is on again. So LobbyFence
  keeps one comment line in the router's Init script (Administration >
  Scripts > Init: `# LobbyFence-reset-mark ...`; it runs nothing), which a
  reset clears. When LobbyFence starts and that line is gone, it starts like a
  new install - default settings, no zones, no learned servers or crash
  records - and keeps the earlier ones on JFFS. For a week its page offers to
  **bring them back** (Status); `/jffs/lobbyfence/lobbyfence restore` does it
  any time. A reset also turns JFFS off, so LobbyFence only starts again once
  you turn JFFS back on. To start fresh by hand: `/jffs/lobbyfence/lobbyfence
  fresh`. To take LobbyFence off the router completely, use `purge` (see
  [Install](#install)), or Format/Erase on the JFFS page, which deletes
  everything on JFFS.
* With hardware acceleration (CTF) on, LobbyFence marks the game device's
  packets so the router still checks them - the same trick FreshTomato uses
  for its VPNs. Nothing to configure. With QoS on, CTF is off anyway.
* Packets per second for servers in use come from the router's connection
  counters (switched on automatically). Connections opened before the
  counters were on show no rate; the map then goes by when the server was
  last seen instead of hiding it.
* IPv6: if the router's `ip6tables` can't add addresses to a set (many
  FreshTomato builds - the log says *Extension SET (target) is not
  supported*), IPv4 works as usual and IPv6 game servers are picked up from
  the router's connection list instead, so they still appear on the map.
  In zones with *strict* on (the default) a new IPv6 server is dropped before
  it gets into that list, so it can't be learned: those zones block the
  game's IPv6 servers, and the game uses IPv4, where everything works.
  *Open for server tests* needs to add to a set as well, so it doesn't open
  IPv6 there. If `ip6tables` refuses the rules that look at a connection's
  state (IPv6 switched off in the firmware), IPv6 is filtered without
  those. Should it refuse the rest too, IPv6 is left unfiltered and IPv4
  goes on: the log names the line it refused, the debug report shows the
  rules, and every Save & Apply tries again.
* **Servers missing from the map?** Run
  `/jffs/lobbyfence/lobbyfence diag` on the router. It explains, per zone,
  what was learned, what was seen in the last two minutes and what counts as
  active right now.
* Files: program and pages in `/jffs/lobbyfence`, settings in
  `/jffs/lobbyfence/lobbyfence.conf` (UCI syntax, like OpenWrt), learned
  servers in `/jffs/lobbyfence/data` (saved about every 15 minutes when new
  servers appear, and at shutdown). Boot, firewall and shutdown hooks:
  `/jffs/etc/config/lobbyfence.init`, `.fire`, `.shut`.
* The menu entry is added by laying a copy of the firmware's own `tomato.js`
  (with one extra entry) over the original until the next reboot. On Tomato64,
  where updates replace the firmware's files one by one, the entry goes into the
  file itself, so an update can replace it; LobbyFence adds the entry again when
  the router starts. To leave the menu alone, create the file
  `/jffs/lobbyfence/.nomenu`; the page still works at the address above.
* Command line on the router: `/jffs/lobbyfence/lobbyfence status`,
  `... list <zone>`, `... whereis <address>`, `... restart`, and the other
  commands below.

Not supported: MIPS FreshTomato builds (older firewall tools, usually no curl).

### Tomato64

[Tomato64](https://tomato64.org) is FreshTomato for 64-bit routers and PCs, with a
current Linux. LobbyFence's package for FreshTomato works there too, and so does
everything above, apart from this:

* **Before you start**, only SSH has to be on (*Administration > Admin Access >
  SSH Daemon*). There is no JFFS page: `/jffs` is an ordinary folder there.
* The lag simulator uses the netem Tomato64 comes with, also with QoS on (see
  above).
* **Firmware updates** leave LobbyFence in place. Going by Tomato64's source, the
  few models that run it from a read-only image (such as the R7000) lose `/jffs`
  with an update - nobody has tried it yet; install LobbyFence again then.

Checked on the GL.iNet GL-MT6000 (Flint 2) with Tomato64 2026.4 and 2026.5: matches,
the lag simulator, restarts and a reset to factory defaults.

## Asuswrt-Merlin

LobbyFence runs on **Asuswrt-Merlin** for ASUS routers with Broadcom's HND
platform - the Wi-Fi 6 / 6E RT-AX and GT-AX models (for example RT-AX86U,
RT-AX88U, RT-AX58U, GT-AX6000, RT-AX86U Pro, RT-AX88U Pro) and the Wi-Fi 7
RT-BE and GT-BE models (for example GT-BE98 Pro, RT-BE96U, RT-BE88U) - on firmware
384.15 or newer (needs Merlin's add-on support; stock ASUS firmware can't run
add-ons). It is the same program and the same map page as on FreshTomato:
iptables + ipset, with the page added to Merlin's web interface through its
add-on API.

**Before you start:** turn on *Administration > System > Persistent JFFS2
partition* (Merlin has it on by default) and SSH (*Administration > System >
Enable SSH: LAN only*).

**Install, update, uninstall:** see [Install](#install). Use your router's
login name and address - ASUS routers default to 192.168.50.1, and the login
name is the one you chose for the web interface. The page has its own entry in the
router's left menu: **LobbyFence**, at the end (below *Network Tools*); the installer
also prints its address, e.g. `http://192.168.50.1/user1.asp`.

What is different on Asuswrt-Merlin:

* **Speed.** This firmware's shell starts a program for every `[` and `echo`
  in a script, some milliseconds each. So the installer puts a small function
  at the top of LobbyFence's scripts that compares texts and numbers in the
  shell itself (`asuswrt-merlin/shell-test.sh`), and the scripts do more in
  one go. *Save & Apply* starts about 200 programs - it was 1,100, which took
  7 seconds on an RT-BE58 Go - and a learning pass about 130 instead of 430.
* LobbyFence lives in `/jffs/addons/lobbyfence` (program, settings in
  `lobbyfence.conf`, learned servers in `data/`). It starts from Merlin's
  user scripts: one line each, marked `# LobbyFence`, in
  `/jffs/scripts/services-start`, `firewall-start`, `service-event` and
  `services-stop` - other add-ons' lines stay as they are. The installer
  switches on *Enable JFFS custom scripts and configs* if it was off.
* The page is a Merlin add-on page (one of the 20 `userN.asp` slots) with the
  map in a frame; **Open full window** shows it on its own. It has the **Map**
  and **Settings** tabs. Changes you make wait **in your browser** until
  **Save & Apply**, which sends them to the router; a server you *always
  allow / block* on the map takes effect at once.
* Merlin's web server can't run LobbyFence's commands, so the page hands each
  request over through the add-on settings file
  (`/jffs/addons/custom_settings.txt`, key `lobbyfence_cmd`, taken out again
  at once) and the `restart_lobbyfence` service event. Each request writes
  that file (on JFFS) and makes the web server save the router settings, and
  the system log shows a "service-event" line - fine for clicks and Save &
  Apply. Just watching the map sends nothing: the live data is a file the
  learning loop writes again each time the page has read it.
* **On a phone**, ASUS's pages are desktop-sized: the LobbyFence page shows a
  yellow *Open LobbyFence in phone layout* link (the map page on its own, made
  for small screens; the same link is on FreshTomato's page). On touch screens
  the map works like other web maps on phones: **one finger scrolls the page,
  two fingers move and zoom the map**. Tap a region to select it. Its
  middle handle moves it (circles and polygons alike), and the edge or corner
  handles reshape it. In *Full screen* one finger moves the map again.
* **Home-screen app** (ASUS and FreshTomato): the phone layout can be added to
  a phone's home screen. It then has its own LobbyFence icon and opens without
  the browser's tabs. On an **iPhone**, in **Safari** tap *Share*, then *Add to
  Home Screen*; it opens in its own window. Brave on iPhone can't add pages to
  the home screen, and neither can the browser inside another app (a link
  opened from Messages or Discord): open the page in Safari for this. The tip's
  steps say so. On **Android** (Brave, Chrome), open the browser
  menu (⋮), then *Add to Home screen*. Android browsers open a page in its own
  window only over HTTPS; the router's page is plain `http://`, so there the
  icon opens LobbyFence in the browser. In the phone layout (not inside the router's
  own page), it shows a one-line tip (× hides it). Tapping the tip opens the browser's own install dialog
  where the browser offers one. Otherwise it shows the steps for that browser
  (Safari, Brave, Chrome, Samsung Internet, Edge, Firefox), with an arrow to
  where its menu usually is. A web page can't open the browser's menu itself.
  For Brave, Chrome and Edge it also explains how to get a real app window:
  in `brave://flags` / `chrome://flags` / `edge://flags`, allow the router's
  `http://` address under *Insecure origins treated as secure*. The tip then
  gets an *Install* button. Opened from the home screen, a *Router* link
  leads to the router's own pages. You log in as usual; after the router logs
  you out, its login page brings you back to the map. Files: `manifest.json`
  (FreshTomato: `manifest.txt`, because its web server serves no `.json`),
  `lf-app.js`, and icons from `app-icon/` (`icon.svg` is the source).
* **Hardware acceleration** (Broadcom's flow cache / Runner) would let the
  game's packets skip the firewall once a connection runs. LobbyFence keeps
  just the game's connections out of it (the `SKIPLOG` target ASUS itself uses)
  and flushes the flow cache when its rules change. Everything else stays
  accelerated. On the 4.19-kernel models `SKIPLOG` is a kernel module
  (`xt_SKIPLOG`) that the firmware loads only for some features of its own:
  LobbyFence loads it from the firmware itself. If it can't be used, the map
  says so: servers are still learned and blocked (a connection to a server
  that turns out to be outside is cut), but a running match's packets skip
  the lag simulator and the live counts. `lobbyfence diag` shows which case a
  router is in.
* **Lag simulator** - two ways, picked automatically:
  * **netem** (the kernel's own network emulator, the same as on OpenWrt and
    FreshTomato) on the models Merlin builds firmware for today (all
    except the GT-BE19000AI):

    | Models | Kernel |
    | --- | --- |
    | GT-BE98 Pro, RT-BE96U, RT-BE88U / RT-BE7200, RT-BE86U, RT-BE92U, RT-BE58 Go | 4.19.294 |
    | GT-AXE16000, GT-AX6000, GT-AX11000 Pro, RT-AX86U Pro, RT-AX88U Pro, ZenWiFi Pro XT12 | 4.19.183 |
    | RT-AX86U / RT-AX86S, RT-AX68U, GT-AXE11000, RT-AX58U / RT-AX3000, TUF-AX5400 (GNUton) | 4.1.52 |
    | RT-AX88U, GT-AX11000 | 4.1.51 |

    ASUS's firmware has no netem, so LobbyFence carries a module built from
    the firmware's own kernel source with each model's own configuration and
    compiler. Sixteen of the eighteen were also checked against ASUS's own
    precompiled drivers for that model (the kernel structures both use are
    laid out identically); ASUS ships none with debug information for the
    RT-AX58U and RT-BE58 Go, so those two rest on the build and the check on
    the router. The TUF-AX5400 (firmware from GNUton's fork of Merlin) is the
    RT-AX58U's platform with the same kernel source and configuration, so it
    gets the RT-AX58U's module. The details are in `asuswrt-merlin/netem/README.md`. A
    module is used only on a matching model and kernel (`nvram get
    productid` or `odmpid`, `uname -r`), and it has to pass four safety
    steps:
    1. The router's kernel must be configured like the one the module was
       built for. The kernel's own build system records which options can
       reach netem's compilation (340 to 490 of about 3,000, depending on
       the model); each of them must have the same value in the router's
       `/proc/config.gz`, and the router must not have an option on that
       the module's kernel doesn't have at all. Otherwise - another
       firmware build, say - the module is never loaded. Options that
       can't reach netem (a USB driver, a cipher) may differ, so the same
       module serves the Merlin releases whose kernels differ only there.
    2. A self-test once per boot, on a private test interface, before it
       touches real traffic.
    3. A guard on every boot it is used: if the router restarts while
       netem is in use, netem is never used again by itself.
    4. A fallback to lf-lagd whenever anything about it doesn't work.
       That includes QoS or the bandwidth limiter using the connection.

    The zone's rule puts its game packets in their own netem queue (CLASSIFY,
    no packet marks).
  * **lf-lagd** on every other model, and whenever netem can't be used: a small C program (one static ARM
    binary; source and build script in `asuswrt-merlin/lagd/`). The firewall
    hands the zone's game packets to it through the kernel's packet queue
    (NFQUEUE); it holds each one for the delay (plus jitter, minus loss) and
    lets it go. Nothing in the kernel is changed, so it can't crash the
    router. If `lf-lagd` stops, packets simply pass without lag, and the next
    pass starts it again. It doesn't use the router's QoS, so QoS settings
    don't get in its way.

  The map shows which one is running ("Active … · netem" or "· lf-lagd"), and
  when lf-lagd stands in for netem it says why underneath - usually QoS or the
  bandwidth limiter using the connection. `lobbyfence diag` shows it too, with
  netem's state. Either way, up to 12 zones
  can use the lag simulator at once.
* Zone names (the short id) are at most 16 characters, like on FreshTomato.
* Command line: `/jffs/addons/lobbyfence/lobbyfence status`, `... diag`,
  `... list <zone>`, `... whereis <address>`, `... restart`.

Supported models: the ones Merlin builds firmware for, on 3004.388.x or
3006.102.x.

* Wi-Fi 6 / 6E: RT-AX86U / S / Pro, RT-AX88U / Pro, RT-AX68U, RT-AX58U /
  RT-AX3000 (V1), GT-AX6000, GT-AX11000 / Pro, GT-AXE11000, GT-AXE16000,
  ZenWiFi Pro XT12.
* With GNUton's builds of Merlin: TUF-AX5400 (the RT-AX58U's platform, and the
  RT-AX58U's netem module), RT-AX82U V2 and TUF-AX3000 V2 (with lf-lagd for the
  lag simulator).
* Wi-Fi 7: GT-BE98 Pro, RT-BE96U, RT-BE88U / RT-BE7200, RT-BE86U, RT-BE92U,
  RT-BE58 Go. Their firmware has the same firewall parts, flow cache and
  add-on support as the Wi-Fi 6 models (checked in Merlin 3006.102.9's
  source and kernel configuration). It runs on a real GT-BE98 Pro and a real
  RT-BE58 Go (see [Tested on real routers](#tested-on-real-routers)); reports
  from the other Wi-Fi 7 models are welcome.

Models Merlin has stopped building for (RT-AX56U, RT-AC68U V4) work on their
last Merlin release, with lf-lagd for the lag simulator. The GT-BE19000AI
isn't in Merlin's published source yet; it also uses lf-lagd.

Not supported: older Wi-Fi 5 models (RT-AC68U v1-v3, RT-AC88U, RT-AC3100,
RT-AC5300, ...) - their CTF acceleration would let game traffic skip the
filter, so the installer stops on them (kernel 2.6); many can run FreshTomato
instead. RT-AC86U (end-of-life Merlin 386) was not built against.

## DD-WRT

LobbyFence also runs on **DD-WRT** - checked on the **Netgear R7000**
(Broadcom ARM, kernel 4.4; recent DD-WRT builds, which bring ipset). Other
Broadcom ARM routers on the same builds (R6400, R6700, R8000, EA6900, ...)
should work the same way. It is the same program and the same map page as on
the other routers; the firewall part is FreshTomato's (iptables + ipset).

**Before you start:**

1. Turn on JFFS: *Administration > Management > JFFS2 Support*: *Enable*,
   tick *Clean JFFS2* once, *Apply Settings*, then reboot.
2. Turn on SSH: *Services > Services > Secure Shell*: *SSHd Enable*, *Apply
   Settings*. You log in as `root` with the router's password.

**Install, update, uninstall:** see [Install](#install). Then open the
router's page and go to **Status > My Page** - it takes you to LobbyFence.

What is different on DD-WRT:

* **The page has its own address.** DD-WRT's web server can't show add-on
  pages, so LobbyFence runs a small web server of its own (DD-WRT's
  lighttpd) on port **8055** of the router's LAN address. *Status > My Page*
  (which needs the router's login) hands your browser a sign-in key and
  opens `http://192.168.1.1:8055/`. The browser remembers the key, so a
  bookmark or the home-screen app keeps working. Without the key the page
  only shows where to get it, and the router refuses its commands - other
  people on your Wi-Fi can't change anything. `lobbyfence newtoken` makes a
  new key (every browser has to come through *My Page* again).
  `lobbyfence url` prints the address with the key. **Router ↗** at the top
  of the page leads back to DD-WRT's own pages (http or https, as you opened
  *My Page*).
* **Lag simulator:** DD-WRT has `tc`, and netem was built into its kernel
  on the R7000's builds of 2026 (up to r66396 at least). A build that has
  netem as a module of its own gets it loaded. Where the build's `tc` can't
  set netem up although the kernel has it (r66951's fails without a word),
  LobbyFence's **lf-netem** does - a small program that asks the kernel for
  the queue (and the filter that sends the zone's packets to it, which that
  `tc` can't add either) itself, built from `ddwrt/netem/lf-netem.c`. The
  R7000's kernel times queues in 10 ms steps (no high-resolution timers), so
  netem holds a packet up to 10 ms past its time - half a step on average;
  LobbyFence asks netem for 5 ms less, and the extra ping matches the
  setting on average (the map says so). netem is guarded as on
  FreshTomato: a restart while it is in use and it isn't used again (the map
  says how to undo that after, say, a power cut). Where netem can't be used -
  missing, refused, `tc` failing, or crashing (a crash is remembered for that
  firmware build and netem isn't tried on it again) - **LobbyFence's own
  lf-lagd** adds the lag instead, as on ASUS routers, when the kernel has
  NFQUEUE: the zone's packets go to its queue as the last step of the
  router's mangle POSTROUTING, after the firewall and the CTF exclusion. The
  map shows which one adds the lag and why, with `tc`'s or the kernel's own
  words; the debug report has the details (`tc`'s exit code, whether the
  kernel's symbol table has netem, NFQUEUE). QoS uses the same place in the
  router's traffic control as netem; with **QoS on**, lf-lagd takes over (without
  NFQUEUE in the kernel, netem adds all of the lag on the side QoS leaves free).
* **Hardware acceleration:** with *Shortcut Forwarding Engine* set to
  **CTF**, LobbyFence takes the game devices' connections out of CTF (DD-WRT's
  own mechanism: a special packet mark, applied twice so the mark itself stays
  unchanged), so their packets are still checked and lagged. Nothing to
  configure. With it set to **SFE** (the software fast path), a connection
  that has already carried 128 packets skips the firewall: new servers are
  still checked, but a running match isn't cut when its server gets blocked,
  and most packets skip the lag. The map says so; for full filtering choose
  CTF or Disable under *Setup > Basic Setup*.
* The page has two tabs, **Map** and **Settings**, like on FreshTomato.
* DD-WRT rebuilds its firewall now and then; LobbyFence's rules come back at
  once through DD-WRT's firewall hook, and the learning loop checks every
  pass as well.
* Files: program, pages and settings in `/jffs/lobbyfence`
  (`lobbyfence.conf`, UCI syntax), learned servers in `/jffs/lobbyfence/data`.
  Hooks: `/jffs/etc/config/lobbyfence.startup` (boot), `.firewall`, and
  `K90lobbyfence` (shutdown); a watchdog line in `/tmp/cron.d/lobbyfence`
  (needs *Cron* on, the default). *My Page* runs `/jffs/lobbyfence/mypage.sh`
  (nvram `mypage_scripts`).
* Command line: `/jffs/lobbyfence/lobbyfence status`, `... diag`,
  `... list <zone>`, `... restart`, `... url`, and the commands below.
* If your build has no lighttpd, the filter still works (set it up over SSH
  with the commands below); the installer says so.

## UniFi OS

LobbyFence also runs on **UniFi OS gateways** - checked on the **UniFi Cloud
Gateway Ultra** and the **UniFi Dream Machine Pro**, both on UniFi OS 6. Other UniFi
OS 4+ gateways (Cloud Gateway Max / Fiber, the Dream Machine family) should
work the same way. It is the same program and the same map page as on the
other routers; the firewall part is FreshTomato's (iptables + ipset).

**Before you start:** turn on SSH - in UniFi, *Settings > Control Plane >
Console*, tick **SSH** and set its password. You log in as `root` with that
password.

**Install, update, uninstall:** see [Install](#install). Then open
**LobbyFence** in UniFi's sidebar.

What is different on UniFi OS:

* **The page is behind UniFi's own sign-in.** UniFi OS can't show add-on
  pages itself, so LobbyFence runs the lighttpd that comes with UniFi OS on
  port **8055** of the gateway's LAN address, and UniFi's web server passes
  `https://<gateway>/proxy/network/lobbyfence/` on to it for whoever is signed
  in to UniFi. The installer adds **LobbyFence** to UniFi's sidebar, which
  opens that page in a new tab. Its own address (`http://<gateway>:8055/`,
  LAN only) needs a sign-in key: `/data/lobbyfence/lobbyfence url` prints the
  address with the key, `... newtoken` makes a new one.
* **Lag simulator:** UniFi OS's kernels have no netem, so **LobbyFence's own
  lf-lagd** adds the lag, as on ASUS routers: the zone's packets go to its
  queue as the last step of the gateway's mangle POSTROUTING.
* **Hardware acceleration** (Qualcomm's NSS / ECM, on the Cloud Gateway
  Ultra): a connection that is already running can be handed to the
  accelerator and skip the firewall. New servers are still checked (a
  connection's first packet always goes through the firewall), but the lag
  and the live counts can stop for an accelerated connection. The map and the
  debug report say whether it is on.
* UniFi rebuilds its firewall whenever a setting changes in the Network app.
  LobbyFence's own chains stay; the jumps into them are checked on every
  learning pass and put back first in line.
* **Firmware updates:** LobbyFence lives in `/data/lobbyfence`, which updates
  keep. Its boot service (`/etc/systemd/system/lobbyfence.service`) and
  watchdog (`/etc/cron.d/lobbyfence`) can be reset by an update; a small
  package the installer keeps in `/persistent/dpkg`, which UniFi OS installs
  again after an update, puts them back. If the installer says it couldn't
  make that package, run `sh /data/lobbyfence/install.sh hooks` after a
  firmware update.
* Files: program, pages and settings in `/data/lobbyfence`
  (`lobbyfence.conf`, UCI syntax), learned servers in `/data/lobbyfence/data`.
* Command line: `/data/lobbyfence/lobbyfence status`, `... diag`,
  `... list <zone>`, `... restart`, `... url`, `... debug`, and the commands
  below.

## MikroTik

LobbyFence also runs on **MikroTik** routers with **RouterOS 7.23 or newer** and an
arm64, arm or x86 processor (hAP ax², hAP ax³, hAP ac³, RB4011, RB5009, L009,
hEX refresh, hEX S (2025), CCR2xxx, CHR). RouterOS takes no add-ons, but it can run
containers: LobbyFence runs in a small one of its own (6 MB) and asks RouterOS to do
the filtering. Its rules are RouterOS's own firewall rules, its lists RouterOS's own
address lists, and the page is the same one as on every other router.

**This is new** in 1.5.4. So far it was tried on one model, a **hAP ax³**, in real
matches, with the files put on the router by hand. The line that gets them straight from
GitHub has not been tried on a router yet: if it doesn't work on yours, there is the way
by hand. Either way a debug report (**Debug…** on the map page) as a GitHub issue helps.

**[mikrotik/README.md](mikrotik/README.md)** has all of it: what you need, installing
(also by hand), updating, removing, and everything LobbyFence adds to the router. In
short:

* **No lag simulator:** RouterOS lets no other program delay packets.
* LobbyFence's first rule has to stay above FastTrack; it puts itself back there.
* Nothing is filtered while the container is stopped.
* A router with 16 MB of flash in all (such as the hAP ac²) has no room for it, and
  mipsbe, mmips, smips and tile models have no containers.

## Quick start

1. Open LobbyFence's page (OpenWrt: **LuCI → Services → LobbyFence**; UniFi
   OS: **LobbyFence** in UniFi's sidebar; the other firmwares: see
   [Install](#install)) - it opens on the map. Click
   **Create your first zone**, pick the **game** and, for PC and console
   games, the **device type** (its ports are filled in - see
   [Game presets](#game-presets)) and the **device** from the list of devices
   on your network. The zone starts in **Monitor** mode, so nothing is blocked
   yet. A second device for the same game - a console next to your PC, say -
   goes into the same zone with **Devices…** (see
   [A PC and a console in one zone](#a-pc-and-a-console-in-one-zone)).
2. Click the map where you want to play and drag the circle's edge dot to size
   it - or use **Draw polygon**: click the corners, then click the first
   corner, double-click or press Enter (Esc cancels). LobbyFence then offers to
   **Align** it: every edge is made exactly straight (level or upright), so a
   hand-drawn shape becomes a clean square / rectangle (an L-shape keeps its
   square corners; a triangle becomes the rectangle around it). The offer stays
   on screen while the polygon is selected; *Straighten* in the panel does the
   same at any time. Saved shapes are drawn as clear
   outlines; click one to edit it (its handles appear), drag it to move it,
   press Delete to remove it. Press **Save & Apply**.
3. Play a few sessions. Learned servers appear as dots (green inside your
   circles, red outside); the panel next to the map lists them and shows how many
   packets *would* have been blocked.
4. Zones start in **Strict** mode: servers outside your region *and* servers
   not located yet are blocked (most are placed at once, by their data
   centre's network, the others within about 3 seconds). Switch between
   **Strict / Enforce / Monitor** in the panel.
   If a server you need is blocked - a login, matchmaking or relay server -
   click it and choose **Always allow**.

If matchmaking breaks, put the login / matchmaking / relay servers in
*Always allow* (look for red dots that you know aren't game servers).
Call of Duty's is filled in for you: choosing the game adds its matchmaking
service, Demonware (`185.34.106.0/23`), to the zone's *Always allow* - the
geolocation service puts it in Las Vegas, and without it the game finds no
matches. A Call of Duty zone made before 1.5.0 gets it once, by itself, the
first time the router applies its settings after the update (the log says
so); taken off the list, it stays off.
Marvel Rivals brings two things along the same way: its ports are filtered
over TCP too, and relays are always blocked - see
[Games that find another way](#games-that-find-another-way).

## Configuration (`/etc/config/lobbyfence`)

| Option (globals)     | Default                    | Meaning |
|----------------------|----------------------------|---------|
| `enabled`            | `0`                        | Master switch |
| `interval`           | `20`                       | Seconds between learning passes (≥ 15) |
| `geo_url`            | `http://ip-api.com/batch`  | ip-api.com–compatible batch endpoint |
| `max_batches`        | `4`                        | Lookups per pass, 100 addresses each (also capped at 14/minute) |
| `data_dir`           | `/etc/lobbyfence`          | Where learned data is kept |
| `persist_interval`   | `21600`                    | How often "last seen" times are saved (s) |
| `log_blocked`        | `0`                        | Log drops to syslog (rate limited) |
| `priority`           | `-5`                       | nftables forward hook priority |

| Option (zone)   | Meaning |
|-----------------|---------|
| `enabled`       | Zone on/off |
| `label`         | Display name |
| `mode`          | `enforce` (default) or `monitor` |
| `strict`        | Also drop servers not located yet (default `1`) |
| `device`        | List: MAC address (recommended, covers all of the device's IPv4/IPv6 addresses) or an IPv4/IPv6 address / subnet |
| `platform`      | The device type the zone's ports are for (PC & console games): `pc`, `ps`, `xbox` or `switch` - also the type of every device without one of its own |
| `device_type`   | List: `<device>=<type>` for a device of another type than the zone's (the device as written in `device`) |
| `remote_port_<type>` / `port_<type>` / `local_port_<type>` | Lists: the ports a device type is filtered on when they differ from the zone's (`remote_port_ps`, say); a type without any uses the zone's |
| `proto`         | `udp`, `tcp` or `both` |
| `port`          | List: ports / ranges matched on either side (server or device) |
| `remote_port`   | List: server-side ports / ranges |
| `local_port`    | List: device-side ports / ranges |
| `tcp_port`      | List: server-side ports / ranges filtered over TCP too, in a zone for `udp` - see [Games that find another way](#games-that-find-another-way) |
| `block_relays`  | Against the relays a game can reach a blocked server through: check every server on UDP ports from 10000 on as well, and always block accelerators - see [Games that find another way](#games-that-find-another-way) (default `0`; Marvel Rivals: `1`) |
| `circle`        | List: `latitude,longitude,radius_km` - the radius east-west at the circle's middle (circles are round on the map) |
| `polygon`       | List: `lat,lon;lat,lon;lat,lon...` (at least 3 corners; may cross the antimeridian) |
| `country`       | List: two-letter country codes |
| `allow_ip`      | List: always allowed addresses / subnets (wins over everything) |
| `block_ip`      | List: always blocked addresses / subnets |
| `expire_days`   | Forget servers not seen for this many days (`0` = never) |
| `burst_servers` | Open for server tests: more than this many servers within `burst_window` seconds opens the zone (default `0` = off; Apex Legends and Fortnite: 2 or more, Call of Duty: 0) |
| `burst_open`    | Seconds the zone stays open after the last such burst (default `20`) |
| `lag` / `lag_delay` / `lag_jitter` / `lag_loss` | Lag simulator: on/off, extra ping (ms), jitter (ms), packet loss (%) - all default `0` |
| `lag_direction` | `both` (default, split half and half), `down` or `up` |
| `burst_window`  | What "at once" means, in seconds (default `10`) |

Set at least one port. Without ports, *all* traffic of the device (of the
chosen protocol) goes through the filter.

Several zones may cover the same device. A packet matching more than one zone
must pass every one of them.

## Game presets

The new-zone dialog fills in the ports for these games. "Official" means the
numbers come from the developer (directly or via an esports body quoting
them); "community" means players reported them, so they may be incomplete.
If a game isn't listed - or nothing shows up on the map - use
**Any game (all UDP traffic)**.

PC & console games (fighting games too) are picked together with the
**device type** - PC, or a console: PlayStation, Xbox or Nintendo Switch -
because some games use other ports on each (Fortnite, Apex Legends, Marvel Rivals, Overwatch, THE FINALS and Dragon Ball Xenoverse 2 below);
the others use the same ports everywhere. The zone panel shows it next to the game (*Fortnite ·
PlayStation*), and **Change…** switches it. A zone with several devices has a
type for each - see [A PC and a console in one zone](#a-pc-and-a-console-in-one-zone).

| Preset | Ports | Source |
|--------|-------|--------|
| Any game | UDP 1024-65535 (server side) | - |
| Any mobile game | TCP 443, 3013, 5001, 5003, 9001, 9330-9340, 10001-10094, 10514, 17500, 18082, 30000-30999, 39003, 39698, 39779, 65010, 65050 (server side); starts in Enforce | 443 / 65010 / 65050: official - [Activision](https://support.activision.com/content/atvi/support/web/en/articles/ports-used-for-call-of-duty-games.html) (CoD: Mobile); the rest: community - [game port list](https://gist.github.com/renomureza/f990392f4f3c78b83bb8a0bb42a438f9), [OpenWrt forum](https://forum.openwrt.org/t/port-forward-mobile-legends-port/71959) |
| Custom | your own ports and name | - |
| Apex Legends | PC: UDP 7700-7799, 8100-8199, 9000-9099, 10000-10599, 10700-10899, 15000-15099, 22200-22299, 27000-27199, 49000-49099 · PlayStation: UDP 1000-1099, 1900-1999, 3000-3199, 7700-7799, 8100-8199, 10000-10999, 27000-27199, 27500-27599, 34100-34199 · Xbox and Nintendo Switch: UDP 1024-65535 (not measured yet) | players' routers (EA's own list - 1024-1124, 37000-40000 - misses the match ports) |
| Call of Duty series (the ports Activision lists for Black Ops 7/6, Warzone and MW III) | UDP 3074-3079, either side | official - [Activision](https://support.activision.com/content/atvi/support/web/en/articles/ports-used-for-call-of-duty-games.html) |
| Counter-Strike 2 / Dota 2 | UDP 27000-27100 | community |
| Fortnite | PC: UDP 9000-9199, 10500-10599, 15000-15199, 22200-22299, 30300-30399, 32900-32999, 35000-35099, 36800-36899, 39200-39299, 45100-45199 · PlayStation: UDP 9000-9199, 10100-10199, 15000-15199, 22200-22299, 36300-36399, 37500-37599, 39900-39999, 41700-41799, 42100-42199, 48200-48299, 51100-51199, 53700-53799, 56100-56199 · Xbox, Nintendo Switch and mobile: UDP 3478-3479, 5060, 5062, 6250, 12000-65000 ([Epic Games](https://fortnitehelp.epicgames.com/help/en-US/c5719335176219/c5719372265755/a000084266), wide range) | players' routers (PC, PlayStation); Epic Games (Xbox, Nintendo Switch, mobile) |
| League of Legends | UDP 5000-5500 | official - Riot, via [British Esports](https://britishesports.org/wp-content/uploads/2023/02/PORT-IP-24-25.pdf) |
| Minecraft | TCP 25565 (Java Edition), UDP 19132-19133 (Bedrock Edition: consoles, phones, Windows) - the servers' default ports; a server on another port: add it with [Ports…](#narrowing-a-zone-to-its-games-real-ports-ports) | official - Mojang's defaults ([Bedrock server](https://learn.microsoft.com/en-us/minecraft/creator/documents/bedrockserver/server-properties)) |
| Overwatch (Overwatch 2 until 2026) | PlayStation: UDP 26500-26599 · PC, Xbox and Nintendo Switch: UDP 3478-3479, 5060, 5062, 6250, 12000-64000 (wide range) | players' routers (PlayStation); official - Blizzard, via [NASEF](https://www.nasef.org/overwatch-it-help-page) (PC, Xbox, Nintendo Switch) |
| Rainbow Six Siege X | UDP 3074, 6015, 10000-10099 | community - [IPFire forum](https://community.ipfire.org/t/rainbow-six-siege-server/4361) |
| Roblox (PC, console and mobile) | UDP 49152-65535 (wide range) | official - [Roblox](https://en.help.roblox.com/hc/articles/203312880) |
| Rocket League | UDP 7000-9000 | official - Psyonix, via [British Esports](https://britishesports.org/wp-content/uploads/2023/02/PORT-IP-24-25.pdf) |
| Rockstar Games (GTA Online, Red Dead Online) | UDP 6672, 61455-61458, either side - peer-to-peer, see below | official - Rockstar ([GTA Online](https://support.rockstargames.com/articles/52C2oBx4yUOClVNK6enH8z), [Red Dead Online](https://support.rockstargames.com/articles/3LzU9sNfbcR8Z2sZ8gpFLH/red-dead-online-pc-connection-troubleshooting)) |
| VALORANT | UDP 7000-8000, 8180-8181 | official - [Riot](https://support.riotgames.com/en-us/valorant/support-tools/how-to-set-up-port-forwarding) |
| Marvel Rivals | PC: UDP 5500-5599, 7700-7799, 9900-9999 · PlayStation: UDP 7700-7799, 9900-9999 · Xbox and Nintendo Switch: UDP 1024-65535 (not measured yet) - on every device TCP 7700-7799, 8800-8899 as well, and against relays every UDP port from 10000 on, see [Games that find another way](#games-that-find-another-way) | players' routers |
| ARC Raiders, Battlefield series, Dead by Daylight, EA SPORTS FC 26, PUBG: BATTLEGROUNDS | UDP 1024-65535 (server side) - their match ports aren't published or measured yet: narrow the zone with [Ports…](#narrowing-a-zone-to-its-games-real-ports-ports) after a few matches | - |
| THE FINALS | PC: UDP 7200-7299, 7600-7699, 7800-7999, 21100-21199, 32800-32899, 33100-33199, 34800-34899, 41900-41999, 45000-45099, 46800-46899, 47700-47799, 48700-48799, 51700-51799, 58200-58299 · PlayStation: UDP 7000-7399, 7500-7999, 39900-39999, 52000-52099, 56300-56399 · Xbox and Nintendo Switch: UDP 1024-65535 (not measured yet) | players' routers |
| **Fighting games:** Street Fighter 6 | UDP 30840-30859, 30870-30879, either side - peer-to-peer, see below | community - Capcom's ports, via [portforward.com](https://portforward.com/street-fighter-6/) |
| Dragon Ball Xenoverse 2 (peer-to-peer, see below) | PC: UDP 3400-3499, 4100-4299, 27000-27199 · PlayStation: UDP 1900-2099, 3300-3499, 3600-3699, 8500-8599, 8700-8799, 9500-9599, 22700-22799, 23900-23999, 31500-31599, 32400-32499, 40800-40899, 43400-43499, 45400-45499, 47400-47499, 52200-52499, 54800-54899, 56200-56299, 57800-57899, 59400-59499, 60000-60099 · Xbox and Nintendo Switch: UDP 1024-65535 (not measured yet) | players' routers |
| **Fighting games:** Dragon Ball: Sparking! ZERO, Guilty Gear -Strive-, Mortal Kombat 1, Super Smash Bros. Ultimate, TEKKEN 8 | UDP 1024-65535 (server side) - peer-to-peer, see below; their match ports aren't published or measured yet: narrow the zone with [Ports…](#narrowing-a-zone-to-its-games-real-ports-ports) after a few matches | - |
| Arena of Valor | UDP/TCP 10001-10094, 17000 | community - [game port list](https://gist.github.com/renomureza/f990392f4f3c78b83bb8a0bb42a438f9) |
| Call of Duty: Mobile | UDP 7500-8000 | official - [Activision](https://support.activision.com/content/atvi/support/web/en/articles/ports-used-for-call-of-duty-games.html) |
| Clash Royale / Clash of Clans | UDP/TCP 9330-9340 | community - [game port list](https://gist.github.com/renomureza/f990392f4f3c78b83bb8a0bb42a438f9) |
| Free Fire | UDP 10001-10012 | community - [game port list](https://gist.github.com/renomureza/f990392f4f3c78b83bb8a0bb42a438f9) |
| Mobile Legends: Bang Bang | UDP/TCP 5001, 5003, 9001, 30000-30999 | community - [game port list](https://gist.github.com/renomureza/f990392f4f3c78b83bb8a0bb42a438f9), [OpenWrt forum](https://forum.openwrt.org/t/port-forward-mobile-legends-port/71959) |
| PUBG Mobile | UDP 10010-20002 | community - [game port list](https://gist.github.com/renomureza/f990392f4f3c78b83bb8a0bb42a438f9) |

*Open for server tests* is filled in per game: Apex Legends and Fortnite
(PC/console and mobile) 2 (raise it if needed); Call of Duty, Call of Duty:
Mobile, Rockstar Games and the fighting games 0 (off). Other games start at 0.

**GTA Online and Red Dead Online (the *Rockstar Games* preset) are peer-to-peer:** the other players in your
session connect to your console or PC directly (from UDP 6672 when they can),
so LobbyFence locates *them*, not servers - the smaller the region, the fewer
players end up in your session. A session is many players at once, so *Open
for server tests* stays off. Players' addresses are never added to the
servers list LobbyFence comes with or sent with *Send to LobbyFence* - their
addresses change with every session and help nobody else. Only the game's own
servers the zone finds (login, matchmaking) can be sent.

**Fighting games are peer-to-peer too:** a match is your console or PC and
the other player's, directly, so LobbyFence locates your opponents - only
players inside your region get through. The game may check a few opponents at
once before a match, so *Open for server tests* stays off for these as well.
As with Rockstar Games, only the game's own servers (login, matchmaking) can be
sent with *Send to LobbyFence*, never the opponents.

**Games whose match ports aren't known yet** (ARC Raiders, Battlefield series,
Dead by Daylight, EA SPORTS FC 26, PUBG: BATTLEGROUNDS; Marvel Rivals and
THE FINALS on Xbox and Nintendo Switch) start with every UDP port, like *Any game*. After a few matches, **Ports…** shows the
ports the game really used: keep those, and the device's other traffic (voice
chat, other games) is left alone. **Roblox** uses its own wide range
(49152-65535), which voice and video calls on the same device (Discord and the
like) use too.

<a id="games-that-find-another-way"></a>
**Games that find another way:** nearly every game plays its matches over UDP, so
that is what a zone filters. A few go on with the same server another way when
it doesn't answer. Marvel Rivals does: over TCP; at the server's second address,
an accelerator's; after about 20 seconds through a relay on Amazon's network; and
with that blocked through an ordinary server - the relays on another high port
each time.

- **Over TCP:** LobbyFence notices it. The Status section says *The game still
  reaches a blocked server on a port this zone doesn't filter*, and
  [Ports…](#narrowing-a-zone-to-its-games-real-ports-ports) lists that TCP port,
  ticked - press *Use these ports*, then Save & Apply, and it is blocked there
  too. Only that port is: what a game does over TCP besides (logging in, the
  lobby, the shop) is left alone.
- **Through relays:** *Block relays* in the zone's settings (Zones page or Settings
  tab, `block_relays`) closes that way. The zone then checks every server on the UDP
  ports from 10000 on as well, by its location like those on its own ports. And it
  always blocks accelerators (Alibaba Cloud's *Anycast EIP*, Amazon's *Global
  Accelerator*): their addresses answer from the nearest of their entries all over
  the world, so they say nothing about where the match is - geolocation services
  put them in London or Seattle. Over TCP, from port 20000 on, it blocks those and
  the servers it knows to be outside. Lower ports are left alone: VALORANT's
  servers, for one, are behind Amazon's accelerator too, and logins and lobbies are
  on lower TCP ports.

  The price: voice chats on the zone's devices (Discord, party chats) use high UDP
  ports too. Their servers - or your friends, where a chat goes from person to
  person - have to be inside the zone as well, or on its *Always allow* list.
  RustDesk's ports (21115-21119) are left alone: that remote desktop program reports
  to its own server every half a minute.

For Marvel Rivals both are set from the start. A Marvel Rivals zone made before
1.5.2 gets them once, by itself, the first time the router applies its settings
after the update; taken out again, they stay out.

**Changing a zone's game:** the panel shows the zone's game with a
*Change…* button. Pick another preset to switch the zone to that game's
ports, protocol and *Open for server tests* value. You can rename the zone to
match. The devices, the region and the learned servers stay. A zone with
several devices shows a type for each, and a ports field for each type in use
(*Game server ports · PC*, *Game server ports · PlayStation*): each starts with
the ports that type is filtered on now - or, after picking another game, that
game's ports on it - and what you type in one changes that type only. A game
with the same ports on every device type has one field, named for the types
it covers. Press Save & Apply afterwards.

### A PC and a console in one zone

One zone can filter several devices - a PC and a PlayStation playing the same
game, say: same region, same learned servers. **Devices…** (in the zone panel,
next to the zone's devices) lists them, adds one from the devices on your
network (or by address), takes one out, and - for PC & console games - says
what each one is. **Each device is filtered on its own type's ports**: a
PlayStation added to an Apex Legends zone set up for a PC gets Apex Legends'
PlayStation ports, and the PC keeps the PC's. (Before, the zone's one device
type decided the ports for every device in it, so the second device was
filtered on the first one's ports.) The ports are not shared: the router keeps
a list for each type and matches each device's packets against its own. The
window shows them - under every device, the ports it is filtered on - and so
does the panel: the types next to the game (*Apex Legends · PC + PlayStation*),
a line for each device with its type, and its ports when you point at it.
Games that use the same ports on every device type (Call of Duty, say) keep
one set of ports for all of them, and the windows say so.

**Ports…** keeps each type's ports apart: a zone with a type on ports of its
own shows a *Devices* choice at the top - pick whose ports to see and narrow.
Set by hand, a device's type is `list device_type '<device>=<type>'` and that
type's ports are `remote_port_<type>` / `port_<type>` / `local_port_<type>`
(see [Configuration](#configuration-etcconfiglobbyfence)).

**Any mobile game** is for a phone or tablet: mobile games find their match
(lobby, matchmaking) over TCP, mostly on port 443, so filtering those
connections keeps the game to servers in your region. Port 443 is also what
every app and website uses, so while the zone filters, apps and sites on that
device whose servers are outside your region won't load. It therefore starts
in **Enforce** (a new server works until it has been located) rather than
Strict; start in Monitor to see what it would block, use *Always allow* for
apps you need, or switch the zone off when you aren't playing. Port 80 (plain
HTTP, in Activision's list for downloads) is left out so web pages keep
working. The game's own UDP traffic isn't filtered by this preset - add a
second zone with the game's UDP preset for that.

Server-side ports are matched on the server's end of the connection, so phones
and PCs (which use random ports themselves) are matched correctly. "Either side"
also catches consoles that always play from the same port.

## No servers on the map?

Work down this list - the side panel shows most of it:

1. **Service running?** The panel should say *Running · rules loaded*. If it
   says *Not running*, press **Start LobbyFence**.
2. **Device seen?** The panel shows *Device at …*. For phones and tablets pick
   the device by its MAC address: phones use several IPv4/IPv6 addresses and
   change them. On an iPhone set *Private Wi-Fi Address* to *Fixed* (or *Off*)
   for your home network.
3. **Game packets above 0?** Play a match. If the counter stays at 0, the ports
   don't match the game - switch the zone to **Any game** (Zones page: delete
   the ports and set *Server ports* to `1024-65535`).
4. **API working?** Press **Test API**. (Its time is how long the location
   service took to answer the router - it is not your ping in the game.)
   Servers waiting for a location appear under *Unknown*, not on the map.
5. On the router: `lobbyfence status`, `lobbyfence list <zone>`, and
   `logread -e lobbyfence`.

## Something not working? The debug report

The map page's Status section has a **Debug…** button. It makes a report on
the router right then and adds what the browser ran into, then lets you
**Download** it as a `.txt` file (or **Copy** it). Attach it when you report a
problem. It contains:

* router, firmware and LobbyFence version, memory, flash space;
* what LobbyFence sees per zone (the same as `lobbyfence diag`);
* recorded crashes, the last error, LobbyFence's own log (kept in memory, so
  it works with the router's system log switched off - DD-WRT's default),
  the system log's LobbyFence lines and the learning loop's error output;
* the settings, LobbyFence's firewall rules (not the long server lists), what
  is saved on flash;
* the platform's own parts (web page, hooks, menu, cron);
* from the browser: page, browser, screen, and its errors (script errors,
  failed requests, error messages the page showed, map errors).

It holds **no passwords** (of the router's nvram only a few model / version
keys are read) and no sign-in token, and MAC addresses are partly hidden
(`70:9e:29:**:**:01` - the number tells devices apart). It does show your
regions and the game servers' addresses: look through it before posting it in
public. The report is at most 240 KB.

**Learning loop stops.** Look under **Learning loop** in the debug report for
the last stop since boot. LobbyFence records service requests and the loop's
exit separately in RAM. It matches them by process ID and start time.

* A completed restart, reload or stop is recorded without a crash alert.
  A clean shutdown without a recorded service request shows the signal received.
* When the LobbyFence service script sends SIGKILL after a timeout, the next
  start records a forced shutdown as a warning. If a requested shutdown began
  but cleanup never finished and there is no confirmed kill, it reports a
  cleanup error. A request alone cannot hide a crash.
* Unexpected stops remain reportable. The report includes the exit status
  when available. A timestamped kernel message that matches the loop can
  identify a forced shutdown due to low memory. A hard kill can leave no
  evidence of its cause. In that case the report says *cause unknown*.
* FreshTomato and Asus routers keep to a limit for the memory of all programs
  together. At it no program can be started ("can't fork"), also when plenty
  of memory is still free, and LobbyFence's loop can end with it. The report
  says so; a swap file on a USB stick (Asuswrt-Merlin: `amtm`) raises the limit.

When the watchdog or procd restarts the loop after an unexpected stop, the
crash record includes the last step, error output, kernel memory messages and
how full the router was (programs running, memory promised to them).
The newest 8 records are kept on flash (`<data_dir>/crash.log`), so they
survive a reboot. Status then shows *The background service stopped
unexpectedly …* and the last error; **Clear crash records** in the Debug
window (or `lobbyfence debug clear`) forgets them once the problem is solved.

From the command line: `lobbyfence debug > /tmp/lf-debug.txt` (on FreshTomato
and DD-WRT `/jffs/lobbyfence/lobbyfence debug`, on Merlin
`/jffs/addons/lobbyfence/lobbyfence debug`, on UniFi OS
`/data/lobbyfence/lobbyfence debug`, on a MikroTik
`/container/shell lobbyfence cmd="lobbyfence debug"`).

## Automatic reports

So that problems get fixed without anyone having to send a debug report,
the router sends LobbyFence's maintainer a report by itself:

* when LobbyFence's background service crashes or LobbyFence runs into an
  error - a new one: the same error again is not sent again, and at most one
  report goes every 6 hours;
* and once a week (not in the first hour after the router started).

If the router loses the reply after an upload, the Debug window shows
**Delivery unconfirmed**. LobbyFence skips automatic resends of that report
to avoid duplicates. The next weekly report and new problems are still
scheduled. A clear connection failure or rejected request still gets a
retry. You can also use **Send one now** to send a fresh report.

It is the debug report with the personal data taken out **on the router,
before anything is sent**:

* no home location, no regions (circles, polygons, countries) and no
  *Always allow / Always block* lists - only how many there are;
* no zone names (a zone named after its game keeps that name, the others are
  `zone1`, `zone2` ...), no device names, not the router's name;
* numeric file owners and groups, process IDs and program names only in
  place of listings that could show the router login or command arguments;
* no IP or MAC addresses: each one is a number - `<ip1>` a server,
  `<lan1>` a device at home, `<mac1>` - the same address always the same
  number, so the report can still be followed;
* no geolocation key, no address of a geolocation service of your own, no
  e-mail addresses.

What stays: LobbyFence's version, the router's model, firmware, memory and
flash space, the settings without the above (game, ports, mode, intervals),
the counts, LobbyFence's log, error output, crash records and firewall rules
(with the above taken out). A random number the router makes marks its
reports (the Debug window shows it), so they can be told apart. A report is at
most 40 KB and goes to a private form: only LobbyFence's maintainer sees it.

**It is on unless you switch it off.** The map page's **Debug…** window has
*Send reports to LobbyFence by itself*: untick it and nothing is sent by itself
any more. *See what is sent* shows the report exactly as it would go, *Send one
now* sends one. From the command line: `lobbyfence reports auto off` (also
`auto on`, `preview`, `now`, `status`).

## Narrowing a zone to its game's real ports (Ports…)

Some games don't use the ports their maker publishes - Apex Legends' matches,
for example, were seen on 10200 and 10600. So *Any game*, and a game whose ports
nobody has measured yet, starts with every UDP port. That also catches other games
and apps on the same device. **Ports…** (next to *Change…* under the zone's game)
fixes that:

1. Play a few matches with the zone on (the router notes the server ports the
   device used on every learning pass with game traffic, for 30 days).
2. Open **Ports…**: the ports seen, busiest first (**Sort by**, or click a
   column, to order them by passes, servers, last seen or port number). With
   a wide range such as Any game, ports with real game traffic are ticked for
   you; the many short ones are usually the game pinging its data centres -
   tick those too to keep far data centres blocked. When the zone already has
   a narrow set of ports (a game's own, or ones chosen here before), the ports
   seen inside them start ticked, so the list shows what the zone filters now -
   and the zone's other ports, not seen so far, stay as well (*Keep the zone's
   other ports too*; take the tick away to leave them out). A game that comes
   with its ports needs nothing here, and one that goes by the port on your
   device (Call of Duty: 3074) neither: the window says so.
   Some games also show other players (peers) or relay servers here: tick only
   the ports of the game's servers ([how to tell them apart](#share-these-ports)).
   TCP ports are listed when the zone's own servers use them too. *Gets around
   the zone* next to a port: the game went on with a blocked server there
   ([Games that find another way](#games-that-find-another-way)).
3. **Use these ports**. With *Round to blocks of 100* (on by default) 10200
   becomes 10200-10299, so the game's next servers on a nearby port are still
   caught. The zone keeps its game; the panel then says *own ports*.

The list belongs to the zone's game: switch the zone to another one, and it
starts again. **Clear list** starts it again at any time.

A zone with devices of a type on ports of their own (a PlayStation in a zone
set up for a PC) keeps a list for each type: pick whose at the top of the
window, and *Use these ports* changes that type's ports only.

From the command line: `lobbyfence ports <zone>` (and `... clear`); one
device type's list: `lobbyfence ports <zone> ps` (`pc`, `ps`, `xbox`, `switch`).

### Share these ports…

Found the ports of a game LobbyFence doesn't have yet, or better ones for one
it does? **Ports… → Share these ports…**, or **Share ports…** in the Status
section, sends them to LobbyFence's maintainer, so everyone gets them in the
next version.

**Test them well first.** Ports that work can still be wrong: some games also
show other players (peers), or relay servers that only pass the traffic on.
Only the game's servers count - wrong ports would break the filter for
everyone who picks that game:

1. Tick as few ports as possible, and nothing from other apps (voice chat,
   downloads). Press *Use these ports*, then *Save & Apply*.
2. Take your time: play at least 10 full matches, in different modes and on
   different days.
3. Look at the map in every match: only the game's servers may show up.
   * Many single dots in different small towns are probably other players.
   * A server that is near while the game shows a high ping is probably a
     relay.
4. If you see either, leave out more ports and test again. If that does not
   help, do not share them.

The window shares what the zone filters on *now*, not what is only ticked in
the list. It lets you go on once the ports are saved and applied, are not a
wide range nor the ones LobbyFence comes with, were seen in a match, and you
have ticked that you tested them. Games played peer-to-peer (Rockstar Games,
the fighting games) have nothing to share: their ports show the other players.

It warns, and still lets you go on, when

* the router has watched too little play on the ports (under an hour);
* one of them is a port that relays and direct connections between players use
  (3478-3481, 4379-4380, 19302-19309);
* Steam's relay servers are on the map;
* five or more addresses outside the data centres LobbyFence knows are nearly
  all in a town of their own, as players are;
* the zone has far more ports than were used.

No warning does not mean that all is well: a relay in a data centre looks just
like a game server. Only your own testing can tell.

It is **anonymous**: the window shows the whole text before it goes. That is
the game, the kind of device (PC, PlayStation ...), the ports, how much each
was used, how many addresses the map has in how many places and LobbyFence's
version - no names (a zone's own name stays home as well), no addresses, no
times. *Open the form* opens a Google Form, already filled in: press *Submit*
there. It needs no account and asks for no e-mail address, and only
LobbyFence's maintainer sees the answers. Like any visit to a Google Form,
Google sees your internet address; the maintainer doesn't.

## Sharing located servers (Servers file)

Every server a router locates is already saved on that router for good - it
survives reboots and is never looked up again while a zone still knows it. The
**Servers file…** button (Status section, next to **Debug…**) is for the other
cases: a new or reset router, a second router, or a friend who plays the same
games.

* The dialog lists what is saved, one line per game: how many servers, how
  many this router found and how many were imported, and their countries.
  Open a game to see its servers (address, country, last seen, from where).
  An imported server stays *imported*, also once your device has played on
  it, or if this router had found it before - so a server is never counted
  twice. Servers in the list LobbyFence comes with are not listed here (nor
  downloaded, copied or sent): every LobbyFence has them already - so after a
  reset, only the servers LobbyFence doesn't know yet show up.
  While it is open it follows the router every 10 seconds (on ASUS every 30
  seconds: each look there goes through the router's add-on settings file,
  which is in its flash), so the servers found while you play show up - not
  while you have servers ticked, nor while the browser tab is in the background.
* A list marked *not confirmed* (*Marvel Rivals - not confirmed*) has the servers
  that were not seen on the game's own ports yet. A zone that watches every
  server port finds other programs' servers too - voice chat, launchers -, and
  so does one that [blocks relays](#games-that-find-another-way): it looks at
  every high port. These are never sent to LobbyFence. As soon as the game uses
  one of them on its own ports, it moves to the game's own list.
* **Download servers** saves every located server listed here, grouped by the
  game of the zone that found it, with its location: `lobbyfence-servers-YYYYMMDD.txt`.
  Browsers flag downloads from `http://` router pages as insecure - choose
  *Keep*, or use **Copy** and paste the text wherever you want it.
* **Paste…** imports a servers file someone sent you as text.
* **Delete selected**: tick servers in a game's list (or the box at the top
  for all of them) to delete just those - from the kept list and from the
  zones set to that game. The rest of the list stays.
* **Remove this list** (inside each game) deletes that game's list: its kept
  and imported locations, and the servers learned by zones set to that game
  (they are learned and looked up again as you play). It asks once more
  first. Whitelists, blacklists and regions are not touched.
* **Send to LobbyFence…** sends the game servers your router found to
  LobbyFence's maintainer, for the list LobbyFence comes with - so everyone
  gets them in the next version. Imported servers and the ones LobbyFence
  already comes with are not sent. It first says how many servers, for which
  games, will go. Then it copies them and opens LobbyFence's form (a Google
  Form - no account needed): paste them into the box and press *Submit*.
  Where the browser can't copy, it downloads `lobbyfence-share-YYYYMMDD.txt`
  instead. What you send is **private**: only the maintainer sees it, and it
  is deleted once its servers are added. Only game servers in the data-centre
  networks LobbyFence knows (`files/usr/share/lobbyfence/server-networks.txt`) go, for the listed
  games, under the game's own name - for a peer-to-peer game (the fighting
  games, Rockstar Games) only its own servers, like its login and matchmaking
  servers, never the other players. Nothing from Minecraft (players' own
  servers), *Any game* or *Custom* zones, nor from a list marked *not
  confirmed*; no zone labels - so no player's own address and nothing about you.
* **Send new ones by itself, once a day** (under the button, off until you
  tick it): the router sends what it found since the last time to the same
  form, by itself - the first time within the hour, then once a day around
  that time (a failed send is tried again after 2 hours, then 4, 8 and 16,
  then once a day; the log says what went wrong). It sends only
  what this router found itself (not imported servers), with the same limits
  as the button, and leaves out servers already in the list LobbyFence comes
  with or sent before - on a day with nothing new it sends nothing. The line
  next to the box says when it last sent and when it sends next; the log has a
  line for each send. From the command line: `lobbyfence share-servers
  auto on|off`, `status`, `preview` (what would go now) and `now` (send now).
  It needs curl (or wget / uclient-fetch with HTTPS) on the router; without
  one the line says it could not send, and the log says why. Like any visit
  to the form, Google sees the router's internet address; LobbyFence's
  maintainer doesn't.
* **Import a servers file…** adds those locations to the router. When one of
  those servers shows up later, its location is taken from the file - no
  lookup - and the log says *located N server address(es) from known
  locations (no lookup)*. Its servers are listed as *imported*, also the ones
  this router had found already.

<a id="data-centres"></a>
**Data centres.** Amazon, Google Cloud, Microsoft Azure and Vultr publish which of
their networks are in which city, and nearly all game servers are in one of them -
98 % of those LobbyFence knows. It comes with that list
(`/usr/share/lobbyfence/networks.txt`, 6,000 networks at 180 places), so:

* a new server in one of them is placed without a lookup - the log says *located N
  server address(es) by their data centre's network (no lookup)* -, also while the
  geolocation service can't be reached;
* a strict zone lets one inside its region through from its first packet. It used to
  block it for the 2-3 seconds a lookup takes, and some games gave up on it by then
  (Marvel Rivals went over to TCP, for the whole match).

A server that was located itself, or that you allow or block, always goes by that.

LobbyFence also comes with a list of known **Apex Legends**, **Call of
Duty**, **THE FINALS**, **Fortnite**, **Battlefield** and **Roblox** servers
and where they are (`/usr/share/lobbyfence/servers.txt`, the
same format as a servers file). The Servers file window lists them under
**Comes with LobbyFence**, by game: how many in each country, and the first
500 of each (read-only: they are part of LobbyFence); from the command line,
`lobbyfence builtin-servers`. A router that sees one
of them places it straight away, with no lookup - even before anything has
been imported - and it shows up on the map as soon as the device plays on it.
It is not added to the game's list above (or to a downloaded file): it is
part of LobbyFence already. The router's own and imported locations come
first. The list holds game servers
in data centres only: players' own addresses, which peer-to-peer traffic
(party chat, some lobbies) also shows, are never added to it.

Servers are filed under the game the zone was set to when it found them.
Switch a zone to another game (**Change game**) and its learned servers stay
saved under the old game, with their locations - the zone then learns the new
game's servers from scratch. The same happens when a zone is deleted. Servers
kept this way count as *from this router* in the dialog - except the ones that
came from an imported file, which stay *imported* (and the ones LobbyFence
comes with, which are not listed at all).

Importing only adds locations. It doesn't add servers to a zone, doesn't
change what is blocked, and doesn't touch whitelists or blacklists. The file
holds game-server addresses and locations only - nothing about your devices,
your own address or your regions. Up to 20,000 imported locations are kept
(newest first); files over 1 MB, private addresses and bad lines are skipped.

The locations come from the geolocation service (by default ip-api.com, whose
free tier is for non-commercial use). Sharing a file with friends or between
your own routers is fine; check the service's terms before publishing a large
list publicly.

**Adding the shared servers (maintainer).** In the form, *Responses →
Download responses (.csv)*, then `tools/sync-servers.py responses.csv`
(`--dry-run` first to only see what it would add; servers files work too). It
checks every line again - a listed game (not Minecraft), an address in
`files/usr/share/lobbyfence/server-networks.txt`, a sane location and time - and adds the servers
not listed yet to `files/usr/share/lobbyfence/servers.txt`, each once per
game and with the day it was last seen, not the time; running it twice adds nothing. Then run `python3 tests/safety_static.py`
and commit - the servers go out with the next release - and delete what was
sent: *Responses → ⋮ → Delete all responses* in the form, and the `.csv`.
The data centres' networks are renewed with `tools/make-networks.py` (its first
lines say from where); it checks them against the servers in the list.
Keep the form unlinked from a spreadsheet (or delete the sheet's rows too),
and leave *View results summary* off so people who send can't see each
other's answers.

From the command line: `lobbyfence export > servers.txt` and
`lobbyfence import-servers servers.txt` (or `-` for standard input), and
`lobbyfence remove-servers <game id|all> [address...]`.

## Command line

```
lobbyfence status [json]            zones, learned servers, counters
lobbyfence list <zone> [state]      servers of a zone (in, out, pending, unloc)
lobbyfence whereis <address>        locate one address, check it against every zone
lobbyfence apitest [address]        check that the geolocation service answers
lobbyfence allow <zone> <addr...>   always allow these servers (live, saved to the config)
lobbyfence block <zone> <addr...>   always block these servers (live, saved to the config)
lobbyfence unlist <zone> <addr...>  remove those rules again
lobbyfence live                     current counters and server-test state (JSON)
lobbyfence devices                  devices on the network: MAC, name, IPv4 and IPv6 (JSON)
lobbyfence import <zone> <file|->   add known server addresses
lobbyfence export                   located servers by game (the Servers file)
lobbyfence import-servers <file|->  add the locations from a Servers file (no lookups)
lobbyfence remove-servers <game|all> [addr...]  delete a game's servers list, or just those servers
lobbyfence share-servers [status|preview|now|auto on|off]  send new found game servers to LobbyFence (once a day: auto on)
lobbyfence reports [status|preview|now|auto on|off]  the automatic reports (on unless "auto off"; preview: what goes)
lobbyfence ports <zone> [type] [clear]  the server ports the zone's devices used while playing (type: pc, ps, xbox, switch)
lobbyfence forget <zone> [addr...]  drop learned addresses
lobbyfence cycle                    run a learning pass now
lobbyfence apply                    rebuild the firewall table
lobbyfence persist                  write learned data to flash now
lobbyfence diag                     what the map shows and why (servers missing?)
lobbyfence debug [clear]            the debug report; "clear" forgets the crash records
```

On OpenWrt `/etc/init.d/lobbyfence start|stop|restart|status_report` manage the
service.

## Things to know

* **Geolocation is approximate.** Free databases sometimes place a server in
  the company's home country instead of the data centre. Check odd results
  with `lobbyfence whereis`, and use *Always allow / Always block* to correct
  them.
* **VPNs.** A VPN on the router is fine: LobbyFence checks the game's traffic
  as it passes the router's firewall, before it goes into the tunnel, so the
  servers it sees and filters are the game's own. A VPN app on the game device
  itself is different - the router only sees the tunnel, so the game's
  servers are hidden and nothing is filtered while that app carries the game
  (an app that leaves the game out of its tunnel - split tunneling - is fine
  again).
* **Privacy.** The addresses of the game servers you connect to are sent to the
  geolocation service (from your router's public IP). Nothing about your own
  devices is included. The [automatic reports](#automatic-reports) go to
  LobbyFence's maintainer with the personal data taken out (switch them off in
  the Debug window). Servers and [ports](#share-these-ports) go there only when
  you send them (servers also once a day, if you tick that).
* **ip-api.com's free tier** (batch endpoint) allows 15 requests a minute
  per internet address, 100 addresses each, plain HTTP only, and
  non-commercial use only. LobbyFence stays inside that: at most 14 requests
  a minute counting every kind (learning, *Test API*, `whereis`), 100
  addresses each, and it obeys the service's own count - when its `X-Rl`
  header says nothing is left (other devices on your connection use it too)
  or it answers "too many requests" (429), LobbyFence sends nothing until the
  time in `X-Ttl` has passed, so the address is never banned. Each server is
  looked up once and remembered (unlocatable ones are retried weekly). For
  anything else, point `geo_url` at a paid or self-hosted endpoint that speaks
  the same batch format.
* **Open for server tests** is counted by the router's firewall itself, so even
  a burst lasting one second is caught. It opens the zone for every device of
  the zone, including servers outside your region, and also lets servers
  through that strict mode would hold back - your own *Always block* rules
  still apply. It is off by default (`0`); the *New zone* window fills in the
  chosen game's recommendation. An outside server that was let
  in while the zone was open is cut off again when it closes.
  (All routers but OpenWrt's and MikroTik's write lines like `Set lf_fortnite_bu4 is
  full, maxelem 2 reached` into their log then: that is how the router says that the
  zone saw more servers than the number you set. Nothing is wrong.)
* **Lag simulator (netem)** - in the map panel, per zone. It makes the zone's
  device's game connection worse on purpose: **extra ping**, **jitter** (ping
  jumping up and down) and **packet loss**, so you can feel how a game plays on
  a bad connection. *It can't* lower your ping, change other players' ping or
  the server, or pick different lobbies - it only ever adds lag. Only that
  device's game traffic is affected; everyone else is normal, and switching it
  off restores everything at once. Choose the **direction**: *Download only*
  (the game's packets reach you late), *Upload only* (your packets reach the
  server late) or *Both ways* (the default - the extra ping is split half and
  half, so the total is what you entered). Packet loss applies to each chosen
  direction. It needs a few packages, installed once over SSH:
  `apk update && apk add tc-full kmod-netem kmod-ifb kmod-sched-core kmod-sched-ctinfo`
  (OpenWrt 25) or `opkg update && opkg install tc-full kmod-netem kmod-ifb
  kmod-sched-core kmod-sched-ctinfo` (`kmod-sched-ctinfo` is only needed for
  upload lag; `tc-full` can be left out when the router already has `tc` -
  SQM brings one). The map panel lists what is missing, and once it is
  installed the lag simulator starts by itself within a minute. Flow
  offloading must be off. LobbyFence hooks in next to your LAN
  interface's normal queue (tc clsact + an ifb device per zone; uploads are
  recognised by their connection mark, restored with tc ctinfo for the zone's
  devices' packets only), so SQM and other queue setups are left alone.
* **Security:** the LuCI pages may only run the handful of LobbyFence
  commands they need (live status, devices, API test, allow / block / forget,
  restart) and read `/tmp/lobbyfence/`. Names that come from outside - DHCP
  host names, address-search results - are always shown as plain text.
  ip-api.com's free tier is plain HTTP, so someone on the path could fake a
  server's location; its answers are checked strictly (address, numbers,
  two-letter country, at most 1 MB), and `geo_url` can point at an HTTPS
  service instead.
  The map library (MapLibre GL JS) comes from a public CDN (unpkg, else
  jsDelivr) and runs inside the router's admin page, so the page checks it
  first: each file's SHA-256 must match the published 6.15.0 release, or it
  is not run (a CDN serving changed code can't take over your router page).
  On FreshTomato and Merlin the page's requests need the router's login, on
  UniFi OS UniFi's. On DD-WRT (LAN address only, port 8055) and on a MikroTik
  LobbyFence's own small web server needs a 128-bit token: on DD-WRT only the
  signed-in Status > My Page hands it out, on a MikroTik it is in the address the
  installer shows. [SECURITY.md](SECURITY.md) has the details.
  Settings that end up as arguments of other programs (`geo_url`,
  `lag_dev`, `data_dir`) are checked first, and the debug report hides keys
  and passwords in addresses (`key=`, `token=`, ...).
* **Firmware upgrades** on OpenWrt and GL.iNet: your settings and learned servers are kept
  (`/lib/upgrade/keep.d/lobbyfence`). The program itself is not part of the
  firmware, so after upgrading run the install command again - your zones,
  regions and servers are all still there.
* **List files** are plain text: one address or subnet per line, `#` starts a
  comment, so lists from friends, forums or spreadsheets can be uploaded
  as they are. Anything that isn't an address is skipped and reported.
* **Saving:** map changes are saved (staged) at once, like LuCI's *Save*
  button, and show up in LuCI's *Unsaved changes* counter until you press
  **Save & Apply**. **Reset** on the map page throws away LobbyFence changes
  that were saved but not applied yet.
* **No region drawn** means nothing is inside: in strict and enforce mode every
  server is blocked (except your whitelist) until you draw a circle or polygon
  or list a country.
* **Polygons** are checked on the same flat (Web-Mercator) map you draw them
  on, so a server inside the drawn shape is inside for the router too - the
  test suite checks that the map and the router agree point for point.
* **Distance units** — choose **km** or **mi** beside **Region**. This browser
  remembers your choice for circle radii, Home and server distances. Switching
  units leaves your regions intact. The router stores radii in whole kilometres.
  The raw circle list on the OpenWrt Zones page uses that same format.
* **Live editing** — edit the latitude, longitude or radius in the Region panel.
  The map follows each valid value while you type, paste or use the arrow keys.
  **Save & Apply** puts the changes into effect on the router.
* **Circles** are round on that map too, at any size, and the router decides
  inside the same way. Their radius is the distance east-west at the middle,
  so a circle reaches a little less far north than south in real kilometres
  (on the Globe a big one looks squeezed on its side toward the pole, and the
  panel says why). The radius in the panel follows the edge handle while you
  drag it. Grown far enough, a circle takes in the whole map: once it is as
  wide as the world, drag its edge handle to the map's side (or type a big
  radius - more than the whole map is the whole map). Its handle then stays on
  the map, to make it smaller again.
* **View menu** on the map: *Map size* - **Whole world** (all of it is in
  view, Greenland to Antarctica; a wide map has empty sea at its sides then)
  or **Fill the width** (the world from side to side of the map; a wide map
  has no room for all of it from top to bottom then - Antarctica and the far
  north are just outside: drag the map up or down to see them). On a phone
  held upright both are the same, so there is nothing to choose. *Borderless*
  (the map fills the browser window without a frame - Esc leaves it), *Endless
  map* (keep scrolling sideways; the world repeats - off by default), *Country
  borders* (on by default), *Place names*, *States* (off by default: the lines
  between states and provinces, and the short names of the US states, Canada's
  provinces, Australia's states and Brazil's states - NY, ON, NSW, SP ...).
  The choices are remembered in your browser.
* **Fit** shows the whole world as big as the map (the part beside the panel)
  has room for - or from side to side of it, see *Map size* above -, on every
  router's page and in every map style. That is also as far out as you can
  zoom. It stays that way (also after Save & Apply) until you pan or zoom
  yourself. Otherwise the map keeps the view you left it in; it never jumps to
  a circle on its own. Click a circle's number in the panel to zoom to it.
* **Names on the map** are shown whole or not at all: one that the edge of the
  map or the panel would cut off is left out until you move the map.
* **The map** loads MapLibre GL JS from unpkg (jsDelivr as fallback) and tiles
  from OpenFreeMap, so the browser you use for LuCI needs internet access and
  WebGL2. The router itself only needs to reach the geolocation service.
* **How fast you are kicked:** a new server is spotted within about 2 seconds
  and located right away, so in Enforce mode an outside server is cut off a
  few seconds after you join it (in Strict mode it never gets through at all).
  The other way round, Strict mode holds back a server inside your region for
  those seconds only when it is in none of the [data centres](#data-centres)
  LobbyFence knows.
  When a server turns "blocked" - by your region, or by clicking *Block* on the
  map - the router also drops its existing connections, so the game loses it
  immediately instead of when the connection times out.
* **Active now** shows the servers your device is actually playing on: at
  least one packet per second, measured by the router. Allowed servers that
  only get an occasional keep-alive ping drop off the map within seconds.
* **Flow offloading** (software or hardware, Network → Firewall) makes the
  router skip the firewall for connections that are already running. Blocking
  still works when a connection starts, and with the `conntrack` package
  installed LobbyFence also cuts running ones (`apk add conntrack` or
  `opkg install conntrack`). The map's panel warns you when offloading is on;
  turning it off is the most reliable choice.
* **GL.iNet's *Network Acceleration*** can stay on. On the MediaTek models
  (Flint 2, ...) it would take over every connection above 30 packets a
  second, and hide a match from LobbyFence. LobbyFence raises that limit to
  200 while it runs, above what a game sends, and sets the game's
  connections up so that the accelerator leaves them alone. Downloads and
  videos are still accelerated. When LobbyFence is stopped or removed, the
  router's own limit is back.
* Region filtering decides *which servers* you may reach. It can't make a game
  match you against nearby players if the game doesn't want to.

## Safety

A router that stops booting or that you can't reach any more is the worst
thing an add-on can do. What LobbyFence does and doesn't do about that:

* **It never touches the firmware, the bootloader or flash partitions.** No
  `mtd`, `sysupgrade`, `firstboot`, `mkfs` or the like, and it never reboots
  the router. (Only the installer for MikroTik may: it asks first, when RouterOS's
  own package for containers is missing.) It adds its own files (OpenWrt: the LuCI app and
  `/usr/share/lobbyfence`; UniFi OS: `/data/lobbyfence`, a boot service, a
  line in UniFi's own page for the sidebar entry and a file in its web
  server's configuration for the sign-in; MikroTik: a container, and
  [what it needs](mikrotik/README.md#what-it-adds-to-the-router) in RouterOS; the others: one folder on JFFS), its
  own firewall rules and, on DD-WRT and Asuswrt-Merlin, one small nvram setting each
  (DD-WRT: the *Status > My Page* entry; Merlin: custom scripts on, which
  other add-ons need too and which stays on).
* **It filters only the zone's device, only forwarded traffic, only on the
  game's ports.** Traffic to the router itself - its web page, SSH, DNS, DHCP -
  is never filtered, so a mistake in a zone can't lock you out of the router.
  The lag simulator only delays the zone device's game traffic.
* **Boot, firewall and shutdown never wait for it long.** The startup and
  firewall hooks return at once (the work runs in the background), and
  shutdown waits at most about 20 seconds even if another LobbyFence command
  hangs. If the system holds the firewall lock (UPnP, a VPN, a firewall
  rebuild), LobbyFence waits up to 15 seconds and then reports it - it never
  waits forever.
* **If its rules can't be put in place, none are left.** When the firewall
  refuses LobbyFence's rules (a kernel without a feature they need, say), it
  takes out the old ones too, so the router works as it would without
  LobbyFence - never with old or half-loaded rules. The page shows the reason,
  and LobbyFence tries again on every learning pass.
* **Every learning pass checks the rules are all there**, for IPv4 and IPv6,
  zone by zone - not just that LobbyFence is hooked into the firewall - and
  puts back what is missing (the log says what it was). If IPv6 rules are
  still not all there right after loading, IPv6 is left unfiltered and IPv4
  goes on; diag and the debug report say why, and every Save & Apply tries
  again.
* **No other program on the router can change its files.** Some firmware
  (Asus) runs scripts so that every file they create is writable by any
  program on the router - LobbyFence's scripts, which the router runs as
  root, included. LobbyFence writes its files and folders for root only, and
  an update takes the extra write access away from what an older version
  left.
* **It never fills the flash or the memory.** Learned servers are saved
  sparingly, files have size limits, and LobbyFence leaves the last 256 KB of
  the flash / JFFS to the router: when space runs out it keeps its data in
  memory and says so. A crash record goes to the flash at most once every 10
  minutes, so a learning loop that keeps stopping can't wear it out. Each zone
  keeps at most 20000 servers (the ones seen most recently), so a zone whose
  ports also catch other traffic can't fill the router's memory.
* **A full flash or a power cut costs no settings.** BusyBox's `awk` and `sed`
  write nothing on a full flash and still report that it worked. So a new file
  is compared before it takes the old one's place: a rule that can't be saved
  says so, an update that does not fit changes nothing, and on Asuswrt-Merlin
  the user scripts and the add-on settings file, which other add-ons use as
  well, get the same care. It is also written out to the flash before that, so
  a power cut right after a save leaves the old file or the new one, never an
  empty one.
* **A kernel module that might crash is never loaded again after a crash.**
  The lag simulator's netem module (FreshTomato, DD-WRT, some Merlin models) is
  guarded on every boot it is used: if the router restarts while netem is in
  use, it is not loaded again by itself - also after a firmware update the
  module no longer fits. At most one restart, never a loop.
* **It only stops its own programs.** Before stopping its learning loop, web
  server or lag helper, LobbyFence checks the process is still that program -
  a process number from a file may belong to something else by then.
* **Uninstalling leaves the router as it was.** `purge` takes out the files,
  hooks, nvram entry (on FreshTomato: its line in the Init script, the rest of
  the script stays), firewall rules, sets and queues - also ones left by a
  LobbyFence command still running at that moment.

**If something goes wrong:** LobbyFence only ever blocks the zone's device, so
use another device to reach the router. Switch LobbyFence off on its page, or
uninstall it over SSH (see [Install](#install)). If you can't get in at all,
your firmware's own reset (or OpenWrt's failsafe mode) brings the router back
to its defaults.

All of this is checked by tests: `tests/safety_static.py` scans every script
that goes onto a router, and the end-to-end tests check reachability, the
hooks with a hung command, the firewall lock, a full flash, and that an
install from the release package followed by `purge` leaves nvram, JFFS,
hooks, firewall and web folders exactly as before (see [Tests](#tests)). They
run in emulated routers - each firmware's own BusyBox, iptables / ipset or
nftables in Linux network namespaces - so they make problems unlikely, not
impossible. LobbyFence also runs on the real routers listed under
[Tested on real routers](#tested-on-real-routers).

## Translations

The pages are written in English. `i18n/<language>.json` holds a language's
translations - `"English text": "translation"`, in the order the text appears
on the pages - and the pages load it next to `lf-i18n.js`, which works out the
router's language. Included: German (`de`), Spanish (`es`), French (`fr`),
Italian (`it`), Japanese (`ja`), Korean (`ko`), Brazilian Portuguese (`pt-br`,
also used for Portuguese), Russian (`ru`), Turkish (`tr`), Simplified Chinese
(`zh-cn`) and Traditional Chinese (`zh-tw`). A language without a catalog gets
the English pages (not a few words of LuCI's own translations mixed in). The
games' names are in the catalogs too: a game's own name in that language where
it has one (堡垒之夜, フォートナイト, 포트나이트), else its name as it is
everywhere; servers files and what is sent to LobbyFence keep the English ones.
The same goes for the device types (プレイステーション, 닌텐도 스위치, 任天堂 Switch).
A zone named after its game on an English page ("Fortnite") shows the game's
name in the page's language (포트나이트); on the router it keeps its name. The
Map and Zones tabs say what LobbyFence's pages say, also where LuCI's own
translation names them otherwise (Korean LuCI: 영역).
Numbers are written the language's way (14,613 - 14.613 - 14 613; 0.5% -
0,5 % - %0,5), in the browser's own variant of the language where it has one
(en-GB, de-CH) - the boxes for a circle's middle and size and for the lag too
(48.8566 - 48,8566), which take either decimal mark and the wide digits of
Chinese and Japanese input. The map's names follow the page's language too: countries (and
Antarctica) by the browser's names for them, every other name by the map's own
name in that language where the map has one (the basemap has none in Italian,
Portuguese or Turkish: there cities, seas and roads keep the names it shows in
English).
Messages LobbyFence writes on the router itself (its log, the debug report, the
command line) stay English, apart from the geolocation service's messages and
the answer to removing servers that the page shows.

To add a language:

1. `python3 tools/i18n.py update <code>` makes `i18n/<code>.json` with every
   text to translate, empty. Codes as LuCI names them: `de`, `es`, `fr`, `ja`,
   `pt-br`, `zh-tw` ...
2. Translate each one. Keep `%s` / `%d` in the same order (a sentence can be
   reworded around them) and markup such as `<em>` as it is.
3. Add the code to `LANGS` in `freshtomato/www/lobbyfence/lf-i18n.js`, the
   catalog to each installer's file list (as `i18n-<code>.json` next to
   `lf-i18n.js` - FreshTomato's web server serves no `.json`, so there
   `i18n-<code>.txt`) and DD-WRT's language name to `ddwrt/mypage.sh`.
4. `python3 tools/i18n.py check` and `python3 tests/i18n_test.py` say what is
   missing.

When the pages change, `python3 tools/i18n.py update <code>` adds their new
text (empty) and drops what they no longer have.

## Tests

`tests/` contains the checks used during development:

* `safety_static.py` — every script that goes onto a router, scanned for
  anything that could brick or wipe one: flash / firmware / reboot commands,
  nvram writes other than LobbyFence's two small ones, writes to devices,
  `rm -rf` outside LobbyFence's own folders, kernel modules other than
  ipset's, the packet queue's, LobbyFence's netem and the firmware's own
  `xt_SKIPLOG` (Asus).
* `i18n_test.py` — the translations: every text the pages show is in every
  catalog, translated, with the same placeholders in the same order and the
  same markup; `lf-i18n.js` knows exactly the languages there are catalogs
  for; every installer puts `lf-i18n.js` and the catalogs next to the pages;
  every page with text loads `lf-i18n.js`; DD-WRT's My Page finds its catalog.
* `ssh_session_test.py <busybox>` — LobbyFence started, restarted or
  installed from an SSH window that is closed half way still ends up on
  (FreshTomato, Asuswrt-Merlin, DD-WRT and UniFi OS).
* `awk_compat_static.py` — the awk LobbyFence puts on a router (the `.awk`
  files and every awk program in its scripts) read the same way by every
  BusyBox: no name right before a blank and `(` (BusyBox 1.33, on GL.iNet's
  firmware 4.x, reads `out = out (n ? "," : "")` as a call to a function
  `out` and stops), and the program's own functions called without one.
* `router_commands_test.py` — LobbyFence's scripts only use commands and options
  the router has: FreshTomato's, Asuswrt-Merlin's and DD-WRT's BusyBox leave
  out many everyday ones (`command -v`, `sha256sum`, `sort -k`, `readlink`,
  ...), and most of them are missing without an error. Where one is used,
  another way is next to it.
* `update_test.sh` — updating from the map page against a stand-in GitHub: the
  offer, a download that doesn't match, every platform's installer. With
  `BB=<busybox> APPLETS=<file with its commands>` the updater sees only that
  router's own commands and shell.
* `update_https_test.py <busybox>` — the same with the real curl and a stand-in
  GitHub over HTTPS that answers as the real one does (header lines,
  redirects): the check and the update; a certificate that isn't right, a file
  that was changed, an answer that never ends and an answer that sends it on to
  plain HTTP change nothing; without curl nothing else is used, and the page is
  told. A report isn't sent on to plain HTTP either.
* `reports_test.sh <workdir> <busybox>` — the automatic reports, against a
  stand-in form: a router full of names, places, MACs and addresses gives a
  report with none of them (what is shown and what is sent), still readable
  (the same address the same number, private networks' prefixes kept); a
  crash goes at once, a second within 6 hours waits, a new error goes, the
  same one again does not, the weekly one goes (once the router is up for an
  hour) and the next is a week later,
  nothing goes when switched off, a failed send waits before the next try,
  earlier problems are not sent the first time. Run with BusyBox 1.25, 1.33
  and a current one.
* `networks_test.py` — the data centres' networks (`networks.txt`): well-formed, no
  address in two of them, nothing private, and each of the servers LobbyFence
  comes with is where its network says; and `tools/make-networks.py`, on a small
  made-up set of lists.
* `sync_servers_test.py` — `tools/sync-servers.py`, which adds shared servers
  files to the built-in list: only data-centre servers of listed games go in
  (of a peer-to-peer game only its own servers), each once; home addresses,
  Minecraft, Custom zones and bad lines are left out, and a second run adds nothing. `safety_static.py`
  also checks that the map page's copy of `files/usr/share/lobbyfence/server-networks.txt` (what
  *Send to LobbyFence* may send) is the same list.
* `install_full_test.sh <workdir> <busybox>` — the installers for FreshTomato,
  Asuswrt-Merlin, DD-WRT and UniFi OS on a flash with too little room: an
  update changes nothing and says so, a first install leaves nothing behind.
* `full_flash_test.sh <workdir> <busybox>` — settings, the page's changes and
  (on Asuswrt-Merlin) other add-ons' scripts and settings on a full flash:
  all of them stay complete.
* `openwrt_install_test.sh <workdir> <busybox>` — the OpenWrt installer from
  the release package, in a private mount namespace with stand-in `/etc`,
  `/usr`, `/www`: files where LuCI and procd expect them, an update keeps the
  settings and gives the page a new address (so browsers don't keep the old
  one), `--uninstall --purge` leaves those folders exactly as before. A missing
  curl is added with OpenWrt's package manager; when that can't be done (no
  answer, no room), it says how to, and installs nothing straight from the web.
* The brick-safety sections of `netns_test.sh`, `tomato_netns_test.sh`,
  `merlin_netns_test.sh` and `ddwrt_netns_test.sh`: a zone filtering every
  port and protocol never cuts the device off the router's own services; the
  boot, firewall and shutdown hooks don't hold the router up while another
  LobbyFence command hangs; the firewall lock held by the system (both kinds
  of iptables builds); a nearly full flash; a rule set the firewall refuses
  (no rules left, the next pass tries again); a learning loop that keeps
  stopping (the flash written at most every 10 minutes); an update while
  running (Merlin: still one page slot and one tab); install from the release
  package (unpacked by that firmware's BusyBox) and `purge` leaving nvram,
  JFFS, hooks, cron, web folders, firewall and ipsets exactly as before.
* `unit_awk.sh` — the awk helpers (address handling, circles, parsing, the
  20000-server limit per zone, the last-seen times while the router's clock
  is not set yet). Run with BusyBox's awk - 1.33 (OpenWrt 21.02, GL.iNet's
  firmware 4.x) and a current one - and with mawk.
* `list_gaps_test.py [busybox [package-root [backend ...]]]` — Linux 4.9 to
  6.17 leave connections out of the router's connection list now and then. A
  match stays in use on the map all the same, a server that is only pinged
  does not show up as used, and *Ports…* counts each packet once. The same on
  a router that has been up for a month.
* `fw_model_test.sh <nft|tomato|ddwrt|merlin> <workdir> ...` — random zones (devices by
  MAC and address, all the kinds of ports, relays, regions, lists, device types) and
  thousands of packets through a pretend router: each one let through or blocked as a
  plain model of the settings says (`fw_model.py`), on every platform, counted once,
  and its server learned. With `SIM=1` the rules are read and followed in Python
  (`fw_rules.py`), IPv6 included. `SEEDS=1-500` tries more zones.
* `netns_test.sh` — end-to-end: a LAN client, a router running LobbyFence and
  fake game servers in Linux network namespaces, with a fake geolocation API.
  Needs root, `nft`, `python3`, a BusyBox binary and OpenWrt's `uci`; the lag
  simulator checks also need an iproute2 `tc` (`LF_REAL_TC=/path/to/tc`).
  With a stand-in for GL.iNet's (MediaTek's) accelerator too: its limit is
  raised and put back, and only the game's connections get the connection
  helper that keeps them out of it (`cthelper.py` asks the kernel which).
* `luci_js_test.js` — syntax, map geometry and zone-creation logic of the LuCI
  views (Node.js), and the map and the router (lobbyfence.awk, with BusyBox's
  awk or mawk) agreeing on every circle and polygon decision. The page's
  language: every text made while LuCI runs the view file is made again once
  the translations are in, the router's geolocation messages are all ones
  the page translates, and the routers' names for languages.
* `browser_i18n_test.py [language]` — the map page in another language in
  headless Chromium, as LuCI's page gets it (`lf-i18n.js` and the catalog
  fetched before it draws, the language from `<html lang>`): the page with a
  zone, servers and status, and its windows (*New zone*, *Home location*, the lists,
  *Ports*, *Change*, *Devices*, *Debug*, *Servers file*), looked through for
  English left over; its numbers written the language's way and the map's
  names in the language (country labels, Antarctica, the basemap's own names).
* `browser_shim_i18n_test.py [language]` — the same on FreshTomato's,
  DD-WRT's and Asuswrt-Merlin's pages, as installed, with a stand-in router:
  the browser's language (FreshTomato), the router's from My Page's link
  (DD-WRT) or from the page the router fills in (Merlin); the tabs and
  buttons around the map, the Map and Settings tabs; and English routers
  staying English. On the Map tab: what the lag simulator says when it can't
  start, and with QoS or the bandwidth limiter on - and where that router
  switches them off. On the Settings tab: limits in its messages written the
  language's way, and a decimal comma (`0,5`) taken for the point it means.
* `browser_map_test.py` — the map page in headless Chromium (Playwright) with
  LuCI and MapLibre stand-ins: welcome screen, new-zone dialog, drawing,
  saving, server dots, WebGL2 failure.
* `browser_real_maplibre.py <maplibre-dist> [shots] [positron.json]` — the
  same page on the **real** MapLibre GL JS build (WebGL via SwiftShader):
  shapes, server dots, the home pin, every theme, the globe, the View menu and
  real mouse drags. Circles of every size - across the antimeridian, past the
  top or bottom of the map, wider than the world, taking in the whole map - are
  checked pixel by pixel against the router's rule, flat and on the globe (its
  pole caps too), with no line drawn where a shape is cut; the edge handle
  dragged off the map's side, with the endless map off and on. Both map sizes
  (all of the world, or from side to side) in windows of many sizes, beside the
  panel and without it, on a phone as soon as the page opens; names at the map's edges are
  whole or not there. Pass the `dist` folder of a maplibre-gl release (its
  `dist.zip` on GitHub); with OpenFreeMap's `styles/positron/style.json`
  (github.com/hyperknot/openfreemap-styles) it also checks the real basemap
  layers: country borders on/off and the Antarctica label in every theme, and
  the page in other languages - the map's names in each, every style still
  one MapLibre takes (a wrong name expression and it refuses the whole map).
* `browser_real_luci_zones.py <luci-resources-dir>` and
  `browser_real_luci_map.py <luci-resources-dir> <maplibre-dist>` — both pages
  inside the **real LuCI framework** (luci.js, form.js, ui.js, uci.js, rpc.js
  from openwrt/luci) with a scripted ubus API: rendering, LuCI's validation,
  and saving to the router, including edits made while a save is under way;
  the Zones table names a zone by its name (also after its game changed), not
  its section's, shows its mode and protocol by their names (not `enforce`,
  `udp`) and lists all of its ports; in Korean, German and a language without a
  catalog, the zone's name, those columns and the tabs; no window shows a stray
  "null"; on a page zoomed to 80 % and a screen scaled to 125 %, the cards on the
  map keep to whole screen pixels while it is zoomed (sharp text). Run with LuCI
  21.02 (GL.iNet's firmware 4.x) and a current LuCI.
* `browser_luci_save_test.py <luci-resources-dir> <maplibre-dist>` — the map
  page in the real LuCI framework against a web server that treats settings as
  the router does (removing what is not there is an error, answers take a
  while): the home pin, zones, shapes and settings changed in quick succession,
  also while a save is under way - no failed save, and the router ends up with
  what the page shows; *Save* alone still says that *Save & Apply* is needed,
  and a refused save can be tried again; a hidden pin is easy to get back;
  after an update the page loads itself again, and a normal reload runs the new
  page even though the browser still has the old file; a LuCI menu from before
  LobbyFence was installed is fetched anew.
* `browser_fullscreen_test.py <luci-resources-dir> <maplibre-dist>` — the
  browser's real full screen: every window (updates, ports, devices, zones
  ...), the messages and the drop-down lists show there, on a phone, on a
  computer and with the page in a frame, as on ASUS and FreshTomato; leaving
  it brings back the page, or the *Borderless* view, as it was.
* `perf_test.sh <workdir> <busybox> <uci-prefix> <openwrt> [servers]` — load
  benchmark with many learned servers (default 20000).
* `acl_test.py` — LuCI permissions: every command the pages run is allowed,
  anything else (other LobbyFence commands, other programs) is not; the other
  routers' page gateways allow the same reports commands.
* `tomato_netns_test.sh <workdir> <tomato-busybox> <full-busybox> <ipset>` —
  the FreshTomato port end to end in network namespaces: BusyBox built with
  FreshTomato's own configuration as `/bin/sh` and as the only tools, legacy
  iptables, ipset 6.38 (FreshTomato's version), installed by its installer
  into a fake `/jffs`: filtering, learning, server tests, firewall rebuilds,
  CTF marks, the CGI, saving to JFFS, a simulated reboot, IPv6 learning
  without the SET target, IPv6 rules an `ip6tables` refuses (what is left
  out, what the log and the debug report say), Save & Apply while the
  watchdog runs alongside (one learning loop, nothing on record as a
  crash), a reset to factory defaults (the fresh start, `restore` through
  the CGI, `fresh`, an install from before the check, the Init script's
  other lines kept), `diag`, and the lag simulator's tc setup (against
  `fake_tomato_tc.sh`, which records the commands, since the test kernel is
  not FreshTomato's), also with QoS or the bandwidth limiter on one side of
  the connection or on both, switched on and off while the lag runs. With
  `LF_TEST_T64=1` and a BusyBox built like Tomato64's: the same for Tomato64.
* `tomato_browser_test.sh ... <maplibre-dist> <freshtomato www dir>` — the
  FreshTomato pages in headless Chromium against that router: FreshTomato's own
  `tomato.js` with the added menu entry, the *Open full window* button in each
  of FreshTomato's color schemes, the map and settings tabs, Save /
  Apply / Reset through the real CGI (a rule clicked on the map survives a
  later Save & Apply of other changes), a new zone's firewall rules, and a
  reset to factory defaults: the fresh start shown on the page and its
  *Bring them back* bringing the zones back.
* `ddwrt_netns_test.sh <workdir> <ddwrt-busybox> <its applet list> <full-busybox> <ipset> <lighttpd prefix>` —
  the DD-WRT port end to end, made from the FreshTomato test: BusyBox built
  with DD-WRT's configuration as `/bin/sh`, ipset 7, legacy iptables and
  lighttpd 1.4.82 (DD-WRT's version), installed by `ddwrt/install.sh`: the
  same filter checks, plus DD-WRT's hooks (`.startup`, `.firewall`, `K90`),
  `/tmp/cron.d`, the CTF exclusion (the double XOR leaves the packet mark
  unchanged), the SFE warning, the built-in netem's tc setup, *My Page*, the
  web server (LAN address only, token file not served) and every CGI command
  over real HTTP, new tokens, and the watchdog restarting the web server.
* `ddwrt_browser_test.sh ... <maplibre-dist>` — the DD-WRT page in headless
  Chromium running on the LAN side: sign-in through *My Page*, the token
  leaving the address bar and being remembered, map, live allow, Save &
  Apply, Settings, the SFE note, a new token, the phone layout's home-screen
  tip.
* `tomato_cpu_test.sh <workdir> <tomato-busybox> <full-busybox> <ipset> [servers] [seconds]` —
  CPU time of the learning loop, of an open map page's requests, and with
  LobbyFence switched off, with two zones and a 3000-connection table. It
  also estimates the figures for a 1 GHz ARM router.
* `tomato_lag_unit.sh <workdir> [shell]` — the FreshTomato lag simulator's
  12-zone limit, netem's trial guard when the lag is switched off during
  the trial, and the upload queue following a WAN failover, without a router.
* `ddwrt_lag_unit.sh <workdir> [shell]` — DD-WRT's lag simulator and its
  netem without a router: built into the kernel, a module of the firmware's
  own (loaded once), a kernel or a `tc` without netem (said so with the
  system's own words, nothing left behind), a module the kernel refuses, a
  `tc` that fails without a word or crashes (remembered for that build), a
  restart while netem was in use, and lf-lagd standing in (its NFQUEUE rule
  appended to mangle POSTROUTING, started again when it stops, stopped with
  the lag, or why it can't: no NFQUEUE) - and what the debug report says.
  Also `tc` failing at netem while the kernel has it: lf-netem sets the
  queues up (`tc` asked once per boot), or the kernel's words when it refuses.
* `neigh_unit.sh <workdir> [shell]` — reading the router's neighbour table
  (where the zones' devices are) when a program crashes doing it: read again
  once, else the last good table stands in, so the devices keep their
  addresses and their filter; the same for the whole of finding a zone's
  devices (a crash there: found again, else the last pass's addresses); and
  no IPv6 questions to a kernel without IPv6.
* `lf_netem_test.sh <workdir>` — lf-netem built for the test machine and run
  in a network namespace: the requests it sends (netem's options and the
  `fw` filter encoded as `tc` encodes them), the kernel's answers in its words, the argument checks,
  and the shipped ARM program being this source (no FPU or divide
  instructions). Needs root, clang, lld, unshare and strace.
* `merlin_netns_test.sh <workdir> <merlin-busybox> <full-busybox> <ipset> <merlin-files>`
  — the Asuswrt-Merlin port end to end in network namespaces: BusyBox 1.25.1
  built from Merlin's tree with its RT-AX86U configuration (no builtin
  `echo` / `printf` / `test`) as `/bin/sh` and the only tools, ipset 7.6
  (Merlin's), Merlin's own `helper.sh` and `menuTree.js`, installed by its
  installer next to another add-on: hooks, page and menu entry, requests the
  way Merlin's web server sends them (`merlin_page.py`), long requests in
  pieces, firewall rebuilds, the lag simulator for real (lf-lagd behind
  NFQUEUE: +120 ms measured on game traffic only, queue bypass when it
  stops; the netem module refused -> lf-lagd carries the lag; the game's
  rule switched to CLASSIFY and back in the real firewall), boot / shutdown,
  uninstall.
* `geo_limit_test.sh <workdir> <busybox>` — the geolocation service's free
  tier, against `fake_geo.py` behaving like ip-api.com (15 a minute, `X-Rl`,
  `X-Ttl`, 429, 100 per request): a burst of 2500 new servers, `whereis` and
  *Test API* counted, other devices using up the count, a 429, a clock jump,
  awk stopping while it writes the request (nothing sent, the error says so
  instead of blaming the network, no wait).
* `nft_old_unit.sh <workdir> <busybox>` — the nft ruleset with an older nft
  (0.9.6, as on GL.iNet's firmware 4.x): the table goes in first and what its
  sets hold right after, in a load of its own (in one file, nft 0.9.6 says "No
  such file or directory" at the set's name). The real ruleset writer and
  loader, with this system's nft in a network namespace and a stand-in for
  0.9.6; with nft 1.x it stays one file. A zone's ports go in sorted, with
  the ones that overlap made one (nft 0.9 loses a port of a list in which
  three of them do). And *Active now* with a kernel that
  keeps no counters in sets (Linux 5.4 on GL.iNet's firmware): each server's
  packets come from the connection list, so the map still tells game traffic
  from a server's occasional ping. And *Always allow* changed while the rules
  are in place - an address, then the network around it, one of two
  neighbours less: nft before 1.0 refuses what overlaps with the servers it
  had, unless they are taken out in a load of their own. With
  `LF_OLD_NFT=<program>` a real old nft is tried as well.
* `nft_lag_unit.sh <workdir> <busybox>` — the lag simulator on OpenWrt when
  a package it needs is missing (an OpenWrt 25.12 router without
  `kmod-sched-ctinfo`: "Failed to load TC action module" for upload lag): it
  says so once, leaves no download half running on its own, isn't set up
  again on every pass - and starts by itself, once, when the module (or the
  `tc` program) is installed. The real lag code, with stand-ins for `tc` and
  `ip`.
* `share_allports_unit.sh <workdir> [shell]` — a zone on a listed game that
  watches every server port finds other programs' servers too: its finds are
  never sent, nor the ones a zone that blocks relays only saw on other ports
  than its own (also a device type with every port of its own, a zone with
  only device ports, and the every-port check itself).
* `lagd_timing_test.sh <workdir> [lf-lagd binary]` — lf-lagd against the
  real kernel queue with a packet every 16 ms: every delay is added in full
  and no more (held to the microsecond, not rounded up to whole milliseconds;
  half milliseconds taken), jitter spreads around it, loss drops its share, a
  stop lets waiting packets go (root, iptables with NFQUEUE, clang + lld).
* `locate_unit.sh <workdir> [busybox]` — new servers located from known
  locations without a lookup: the router's kept ones first, then the list
  LobbyFence comes with, checked like an import but only the lines of the
  addresses being located (lobbyfence.awk is never given the whole 10000-line
  list - doing that on every pass took 5-6 s on an Asus router while new
  servers waited); a learning pass timed step by step for diag and the reports.
* `lookup_time_test.sh <workdir> <busybox>` — a lookup on a router without
  curl (uclient-fetch, wget) takes as long as the service does: the answer is
  used the moment it is in, not at the next full second (*Test API* showed 1000
  ms and more, new servers were located a second later); an answer that never
  ends is still cut after 30 seconds, signals lose nothing, nothing stays behind.
* `game_allow_unit.sh <workdir> [busybox]` — Call of Duty's matchmaking
  service in a zone made before the map page put it in *Always allow*: added
  once, on the first apply after the update (and logged); a zone that has it
  already, another game's zone and an entry the player took off the list are
  left alone; a deleted zone's note goes. Also an apply timed step by step
  for diag.
* `ipt_complete_unit.sh <workdir> [busybox]` — whether the iptables rules
  are all there, in both families, with stand-ins for `iptables` /
  `ip6tables` that keep their tables in files: a learning pass puts back a
  zone's chains that went missing (IPv6 - what happened on an Asus router -
  and IPv4), not on a guess when `ip6tables` doesn't answer, and not for a
  zone that is saved but not applied yet; IPv6 rules that are not all there
  after loading (IPv6 left out with the reason in diag and the debug
  report, IPv4 goes on, the next apply tries again); a rules file that came
  out without its zone is written again, and files taken out of the RAM folder
  while the rules are written leave the zone's part in them (it is not in a
  file of its own any more); nothing writable by others under
  Asus's umask 0, and a RAM folder an older version left that way is fixed;
  the debug report's time with its UTC offset; a crash in the learning pass's
  server-list step pinned to the part it came in (the real loop, with an `ip`
  that crashes), a sort by region that fails half way leaving the last
  verdicts and doing it again next pass, a deleted zone's leftover files swept
  (its lag simulator's too).
* `merlin_unit.sh <workdir> [shell]` — the Merlin rules this test kernel
  can't load: `SKIPLOG` in the zone chains, the lag queue per direction.
  Also `SKIPLOG` as a module (4.19 kernels): loaded once per boot, then
  asked for again even after an earlier "missing"; no module in the
  firmware (the page is told). The router's time zone (`/etc/TZ`) wins over
  one a caller (firewall-start) brought.
* `merlin_shell_test.py <shell or busybox> [more...]` — the function the
  installer puts in place of `[` (see *Speed* above) gives what `[` gives, for
  thousands of texts and numbers; every place it changes is a command, not
  text or a pattern; and the shells read the installed scripts. Asus's and
  FreshTomato's shells count with 32 bits: run the tests with a BusyBox built
  with `-m32` as well.
* `tomato_menu_unit.sh <new workdir> [the router's BusyBox]` — LobbyFence's
  entry in FreshTomato's and Tomato64's menu, by the disk the firmware is on.
  An image (squashfs, overlay): a changed copy is laid over the menu file, which
  itself is never changed. A plain disk: into the file, so that an update of
  Tomato64 can replace it (unpacked over it with GNU tar, as the router does),
  with the entry back at the next start; a copy an older LobbyFence laid over
  the file goes first. Taken out again, not a byte is different. A full or
  read-only disk leaves the file whole. The debug report tells an update of
  Tomato64 that stopped half way.
* `merlin_menu_unit.sh <workdir> [shell]` — LobbyFence's own entry in
  Merlin's left menu: added once at the end of the menu list (the page's one
  tab, no tab row), next to another add-on's "Addons" menu, moved over from
  1.4.8's tab under Administration and to a new page slot, removed by
  `menu-off` and `.nomenu`; the file still loads (node), and its icon is
  LobbyFence's app icon. On a menu file of another shape, the tab under
  Administration as before.
* `merlin_netem_unit.sh <workdir> [shell]` — the Merlin lag simulator's choice
  between netem and lf-lagd, with stand-ins for the GT-AXE16000's `tc`, `ip`,
  `ping` and `insmod`. It covers:
  - which module is picked: one per model and kernel version, each fitting
    its checksum and kernel configuration
  - the kernel configuration check: an option that matters differs, the
    router has one the module's kernel doesn't know, no `/proc/config.gz` -
    the module is never loaded; options that can't reach netem may differ
  - the self-test on a private test interface (dummy, or ifb on kernel 4.1)
    before any real device gets a queue
  - the queues and CLASSIFY bands
  - the trial
  - every fallback: QoS on, self-test failing, module refused, a restart
    during an earlier trial, another model
  - a network restart dropping the queue, a WAN failover moving it
  - the lag switched off or LobbyFence stopped during the trial (a later
    restart is not taken for a crash)
* `LF_BROWSER_SCRIPT=browser_merlin_mobile.py merlin_browser_test.sh ...` — the
  same pages on a touch phone (390×844, real touch events): one finger over
  the map and a region scrolls the page without moving them, two fingers move
  the map, a region's handle moves it without scrolling, Save & Apply reachable
  at the bottom, full screen gives one finger back to the map, the router's
  page offers the phone layout (not on a computer). It also checks the
  home-screen app: the tip (and that × keeps it closed), the manifest as
  Chromium reads it, the icons at their sizes, the iPhone tags, and that the
  app window gets the *Router* link.
* `merlin_browser_test.sh ... <maplibre-dist>` — the Merlin pages in headless
  Chromium with a stand-in for Merlin's web server (`<% %>` processing,
  `start_apply.htm`, add-on settings): menu entry, map, live data, always
  allow, Save & Apply of changes kept in the browser, Settings tab, lag
  simulator from the map.
* `ros_netns_test.sh <workdir> mikrotik/base` — the MikroTik port end to end:
  LobbyFence in its container, exactly as it is built, next to a stand-in for
  RouterOS (`fake_ros.py`: its API, with the rules and address lists put into the
  kernel, so real packets go through them). `LAGGY=--lag`: with RouterOS's delays;
  `LF_TEST_ARCH=arm64` or `arm`: the programs for that processor; with
  `LF_BROWSER=<maplibre-dist>` also the page in headless Chromium
  (`browser_mikrotik.py`).
* `browser_theme_fx_test.py` — the map themes' moving parts only move or
  fade (no blending modes or filters on them), all on one clock of 20 changes a
  second. What is painted again while you watch (the aurora, the penguins, the
  purple & blue Galaxy, the Nebula) is painted 30 times a second at most, stands
  still for people who ask for less motion, and stops, graphics chip and all,
  when another style is chosen.
* `browser_text_test.py` — every text of the map page stands out from what is
  behind it (a contrast of at least 4.5) in every map style, on a computer and
  a phone: the bar, the panel's small print and lists, menus, the lag
  simulator's help, the welcome card, warnings, errors and links, the effects'
  own text; in windows too, whether the router's pages are light or dark.
* `browser_shim_text_test.py` — the same in the windows of UniFi OS's page
  and on its Settings tab, with the browser set to dark and to light: links,
  tabs, messages, examples in empty boxes. FreshTomato's, DD-WRT's and
  Asuswrt-Merlin's pages must have the same colours.
* `browser_shim_save_test.py` — settings on those pages with a router that
  takes its time: changes in quick succession, *Save & Apply*, *Reset* and the
  other tab pressed while a change is still being saved. The router ends up
  with what the page shows.
* `browser_unifi_login_test.py` — UniFi OS's page behind UniFi's sign-in
  (a stand-in for UniFi's web server): opens at /proxy/network/lobbyfence/ without
  LobbyFence's token, everything from there, UniFi's CSRF token on every
  request (and the new one UniFi gives back), "sign in to UniFi again" when
  UniFi's sign-in ends; LobbyFence's own address with its token as before.
* `browser_unifi_link_test.py` — UniFi's sidebar entry on a stand-in
  sidebar that paints every icon one colour: added once, opens LobbyFence in a
  new tab, LobbyFence's app icon (the globe on its dark rounded square) in its
  own colours, back after a redraw.
* `browser_unifi_layout_test.py` — UniFi OS's page fills the window down to
  its bottom buttons, follows the window's size, and Borderless / Full screen
  in and out many times leave the map exactly as tall as before.
* `browser_window_fill_test.py <luci-resources-dir> <maplibre-dist>` — every
  router's page ends where the window does, without a gap and without having to
  scroll: DD-WRT's, UniFi OS's, FreshTomato's (in its frame too), the ASUS full
  window and LuCI's with three kinds of theme; also with a message above the
  map, a second line in the toolbar and a window open while the size changes.
* `unifi_unit.sh <workdir> [shell]` — UniFi OS's backend without a gateway:
  the lag simulator straight to lf-lagd (mark bits clear of UniFi's own, the
  queue rule last in mangle POSTROUTING, started again when it stops), the
  debug report's firewall part (the short state first, the sets one line a
  zone, the UDM Pro's ipset warning left out), the service script, the
  sidebar entry, and LobbyFence behind UniFi's sign-in (UniFi's web server's
  configuration, its checks before reloading, what the CGI trusts and the
  reports commands it lets the page run).
* `browser_merlin_layout_test.py` — the Merlin page's size in a 1366x641
  window, with a stand-in for the router's menu: the map's frame reaches down
  to the end of the menu, the map in it no taller than the window (nor than it
  is wide), a resized
  window and Full screen followed; the map page loaded once although Merlin
  moves the page's content while it draws its menu; and the *Open full window*
  button (it flashes until it is pointed at, for 15 seconds at most).
* `tomato_perf_test.sh <workdir> <tomato-busybox> <full-busybox> <ipset> [servers]` —
  the same load benchmark for the FreshTomato port (ipset / iptables).
* `zones_page_test.js [luci-resources-dir]` — the Zones page options; given
  LuCI's `modules/luci-base/htdocs/luci-static/resources` it checks every input
  rule with LuCI's own `validation.js`.

## Disclaimer

LobbyFence is provided "as is", without warranty of any kind, express or
implied, including the warranties of merchantability and fitness for a
particular purpose. You install and run it at your own risk. In no event shall
the author or contributors be liable for any claim, damages or other
liability - including a router that no longer starts ("bricked"), can't be
reached, loses its settings or must be reset, lost or interrupted
connections, lost data, or any other loss - arising from, out of or in
connection with the software or its use. Sections 15 and 16 of the GNU
General Public License (`LICENSE`) say the same in legal terms.

Keep a backup of your router's settings, know how to reset your router, and
make sure you are allowed to change the network you install it on. Whether a
game's terms allow filtering which servers you connect to is for you to
check. The default geolocation service (ip-api.com) is free for
non-commercial use only.

## License

Copyright (C) 2026 Femto-Gurifisu

LobbyFence is free software: you can redistribute it and/or modify it under
the terms of the GNU General Public License as published by the Free Software
Foundation, either version 3 of the License, or (at your option) any later
version (GPL-3.0-or-later). It comes with no warranty - see `LICENSE` for the
full text.

MapLibre GL JS (loaded by the map page) is
BSD-3-Clause. Map tiles: OpenFreeMap, © OpenMapTiles, data © OpenStreetMap
contributors. Satellite imagery: EOxCloudless by EOX IT Services GmbH
(contains modified Copernicus Sentinel data 2020), free for non-commercial use
(CC BY-NC-SA 4.0); close-ups (zoom 10 and in): Esri World Imagery (© Esri,
Maxar, Earthstar Geographics) under Esri's terms of use.

The container for MikroTik routers also holds BusyBox (GPL-2.0), curl, Mbed TLS,
lighttpd and Mozilla's list of certificate authorities, each under its own license:
[mikrotik/base/README.md](mikrotik/base/README.md) says which, and how they are built.
