#!/bin/bash
# Route A: our graphics parts inside NotProton's own CrossOver runner. The originals are kept next to the files as *.neogame-orig.
# Undo: ./scripts/uninstall.sh notproton
set -euo pipefail
. "$(dirname "$0")/common.sh"
need_apple_silicon; need_built
RUNNER=$(find_runner)
[ -n "$RUNNER" ] && [ -d "$RUNNER/lib/wine" ] || die "NotProton's CrossOver (FEX) runner was not found in $NP/runners. Install NotProton, choose CrossOver Preview (FEX) in it and start one game first"
say "NotProton runner: $RUNNER"
check_build "$RUNNER"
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
for p in ddraw d3d8; do   # 32-bit only; NotProton wants a 64-bit file too, so it gets CrossOver's own
  [ -d "$OUT/old/neo-$p" ] || continue
  d="$REPO/notproton/resources/variants/neo-$p"; mkdir -p "$d/aarch64-windows"; cp -R "$OUT/old/neo-$p/" "$d/"
  cp "$RUNNER/lib/wine/aarch64-windows/$p.dll" "$d/aarch64-windows/"
done
echo "$RUNNER" > "$NEO/notproton-runner"            # for uninstall.sh
echo "$(cx_build "$RUNNER")-fex" > "$NEO/notproton-build"   # for neogamectl: the parts belong to this build
python3 "$REPO/notproton/neogamectl" install
python3 "$REPO/notproton/neogamectl" steam
