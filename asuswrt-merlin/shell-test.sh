# Asuswrt-Merlin's shell has no "[" of its own: every test in a script starts a
# program, some milliseconds each - Save & Apply made 600 of them (7 seconds on
# an RT-BE58 Go), the learning loop 20 a second, all day. So the installer puts
# this function at the top of LobbyFence's scripts and writes "_T" for "[" in
# them (_T "$a" = "$b" ]). It compares text and whole numbers in the shell
# itself; everything else (-f, -d, two conditions in one) the real "[" does.
_T() {
	case "$#$2" in
		'4=') case "$1" in "$3") return 0;; esac; return 1;;
		'4!=') case "$1" in "$3") return 1;; esac; return 0;;
		4-eq|4-ne|4-lt|4-le|4-gt|4-ge)
			# (its arithmetic has 32 bits, and 0... would be octal: plain numbers below 2000000000)
			case "$1" in ''|*[!0-9]*|0?*|[!1]?????????|???????????*) [ "$@"; return;; esac
			case "$3" in ''|*[!0-9]*|0?*|[!1]?????????|???????????*) [ "$@"; return;; esac
			case "$2" in
				-eq) return $(($1 != $3));; -ne) return $(($1 == $3));;
				-lt) return $(($1 >= $3));; -le) return $(($1 > $3));;
				-gt) return $(($1 <= $3));; *) return $(($1 < $3));;
			esac;;
	esac
	case "$#$1" in
		3-n) case "$2" in '') return 1;; esac; return 0;;
		3-z) case "$2" in '') return 0;; esac; return 1;;
	esac
	[ "$@"
}
