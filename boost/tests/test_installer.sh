#!/bin/zsh
# The app's command line (build/app-bin) on a temp home and a stand-in Steam folder: install, next to PoE2 Mac
# Controller, the version gate, settings, the notch undo on uninstall, hand-over to the controller. Never touches the real
# ~/Library or Steam: HOME and CFFIXED_USER_HOME (what NSHomeDirectory follows) point at a temp folder, POE2_STEAM_DIR at
# a stand-in Steam (which also counts as closed, and the game as not running), and POE2_BOOST_RESOURCES at a temp copy
# of the app's resources.
set -u
root=${0:A:h:h}
bin=$root/build/app-bin
# NSHomeDirectory() drops /private from /private/var/...: use the same spelling, so paths compare equal.
tmp=${$(mktemp -d):A}; tmp=${tmp#/private}; trap 'rm -rf "$tmp"' EXIT
fail=0
check() {  # name, expected, actual
    if [[ $2 == $3 ]]; then print "  ok   $1"; else print "  FAIL $1\n       want: $2\n       got:  $3"; fail=1; fi
}

# The app's resources: the launcher from the source tree, a stand-in library.
res=$tmp/resources
mkdir -p $res
cp $root/build/launch $res/launch.sh; cp $root/scripts/launch.zsh $res/
print 'stand-in library' > $res/libpoe2boost.dylib

# localconfig.vdf: another game's options, another block, and Path of Exile 2's launch options ($1, as written in the
# file: quotes escaped), left out when empty.
config() {
    local lo=${1:-}
    cat <<EOF
"UserLocalConfigStore"
{
	"friends"
	{
		"name"		"someone"
	}
	"Software"
	{
		"Valve"
		{
			"Steam"
			{
				"apps"
				{
					"730"
					{
						"LaunchOptions"		"-novid"
					}
					"2694490"
					{
						"LastPlayed"		"1765000000"
EOF
    [[ -n $lo ]] && print -r -- "						\"LaunchOptions\"		\"$lo\""
    cat <<EOF
					}
				}
			}
		}
	}
}
EOF
}

fresh() {  # name, launch options (<C> and <B>: the two folders): a new home, Steam folder with the game, config
    home=$tmp/$1/home steam=$tmp/$1/steam
    C="$home/Library/Application Support/poe2-mac-controller" B="$home/Library/Application Support/poe2-mac-boost"
    game="$steam/steamapps/common/Path of Exile 2"
    cfg=$steam/userdata/12345/config/localconfig.vdf
    mkdir -p "$home/Library" ${cfg:h} "$game/PathOfExileClient.app/Contents/MacOS"
    print 'stand-in game' > "$game/PathOfExileClient.app/Contents/MacOS/Path of Exile 2"
    local lo=${2:-}
    lo=${lo//<C>/$C}; lo=${lo//<B>/$B}
    config "$lo" > $cfg
}
app() { HOME=$home CFFIXED_USER_HOME=$home POE2_STEAM_DIR=$steam POE2_BOOST_RESOURCES=$res POE2_TEST_GAME_RUNNING=${POE2_TEST_GAME_RUNNING:-0} $bin "$@"; }
line() {  # the game's launch options, unescaped; (none) if absent
    local l=$(sed -n '/"2694490"/,/}/s/^[[:space:]]*"LaunchOptions"[[:space:]]*"\(.*\)"$/\1/p' $cfg)
    [[ -n $l ]] && print -r -- ${l//\\\"/\"} || print "(none)"
}
fakeController() {  # an installed PoE2 Mac Controller: 0.1.5 (peer file), "script" (0.1.3/0.1.4: launch.sh is the
                     # script), or "old" (0.1.2: no peer file)
    mkdir -p "$C"; cp $root/build/launch "$C/launch.sh"; cp $root/scripts/launch.zsh "$C/launch.zsh"; print 'controller' > "$C/libpoe2controller.dylib"
    [[ ${1:-} == script ]] && cp $root/scripts/launch.zsh "$C/launch.sh"
    [[ ${1:-} == old ]] || print 1 > "$C/peer"
}
notchFiles() {  # the game's config at the height boost wrote under the notch, and boost's record of it
    mkdir -p "$game/Preferences"
    printf '[DISPLAY]\nresolution_width=2992\nresolution_height=1878\nfullscreen=true\n' > "$game/Preferences/poe2_production_Config.ini"
    print -r -- '{"2992x1934":{"original":1934,"written":1878}}' > "$B/notch.json"
}
height() { sed -n 's/^resolution_height=//p' "$game/Preferences/poe2_production_Config.ini"; }

print "installer"

# install_fresh
fresh fresh
out=$(app --install 2>&1); rc=$?
check "install_fresh: exit 0" 0 $rc
check "install_fresh: launch option" "\"$B/launch.sh\" %command%" "$(line)"
check "install_fresh: peer file" 1 "$(cat "$B/peer" 2>/dev/null)"
check "install_fresh: files copied" "yes" "$([[ -x $B/launch.sh && -f $B/libpoe2boost.dylib ]] && cmp -s $res/libpoe2boost.dylib "$B/libpoe2boost.dylib" && print yes)"
check "install_fresh: original line saved" '{"launch_options":null}' "$(cat "$B/launch-previous.json" 2>/dev/null)"
check "install_fresh: other games untouched" 1 "$(grep -c '"-novid"' $cfg)"
check "install_fresh: Steam Input untouched" 0 "$(grep -c 'UseSteamControllerConfig' $cfg)"
check "install_fresh: status, launch option" "ok  Steam launch option: set" "$(app --status | grep 'Steam launch option')"
check "install_fresh: status, installed" "ok  installed" "$(app --status | grep 'installed')"
hash=$(shasum -a 256 "$game/PathOfExileClient.app/Contents/MacOS/Path of Exile 2" | cut -c1-12)
check "install_fresh: status, untested build" "~   This game version might be supported (Untested)" "$(app --status | grep 'game version')"

# install_after_controller: the controller 0.1.3 is host; boost is added without touching the line
fresh after '\"<C>/launch.sh\" %command%'
fakeController
cp $cfg $tmp/after/before.vdf
out=$(app --install 2>&1); rc=$?
check "install_after_controller: exit 0" 0 $rc
check "install_after_controller: Steam's file byte-identical" "same" "$(cmp -s $cfg $tmp/after/before.vdf && print same)"
check "install_after_controller: status" "ok  Steam launch option: set through PoE2 Mac Controller" "$(app --status | grep 'Steam launch option')"
check "install_after_controller: files and peer file" "yes|1" "$([[ -x $B/launch.sh && -f $B/libpoe2boost.dylib ]] && print yes)|$(cat "$B/peer" 2>/dev/null)"
check "install_after_controller: no record of its own" "absent" "$([[ -e $B/launch-previous.json ]] && print present || print absent)"

# install_refused_next_to_012: a controller install without a peer file
fresh gate '\"<C>/launch.sh\" %command%'
fakeController old
cp $cfg $tmp/gate/before.vdf
out=$(app --install 2>&1); rc=$?
check "install_refused_next_to_012: message, exit 1" "Update PoE2 Mac Controller to 0.1.3 or later first, then install PoE2 Mac Boost.|1" "$(print -r -- $out | head -1)|$rc"
check "install_refused_next_to_012: no boost folder, Steam untouched" "absent|same" "$([[ -e $B ]] && print present || print absent)|$(cmp -s $cfg $tmp/gate/before.vdf && print same)"
check "install_refused_next_to_012: status shows the gate" "--  Update PoE2 Mac Controller to 0.1.3 or later first, then install PoE2 Mac Boost." "$(app --status | grep '^--  Update')"

# uninstall_restores_notch
fresh notch
app --install >/dev/null 2>&1
notchFiles
out=$(app --uninstall 2>&1); rc=$?
check "uninstall_restores_notch: exit 0" 0 $rc
check "uninstall_restores_notch: config height back" 1934 "$(height)"
check "uninstall_restores_notch: boost folder gone" "gone" "$([[ -e $B ]] || print gone)"
check "uninstall_restores_notch: line removed" "(none)" "$(line)"

# set_and_read_settings
fresh settings
app --install >/dev/null 2>&1
check "set_and_read_settings: defaults" "enabled on|concurrent_compute on|notch on|small_passes on|merge_passes on|trim_memory on" "$(app --settings | paste -sd'|' -)"
app --set notch=off >/dev/null; rc=$?
check "set_and_read_settings: --set exit 0" 0 $rc
check "set_and_read_settings: notch off" "notch off" "$(app --settings | grep '^notch')"
check "set_and_read_settings: all six keys written" 6 "$(tr ',' '\n' < "$B/settings.json" | grep -cE '"(enabled|concurrent_compute|notch|small_passes|merge_passes|trim_memory)" ?: ?(true|false)')"
check "set_and_read_settings: written as JSON false" 1 "$(tr ',' '\n' < "$B/settings.json" | grep -cE '"notch" ?: ?false')"
app --set notch=on >/dev/null
check "set_and_read_settings: notch on again" "notch on" "$(app --settings | grep '^notch')"
echo '{"layer_scaling":true}' > "$B/settings.json"
app --set notch=on >/dev/null
check "set_and_read_settings: a key the app doesn't show stays" 1 "$(tr ',' '\n' < "$B/settings.json" | grep -cE '"layer_scaling" ?: ?true')"
app --set bogus=off >/dev/null 2>&1; rc=$?
check "set_and_read_settings: unknown setting refused" 64 $rc
app --set notch=maybe >/dev/null 2>&1; rc=$?
check "set_and_read_settings: bad value refused" 64 $rc

# install_steam_open: files and peer file now; the launch option waits for Steam to close
fresh open
cp $cfg $tmp/open/before.vdf
out=$(POE2_TEST_STEAM_RUNNING=1 app --install 2>&1); rc=$?
check "install_steam_open: needs Steam closed (exit 2), Steam untouched" "2|same" "$rc|$(cmp -s $cfg $tmp/open/before.vdf && print same)"
check "install_steam_open: files and peer file" "yes|1" "$(cmp -s $res/launch.sh "$B/launch.sh" && print yes)|$(cat "$B/peer" 2>/dev/null)"
check "install_steam_open: status asks for Steam closed" "--  Steam is open: quit it to set the launch option" "$(POE2_TEST_STEAM_RUNNING=1 app --status | grep 'Steam is open')"
app --install >/dev/null 2>&1
check "install_steam_open: set once Steam is closed" "\"$B/launch.sh\" %command%" "$(line)"
check "install_steam_open: no Steam row once set" "" "$(POE2_TEST_STEAM_RUNNING=1 app --status | grep 'Steam is open')"
POE2_TEST_STEAM_RUNNING=1 app --install >/dev/null 2>&1; rc=$?
check "install_steam_open: once set up, reinstall with Steam open is done (exit 0)" 0 $rc
out=$(POE2_TEST_STEAM_RUNNING=1 app --uninstall 2>&1); rc=$?
check "install_steam_open: uninstall waits for Steam to close" "Steam must be closed to put its launch option back.|1|present" "$out|$rc|$([[ -e $B ]] && print present)"

# uninstall_refused_while_game_runs: nothing undone, notch included
fresh running
app --install >/dev/null 2>&1
notchFiles
out=$(POE2_TEST_GAME_RUNNING=1 app --uninstall 2>&1); rc=$?
check "uninstall_refused_while_game_runs: message, nothing removed" "Quit Path of Exile 2 first.|1|present|1878" "$out|$rc|$([[ -e $B ]] && print present)|$(height)"

# uninstall_restores
fresh restore '%command% --nologo \"-x\"'
cp $cfg $tmp/restore/before.vdf
app --install >/dev/null 2>&1
check "uninstall_restores: installed" "\"$B/launch.sh\" %command% --nologo \"-x\"" "$(line)"
out=$(app --uninstall 2>&1); rc=$?
check "uninstall_restores: exit 0" 0 $rc
check "uninstall_restores: original file back" "same" "$(cmp -s $cfg $tmp/restore/before.vdf && print same)"
check "uninstall_restores: folder gone" "gone" "$([[ -e $B ]] || print gone)"

# uninstall_hands_to_controller
fresh handover '-nologo'
app --install >/dev/null 2>&1
fakeController
out=$(app --uninstall 2>&1); rc=$?
check "uninstall_hands_to_controller: exit 0, message" "0|Uninstalled. The game's launch option is now PoE2 Mac Controller's." "$rc|$out"
check "uninstall_hands_to_controller: controller's launcher on the line" "\"$C/launch.sh\" %command% -nologo" "$(line)"
check "uninstall_hands_to_controller: boost folder gone" "gone" "$([[ -e $B ]] || print gone)"
check "uninstall_hands_to_controller: controller keeps the original line" '{"launch_options":"-nologo"}' "$(cat "$C/launch-previous.json" 2>/dev/null)"

# uninstall_next_to_controller: the controller is host; boost goes, the line stays
fresh nextto '\"<C>/launch.sh\" %command%'
fakeController
app --install >/dev/null 2>&1
cp $cfg $tmp/nextto/before.vdf
out=$(app --uninstall 2>&1); rc=$?
check "uninstall_next_to_controller: exit 0, line unchanged" "0|same" "$rc|$(cmp -s $cfg $tmp/nextto/before.vdf && print same)"
check "uninstall_next_to_controller: message" "Uninstalled. PoE2 Mac Controller stays set up in Steam." "$out"
check "uninstall_next_to_controller: boost gone, controller kept" "gone|present" "$([[ -e $B ]] || print gone)|$([[ -x $C/launch.sh && -f $C/peer ]] && print present)"

# install_next_to_controller_014: controller 0.1.4 is host with its script launcher (Steam runs it under Rosetta, which
# macOS 27 doesn't install by default): boost takes the line over, so the game starts natively
fresh oldhost '\"<C>/launch.sh\" %command% -nologo'
fakeController script
print '{"launch_options":"-nologo"}' > "$C/launch-previous.json"
out=$(app --install 2>&1); rc=$?
check "install_next_to_controller_014: takes the line over, with the record" "0|\"$B/launch.sh\" %command% -nologo|{\"launch_options\":\"-nologo\"}|moved" \
    "$rc|$(line)|$(cat "$B/launch-previous.json" 2>/dev/null)|$([[ -e $C/launch-previous.json ]] && print left || print moved)"
check "install_next_to_controller_014: files" "arm64|yes" "$(lipo -archs $B/launch.sh 2>/dev/null)|$([[ -f $B/launch.zsh ]] && print yes)"
out=$(app --uninstall 2>&1); rc=$?
check "install_next_to_controller_014: uninstall hands the line back" "0|\"$C/launch.sh\" %command% -nologo" "$rc|$(line)"

# missing_launcher_repaired: boost's launcher on the line, its folder deleted by hand
fresh missing '\"<B>/launch.sh\" %command% -nologo'
check "missing_launcher_repaired: status" "--  Steam launch option: points to a launcher that no longer exists" "$(app --status | grep 'Steam launch option')"
app --install >/dev/null 2>&1; rc=$?
check "missing_launcher_repaired: install repairs" "0|\"$B/launch.sh\" %command% -nologo|ok  Steam launch option: set" "$rc|$(line)|$(app --status | grep 'Steam launch option')"

# uninstall_clears_missing_controller: the controller was host, its folder deleted by hand; the last uninstall must not
# leave a launcher that doesn't exist (the game would no longer start from Steam)
fresh gonehost '\"<C>/launch.sh\" %command% -nologo'
fakeController
app --install >/dev/null 2>&1
rm -rf "$C"
check "uninstall_clears_missing_controller: status" "--  Steam launch option: points to a launcher that no longer exists" "$(app --status | grep 'Steam launch option')"
out=$(app --uninstall 2>&1); rc=$?
check "uninstall_clears_missing_controller: exit 0, message" "0|Uninstalled. The game's launch option is back to what it was." "$rc|$out"
check "uninstall_clears_missing_controller: no launcher left on the line" "%command% -nologo" "$(line)"
check "uninstall_clears_missing_controller: boost folder gone" "gone" "$([[ -e $B ]] || print gone)"

# not_set: no launcher on the line
fresh notset '-nologo'
check "not_set: status" "--  installed: no|--  Steam launch option: not set" "$(app --status | grep -E 'Steam launch option|installed' | paste -sd'|' -)"

# game_in_other_library: the game in a second Steam library (libraryfolders.vdf), with the notch undone in its config
fresh library
lib=$tmp/library/lib2
mkdir -p "$steam/steamapps"
cat > "$steam/steamapps/libraryfolders.vdf" <<EOF
"libraryfolders"
{
	"0"
	{
		"path"		"$steam"
		"apps"
		{
			"730"		"1"
		}
	}
	"1"
	{
		"path"		"$lib"
		"apps"
		{
			"2694490"		"1"
		}
	}
}
EOF
rm -rf "$game"; game="$lib/steamapps/common/Path of Exile 2"
mkdir -p "$game/PathOfExileClient.app/Contents/MacOS"
check "game_in_other_library: found there" "ok  Path of Exile 2 $game" "$(app --status | grep 'Path of Exile 2')"
app --install >/dev/null 2>&1
notchFiles
app --uninstall >/dev/null 2>&1
check "game_in_other_library: notch undone in that config" 1934 "$(height)"

# resources_override_needs_test_steam: without POE2_STEAM_DIR the app takes its own resources, not POE2_BOOST_RESOURCES
# (still a temp home: Steam's folder there is the stand-in)
fresh override
steam2="$home/Library/Application Support/Steam"
mkdir -p ${steam2:h}; mv $steam $steam2
HOME=$home CFFIXED_USER_HOME=$home POE2_BOOST_RESOURCES=$res $bin --install >/dev/null 2>&1
check "resources_override_needs_test_steam: stand-in library not used" "not used" "$(cmp -s $res/libpoe2boost.dylib "$B/libpoe2boost.dylib" || print 'not used')"

exit $fail
