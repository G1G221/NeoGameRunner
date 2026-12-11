#!/bin/bash
# uninstall.sh notproton | crossover
set -euo pipefail
. "$(dirname "$0")/common.sh"
case ${1:-} in
  notproton)
    ! pgrep -f "^$NP/.*/wineserver" >/dev/null || die "close all games first"
    R=$(cat "$NEO/notproton-runner" 2>/dev/null || find_runner)/lib
    for f in "$R"/aarch64/libMoltenVK.dylib "$R"/dxvk/{i386,x86_64}-windows/d3d9.dll; do
      [ ! -f "$f.neogame-orig" ] || { mv -f "$f.neogame-orig" "$f"; echo "restored $f"; }
    done
    rm -f "$R/aarch64/libvulkan_loader.1.dylib" "$NP/variants/dxmt-metal4.conf" "$NP/variants/dxmt-metal4-x64.conf"
    rm -rf "$NP/dxmt-variants/dxmt-metal4" "$NP/dxmt-variants/dxmt-metal4-x64"
    python3 "$REPO/notproton/neogamectl" steam off
    python3 "$REPO/notproton/neogamectl" uninstall
    rm -f "$NEO/notproton-runner" "$NEO/notproton-build"
    echo "Restart Steam. For each game that used NeoGameRunner, choose NotProton again." ;;
  crossover)
    [ -f "$NEO/crossover/.neogamerunner" ] || die "nothing to remove"
    ! pgrep -f "^$NEO/crossover/bin/wineserver" >/dev/null || die "close Steam and games first"
    rm -rf "$NEO/crossover"
    for f in neogamerunner cs2video.py steamsettings.py tf2friends.py gamescreen settings; do rm -f "$NEO/bin/$f"; done
    c="$BOTTLES/$BOTTLE/cxbottle.conf"
    [ ! -f "$c" ] || sed -E -i '' '/^"(CX_ROOT|VK_DRIVER_FILES)" = /d' "$c"
    echo "The bottle $BOTTLE is kept, with Steam and your games: it now runs on plain CrossOver. Delete it in CrossOver if you don't need it." ;;
  *) die "usage: uninstall.sh notproton | crossover" ;;
esac
