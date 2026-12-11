#!/bin/bash
# Route B: a private copy of your CrossOver Preview with our graphics parts, and a bottle that uses it.
# /Applications is not changed. Undo: ./scripts/uninstall.sh crossover
set -euo pipefail
. "$(dirname "$0")/common.sh"
need_neo_mac; need_built
[ -x "$CX/bin/cxbottle" ] || die "CrossOver Preview not found at $CX"
[ -d "$CX/lib/wine/aarch64-windows" ] || die "this CrossOver has no ARM64 Wine. You need CrossOver Preview for Apple Silicon"
v=$(plutil -extract CFBundleVersion raw "$CX/../../Info.plist" 2>/dev/null || echo unknown)
[ "$v" = $TESTED ] || [ -n "${NEO_FORCE:-}" ] || die "CrossOver $v has not been tested, only $TESTED. To try anyway: NEO_FORCE=1 $0"
copy="$NEO/crossover"
[ ! -e "$copy" ] || [ -f "$copy/.neogamerunner" ] || die "$copy exists and was not made by this script"
[ ! -d "$BOTTLES/$BOTTLE" ] || [ -f "$BOTTLES/$BOTTLE/.neogamerunner" ] || die "a bottle named $BOTTLE already exists. Pick another name: NEO_BOTTLE=MyBottle $0"
! pgrep -f "^$copy/bin/wineserver" >/dev/null || die "close Steam and games in the $BOTTLE bottle first"

say "copying CrossOver (an APFS clone: takes almost no space)"
rm -rf "$copy"; mkdir -p "$NEO"
cp -Rc "$CX" "$copy"; touch "$copy/.neogamerunner"
say "putting in our parts"
install_driver
cp "$OUT/shim/"* "$copy/lib/aarch64/"
cp "$OUT/dxmt/aarch64-unix/"* "$copy/lib/dxmt/aarch64-unix/"
for a in i386 aarch64; do
  x=$a; [ $a = aarch64 ] && x=x86_64
  cp "$OUT/dxmt/$a-windows/"* "$copy/lib/dxmt/$a-windows/"
  mkdir -p "$copy/lib/dxvk/$a-windows"
  cp "$OUT/dxvk/$x-windows/d3d9.dll" "$copy/lib/dxvk/$a-windows/"
  cp "$OUT/dxvk/$x-windows/d3d9.dll" "$copy/lib/dxmt/$a-windows/"    # so "DXMT" means DXMT for DX10/11 and DXVK for DX9
done
mkdir -p "$NEO/cache" "$NEO/bin"
cp "$REPO/crossover/"* "$OUT/bin/gamescreen" "$NEO/bin/"
[ -f "$NEO/dxvk.conf" ] || cp "$REPO/crossover/dxvk.conf" "$NEO/dxvk.conf"
rm -f "$NEO/bin/dxvk.conf"

if [ ! -d "$BOTTLES/$BOTTLE" ]; then
  say "making the bottle $BOTTLE"
  "$CX/bin/cxbottle" --bottle "$BOTTLE" --create --template win11_64 --winearch arm64 --description "NeoGameRunner"
  touch "$BOTTLES/$BOTTLE/.neogamerunner"
fi
grep -q '^"WineArch" = "arm64"' "$BOTTLES/$BOTTLE/cxbottle.conf" || die "the bottle is not arm64"
mem=$(($(sysctl -n hw.memsize) / 1073741824))
python3 -I - "$BOTTLES/$BOTTLE/cxbottle.conf" "$copy" "$NEO" "$mem" <<'P'
import sys, re
conf, copy, neo, mem = sys.argv[1:]
want = {"CX_ROOT": copy, "CX_GRAPHICS_BACKEND": "dxmt", "DXVK_STATE_CACHE_PATH": "Z:" + neo + "/cache",
        "DXVK_LOG_PATH": "Z:" + neo + "/cache", "DXVK_CONFIG_FILE": "Z:" + neo + "/dxvk.conf",
        "VK_DRIVER_FILES": neo + "/kosmickrisp/kosmickrisp_icd.json"}
if int(mem) <= 8:
    want["DXMT_VRAM_MB"] = "2048"                 # what games are told about video memory on an 8 GB Mac
s = open(conf, encoding="utf8").read()
for k in want:
    s = re.sub(r'(?m)^"%s" = .*\n' % k, "", s)
assert "[EnvironmentVariables]\n" in s
s = s.replace("[EnvironmentVariables]\n", "[EnvironmentVariables]\n" + "".join('"%s" = "%s"\n' % x for x in want.items()), 1)
open(conf, "w", encoding="utf8").write(s)
P
say "turning mouse acceleration off in the bottle"
for k in MouseSpeed MouseThreshold1 MouseThreshold2; do
  "$CX/bin/wine" --bottle "$BOTTLE" reg add 'HKCU\Control Panel\Mouse' /v $k /t REG_SZ /d 0 /f >/dev/null 2>&1 || echo "could not set $k"
done
printf '%s\n' "NEO_CROSSOVER=$(printf %q "$CX")" "NEO_BOTTLE=$(printf %q "$BOTTLE")" "NEO_BOTTLES=$(printf %q "$BOTTLES")" > "$NEO/bin/settings"
chmod +x "$NEO/bin/neogamerunner" "$NEO/bin/gamescreen"
say "done. Next: get the Windows version of Steam from https://store.steampowered.com/about/ and run"
echo "    \"$NEO/bin/neogamerunner\" install-steam ~/Downloads/SteamSetup.exe"
