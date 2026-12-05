#!/bin/bash
# Publishes the app: stamps build + version (from changelog.json, newest first) and writes version.json for the in-app updater.
set -e
SRC="${1:-../navix-app.html}"
BUILD=$(date -u +%Y%m%d%H%M%S)
python3 - "$SRC" "$BUILD" <<'PY'
import json,sys
src,build=sys.argv[1],sys.argv[2]
top=json.load(open('changelog.json',encoding='utf-8'))[0]
html=open(src,encoding='utf-8').read().replace('__NX_BUILD__',build).replace('__NX_VER__',top['version'])
open('index.html','w',encoding='utf-8').write(html)
json.dump({'build':build,'version':top['version'],'apk':top.get('apk',2),'notes':top.get('notes',{})},open('version.json','w',encoding='utf-8'),ensure_ascii=False)
print('build',build,'version',top['version'])
PY
