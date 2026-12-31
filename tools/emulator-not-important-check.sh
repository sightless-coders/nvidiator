#!/bin/sh
# Proves the reader is handed a view that the app marks as not important to accessibility.
#
# The finding: accessibility_service.xml asked for flagDefault and not
# flagIncludeNotImportantViews, so the platform pruned those views before the service saw the tree.
# TalkBack asks for them. A blind user could not reach anything an app marked that way.
#
# How it is proved, on a device: the debug build carries NotImportantProbeActivity, a screen with
# one ordinary line of text and one line marked importantForAccessibility="no". This opens that
# screen, dumps the tree through the app's own accessibility service (the same
# getRootInActiveWindow() a screen reader uses), and looks for both lines.
#
#   the ordinary line must be in the dump - the control, without which a missing second line only
#   means the dump read the wrong screen;
#   the marked line must be in the dump - the fact under test.
#
# Three attempts are allowed, because three things go wrong on an emulator and none of them is the
# flag: the service is not connected when the dump is asked for (the app turns itself off fifteen
# seconds after connecting when nothing can speak), the dump comes back of another window (the app
# restarts when the service is switched on, and its Welcome screen can be what is in front), or no
# tree comes back at all. Each attempt switches the service on again, opens the probe, waits for it
# to be the resumed activity, and only then dumps. A run that never gets a tree holding the control
# line says so and proves nothing, rather than reporting a missing view.
set -u

ADB_TIMEOUT=${ADB_TIMEOUT:-90}
PKG=com.irondonkey.nvidiator.sidebyside
SERVICE=com.irondonkey.nvidiator.NvidiatorService
SELF="$PKG/$SERVICE"
PROBE="$PKG/com.irondonkey.nvidiator.NotImportantProbeActivity"
ORDINARY="probe ordinary text"
HIDDEN="probe not important text"

fails=0
ok() { echo "PASS $*"; }
no() { echo "::error::FAIL $*"; echo "FAIL $*"; fails=$((fails + 1)); }
adbq() { timeout --kill-after=10 "$ADB_TIMEOUT" adb "$@"; }

adbq wait-for-device || { echo "::error::no device"; exit 1; }
i=0
while [ "$i" -lt 60 ]; do
	[ "$(adbq shell getprop sys.boot_completed 2>/dev/null | tr -d '\r')" = "1" ] && break
	i=$((i + 1))
	sleep 5
done
[ "$i" -lt 60 ] || { echo "::error::the emulator never finished booting"; exit 1; }

COUNT=$(find apks -type f -name '*x86_64*debug*.apk' | wc -l)
[ "$COUNT" -eq 1 ] || {
	echo "::error::expected exactly one x86_64 debug APK in apks/, found $COUNT"
	find apks -type f -name '*.apk' | sort | sed 's/^/  /'
	exit 1
}
APK=$(find apks -type f -name '*x86_64*debug*.apk')
# Installed only when it is not already there. Reinstalling kills the process the accessibility
# service is bound to, and the lane runs the smoke check first, which has just installed it.
if adbq shell pm list packages 2>/dev/null | tr -d '\r' | grep -qx "package:$PKG"; then
	echo "Already installed, so it is left alone: $PKG"
else
	adbq install -r "$APK" >/dev/null 2>&1 || true
fi
adbq shell pm list packages 2>/dev/null | tr -d '\r' | grep -qx "package:$PKG" \
	|| { echo "::error::the app is not installed, so nothing here can be about the flag"; exit 1; }

svc_on() {
	adbq shell settings put secure enabled_accessibility_services "$SELF" >/dev/null 2>&1
	adbq shell settings put secure accessibility_enabled 1 >/dev/null 2>&1
}

# The window the platform says is in front, and whether it is the probe.
probe_in_front() {
	pf=$(adbq shell dumpsys activity activities 2>/dev/null | tr -d '\r' \
		| grep -m1 -E 'ResumedActivity|topResumedActivity' | sed 's/^ *//')
	case "$pf" in *NotImportantProbeActivity*) return 0 ;; *) return 1 ;; esac
}

# Opens the probe and waits for it to be the resumed activity. Prints what was in front when it
# could not get there, so a failure says which window it saw.
open_probe() {
	adbq shell am start -W -n "$PROBE" >/dev/null 2>&1
	op_i=0
	while [ "$op_i" -lt 20 ]; do
		probe_in_front && return 0
		op_i=$((op_i + 1))
		sleep 2
	done
	echo "  the probe screen is not in front; what is: ${pf:-unknown}"
	return 1
}

# One dump into $DUMP, with the log cleared first so the tree is this one's.
dump_now() {
	adbq logcat -c >/dev/null 2>&1 || true
	adbq shell am broadcast -a com.irondonkey.nvidiator.DUMP -p "$PKG" >/dev/null 2>&1
	dn_i=0
	while [ "$dn_i" -lt 20 ]; do
		DUMP=$(adbq logcat -d -s NvidiatorA11y 2>/dev/null | tr -d '\r')
		case "$DUMP" in *A11Y*) return 0 ;; esac
		dn_i=$((dn_i + 1))
		sleep 1
	done
	return 1
}

VALID=""
DUMP=""
attempt=1
while [ "$attempt" -le 3 ]; do
	echo "Attempt $attempt."
	svc_on
	if [ "$attempt" -eq 1 ]; then
		# The first attempt switches the service off and on, so this install's process really
		# binds rather than inheriting a connection from before the app was started.
		adbq shell settings put secure enabled_accessibility_services "" >/dev/null 2>&1
		adbq shell settings put secure accessibility_enabled 0 >/dev/null 2>&1
		sleep 1
		svc_on
		sleep 3
	fi
	if ! open_probe; then
		attempt=$((attempt + 1))
		continue
	fi
	if ! dump_now; then
		echo "  no tree came back."
		attempt=$((attempt + 1))
		continue
	fi
	case "$DUMP" in
		*"service is not connected"*)
			echo "  the dump says the service is not connected."
			attempt=$((attempt + 1))
			continue ;;
	esac
	case "$DUMP" in
		*"$ORDINARY"*)
			VALID="yes"
			break ;;
		*)
			echo "  the tree is not of the probe screen (no control line in it)."
			attempt=$((attempt + 1))
			continue ;;
	esac
done

adbq logcat -d > not-important-logcat.txt 2>/dev/null || true
printf '%s\n' "$DUMP" > not-important-tree.txt

if [ -z "$VALID" ]; then
	echo "::error::three attempts and no tree of the probe screen: this run proves nothing about the flag"
	printf '%s\n' "$DUMP" | head -20
	exit 1
fi

ok "the probe screen is in front: ${pf}"
ok "the control line is in the tree: \"$ORDINARY\""

case "$DUMP" in
	*"$HIDDEN"*) ok "the view marked not important is in the tree: \"$HIDDEN\"" ;;
	*) no "the view marked not important is not in the tree, so the reader cannot reach it: flagIncludeNotImportantViews is missing from accessibility_service.xml"
	   echo "--- the tree that came back:"
	   printf '%s\n' "$DUMP" | head -30 ;;
esac

echo ""
if [ "$fails" -ne 0 ]; then
	echo "::error::$fails check(s) failed. The tree and the log are in the artifacts."
	exit 1
fi
echo "Both lines are in the tree: the reader is handed what the app marks as not important."
