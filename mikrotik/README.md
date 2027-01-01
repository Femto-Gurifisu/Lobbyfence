# LobbyFence on a MikroTik (RouterOS)

RouterOS takes no add-ons, but it can run containers. LobbyFence runs in a small container of its
own (6 MB) on the router and asks RouterOS to do the filtering: its rules are RouterOS's own
firewall rules, its lists RouterOS's own address lists. The page is the same one as on every other
router.

## What you need

* A MikroTik with an **arm64, arm or x86** processor and 20 MB of free flash (so not the ones with
  16 MB in all, such as the hAP ac²). Tried on a **hAP ax³** (RouterOS 7.23.7 and 7.25.3); made for the others as well: hAP ax²,
  hAP ac³, RB4011, RB5009, L009, hEX refresh, hEX S (2025), CCR2xxx, CHR. *(System > Resources >
  Architecture Name says which one it is. mipsbe, mmips, smips and tile have no containers.)*
* **RouterOS 7.23 or newer** (the *long-term* channel has it)
* The MikroTik has to be the router of the PC or console you play on, not only a switch or an
  access point.

## Install

Two lines for the router's *Terminal*: in its own page (WebFig, usually http://192.168.88.1) the button is
at the top right, in WinBox it is *New Terminal*.

1. **Allow containers and downloads**, once:

       /system/device-mode/update container=yes fetch=yes

   Then **pull the router's power plug within 5 minutes and put it back in** (or press the button it names).
   That is MikroTik's own safety lock: only someone who stands at the router can open it.
2. **Install**, when the router is back (all of it is one line):

       /tool/fetch check-certificate=yes dst-path=lobbyfence.rsc url="https://github.com/Femto-Gurifisu/Lobbyfence/releases/latest/download/lobbyfence.rsc"; :delay 1s; /import lobbyfence.rsc

   * The first time it may say that RouterOS's own package for containers is missing: press **y**, the router
     gets it from MikroTik and restarts. Then enter the same line once more.
   * It takes less than a minute and ends with the address of LobbyFence's page. Open all of it, up to its last
     letter, in a browser at home. This browser remembers it after that: `http://172.31.77.2` is enough then.
     (For another browser or a phone: *Container*, click *lobbyfence* - the whole address stands in its
     *Comment*.)

**By hand**, when step 2 doesn't work (this way is the one that was tried on a real router; the line of step 2 is
new), or when the router can't or shouldn't download anything itself (`fetch=yes` is not needed then):

1. *System > Packages > Check For Updates*, click **container** in the list, *Enable*, *Apply Changes* (the router
   restarts). Or put `container-<version>-<architecture>.npk` from [mikrotik.com/download](https://mikrotik.com/download)
   into *Files* and restart.
2. `/system/device-mode/update container=yes`, and the power plug as above.
3. Two files from the [latest release](https://github.com/Femto-Gurifisu/Lobbyfence/releases/latest) into *Files*
   (*Upload...*, or drag them into WinBox's window): `lobbyfence.rsc` and the container for your router's
   architecture - `lobbyfence-mikrotik-arm64.tar`, `lobbyfence-mikrotik-arm.tar` or `lobbyfence-mikrotik-x86.tar`.
4. `/import lobbyfence.rsc`

**Like a program:** RouterOS has no place in its menu for add-ons. Bookmark the page, or make it an
app of its own: in Chrome, Edge and Brave *Install page as app* (in the browser's menu, under *Save and
share*), on a phone *Add to Home screen*. LobbyFence itself starts with the router.

**Update:** *Check for updates* on LobbyFence's page. Or enter the line of step 2 again: settings, learned servers
and the page's address stay.

**Remove** (one line again, or put `lobbyfence-remove.rsc` into *Files* and import it):

       /tool/fetch check-certificate=yes dst-path=lobbyfence-remove.rsc url="https://github.com/Femto-Gurifisu/Lobbyfence/releases/latest/download/lobbyfence-remove.rsc"; :delay 1s; /import lobbyfence-remove.rsc

The folder `lobbyfence` with the settings and the page's address stays: delete it in *Files* if you don't want it
back.

## What it adds to the router

Everything has *LobbyFence* in its name or comment:

| What | Why |
|---|---|
| container `lobbyfence`, folder `lobbyfence-container` | LobbyFence itself |
| folder `lobbyfence` | its settings and what it has learned |
| veth `lobbyfence` with 172.31.77.1/30 | the container's link to the router (another network when that one is in use) |
| user and group `lobbyfence` | its account for RouterOS's API: read, write and api, from the container's address only, with a random password that is kept in the container |
| three input rules, one masquerade rule | the container may ask the API and this router's DNS, and look up where servers are. (Two more rules when the firewall drops everything it doesn't know in *forward*) |
| IP > Services > api | switched on **only if it was off**, and then for the container alone |
| filter rules in chains `lfa-...` / `lfb-...`, address lists `lf-...` | the filtering (when LobbyFence is on) |

## Good to know

* **One rule has to stay on top.** LobbyFence's first rule in *forward* has to come before
  FastTrack: a connection RouterOS takes past its firewall can't be filtered. When it is moved,
  LobbyFence puts it back within its next pass. Everything but the game's own connections is
  FastTracked as before.
* **After a restart** the filter is on before the router's ports are. (RouterOS 7.24 and newer start a
  container only when the router knows a DNS server, which would be after the internet is there:
  LobbyFence sees to its DNS servers itself, so it doesn't have to wait. Leave the container's DNS
  setting empty.)
* **When LobbyFence is not there, nothing is filtered.** Its rules work only while LobbyFence says so
  every minute. When the container is stopped they do nothing at once, after a crash within five
  minutes.
* **The flash is spared.** Lists and counters are in memory. Rules are written when you change
  settings, learned servers every six hours.
* **No lag simulator**: RouterOS lets no other program delay packets.
* **RouterOS's log** shows LobbyFence's messages under the topic *script*, and every rule it adds
  or removes when you save new settings.
* **Commands**: `/container/shell lobbyfence cmd="lobbyfence status"` (also `diag`, `debug`, `url`,
  `newtoken`).
* **Another address for the API's port or container**: import `lobbyfence.rsc` again after changing
  the port of *IP > Services > api*.

## How it is made

* [`lf-ros.c`](lf-ros.c) - the link to RouterOS's API: one lasting connection, rules and lists
  compared with what is there and only the differences sent
* [`../files/usr/share/lobbyfence/fw-ros.sh`](../files/usr/share/lobbyfence/fw-ros.sh) - the rules
* [`base/`](base/) - the programs in the container (BusyBox, curl, lighttpd) and how they are built
* [`../tools/build-mikrotik.py`](../tools/build-mikrotik.py) - puts the container together
* `../tests/ros_netns_test.sh` - the whole of it on a stand-in for RouterOS
