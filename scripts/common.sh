# Paths shared by the scripts. Every one can be overridden from the environment.
REPO=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
OUT=${NEO_OUT:-$REPO/out}
CX=${NEO_CROSSOVER:-/Applications/CrossOver Preview.app/Contents/SharedSupport/CrossOver}
NEO=${NEO_HOME:-$HOME/Library/Application Support/NeoGameRunner}
BOTTLE=${NEO_BOTTLE:-NeoGameRunner}
BOTTLES=${NEO_BOTTLES:-$HOME/Library/Application Support/CrossOver/Bottles}
NP=${NEO_NOTPROTON:-$HOME/Library/Application Support/notproton}
TESTED=27.0.0.41073      # the only CrossOver build these files have been tested with
die() { echo "error: $*" >&2; exit 1; }
say() { echo "==> $*"; }
need_neo_mac() { [ "$(uname -s)-$(uname -m)" = Darwin-arm64 ] || die "this needs a Mac with Apple Silicon"; }
need_built() { [ -f "$OUT/kosmickrisp/libvulkan_kosmickrisp.dylib" ] && [ -f "$OUT/dxvk/x86_64-windows/d3d9.dll" ] && [ -f "$OUT/dxmt/aarch64-unix/winemetal-base.so" ] && [ -f "$OUT/shim/libMoltenVK.dylib" ] || die "run ./scripts/build.sh first"; }
install_driver() {   # KosmicKrisp, where the shim looks for it
  mkdir -p "$NEO/kosmickrisp"
  cp "$OUT/kosmickrisp/"* "$NEO/kosmickrisp/"
}
