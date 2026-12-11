#!/bin/bash
# Builds NeoInput.app and puts it next to neogamectl's other data. An app, not a bare program: macOS grants access to sound by app.
set -e
D=$(cd "$(dirname "$0")"; pwd); A="$HOME/Library/Application Support/NeoGameRunner/NeoInput.app"; mkdir -p "$A/Contents/MacOS"
cp "$D/Info.plist" "$A/Contents/Info.plist"
clang++ -std=c++20 -fobjc-arc -Os -Wall -mmacosx-version-min=14.4 "$D/neoinput.mm" -o "$A/Contents/MacOS/neoinput" -framework Foundation -framework CoreAudio -framework IOKit -framework Accelerate
codesign --force --sign - --identifier local.neogamerunner.input "$A"
echo "$A"
