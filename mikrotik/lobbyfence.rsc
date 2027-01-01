# LobbyFence for RouterOS (MikroTik)
# Puts LobbyFence on the router: it runs in a container of its own there.
#
# In a terminal:
#   1. once, then pull the power plug and put it back in (or press the button it names):
#        /system/device-mode/update container=yes fetch=yes
#   2. (one line)
#        /tool/fetch check-certificate=yes dst-path=lobbyfence.rsc url="https://github.com/Femto-Gurifisu/Lobbyfence/releases/latest/download/lobbyfence.rsc"; :delay 1s; /import lobbyfence.rsc
#
# What is missing it gets itself: RouterOS's package "container" (the router restarts for it: 2. again
# after that) and the file with the container for the router's processor. A file that is in Files
# already is taken from there: lobbyfence-mikrotik-arm64.tar, lobbyfence-mikrotik-arm.tar or
# lobbyfence-mikrotik-x86.tar.
#
# It can be started again at any time: that puts the container of the file in anew and
# keeps the settings, the learned servers and the page's address.
#
# What it makes, everything with "LobbyFence" in its comment or name:
#   * the container "lobbyfence", its files (folder lobbyfence-container) and the folder
#     "lobbyfence" for its settings and what it learns
#   * a network link of its own for it (veth "lobbyfence", an address from 172.31.77.0/30)
#   * an account "lobbyfence" with a random password that works from the container alone:
#     LobbyFence asks RouterOS for its firewall rules and lists through the API
#   * the firewall rules that let the container do that, and look up where servers are
# lobbyfence-remove.rsc takes all of it out again.
#
# SPDX-License-Identifier: GPL-3.0-or-later

