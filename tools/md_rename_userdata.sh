#!/bin/bash
# Carry saved DIP switches and NVRAM / high scores over the 2026-12-03 rename
# of every NMK16 .mra to "<game> [MD].mra". Run on the MiSTer after copying
# the new .mra files into _Arcade:
#
#   bash md_rename_userdata.sh            # show what would be renamed
#   bash md_rename_userdata.sh --apply    # rename
#
# MiSTer names a game's DIP file (config/dips/<file>.dip) and NVRAM file
# (config/nvram/<file>.nvm) after the .mra FILE name, so the old files are no
# longer found once the .mra is renamed. For each "<game> [MD].mra" under
# _Arcade whose <rbf> is one of this project's cores, "<game>.dip" and
# "<game>.nvm" are renamed to "<game> [MD].dip" / ".nvm". A file whose new
# name already exists is left alone. Black Heart is skipped: Coin-Op
# Collection's own core uses "Black Heart.mra" and "Black Heart (Japan).mra",
# so those files may be its, not this project's.
ROOT=${MISTER_ROOT:-/media/fat}
APPLY=0; [ "$1" = "--apply" ] && APPLY=1
n=0
while IFS= read -r -d '' mra; do
	grep -qE '<rbf>NMK16_(Gunnail|Afega|Macross2|Raphero)MD</rbf>' "$mra" || continue
	base=$(basename "$mra" " [MD].mra")
	case "$base" in "Black Heart"|"Black Heart (Japan)") continue ;; esac
	for pair in "dips:dip" "nvram:nvm"; do
		dir="$ROOT/config/${pair%%:*}"; ext="${pair##*:}"
		old="$dir/$base.$ext"; new="$dir/$base [MD].$ext"
		[ -f "$old" ] || continue
		if [ -e "$new" ]; then echo "skip (exists): $new"; continue; fi
		echo "$old -> $new"; n=$((n + 1))
		[ $APPLY = 1 ] && mv -- "$old" "$new"
	done
done < <(find "$ROOT/_Arcade" -name '* \[MD\].mra' -print0)
if [ $APPLY = 1 ]; then echo "renamed $n file(s)"; else echo "$n file(s) to rename; run with --apply"; fi
