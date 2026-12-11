#!/bin/bash
# Route A: our graphics parts inside NotProton's own CrossOver runner. The originals are kept next to the files as *.neogame-orig.
# Undo: ./scripts/uninstall.sh notproton
set -euo pipefail
. "$(dirname "$0")/common.sh"
need_neo_mac; need_built
RUNNER="$NP/runners/crossover-$TESTED-fex/CrossOver"
[ -d "$RUNNER" ] || die "NotProton's FEX runner $TESTED was not found. Install NotProton, choose CrossOver Preview (FEX) and start one game first.
Only this build has been tested. Yours: $(ls "$NP/runners" 2>/dev/null | tr '\n' ' ')"
! pgrep -f "^$NP/.*/wineserver" >/dev/null || die "close all games first"
replace() {   # replace <our file> <their file>
  [ ! -f "$2" ] || [ -f "$2.neogame-orig" ] || cp -c "$2" "$2.neogame-orig"
  rm -f "$2"; cp "$1" "$2"
}
say "the Vulkan driver and DXVK"
install_driver
replace "$OUT/shim/libMoltenVK.dylib" "$RUNNER/lib/aarch64/libMoltenVK.dylib"
cp "$OUT/shim/libvulkan_loader.1.dylib" "$RUNNER/lib/aarch64/"
for a in i386 x86_64; do replace "$OUT/dxvk/$a-windows/d3d9.dll" "$RUNNER/lib/dxvk/$a-windows/d3d9.dll"; done
say "DXMT on Metal 4 (off until you choose it)"
mkdir -p "$NP/variants"
for v in "" -x64; do
  d="$NP/dxmt-variants/dxmt-metal4$v"; rm -rf "$d"; mkdir -p "$d"/{aarch64-unix,aarch64-windows}
  cp "$OUT/dxmt/aarch64-unix/"* "$d/aarch64-unix/"
  if [ -z "$v" ]; then mkdir "$d/i386-windows"; cp "$OUT/dxmt/i386-windows/"* "$d/i386-windows/"; cp "$OUT/dxmt/aarch64-windows/winemetal.dll" "$d/aarch64-windows/"
  else cp "$OUT/dxmt/aarch64-windows/"* "$d/aarch64-windows/"; fi
  printf '%s\n' "# NeoGameRunner. Off unless a game asks for it." "[dxmt-metal4$v]" "label = DXMT 0.81, Metal 4" "src = $d" "dst = lib/dxmt" > "$NP/variants/dxmt-metal4$v.conf"
done
say "neogamectl"
rm -rf "$REPO/notproton/resources"; mkdir -p "$REPO/notproton/resources/plugins"; cp -R "$OUT/plugins/" "$REPO/notproton/resources/plugins/"
python3 "$REPO/notproton/neogamectl" install
python3 "$REPO/notproton/neogamectl" steam
