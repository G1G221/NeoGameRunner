#!/bin/bash
# Builds everything into out/. Downloads the sources of Mesa, DXVK and the dxvk-async patch, and the official DXMT release.
#   ./scripts/build.sh deps            first: install the Homebrew packages it needs
#   ./scripts/build.sh                 everything
#   ./scripts/build.sh kosmickrisp     one part: kosmickrisp, shim, dxvk, dxmt, old (DirectDraw and DirectX 8), tools
#   ./scripts/build.sh vkd3d           only on request: the spare DirectX 12 path (vkd3d-proton), for NotProton
set -Eeuo pipefail
. "$(dirname "$0")/common.sh"
need_apple_silicon
WORK=${NEO_WORK:-$REPO/build}; mkdir -p "$WORK" "$OUT"
MESA_REPO=${NEO_MESA_REPO:-https://gitlab.freedesktop.org/mesa/mesa.git}
MESA_COMMIT=e9509d32726458d6521364056607d3b12cfe29c4
DXVK_REPO=${NEO_DXVK_REPO:-https://github.com/doitsujin/dxvk.git}
DXVK_COMMIT=e4fd5e9e8d335e8a2c0814829207cbd421f7e40e      # v1.10.3
ASYNC_URL=https://raw.githubusercontent.com/Sporif/dxvk-async/8665e600c04f9df2958f1b7aa348fa63f2ae24a9/dxvk-async-af418dc.patch
ASYNC_SHA=14e9011b9aa40fe3dcc7a248735eec717a525aa2866e2bba5fd6fa5662c3dec0
DXMT_URL=https://github.com/3Shain/dxmt/releases/download/v0.81/dxmt-v0.81.tar.gz
DXMT_SHA=476e59eccd974c3dc74510ea8a9d8d923684414ff1a67c3c76d919cc05eccbe3
PACKAGES="bison cmake glslang libclc llvm meson mingw-w64 ninja pkgconf python@3.15 spirv-headers spirv-llvm-translator spirv-tools vulkan-headers vulkan-loader"

# Everything that is missing is found now, not halfway through
[ "$(sw_vers -productVersion | cut -d. -f1)" -ge 26 ] || die "macOS 26 or newer is needed (Metal 4). Yours: $(sw_vers -productVersion)"
xcode-select -p >/dev/null 2>&1 || die "Apple's command line tools are missing. Run: xcode-select --install"
sdk=$(xcrun --show-sdk-version 2>/dev/null || echo 0)
[ "${sdk%%.*}" -ge 26 ] || die "Apple's command line tools are too old (SDK $sdk, 26 or newer is needed). Update them in System Settings, General, Software Update"
command -v brew >/dev/null || [ ! -x /opt/homebrew/bin/brew ] || eval "$(/opt/homebrew/bin/brew shellenv)"
command -v brew >/dev/null || die "Homebrew is missing. Install it from https://brew.sh, then open a new Terminal window"
BREW=$(brew --prefix)
# A Mac moved over from an Intel Mac can still have the Intel Homebrew in /usr/local: its tools can't build for Apple Silicon
[ "$BREW" != /usr/local ] || [ ! -x /opt/homebrew/bin/brew ] || { eval "$(/opt/homebrew/bin/brew shellenv)"; BREW=$(brew --prefix); }
[ "$BREW" != /usr/local ] || die "this Homebrew is the Intel one (/usr/local). Install the Apple Silicon one from https://brew.sh (it goes to /opt/homebrew), then open a new Terminal window"
missing=; for p in $PACKAGES; do [ -d "$BREW/opt/$p" ] || missing="$missing $p"; done
if [ "${1:-}" = deps ]; then
  [ -n "$missing" ] || { say "all packages are already installed"; exit 0; }
  say "installing:$missing"; brew install $missing; say "done. Now run: ./scripts/build.sh"; exit 0
fi
[ -z "$missing" ] || die "some packages are missing:$missing
Run this first: ./scripts/build.sh deps"
WINE_CX=$CX
[ -f "$WINE_CX/lib/wine/aarch64-unix/ntdll.so" ] || WINE_CX=$(find_runner)
[ -n "$WINE_CX" ] && [ -f "$WINE_CX/lib/wine/aarch64-unix/ntdll.so" ] || die "CrossOver Preview (ARM64) was not found at $CX
Put it in Applications, or set NEO_CROSSOVER to its SharedSupport/CrossOver folder"
WINE_UNIX="$WINE_CX/lib/wine/aarch64-unix"
say "$(sysctl -n machdep.cpu.brand_string), $RAM_GB GB, $CPUS cores, macOS $(sw_vers -productVersion), CrossOver $(cx_build "$WINE_CX" || echo '?')"
free=$(df -g "$WORK" | awk 'NR==2 {print $4}')
[ "$free" -ge 10 ] || die "only $free GB of disk space is free, 10 GB is needed"
trap 'echo "error: the build stopped at: ${part:-start}. Please report it with the last 30 lines above: https://github.com/G1G221/NeoGameRunner/issues" >&2' ERR
export PATH="$BREW/opt/bison/bin:$BREW/opt/llvm/bin:$BREW/bin:$PATH"

fetch() {   # fetch <url> <sha256> <file>
  if [ ! -f "$3" ]; then curl -fL --retry 3 -o "$3.part" "$1"; mv "$3.part" "$3"; fi
  echo "$2  $3" | shasum -a 256 -c - >/dev/null || { rm -f "$3"; die "wrong checksum: $1"; }
}
checkout() {   # checkout <repo> <commit> <dir>: that commit, with no local changes
  if [ ! -d "$3/.git" ]; then git init -q "$3"; git -C "$3" remote add origin "$1"; fi
  [ "$(git -C "$3" rev-parse HEAD 2>/dev/null)" = "$2" ] || git -C "$3" fetch -q --depth 1 origin "$2"
  git -C "$3" -c advice.detachedHead=false checkout -qf "$2"
  git -C "$3" clean -fdq -e /build
}

build_kosmickrisp() {
  say "KosmicKrisp (Vulkan on Metal)"
  checkout "$MESA_REPO" $MESA_COMMIT "$WORK/mesa"
  git -C "$WORK/mesa" apply "$REPO/patches/mesa/kosmickrisp-neogamerunner.patch"
  [ -x "$WORK/venv/bin/python" ] || "$BREW/opt/python@3.15/bin/python3.15" -m venv "$WORK/venv"
  "$WORK/venv/bin/pip" install -q mako==1.4.3 packaging==26.4 pyyaml==6.0.4
  ( . "$WORK/venv/bin/activate"; cd "$WORK/mesa"
    [ -f build/build.ninja ] || meson setup build -Dbuildtype=release -Dplatforms=macos -Dvulkan-drivers=kosmickrisp -Dgallium-drivers= -Dopengl=false -Dzstd=disabled -Dprefer_static=true >/dev/null
    ninja -C build )
  mkdir -p "$OUT/kosmickrisp"
  cp "$(find "$WORK/mesa/build/src/kosmickrisp" -name libvulkan_kosmickrisp.dylib | head -1)" "$OUT/kosmickrisp/"
  codesign -f -s - "$OUT/kosmickrisp/libvulkan_kosmickrisp.dylib" 2>/dev/null
  printf '%s\n' '{' '  "ICD": { "api_version": "1.4.363", "library_path": "./libvulkan_kosmickrisp.dylib" },' '  "file_format_version": "1.0.0"' '}' > "$OUT/kosmickrisp/kosmickrisp_icd.json"
}

build_shim() {
  say "Vulkan shim"
  mkdir -p "$OUT/shim"; cd "$OUT/shim"
  cp -f "$BREW/opt/vulkan-loader/lib/libvulkan.1.dylib" libvulkan_loader.1.dylib; chmod u+w libvulkan_loader.1.dylib
  install_name_tool -id @loader_path/libvulkan_loader.1.dylib libvulkan_loader.1.dylib 2>/dev/null
  codesign -f -s - libvulkan_loader.1.dylib 2>/dev/null
  clang -O2 -arch arm64 -dynamiclib -install_name @rpath/libMoltenVK.dylib "$REPO/src/kk-shim/shim.c" -o libMoltenVK.dylib -Wl,-reexport_library,libvulkan_loader.1.dylib
}

build_dxvk() {
  say "DXVK 1.10.3, async (Direct3D 9)"
  checkout "$DXVK_REPO" $DXVK_COMMIT "$WORK/dxvk"
  fetch "$ASYNC_URL" $ASYNC_SHA "$WORK/dxvk-async.patch"
  ( cd "$WORK/dxvk"
    patch -p1 -s -F3 --no-backup-if-mismatch < "$WORK/dxvk-async.patch"
    git apply "$REPO/patches/dxvk/dxvk-1.10.3-neogamerunner.patch"
    for a in "32 i386 i686" "64 x86_64 x86_64"; do set -- $a
      [ -f build.w$1/build.ninja ] || meson setup --cross-file build-win$1.txt --buildtype release -Dcpp_args='-include cstdint' build.w$1 >/dev/null
      ninja -C build.w$1 src/d3d9/d3d9.dll
      mkdir -p "$OUT/dxvk/$2-windows"
      "$3-w64-mingw32-strip" -o "$OUT/dxvk/$2-windows/d3d9.dll" build.w$1/src/d3d9/d3d9.dll
    done )
  # NotProton takes the 64-bit one as a game's own DLL: that copy must not carry Wine's mark
  mkdir -p "$OUT/plugins/NOTPROTON_NEO_DXVK64"; cp "$OUT/dxvk/x86_64-windows/d3d9.dll" "$OUT/plugins/NOTPROTON_NEO_DXVK64/"
  # Without the mark CrossOver quietly uses WineD3D instead
  for f in "$OUT"/dxvk/*/d3d9.dll; do python3 -I "$REPO/scripts/mark-builtin.py" "$f"; done
}

build_dxmt() {
  say "DXMT 0.81 with the Metal 4 layer (Direct3D 10 and 11)"
  W=$WINE_UNIX
  if [ -n "${NEO_DXMT_DIR:-}" ]; then d=$NEO_DXMT_DIR
  else fetch "$DXMT_URL" $DXMT_SHA "$WORK/dxmt.tar.gz"; rm -rf "$WORK/dxmt"; mkdir "$WORK/dxmt"; tar xzf "$WORK/dxmt.tar.gz" -C "$WORK/dxmt" --strip-components 1; d=$WORK/dxmt; fi
  o=$OUT/dxmt; rm -rf "$o"; mkdir -p "$o"/{aarch64-unix,i386-windows,aarch64-windows}
  for f in d3d10core d3d11 dxgi winemetal; do
    cp "$d/i386-windows/$f.dll" "$o/i386-windows/"
    cp "$d/x86_64-windows/$f.dll" "$o/aarch64-windows/"     # 64-bit games: the x86_64 files, through FEX
  done
  cp "$d/aarch64-unix/winemetal.so" "$o/aarch64-unix/winemetal-base.so"
  install_name_tool -id @loader_path/winemetal-base.so "$o/aarch64-unix/winemetal-base.so" 2>/dev/null
  codesign -f -s - "$o/aarch64-unix/winemetal-base.so" 2>/dev/null
  clang -O2 -arch arm64 -mmacosx-version-min=26.0 -dynamiclib -fvisibility=hidden -Wno-unused-function "$REPO/src/dxmt-metal4/dxmt_metal4.m" -o "$o/aarch64-unix/winemetal.so" \
    -install_name @rpath/winemetal.so "-Wl,-needed_library,$W/winemac.so" "-Wl,-needed_library,$W/ntdll.so" -Wl,-rpath,@loader_path/ -Wl,-rpath,@loader_path/../../ \
    -framework Foundation -framework Metal -framework MetalFX -framework QuartzCore
  cx_build "$WINE_CX" > "$OUT/crossover-build" || true   # winemetal.so is tied to this build's Wine
}

build_old() {
  say "cnc-ddraw (DirectDraw) and d3d8to9 (DirectX 8)"
  checkout "${NEO_CNC_REPO:-https://github.com/FunkyFr3sh/cnc-ddraw.git}" 279a057ee7e1e4d584b56141c014ab01f3c6ee6d "$WORK/cnc-ddraw"
  checkout "${NEO_D3D8_REPO:-https://github.com/crosire/d3d8to9.git}" 3017d01f15d6f6918886fa2bcaea869cf8987341 "$WORK/d3d8to9"
  mkdir -p "$OUT"/old/{neo-ddraw,neo-d3d8}/i386-windows
  ( cd "$WORK/cnc-ddraw"; make -j$CPUS >/dev/null 2>"$WORK/cnc-ddraw.log" || { cat "$WORK/cnc-ddraw.log"; exit 1; }; cp ddraw.dll "$OUT/old/neo-ddraw/i386-windows/" )
  ( cd "$WORK/d3d8to9"
    i686-w64-mingw32-g++ -O2 -std=c++17 -w -DD3D8TO9NOLOG -shared -static -s -Isource -Ires -o d3d8.dll source/*.cpp res/d3d8.def -Wl,--enable-stdcall-fixup -ld3d9 -lgdi32
    cp d3d8.dll "$OUT/old/neo-d3d8/i386-windows/" )
  for f in "$OUT"/old/*/*/*.dll; do python3 -I "$REPO/scripts/mark-builtin.py" "$f"; done
}

build_vkd3d() {
  say "vkd3d-proton 3.0 (Direct3D 12, experimental) and the dxgi.dll it needs"
  checkout https://github.com/HansKristian-Work/vkd3d-proton.git 6d97b022a1c501b8574a2dd5d9e0446c83055043 "$WORK/vkd3d-proton"
  git -C "$WORK/vkd3d-proton" submodule update -q --init --recursive --depth 1
  git -C "$WORK/vkd3d-proton" apply "$REPO/patches/vkd3d-proton/vkd3d-proton-3.0-neogamerunner.patch"
  checkout https://github.com/doitsujin/dxvk.git 9d6f54a1ade20d1d27dd421024717a636f3d8c68 "$WORK/dxvk2"
  git -C "$WORK/dxvk2" submodule update -q --init --recursive --depth 1
  p="$OUT/plugins/NOTPROTON_NEO_VKD3D"; mkdir -p "$p"
  ( cd "$WORK/vkd3d-proton"
    [ -f build/build.ninja ] || meson setup --cross-file build-win64.txt --buildtype release -Denable_tests=false -Denable_extras=false build >/dev/null
    ninja -C build
    for f in d3d12 d3d12core; do x86_64-w64-mingw32-strip -o "$p/$f.dll" "$(find build/libs -name $f.dll | head -1)"; done
    cd "$WORK/dxvk2"
    [ -f build/build.ninja ] || meson setup --cross-file build-win64.txt --buildtype release build >/dev/null
    ninja -C build src/dxgi/dxgi.dll
    x86_64-w64-mingw32-strip -o "$p/dxgi.dll" build/src/dxgi/dxgi.dll )
}

build_tools() {
  say "gamescreen"
  mkdir -p "$OUT/bin"; swiftc -O "$REPO/src/gamescreen/gamescreen.swift" -o "$OUT/bin/gamescreen"
}

[ $# -gt 0 ] || set -- kosmickrisp shim dxvk dxmt old tools
for part; do case $part in kosmickrisp|shim|dxvk|dxmt|old|vkd3d|tools) "build_$part" ;; *) die "unknown part: $part" ;; esac; done
say "done: $OUT"
