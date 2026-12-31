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
adbq install -r "$APK" >/dev/null 2>&1 || true
adbq shell pm list packages 2>/dev/null | tr -d '\r' | grep -qx "package:$PKG" \
	|| { echo "::error::the app is not installed, so nothing here can be about the flag"; exit 1; }

# The reader has to be on, and it has to be on for THIS install.
#
# The first version of this check set the two settings, then waited for the app's
# "core: accessibility service connected" line without clearing the log first, and it matched the
# line the smoke check had left minutes earlier. It then dumped a screen with no service behind it
# and reported "the control line is missing", which is the check saying it had proved nothing - on
# a run that was meant to be the before-picture of the flag. So: clear the log, toggle the service
# off and on so the install's process really binds, and read the connection from a log that starts
# empty.
adbq shell am force-stop "$PKG" >/dev/null 2>&1
adbq shell settings put secure enabled_accessibility_services "" >/dev/null 2>&1
adbq shell settings put secure accessibility_enabled 0 >/dev/null 2>&1
sleep 2
adbq logcat -c >/dev/null 2>&1 || true
adbq shell settings put secure enabled_accessibility_services "$SELF" >/dev/null 2>&1
adbq shell settings put secure accessibility_enabled 1 >/dev/null 2>&1
i=0
CONNECTED=0
while [ "$i" -lt 90 ]; do
	if adbq logcat -d 2>/dev/null | grep -q 'core: accessibility service connected'; then
		CONNECTED=1
		break
	fi
	i=$((i + 1))
	sleep 2
done
[ "$CONNECTED" = "1" ] || {
	echo "::error::the reader never connected for this install, so there is no tree to read and this run says nothing about the flag"
	adbq logcat -d 2>/dev/null | grep -i 'nvidiator' | tail -20
	exit 1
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
adbq logcat -c >/dev/null 2>&1 || true
adbq shell am broadcast -a com.irondonkey.nvidiator.DUMP -p "$PKG" >/dev/null 2>&1
i=0
DUMP=""
while [ "$i" -lt 30 ]; do
	DUMP=$(adbq logcat -d -s NvidiatorA11y 2>/dev/null | tr -d '\r')
	case "$DUMP" in *A11Y*) break ;; esac
	i=$((i + 1))
	sleep 1
done
[ -n "$DUMP" ] || { echo "::error::the service produced no tree at all"; exit 1; }
case "$DUMP" in
	*"service is not connected"*)
		echo "::error::the service was not connected when the dump was asked for, so this run proves nothing about the flag"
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
