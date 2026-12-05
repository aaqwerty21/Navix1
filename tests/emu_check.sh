#!/bin/bash
# Installs Navix.apk on the emulator, opens it, and checks that the web app really started.
set -x
adb install -r Navix.apk || exit 1
adb shell pm grant io.github.aaqwerty21.navix android.permission.ACCESS_FINE_LOCATION
adb shell pm grant io.github.aaqwerty21.navix android.permission.ACCESS_COARSE_LOCATION
adb emu geo fix 44.3661 33.3152
adb logcat -c
adb shell am start -W -n io.github.aaqwerty21.navix/.MainActivity
ok=0
for i in $(seq 1 36); do
  sleep 5
  if adb logcat -d -s NavixWeb:I | grep -q NAVIX_READY; then ok=1; break; fi
done
echo "==== NavixWeb log ===="
adb logcat -d -s NavixWeb:I | tail -40
echo "==== crash check ===="
adb logcat -d -b crash | tail -20
adb shell dumpsys activity activities | grep -E "mResumedActivity|topResumedActivity" | head -3
adb exec-out screencap -p > emu-shot.png
adb shell uiautomator dump /sdcard/ui.xml >/dev/null 2>&1 && adb pull /sdcard/ui.xml ui.xml >/dev/null 2>&1
echo "==== visible text ===="
grep -o 'text="[^"]\+"' ui.xml | head -30
# relaunch (second open) must also work
adb shell am force-stop io.github.aaqwerty21.navix
adb logcat -c
adb shell am start -W -n io.github.aaqwerty21.navix/.MainActivity
ok2=0
for i in $(seq 1 24); do
  sleep 5
  if adb logcat -d -s NavixWeb:I | grep -q NAVIX_READY; then ok2=1; break; fi
done
adb logcat -d -s NavixWeb:I | grep NAVIX_READY
echo "RESULT first=$ok second=$ok2"
[ "$ok" = 1 ] && [ "$ok2" = 1 ]
