#!/bin/bash
# Copies the app into the site with a fresh build stamp (used by the in-app updater).
set -e
SRC="${1:-../navix-app.html}"
BUILD=$(date -u +%Y%m%d%H%M%S)
sed "s/__NX_BUILD__/$BUILD/" "$SRC" > index.html
printf '{"build":"%s"}\n' "$BUILD" > version.json
echo "build $BUILD"
