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
# Run by reactivecircus/android-emulator-runner after the APK is downloaded into apks/, exactly
# like tools/emulator-smoke-check.sh.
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
# service is bound to, and the lane runs the smoke check first, which has just installed it: an
# install here cost one run its reader, and the dump that followed had no service behind it.
if adbq shell pm list packages 2>/dev/null | tr -d '\r' | grep -qx "package:$PKG"; then
	echo "Already installed, so it is left alone: $PKG"
else
	adbq install -r "$APK" >/dev/null 2>&1 || true
fi
adbq shell pm list packages 2>/dev/null | tr -d '\r' | grep -qx "package:$PKG" \
	|| { echo "::error::the app is not installed, so nothing here can be about the flag"; exit 1; }

# The reader has to be on. It is switched on here rather than waited for in the log: the app turns
# itself off fifteen seconds after connecting when nothing can speak, and a check that waits on a
# log line then dumps a minute later can arrive after that. The dump itself is the readiness test -
# if it comes back saying the service is not connected, the service is switched on again and the
# dump is taken once more, immediately.
adbq shell settings put secure enabled_accessibility_services "$SELF" >/dev/null 2>&1
adbq shell settings put secure accessibility_enabled 1 >/dev/null 2>&1

# One dump, into $1, with the log cleared first so the tree that comes back is this one's.
dump_now() {
	adbq logcat -c >/dev/null 2>&1 || true
	adbq shell am broadcast -a com.irondonkey.nvidiator.DUMP -p "$PKG" >/dev/null 2>&1
	dump_i=0
	while [ "$dump_i" -lt 20 ]; do
		DUMP=$(adbq logcat -d -s NvidiatorA11y 2>/dev/null | tr -d '\r')
		case "$DUMP" in *A11Y*) return 0 ;; esac
		dump_i=$((dump_i + 1))
		sleep 1
	done
	return 1
}

# The probe screen, and proof that it is the window in front before its tree is trusted.
adbq shell am start -W -n "$PROBE" >/dev/null 2>&1
i=0
FRONT=""
while [ "$i" -lt 20 ]; do
	FRONT=$(adbq shell dumpsys activity activities 2>/dev/null | tr -d '\r' \
		| grep -m1 -E 'ResumedActivity|topResumedActivity' | sed 's/^ *//')
	case "$FRONT" in *NotImportantProbeActivity*) break ;; esac
	i=$((i + 1))
	sleep 2
done
case "$FRONT" in
	*NotImportantProbeActivity*) ok "the probe screen is in front: $FRONT" ;;
	*) no "the probe screen did not come to the front in 40 s; the resumed activity is '${FRONT:-unknown}'"
	   echo "::error::without the probe screen in front, a dump would describe a different window"
	   adbq logcat -d -t 100 2>/dev/null | tail -20
	   exit 1 ;;
esac

# The dump, through the service, into the log.
DUMP=""
if ! dump_now; then
	echo "::error::the service produced no tree at all"
	exit 1
fi
case "$DUMP" in
	*"service is not connected"*)
		echo "The dump says the service is not connected; switching it on again and taking it once more."
		adbq shell settings put secure enabled_accessibility_services "" >/dev/null 2>&1
		adbq shell settings put secure accessibility_enabled 0 >/dev/null 2>&1
		sleep 1
		adbq shell settings put secure enabled_accessibility_services "$SELF" >/dev/null 2>&1
		adbq shell settings put secure accessibility_enabled 1 >/dev/null 2>&1
		sleep 3
		adbq shell am start -W -n "$PROBE" >/dev/null 2>&1
		sleep 2
		if ! dump_now; then
			echo "::error::the service produced no tree at all, even after switching it on again"
			exit 1
		fi ;;
esac
case "$DUMP" in
	*"service is not connected"*)
		echo "::error::the service was not connected when the dump was asked for, twice, so this run proves nothing about the flag"
		exit 1 ;;
esac
adbq logcat -d > not-important-logcat.txt 2>/dev/null || true
printf '%s\n' "$DUMP" > not-important-tree.txt

case "$DUMP" in
	*"$ORDINARY"*) ok "the control line is in the tree: \"$ORDINARY\"" ;;
	*) no "the control line is missing, so this dump is not of the probe screen and proves nothing about the flag"
	   printf '%s\n' "$DUMP" | head -30 ;;
esac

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
