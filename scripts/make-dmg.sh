#!/bin/bash
# Packs build/Earshot.app into build/Earshot.dmg, next to an Applications shortcut to drag it onto.
set -euo pipefail
cd "$(dirname "$0")/.."

staging=$(mktemp -d)
trap 'rm -rf "$staging"' EXIT
cp -R build/Earshot.app "$staging/"
ln -s /Applications "$staging/Applications"
hdiutil create -quiet -ov -volname Earshot -srcfolder "$staging" -format UDZO build/Earshot.dmg
echo "Built $PWD/build/Earshot.dmg"
