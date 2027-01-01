# LobbyFence for RouterOS (MikroTik) - takes LobbyFence off the router again
#
#   /import lobbyfence-remove.rsc
#
# The container, its account, its network link and every rule and list of LobbyFence's go.
# Its folder "lobbyfence" (settings, learned servers) stays, for a later installation:
# it can be deleted in Files.
#
# SPDX-License-Identifier: GPL-3.0-or-later

:onerror e in={

:local say do={ :put ("LobbyFence: " . $1) }

# the container: it takes its rules out of use when it stops
:foreach c in=[/container/find where name="lobbyfence" or name="lobbyfence-new"] do={
	:if ([:tostr [/container/get $c stopped]] != "true") do={ /container/stop $c }
	:local n 0
	:while (($n < 40) and ([:tostr [/container/get $c stopped]] != "true")) do={ :delay 1s; :set n ($n + 1) }
	/container/remove $c
}

# its rules (the way into them first) and lists
/ip/firewall/filter/remove [find where comment~"^LobbyFence" and !dynamic]
/ip/firewall/filter/remove [find where chain~"^lf[ab]-" and !dynamic]
/ip/firewall/nat/remove [find where comment~"^LobbyFence" and !dynamic]
/ip/firewall/address-list/remove [find where list~"^lf-"]
:onerror x in={
	/ipv6/firewall/filter/remove [find where comment~"^LobbyFence" and !dynamic]
	/ipv6/firewall/filter/remove [find where chain~"^lf[ab]-" and !dynamic]
	/ipv6/firewall/address-list/remove [find where list~"^lf-"]
} do={}

# RouterOS's API: off again when it was on for LobbyFence alone
:local ip ""
:foreach v in=[/interface/veth/find where name="lobbyfence"] do={
	:local a [:tostr [/interface/veth/get $v address]]
	:set ip [:pick $a 0 [:find $a "/"]]
}
:if ($ip != "") do={
	# (who may use it: "available-from" in newer versions of RouterOS, "address" in 7.23)
	:local api [/ip/service/get [find where name="api" and !dynamic]]
	:local who "address"
	:if ([:typeof ($api->"available-from")] != "nothing") do={ :set who "available-from" }
	:local rest ""
	:local was false
	:foreach x in=($api->$who) do={
		:if ([:tostr $x] = ($ip . "/32")) do={ :set was true } else={
			:if ($rest != "") do={ :set rest ($rest . ",") }
			:set rest ($rest . $x)
		}
	}
	:if ($was) do={
		:local off ""
		:if ($rest = "") do={ :set off "disabled=yes " }
		[[:parse ("/ip/service/set [find where name=\"api\" and !dynamic] " . $off . $who . "=\"" . $rest . "\"")]]
	}
}

# its account and network link
/user/remove [find where name="lobbyfence"]
/user/group/remove [find where name="lobbyfence"]
/ip/address/remove [find where interface="lobbyfence"]
/interface/veth/remove [find where name="lobbyfence"]

$say "all of it is out. Its settings are still in Files, in the folder lobbyfence: delete that as well if you don't want it back."

} do={ :put ("LobbyFence: STOPPED - " . $e) }