:onerror e in={

:local say do={ :put ("LobbyFence: " . $1) }
# (a question at the terminal: only y goes on. The Enter of a pasted line may still be on its way)
:local ask do={
	:put ("LobbyFence: " . $1 . " [y/N]")
	:local k 13
	:local i 0
	:while ((($k = 13) or ($k = 10)) and ($i < 5)) do={
		:set k [/terminal/inkey timeout=120]
		:set i ($i + 1)
	}
	:return (($k = 121) or ($k = 89))
}
# (where its files are. In a release this is the release's own address: tools/build-packages.sh)
:local from "https://github.com/Femto-Gurifisu/Lobbyfence/releases/latest/download/"

# ---------------------------------------------------------------- can it run here?
:local arch [/system/resource/get architecture-name]
:if (($arch != "arm64") and ($arch != "x86_64") and ($arch != "arm")) do={ :error ("there is no LobbyFence for this kind of processor (" . $arch . "): containers need arm64, arm or x86") }
:local ver [/system/resource/get version]
:local dot [:find $ver "."]
:local major [:tonum [:pick $ver 0 $dot]]
:local minor ""
:local digits true
:for i from=($dot + 1) to=([:len $ver] - 1) do={
	:local c [:pick $ver $i]
	:if ($digits and ($c ~ "[0-9]")) do={ :set minor ($minor . $c) } else={ :set digits false }
}
:if (($major < 7) or (($major = 7) and ([:tonum $minor] < 23))) do={ :error ("this needs RouterOS 7.23 or newer, the router has " . $ver . ". Update it first (System > Packages > Check For Updates, channel long-term or stable)") }
:if (![/system/device-mode/get container]) do={ :error "this router doesn't allow containers yet. Enter  /system/device-mode/update container=yes fetch=yes  and within 5 minutes pull the power plug and put it back in, or press the button it names. Then start this again" }
:if ([:len [/system/package/find where name="container" and !disabled]] = 0) do={
	:local byhand "By hand: System > Packages > Check For Updates, click container, Enable, Apply Changes"
	$say "RouterOS's own package for containers is missing. The router can get it from MikroTik now, and restarts for it (a minute or two without internet)."
	$say "When it is back, open the terminal again and enter the same line once more: then LobbyFence is put in."
	:if (![$ask "get the package and restart the router now?"]) do={ :error ("nothing was changed. " . $byhand) }
	:onerror x in={
		:local u [/system/package/update/check-for-updates as-value]
		:if ([:len [/system/package/find where name="container"]] = 0) do={ :error "MikroTik's list of packages did not come" }
		/system/package/enable [find where name="container"]
		/system/package/apply-changes
		:delay 2m
	} do={ :error ("the package could not be put in (" . $x . "). " . $byhand) }
	:error ("the router did not restart for the package. " . $byhand)
}
:local tar ("lobbyfence-mikrotik-" . $arch . ".tar")
:if ($arch = "x86_64") do={ :set tar "lobbyfence-mikrotik-x86.tar" }
:if ([:len [/file/find where name="lobbyfence.tar"]] > 0) do={ :set tar "lobbyfence.tar" }
:if ([:len [/file/find where name=$tar]] = 0) do={
	:local byhand ("put " . $tar . " into Files yourself (from github.com/Femto-Gurifisu/Lobbyfence/releases), then start this again")
	:if (![/system/device-mode/get fetch]) do={ :error ("the file " . $tar . " is not there, and this router isn't allowed to download it. Enter  /system/device-mode/update fetch=yes  and within 5 minutes pull the power plug and put it back in, or press the button it names - or " . $byhand) }
	:if ([/system/resource/get free-hdd-space] < 20000000) do={ :error "there is too little room: LobbyFence needs 20 MB free on the router's flash while it is put in" }
	$say ("downloading its container (" . $tar . ", 6 MB) ...")
	:onerror x in={
		:local got [/tool/fetch url=($from . $tar) check-certificate=yes http-max-redirect-count=5 dst-path=$tar as-value]
		:local w 0
		:while (([:len [/file/find where name=$tar]] = 0) and ($w < 20)) do={ :delay 500ms; :set w ($w + 1) }
		:if ([/file/get [find where name=$tar] size] < 3000000) do={ :error "only a part of it came" }
	} do={
		/file/remove [find where name=$tar]
		:error ("it could not be downloaded (" . $x . "). Try again, or " . $byhand)
	}
}
:if ([/system/resource/get free-hdd-space] < 14000000) do={ :error "there is too little room: LobbyFence needs 14 MB free on the router's flash" }

# ---------------------------------------------------------------- its network link
# (what is there already is kept; otherwise the first small network from 172.31.77.0/30 on
# that nothing on this router uses)
:local ip ""
:local gw ""
:local veth [/interface/veth/find where name="lobbyfence"]
:if ([:len $veth] > 0) do={
	:local a [:tostr [/interface/veth/get $veth address]]
	:set ip [:pick $a 0 [:find $a "/"]]
	:set gw [:tostr [/interface/veth/get $veth gateway]]
} else={
	:for i from=77 to=127 do={
		:local t [:toip ("172.31." . $i . ".2")]
		:if (($ip = "") and ([:len [/ip/route/find where dst-address!=0.0.0.0/0 and ($t in dst-address)]] = 0)) do={
			:set ip ("172.31." . $i . ".2")
			:set gw ("172.31." . $i . ".1")
		}
	}
	:if ($ip = "") do={ :error "no free network found for the container (172.31.77.0 to 172.31.127.0)" }
	/interface/veth/add name=lobbyfence address=($ip . "/30") gateway=$gw comment="LobbyFence: its container"
}
:if ([:len [/ip/address/find where interface="lobbyfence"]] = 0) do={ /ip/address/add interface=lobbyfence address=($gw . "/30") comment="LobbyFence: its container" }

# ---------------------------------------------------------------- its account
# (this password is nobody's: LobbyFence makes its own when it starts - see below)
:local pass ([:rndstr length=40 from="ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz23456789"] . "-aA1")
:if ([:len [/user/group/find where name="lobbyfence"]] = 0) do={ /user/group/add name=lobbyfence policy=read,write,api comment="LobbyFence: its container" } else={ /user/group/set [find where name="lobbyfence"] policy=read,write,api }
:if ([:len [/user/find where name="lobbyfence"]] = 0) do={
	/user/add name=lobbyfence group=lobbyfence address=($ip . "/32") password=$pass comment="LobbyFence: its container signs in with it"
} else={
	/user/set [find where name="lobbyfence"] group=lobbyfence address=($ip . "/32") disabled=no
}

# RouterOS's API: only switched on when it is off, and then for the container alone.
# (Who may use it is called "available-from" in newer versions, "address" in 7.23: put
# together as text, or a version that doesn't know the name would refuse this whole file)
:local api [/ip/service/get [find where name="api" and !dynamic]]
:local port ($api->"port")
:local who "address"
:if ([:typeof ($api->"available-from")] != "nothing") do={ :set who "available-from" }
:if ($api->"disabled") do={
	[[:parse ("/ip/service/set [find where name=\"api\" and !dynamic] disabled=no " . $who . "=" . $ip . "/32")]]
	$say "switched on RouterOS's API, for LobbyFence's container alone"
} else={
	:local from ""
	:local in false
	:foreach x in=($api->$who) do={
		:set from ($from . $x . ",")
		:if ([:toip $ip] in $x) do={ :set in true }
	}
	:if (($from != "") and !$in) do={
		[[:parse ("/ip/service/set [find where name=\"api\" and !dynamic] " . $who . "=" . $from . $ip . "/32")]]
		$say "RouterOS's API now answers LobbyFence's container as well"
	}
}

# ---------------------------------------------------------------- firewall rules
/ip/firewall/filter/remove [find where comment~"^LobbyFence: its container"]
/ip/firewall/nat/remove [find where comment~"^LobbyFence: its container"]
:local rule do={
	# (first in its chain: a rule in front of it could stop what it lets through. Switched off
	# until it says what it is for, or it would let everything in for a moment)
	:local first [/ip/firewall/filter/find where chain=$c and !dynamic]
	:local id
	:if ([:len $first] > 0) do={
		:set id [/ip/firewall/filter/add disabled=yes chain=$c action=accept comment=("LobbyFence: its container " . $what) place-before=($first->0)]
	} else={
		:set id [/ip/firewall/filter/add disabled=yes chain=$c action=accept comment=("LobbyFence: its container " . $what)]
	}
	:return $id
}
:local r
:set r [$rule c=input what="speaks with RouterOS (API)"]
/ip/firewall/filter/set $r in-interface=lobbyfence src-address=$ip protocol=tcp dst-port=$port disabled=no
:set r [$rule c=input what="asks this router for addresses (DNS)"]
/ip/firewall/filter/set $r in-interface=lobbyfence src-address=$ip protocol=udp dst-port=53 disabled=no
:set r [$rule c=input what="asks this router for addresses (DNS over TCP)"]
/ip/firewall/filter/set $r in-interface=lobbyfence src-address=$ip protocol=tcp dst-port=53 disabled=no
:if (([:len [:tostr [/ip/dns/get servers]]] = 0) and ([:len [:tostr [/ip/dns/get dynamic-servers]]] = 0) and ![/ip/dns/get allow-remote-requests]) do={
	$say "careful: this router knows no DNS server that LobbyFence could ask. It can ask the router itself after  /ip/dns/set allow-remote-requests=yes"
}
# (a firewall that stops everything it doesn't know between networks: the page and the lookups have to get through)
:local closed false
:foreach f in=[/ip/firewall/filter/find where chain=forward and !dynamic and !disabled and (action=drop or action=reject)] do={
	:local g [/ip/firewall/filter/get $f]
	:if (([:typeof ($g->"connection-state")] = "nothing") and ([:typeof ($g->"connection-nat-state")] = "nothing")) do={ :set closed true }
}
:if ($closed) do={
	:set r [$rule c=forward what="looks up where servers are"]
	/ip/firewall/filter/set $r in-interface=lobbyfence src-address=$ip disabled=no
	:set r [$rule c=forward what="shows its page"]
	/ip/firewall/filter/set $r out-interface=lobbyfence dst-address=$ip protocol=tcp dst-port=80 disabled=no
}
/ip/firewall/nat/add chain=srcnat action=masquerade src-address=$ip out-interface=!lobbyfence comment="LobbyFence: its container goes out with the router's address"

# ---------------------------------------------------------------- the container
# (the new one is unpacked next to the old one, which goes on running until that has worked)
:local old [/container/find where name="lobbyfence"]
:local dir "lobbyfence"
:if ([:len [/file/find where name="flash" and type="disk"]] > 0) do={ :set dir "flash/lobbyfence" }
:local root ($dir . "-container")
:if ([:len $old] > 0) do={ :if ([:tostr [/container/get $old root-dir]] ~ "-container\$") do={ :set root ($dir . "-container-2") } }
/container/remove [find where name="lobbyfence-new"]
$say "unpacking its files ..."
:local new [/container/add file=$tar interface=lobbyfence name=lobbyfence-new hostname=lobbyfence root-dir=$root mount=($dir . ":/data:rw") tmpfs="/tmp:67108864:01777" logging=yes stop-time=20s comment="LobbyFence: being put in"]
:local n 0
:local lost 0
:local ready false
:while (!$ready and ($lost < 4) and ($n < 300)) do={
	:delay 1s
	:set n ($n + 1)
	:local g [/container/get $new]
	:if ([:tostr ($g->"stopped")] = "true") do={ :set ready true } else={
		:if ([:tostr ($g->"downloading/extracting")] = "true") do={ :set lost 0 } else={ :set lost ($lost + 1) }
	}
}
:if (!$ready) do={
	/container/remove $new
	:error ("RouterOS could not unpack " . $tar . " (System > Log says more). Is it whole, and the one for this router's processor?")
}
# (its DNS servers are left to LobbyFence, which keeps them up to date - "names" in mikrotik/lobbyfence.
# From 7.24 on RouterOS starts no container without any, unless it is told that this is meant: after a
# restart it would have to wait for the internet, and the filter with it)
:onerror x in={
	:local none ""
	/container/set $new dns=$none
} do={}

# the old one goes, the new one takes its place. The sign-in part of the page's address stays (what
# LobbyFence itself has counts, see below)
:local token ""
:if ([:len $old] > 0) do={
	:local t [:tostr [/container/get $old comment]]
	:local p [:find $t "/#t="]
	:if ([:typeof $p] = "num") do={ :set token [:pick $t ($p + 4) ($p + 36)] }
	:if ([:tostr [/container/get $old stopped]] != "true") do={ /container/stop $old }
	:set n 0
	:while (($n < 40) and ([:tostr [/container/get $old stopped]] != "true")) do={ :delay 1s; :set n ($n + 1) }
	/container/remove $old
	:onerror x in={ :foreach u in=[/user/active/find where name="lobbyfence"] do={ /user/active/request-logout $u } } do={}
	:delay 1s
}
:if (([:len $token] != 32) or !($token ~ "^[0-9a-f]+\$")) do={ :set token [:rndstr length=32 from="0123456789abcdef"] }
:local page ("http://" . $ip . "/#t=" . $token)
/container/set $new name=lobbyfence start-on-boot=yes restart-policy=on-failure comment=("LobbyFence - its page: " . $page)

# It makes the password for its account itself when it starts, and hands it over in a file (this
# way it is in none of the commands that RouterOS writes into its log)
:if ([:len [/file/find where name=$dir]] = 0) do={ /file/add name=$dir type=directory }
/file/remove [find where name=($dir . "/setup.txt") or name=($dir . "/setup-answer.txt")]
/file/add name=($dir . "/setup.txt") contents=("LF_ROS_PORT=" . $port . "\nLF_TOKEN=" . $token . "\n")
$say "starting ..."
/container/start $new
:local answered false
:local code ""
:set n 0
:while (!$answered and ($n < 100)) do={
	:delay 500ms
	:set n ($n + 1)
	:foreach f in=[/file/find where name=($dir . "/setup-answer.txt")] do={
		:local t [/file/get $f contents]
		:if ([:len $t] >= 52) do={
			/user/set [find where name="lobbyfence"] password=[:pick $t 0 52]
			:set code [:pick $t 53 85]
			:set answered true
			/file/remove $f
		}
	}
}
:if (!$answered) do={ :error "the container is there, but LobbyFence did not start in it (System > Log says more)" }
# (its page's sign-in token is another one than the comment says: made new since, or kept in the folder with
# the settings when LobbyFence was taken off. RouterOS starts a container anew when its comment changes)
:if (($code != $token) and ([:len $code] = 32) and ($code ~ "^[0-9a-f]+\$")) do={
	:set page ("http://" . $ip . "/#t=" . $code)
	/container/set $new comment=("LobbyFence - its page: " . $page)
	:delay 3s
}
# (it works when it has signed in to RouterOS)
:set n 0
:while (($n < 60) and ([:len [/user/active/find where name="lobbyfence"]] = 0)) do={ :delay 1s; :set n ($n + 1) }
:if ([:len [/user/active/find where name="lobbyfence"]] = 0) do={ :error "the container is there, but LobbyFence did not sign in to RouterOS within a minute (System > Log says more)" }
/file/remove [find where name=$tar]

$say "done. Open its page in a browser at home (this address also stands in the container's comment):"
:put ("   " . $page)

} do={
	:local t [:tostr $e]
	:local p [:find $t " (:error"]
	:if ([:typeof $p] = "num") do={ :set t [:pick $t 0 $p] }
	:put ("LobbyFence: STOPPED - " . $t)
}
