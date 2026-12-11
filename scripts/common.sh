# Paths shared by the scripts. Every one can be overridden from the environment.
REPO=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
OUT=${NEO_OUT:-$REPO/out}
CX=${NEO_CROSSOVER:-/Applications/CrossOver Preview.app/Contents/SharedSupport/CrossOver}
NEO=${NEO_HOME:-$HOME/Library/Application Support/NeoGameRunner}
BOTTLE=${NEO_BOTTLE:-NeoGameRunner}
BOTTLES=${NEO_BOTTLES:-$HOME/Library/Application Support/CrossOver/Bottles}
NP=${NEO_NOTPROTON:-$HOME/Library/Application Support/notproton}
TESTED=27.0.0.41073      # the CrossOver build these files were made on; other builds get a warning, not a stop
die() { echo "error: $*" >&2; exit 1; }
say() { echo "==> $*"; }
warn() { echo "warning: $*" >&2; }

# Any Apple Silicon Mac: M1 to M5, MacBook Neo. Not Intel, and not a Terminal running under Rosetta.
need_apple_silicon() {
  [ "$(uname -s)" = Darwin ] || die "this needs macOS"
  [ "$(sysctl -n hw.optional.arm64 2>/dev/null)" = 1 ] || die "this needs a Mac with Apple Silicon (M1 or newer, or MacBook Neo). Intel Macs are not supported"
  [ "$(sysctl -n sysctl.proc_translated 2>/dev/null)" != 1 ] || die "this Terminal runs under Rosetta. Quit it, then in Finder: Applications, Utilities, Terminal, Get Info, untick \"Open using Rosetta\", and run the command again"
}
need_neo_mac() { need_apple_silicon; }   # old name

# What this Mac has. Used for defaults only.
RAM_GB=$(( $(sysctl -n hw.memsize) / 1073741824 ))
CPUS=$(sysctl -n hw.ncpu)
THREADS=${NEO_THREADS:-$(( CPUS > 4 ? CPUS - 2 : 2 ))}   # shader compiler threads: all cores but two, so 4 on a 6-core Neo
[ "$THREADS" -le 12 ] || THREADS=12

cx_build() {   # cx_build <CrossOver folder>: its build number, like 27.0.0.41073
  plutil -extract CFBundleVersion raw "$1/../../Info.plist" 2>/dev/null ||
    basename "$(dirname "$1")" | sed -n 's/^crossover-\([0-9.]*\)-fex$/\1/p'
}
# NotProton's own FEX runner (its variants have a + in the name and are skipped): the one of the same build
# as CrossOver Preview in Applications, else the newest. NEO_RUNNER=<runner>/CrossOver picks one by hand.
find_runner() {
  [ -z "${NEO_RUNNER:-}" ] || { echo "$NEO_RUNNER"; return; }
  local want last
  want=$(cx_build "$CX" 2>/dev/null || true)
  if [ -n "$want" ] && [ -d "$NP/runners/crossover-$want-fex/CrossOver" ]; then echo "$NP/runners/crossover-$want-fex/CrossOver"; return; fi
  last=$(ls -d "$NP"/runners/crossover-*-fex 2>/dev/null | sort -V | tail -1)
  [ -z "$last" ] || echo "$last/CrossOver"
}
check_build() {   # check_build <CrossOver folder>: warns about a build of CrossOver nobody has tried, or another one than the parts were built for
  local have built
  have=$(cx_build "$1" || true); built=$(cat "$OUT/crossover-build" 2>/dev/null || true)
  [ -z "$built" ] || [ "$built" = "$have" ] || warn "the parts were built against CrossOver $built, this one is $have. If games crash at start, run ./scripts/build.sh dxmt again"
  [ "$have" = "$TESTED" ] || warn "CrossOver ${have:-?} has not been tried yet, only $TESTED. It will probably work; please report how it goes"
}

need_built() { [ -f "$OUT/kosmickrisp/libvulkan_kosmickrisp.dylib" ] && [ -f "$OUT/dxvk/x86_64-windows/d3d9.dll" ] && [ -f "$OUT/dxmt/aarch64-unix/winemetal-base.so" ] && [ -f "$OUT/shim/libMoltenVK.dylib" ] || die "run ./scripts/build.sh first"; }
install_driver() {   # KosmicKrisp, where the shim looks for it
  mkdir -p "$NEO/kosmickrisp"
  cp "$OUT/kosmickrisp/"* "$NEO/kosmickrisp/"
}
