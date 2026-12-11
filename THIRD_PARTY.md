# Other people's work

This repository contains no binaries. `scripts/build.sh` downloads the parts below from their authors, at fixed versions.

| Project | Licence | What is here |
|---|---|---|
| [Mesa / KosmicKrisp](https://gitlab.freedesktop.org/mesa/mesa) | MIT | `patches/mesa`, under Mesa's licence |
| [DXVK 1.10.3](https://github.com/doitsujin/dxvk) | zlib | `patches/dxvk`, an altered version, under DXVK's licence |
| [dxvk-async](https://github.com/Sporif/dxvk-async) by Sporif | none stated | nothing: downloaded from the author |
| [DXMT 0.81](https://github.com/3Shain/dxmt) | LGPL 2.1 or later | nothing: the official release is downloaded. `src/dxmt-metal4` is our own code, a separate library that loads it unchanged |
| [vkd3d-proton 3.0](https://github.com/HansKristian-Work/vkd3d-proton) | LGPL 2.1 or later | `patches/vkd3d-proton`, under its licence |
| [DXVK 2.6.2](https://github.com/doitsujin/dxvk) | zlib | nothing: only its dxgi.dll is built, for vkd3d-proton |
| [cnc-ddraw](https://github.com/FunkyFr3sh/cnc-ddraw) | MIT | nothing: built from the author's source |
| [d3d8to9](https://github.com/crosire/d3d8to9) | BSD 2-Clause | nothing: built from the author's source |
| [Vulkan loader](https://github.com/KhronosGroup/Vulkan-Loader) | Apache 2.0 | nothing: comes from Homebrew |

Not included and not downloaded: CrossOver, NotProton, Steam, games. `install-crossover.sh` works on a private copy of the CrossOver you already have; check that your CrossOver licence allows what you do with it.
