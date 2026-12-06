#!/bin/bash
# Adjusts the generated Flutter Android project: permissions, app name, icons.
set -e
APP="$1"
M="$APP/android/app/src/main/AndroidManifest.xml"
python3 - "$M" <<'PY'
import re,sys
p=sys.argv[1];s=open(p).read()
perms='''    <uses-permission android:name="android.permission.INTERNET"/>
    <uses-permission android:name="android.permission.ACCESS_NETWORK_STATE"/>
    <uses-permission android:name="android.permission.ACCESS_FINE_LOCATION"/>
    <uses-permission android:name="android.permission.ACCESS_COARSE_LOCATION"/>
    <uses-permission android:name="android.permission.WAKE_LOCK"/>
    <uses-permission android:name="android.permission.REQUEST_INSTALL_PACKAGES"/>
'''
s=re.sub(r'(<manifest[^>]*>\n)',r'\1'+perms,s,count=1)
s=re.sub(r'android:label="[^"]*"','android:label="Navix"',s,count=1)
if '<queries>' in s and 'TTS_SERVICE' not in s:
    s=s.replace('<queries>','<queries>\n        <intent><action android:name="android.intent.action.TTS_SERVICE"/></intent>',1)
open(p,'w').write(s)
PY
for d in mdpi hdpi xhdpi xxhdpi xxxhdpi; do
  cp "android/app/src/main/res/mipmap-$d/ic_launcher.png" "$APP/android/app/src/main/res/mipmap-$d/ic_launcher.png" 2>/dev/null || true
done
grep -n "uses-permission\|android:label" "$M"
