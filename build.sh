#!/bin/sh
# Compiles the native module and puts the release archives in dist/.
set -eu
cd "$(dirname "$0")"
${CC:-cc} -shared -fPIC -O2 -s -Wall -Wextra -fvisibility=hidden infractions/src/script_pack.c -o infractions/libinfractions.so -lpthread
rm -rf dist
mkdir -p dist/pengvin
cp -r infractions dist/pengvin/
cp README.md LICENSE dist/pengvin/infractions/
if [ -d licenses ]; then cp -r licenses dist/pengvin/infractions/; fi
(cd dist/pengvin && zip -qrX ../infractions-1.0.2-pengvin.zip infractions)
mkdir -p dist/vise/scripts/infractions
cp -r infractions/scripts/. dist/vise/scripts/
cp README.md LICENSE dist/vise/scripts/infractions/
if [ -d licenses ]; then cp -r licenses dist/vise/scripts/infractions/; fi
(cd dist/vise && zip -qrX ../infractions-1.0.2-vise-scripts.zip scripts)
rm -rf dist/pengvin dist/vise
