#!/bin/sh
# The emulator lane's smoke check: the build installs, the app opens, and the reader comes up.
#
# Run by reactivecircus/android-emulator-runner, which starts the emulator and then runs this file.
# It is deliberately the cheapest honest check of the lane: no report is filed, nothing is
# registered with the tracker, and no add-on is installed. Those belong to the checks in
# .github/workflows/android.yml, which need the reporting key; this one needs nothing but adb.
#
# What it proves, in order:
#   1. the artifact holds exactly one x86_64 debug APK, and that one is what gets installed
#   2. the app installs, and the package manager lists it with this run's versionCode
#   3. it opens, and the window in front is the app's
#   4. the app declares its accessibility service, and once the service is switched on the app's
#      own log says it connected
#
# What it does not prove: that anything is spoken, that add-ons work, or that any screen is right.
# Those need the fuller checks and a voice.
set -u

ADB_TIMEOUT=${ADB_TIMEOUT:-90}
PKG=com.irondonkey.nvidiator.sidebyside
SERVICE=com.irondonkey.nvidiator.NvidiatorService
SELF="$PKG/$SERVICE"

fails=0
ok() { echo "PASS $*"; }
no() { echo "::error::FAIL $*"; echo "FAIL $*"; fails=$((fails + 1)); }

# Every adb call is bounded: a wedged device must cost a bounded wait, not the job.
adbq() { timeout --kill-after=10 "$ADB_TIMEOUT" adb "$@"; }

adbq wait-for-device || { echo "::error::no device: adb wait-for-device failed"; exit 1; }

i=0
while [ "$i" -lt 60 ]; do
	if [ "$(adbq shell getprop sys.boot_completed 2>/dev/null | tr -d '\r')" = "1" ]; then
		break
	fi
	i=$((i + 1))
	sleep 5
done
[ "$i" -lt 60 ] || { echo "::error::the emulator never finished booting"; exit 1; }
echo "Emulator booted after $((i * 5)) seconds of waiting."

# --- 1. one APK, named, and it is the debug one ------------------------------------------------
COUNT=$(find apks -type f -name '*x86_64*debug*.apk' | wc -l)
if [ "$COUNT" -ne 1 ]; then
	echo "::error::expected exactly one x86_64 debug APK in apks/, found $COUNT. What is there:"
	find apks -type f -name '*.apk' | sort | sed 's/^/  /'
	exit 1
fi
APK=$(find apks -type f -name '*x86_64*debug*.apk')
echo "Installing $APK"

# --- 2. it installs, and it is this run's build ------------------------------------------------
if adbq install -r "$APK"; then ok "the APK installed"; else no "the APK did not install"; fi

if adbq shell pm list packages 2>/dev/null | tr -d '\r' | grep -qx "package:$PKG"; then
	ok "the package manager lists $PKG"
else
	no "the package manager does not list $PKG, so nothing below can be about the app"
	echo "::error::the app is not installed; the checks that follow would be about nothing"
	adbq logcat -d -t 200 2>/dev/null | tail -40
	exit 1
fi

BUILT_CODE=$(grep -oP 'versionCode\s*=\s*\K[0-9]+' build.gradle | head -1)
INSTALLED_CODE=$(adbq shell dumpsys package "$PKG" 2>/dev/null | tr -d '\r' \
	| grep -m1 'versionCode=' | sed 's/.*versionCode=\([0-9]*\).*/\1/')
if [ -n "$INSTALLED_CODE" ] && [ "$INSTALLED_CODE" = "$BUILT_CODE" ]; then
	ok "the installed build is this run's: versionCode $INSTALLED_CODE"
else
	no "the installed versionCode '$INSTALLED_CODE' is not this run's '$BUILT_CODE', so a stale install could be what is being measured"
fi

# --- 3. it opens, and the app's window is in front ---------------------------------------------
adbq shell am force-stop "$PKG" >/dev/null 2>&1
LAUNCH=$(adbq shell monkey -p "$PKG" -c android.intent.category.LAUNCHER 1 2>&1 | tr -d '\r')
i=0
FRONT=""
while [ "$i" -lt 20 ]; do
	FRONT=$(adbq shell dumpsys activity activities 2>/dev/null | tr -d '\r' \
		| grep -m1 -E 'ResumedActivity|topResumedActivity' | sed 's/^ *//')
	case "$FRONT" in
		*"$PKG"*) break ;;
	esac
	i=$((i + 1))
	sleep 2
done
case "$FRONT" in
	*"$PKG"*) ok "the app is the resumed activity: $FRONT" ;;
	*) no "the app did not come to the front in 40 s; the resumed activity is '${FRONT:-unknown}'"
	   echo "$LAUNCH" | tail -5 ;;
esac

# --- 4. the accessibility service is declared, then connects -----------------------------------
if adbq shell dumpsys package "$PKG" 2>/dev/null | tr -d '\r' | grep -q 'NvidiatorService'; then
	ok "the app declares its accessibility service"
else
	no "the app's accessibility service is not declared in the installed package"
fi

adbq shell settings put secure enabled_accessibility_services "$SELF" >/dev/null 2>&1
adbq shell settings put secure accessibility_enabled 1 >/dev/null 2>&1

# Whether the reader is up is asked of the reader, not of the log. The first version of this check
# waited for the line "core: accessibility service connected", and that line is not the same thing
# as a service that is still bound: one run showed the core ready in 3.4 s and the service unbound
# and destroyed soon after, with no line saying so, and the check called it a timeout. So the app
# is asked for a tree - the same dump the device checks use - and a tree that is not "the service
# is not connected" is the reader answering.
CONNECTED=0
i=0
while [ "$i" -lt 40 ]; do
	adbq logcat -c >/dev/null 2>&1 || true
	adbq shell am broadcast -a com.irondonkey.nvidiator.DUMP -p "$PKG" >/dev/null 2>&1
	sleep 2
	TREE=$(adbq logcat -d -s NvidiatorA11y 2>/dev/null | tr -d '\r')
	case "$TREE" in
		*A11Y*"service is not connected"*) : ;;
		*A11Y*) CONNECTED=1; break ;;
	esac
	i=$((i + 1))
done
if [ "$CONNECTED" = "1" ]; then
	ok "the reader answered: asked for a tree through the service, it came back with $(printf '%s' "$TREE" | head -1 | cut -c1-60)"
else
	no "the reader never answered a dump: the service was switched on and asked for a tree 40 times over about two minutes"
	echo "--- what the app said instead:"
	adbq logcat -d 2>/dev/null | grep -i 'nvidiator\|AndroidRuntime\|FATAL' | tail -30
fi

# --- evidence, whether it passed or failed -----------------------------------------------------
adbq logcat -d > smoke-logcat.txt 2>/dev/null || true
adbq exec-out screencap -p > smoke-screen.png 2>/dev/null || true
echo "--- adb devices"
adbq devices 2>&1 | sed 's/^/  /'

echo ""
if [ "$fails" -ne 0 ]; then
	echo "::error::$fails smoke check(s) failed. The log and a screenshot are in the artifacts."
	exit 1
fi
echo "Every smoke check passed: the build installs, the app opens, and the reader connects."
