# NeoGameRunner

**Windows games on Apple Silicon Macs (M1 to M5, MacBook Neo), with no Rosetta.** [Русская версия](README.ru.md)

[![Counter-Strike 2, warm-up: 119 fps](docs/screenshots/cs2.jpg)](docs/screenshots/cs2.jpg)

Counter-Strike 2, warm-up: 119 fps

| | |
|---|---|
| [![S.T.A.L.K.E.R.: 282 fps](docs/screenshots/stalker.jpg)](docs/screenshots/stalker.jpg)<br>S.T.A.L.K.E.R.: 282 fps | [![Black Ops II, cutscene: 162 fps](docs/screenshots/black-ops-2.jpg)](docs/screenshots/black-ops-2.jpg)<br>Black Ops II, cutscene: 162 fps |
| [![Team Fortress 2, setup time: 163 fps](docs/screenshots/tf2.jpg)](docs/screenshots/tf2.jpg)<br>Team Fortress 2, setup time: 163 fps | [![Black Ops, zombies: 90 fps](docs/screenshots/black-ops.jpg)](docs/screenshots/black-ops.jpg)<br>Black Ops, zombies: 90 fps |

MacBook Neo, 1408×881, Apple's own fps counter. Each picture is one quiet moment; for real play see [Measured on our Mac](#measured-on-our-mac).

**DirectX 1 to 12, Vulkan and OpenGL.** NeoGameRunner brings faster graphics drivers to CrossOver Preview (ARM64) on Apple Silicon and picks the path for each game:

| Game uses | Path with NotProton | Checked |
|---|---|---|
| DirectDraw (DirectX 1–7, 2D) | cnc-ddraw → DXVK → KosmicKrisp → Metal | yes, 82 fps |
| Direct3D 3–7 | Wine → OpenGL → Metal | yes (Direct3D 7), 58 fps |
| DirectX 8 | d3d8to9 → DXVK → KosmicKrisp → Metal | yes, 86 fps |
| DirectX 9 | **our DXVK** → **our KosmicKrisp** → Metal | yes, and in games |
| DirectX 10, 11 | DXMT → Metal, or **our Metal 4 layer** | yes, and in games |
| DirectX 12 | CrossOver's vkd3d → KosmicKrisp → Metal | yes, feature level 11_0, 120 fps |
| DirectX 12, spare | vkd3d-proton → KosmicKrisp → Metal | yes, feature level 11_1, experimental |
| Vulkan | KosmicKrisp → Metal | yes, it starts |
| OpenGL | Apple OpenGL | yes, 80 fps |

"Checked" means a small test program drew frames; its fps says nothing about games. DirectX 9 to 11 were also played in real games. The CrossOver route has our DirectX 9, 10 and 11; older versions and DirectX 12 use what CrossOver has, and we have not tested them there.

What we changed:

- **DXVK** compiles shaders in the background and shows progress.
- **KosmicKrisp**, Mesa's Vulkan driver, gets wireframe mode (DXVK needs it), a shader cache on disk and Direct display output.
- **DXMT** runs on Metal 4 and frees shader memory: 7.1 GB → 5.3 GB in CS2.

Nothing here is a finished app. It is a set of patches, build scripts and launchers. It was made and tested on a MacBook Neo (A18 Pro, 8 GB, macOS 27.2, CrossOver Preview 27.0.0.41073), but nothing in it is tied to that Mac: the scripts look at yours and set things to match.

- **Chip:** any Apple Silicon, M1 to M5 and Neo. Shader compiling uses all cores but two (4 on a 6-core Neo, 8 on a 10-core M1 Pro, 12 at most).
- **Memory:** the video memory games are told about follows your RAM: 4.5 GB on 8 GB, 9 GB on 16 GB, up to 16 GB.
- **Screen:** games are sized to your main display, built-in or external, whatever its resolution.
- **CrossOver:** other Preview builds work with a warning; NotProton's newest runner is found by itself.

