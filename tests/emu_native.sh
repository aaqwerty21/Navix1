#!/bin/bash
# Smoke test of the native app: opens, map style loads, no crash; reopens.
set -x
PKG=io.github.aaqwerty21.navix_native
adb install -r Navix-Native-x86_64.apk || exit 1
adb shell pm grant $PKG android.permission.ACCESS_FINE_LOCATION
adb shell pm grant $PKG android.permission.ACCESS_COARSE_LOCATION
adb emu geo fix 44.3661 33.3152
ok=0
for run in 1 2; do
  adb logcat -c
  adb shell am force-stop $PKG
  adb shell monkey -p $PKG -c android.intent.category.LAUNCHER 1 >/dev/null
  for i in $(seq 1 30); do
    sleep 4
    if adb logcat -d | grep -q NAVIX_NATIVE_READY; then ok=$((ok+1)); break; fi
  done
  echo "==== run $run log ===="
  adb logcat -d | grep -E "flutter|AndroidRuntime|FATAL|maplibre|MapLibre" | grep -v "^--" | tail -25
done
adb logcat -d -b crash | tail -20
adb shell dumpsys window | grep -E "mCurrentFocus" | head -2
echo "RESULT ready_runs=$ok"
[ "$ok" = 2 ]
