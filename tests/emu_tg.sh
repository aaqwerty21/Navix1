#!/bin/bash
# Does "contact the developer" leave the app and open Telegram/browser? Taps through the real UI.
set -x
adb install -r Navix.apk || exit 1
adb shell pm grant io.github.aaqwerty21.navix android.permission.ACCESS_FINE_LOCATION
adb shell am start -W -n io.github.aaqwerty21.navix/.MainActivity
sleep 40
adb shell am force-stop io.github.aaqwerty21.navix; adb shell am start -W -n io.github.aaqwerty21.navix/.MainActivity; sleep 25
tapText() {  # tap the first node whose text/desc contains $1
  adb shell uiautomator dump /sdcard/ui.xml >/dev/null 2>&1; adb pull /sdcard/ui.xml ui.xml >/dev/null 2>&1
  b=$(python3 - "$1" <<'PY'
import re,sys
import os;x=open('ui.xml',encoding='utf-8').read();k=os.fsencode(sys.argv[1]).decode('utf-8')
for m in re.finditer(r'<node [^>]*>',x):
    n=m.group(0)
    if k in n:
        bb=re.search(r'bounds="\[(\d+),(\d+)\]\[(\d+),(\d+)\]"',n)
        if bb:
            a,b,c,d=map(int,bb.groups());print((a+c)//2,(b+d)//2);break
PY
)
  echo "tap '$1' at $b"; [ -n "$b" ] && adb shell input tap $b
}
# skip the permission screen if shown
tapText "perm-allow"; sleep 4
tapText "help"; sleep 3
adb shell uiautomator dump /sdcard/ui.xml >/dev/null 2>&1; adb pull /sdcard/ui.xml ui.xml >/dev/null 2>&1; grep -o "text=\"[^\"]*\"" ui.xml | grep -E "مساعد|المطو|مشكلة" | head
tapText "help-dev"; sleep 8
echo "==== focus after tap ===="
adb shell dumpsys window | grep -E "mCurrentFocus|mFocusedApp" | head -4
adb logcat -d -s NavixWeb:I | tail -20
adb logcat -d | grep -iE "ActivityTaskManager: START|No Activity found|ActivityNotFound" | tail -10