Other Macs are not confirmed yet: [tell us how it went](#help-wanted-other-macs).

## What you need

| | |
|---|---|
| Mac | Apple Silicon: M1, M2, M3, M4, M5 (any version: Air, Pro, Max, Ultra, mini, iMac, Studio) or MacBook Neo. Not Intel |
| macOS | 26 or newer (Metal 4) |
| Memory | 8 GB works; with 16 GB and more, heavy games have more room |
| Disk | about 10 GB free for the build |
| Tools | Apple's command line tools (`xcode-select --install`) and [Homebrew](https://brew.sh) for Apple Silicon (in `/opt/homebrew`) |
| CrossOver | CrossOver Preview for ARM64, your own licence |

## Pick your route

| | **A. NotProton** | **B. CrossOver** |
|---|---|---|
| Steam | your normal Mac Steam | Windows Steam inside CrossOver |
| Memory | lighter | Windows Steam takes up to 3 GB more |
| Single-player games | **best choice** | works |
| CS2, TF2 and other VAC servers | **does not work** | works for us in CS2, [with a risk](#vac-read-this-first) |
| Needs | [NotProton](https://github.com/NotProtonNot/NotProton) + CrossOver Preview | CrossOver Preview |

You can install both.

### VAC: read this first

- **Route A never works on VAC servers.** NotProton changes Steam's client library in memory, so VAC refuses the connection. No setting here changes that.
- **Route B is the real Windows Steam.** CS2 on VAC servers has worked for us. NotProton's developer says modified graphics libraries such as DXVK and DXMT are not a VAC ban risk, and that matches our experience. It is **not an official guarantee from Valve**. If you want no doubt at all, play VAC games in a plain CrossOver bottle without NeoGameRunner.
- This project does not hide anything from VAC and will not help to get around it.

## Install

You need about 10 GB of free space and half an hour, mostly downloading tools. The build itself took 4 minutes on our Mac.

**1. CrossOver Preview.** Get the ARM64 build from CodeWeavers' Preview Center ([what it is](https://www.codeweavers.com/blog/mjohnson/2026/7/31/crossover-preview-the-right-to-bear-arm64-on-mac)) and put it in Applications. You need your own licence; CrossOver is not included here.

**2. This project.** Press **Code → Download ZIP** above and unpack it, or:

```bash
git clone https://github.com/G1G221/NeoGameRunner.git
```

**3. Tools.** Install [Homebrew](https://brew.sh), then in the project's folder:

```bash
./scripts/build.sh deps
```

It installs only what is missing. Keep it installed: the driver uses `spirv-tools` while games run. On a Mac moved over from an Intel Mac, make sure it is the Apple Silicon Homebrew in `/opt/homebrew`; the script tells you if it is not.

**4. Build.**

```bash
./scripts/build.sh
```

If something is missing, it says what and stops before it starts. Early on it prints a line with your chip, memory, cores and CrossOver build: put it in any report.

Now do A or B.

### A. NotProton

1. Install [NotProton](https://github.com/NotProtonNot/NotProton/releases), choose CrossOver Preview (FEX) in it and start any game once.
2. Close the games and run:

   ```bash
   ./scripts/install-notproton.sh
   ```
3. Restart Steam. In a game's **Properties → Compatibility** choose **NeoGameRunner (Auto — FEX)**. It picks the graphics path for each game. For Metal 4 choose **NeoGameRunner (DXMT Metal 4 — FEX)**.

Extra commands: `./notproton/neogamectl list` shows your games and their paths, `scan <appid>` shows why, `set <appid> dxvk` picks by hand.

The spare DirectX 12 path is optional: run `./scripts/build.sh vkd3d` before step 2, then choose **NeoGameRunner (vkd3d-proton — FEX)**.

### B. CrossOver

1. Run:

   ```bash
   ./scripts/install-crossover.sh
   ```

   It makes a private copy of CrossOver (almost no extra space) and a bottle called NeoGameRunner. The CrossOver in Applications is not changed.
2. Download **Windows** Steam (`SteamSetup.exe`) from [Steam's site](https://store.steampowered.com/about/) and install it:

   ```bash
   ~/Library/Application\ Support/NeoGameRunner/bin/neogamerunner install-steam ~/Downloads/SteamSetup.exe
   ```
3. Open Steam, sign in and install your games:

   ```bash
   ~/Library/Application\ Support/NeoGameRunner/bin/neogamerunner steam
   ```
4. After that, use `steam`, `cs2` or `tf2` in the same command.

Always start Steam with this command. From CrossOver's own window its web helper crashes over and over.

## Problems and fixes

| Problem | Fix |
|---|---|
| TF2: 5 fps in the menu or console | `neogamerunner tf2-fix` (sets `engine_no_focus_sleep 0`) |
| TF2: still slow in the menu | `neogamerunner tf2-fix --friends` hides the friends list in the menu. **Not confirmed yet.** Undo: `tf2-unfix` |
| CS2: black or cropped in fullscreen | start it with `neogamerunner cs2`: a borderless window the size of the screen |
| CS2 on an external monitor is slow | `CS2_EXTERNAL_MODE=1920x1080 neogamerunner cs2` (any mode your monitor has; a lower one is faster) |
| Mouse feels wrong | the installer turns Windows mouse acceleration off in the bottle, and `steam`, `cs2` and `tf2` turn Steam's overlay off. Leave that overlay off |
| The game ignores KosmicKrisp | close Vulkan Configurator: its settings win while it is open |
| Black spots with Metal 4 | `DXMT_METAL4_SAFE=1` (slower); `DXMT_METAL4=0` goes back to Metal 3 |

Don't delete the shader caches: without them games stutter until everything is compiled again.

### Setup messages

| Message | What to do |
|---|---|
| this needs a Mac with Apple Silicon | Intel Macs can't run this; there is no way around it |
| this Terminal runs under Rosetta | Quit Terminal. In Finder: Applications → Utilities → Terminal → Get Info, untick **Open using Rosetta**. Run the command again |
| this Homebrew is the Intel one | Install Homebrew again from [brew.sh](https://brew.sh) in a Terminal without Rosetta, open a new window, run `./scripts/build.sh deps` |
| macOS 26 or newer is needed / tools are too old | update macOS, then Apple's command line tools in System Settings → General → Software Update |
| CrossOver … has not been tried yet | only a warning. If games crash at start, [report it](https://github.com/G1G221/NeoGameRunner/issues/new/choose) with the build number |
| the parts were built against another CrossOver | CrossOver or NotProton was updated: run `./scripts/build.sh dxmt`, then the install script of your route again |
| NotProton's runner was not found | in NotProton choose CrossOver Preview (FEX) and start one game once, then try again |

Settings you can change for any script: `NEO_THREADS=6` (shader compiler threads), `NEO_CROSSOVER=<…>/SharedSupport/CrossOver` (CrossOver somewhere else), `NEO_RUNNER=<…>/runners/crossover-<build>-fex/CrossOver` (a NotProton runner by hand), `NEO_BOTTLE=MyBottle` (another bottle name).

## Measured on our Mac

What we saw while playing, not a benchmark.

| Game | Path | FPS |
|---|---|---|
| S.T.A.L.K.E.R.: Shadow of Chernobyl, minimum settings, native resolution | A, DXVK | about 300 |
| Call of Duty: Black Ops | A, DXVK | 65–113 in the first minute |
| Call of Duty: Black Ops II | A, DXMT | 60 |
| Counter-Strike 2, online Wingman | B, DXMT Metal 4 | about 70, with an occasional hitch |
| Team Fortress 2 | B, DXVK | 80–90 |

## Help wanted: other Macs

All of this was tested on one MacBook Neo. If you have an M1 to M5 (any version) or another Neo, please [send your result](https://github.com/G1G221/NeoGameRunner/issues/new/choose): Mac, macOS, game, fps, what broke. "It works" and "it doesn't even build" both help.

## Uninstall

```bash
./scripts/uninstall.sh notproton
```

```bash
./scripts/uninstall.sh crossover
```

The CrossOver bottle, with Steam and your games, is kept.

## Licence

Our scripts and code are [MIT](LICENSE). The patches keep the licences of the projects they change; see [THIRD_PARTY.md](THIRD_PARTY.md). Not affiliated with Apple, Valve, CodeWeavers, NotProton, Mesa, DXVK or DXMT.
