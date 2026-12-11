# NeoGameRunner

**Игры для Windows на маках с Apple Silicon (M1–M5, MacBook Neo), без Rosetta.** [English](README.md)

[![Counter-Strike 2, разминка: 119 fps](docs/screenshots/cs2.jpg)](docs/screenshots/cs2.jpg)

Counter-Strike 2, разминка: 119 fps

| | |
|---|---|
| [![S.T.A.L.K.E.R.: 282 fps](docs/screenshots/stalker.jpg)](docs/screenshots/stalker.jpg)<br>S.T.A.L.K.E.R.: 282 fps | [![Black Ops II, заставка: 162 fps](docs/screenshots/black-ops-2.jpg)](docs/screenshots/black-ops-2.jpg)<br>Black Ops II, заставка: 162 fps |
| [![Team Fortress 2, подготовка: 163 fps](docs/screenshots/tf2.jpg)](docs/screenshots/tf2.jpg)<br>Team Fortress 2, подготовка: 163 fps | [![Black Ops, зомби: 90 fps](docs/screenshots/black-ops.jpg)](docs/screenshots/black-ops.jpg)<br>Black Ops, зомби: 90 fps |

MacBook Neo, 1408×881, счётчик fps от Apple. Каждый кадр снят в спокойный момент; цифры для настоящей игры — в разделе [Замеры на нашем маке](#замеры-на-нашем-маке).

**DirectX с 1 по 12, Vulkan и OpenGL.** NeoGameRunner добавляет в CrossOver Preview (ARM64) на Apple Silicon более быструю графику и сам выбирает путь для каждой игры:

| Игра использует | Путь в варианте NotProton | Проверено |
|---|---|---|
| DirectDraw (DirectX 1–7, 2D) | cnc-ddraw → DXVK → KosmicKrisp → Metal | да, 82 fps |
| Direct3D 3–7 | Wine → OpenGL → Metal | да (Direct3D 7), 58 fps |
| DirectX 8 | d3d8to9 → DXVK → KosmicKrisp → Metal | да, 86 fps |
| DirectX 9 | **наш DXVK** → **наш KosmicKrisp** → Metal | да, и в играх |
| DirectX 10, 11 | DXMT → Metal или **наш слой Metal 4** | да, и в играх |
| DirectX 12 | vkd3d из CrossOver → KosmicKrisp → Metal | да, уровень 11_0, 120 fps |
| DirectX 12, запасной | vkd3d-proton → KosmicKrisp → Metal | да, уровень 11_1, экспериментально |
| Vulkan | KosmicKrisp → Metal | да, запускается |
| OpenGL | OpenGL от Apple | да, 80 fps |

«Проверено» значит, что маленькая тестовая программа рисовала кадры; её fps ничего не говорит об играх. DirectX 9–11 проверены и в настоящих играх. В варианте CrossOver наши только DirectX 9, 10 и 11; для старых версий и DirectX 12 там работает то, что есть в CrossOver, и мы это не проверяли.

Что мы изменили:

- **DXVK** собирает шейдеры в фоне и показывает прогресс.
- **KosmicKrisp** (Vulkan-драйвер из Mesa) получил каркасный режим, который нужен DXVK, кэш шейдеров на диске и прямой вывод на экран (Direct).
- **DXMT** работает на Metal 4 и освобождает память шейдеров: в CS2 было 7,1 ГБ, стало 5,3 ГБ.

Это не готовая программа, а набор патчей, скриптов сборки и запуска. Сделано и проверено на MacBook Neo (A18 Pro, 8 ГБ, macOS 27.2, CrossOver Preview 27.0.0.41073), но к этому маку ничего не привязано: скрипты смотрят на твой мак и настраиваются под него.

- **Чип:** любой Apple Silicon, M1–M5 и Neo. Шейдеры собираются на всех ядрах, кроме двух (4 на 6-ядерном Neo, 8 на 10-ядерном M1 Pro, максимум 12).
- **Память:** сколько видеопамяти видят игры, зависит от твоей RAM: 4,5 ГБ при 8 ГБ, 9 ГБ при 16 ГБ, максимум 16 ГБ.
- **Экран:** игры подстраиваются под главный экран, встроенный или внешний, с любым разрешением.
- **CrossOver:** другие сборки Preview работают с предупреждением; самый новый раннер NotProton находится сам.

На других маках пока не подтверждено: [расскажи, как прошло](#нужна-помощь-другие-маки).

## Что нужно

| | |
|---|---|
| Мак | Apple Silicon: M1, M2, M3, M4, M5 (любые: Air, Pro, Max, Ultra, mini, iMac, Studio) или MacBook Neo. Intel не подходит |
| macOS | 26 или новее (Metal 4) |
| Память | 8 ГБ хватает; с 16 ГБ и больше тяжёлым играм свободнее |
| Диск | около 10 ГБ свободно для сборки |
| Инструменты | инструменты командной строки Apple (`xcode-select --install`) и [Homebrew](https://brew.sh) для Apple Silicon (в `/opt/homebrew`) |
| CrossOver | CrossOver Preview для ARM64, своя лицензия |

## Выбери вариант

| | **A. NotProton** | **B. CrossOver** |
|---|---|---|
| Steam | обычный Steam для Mac | Steam для Windows внутри CrossOver |
| Память | легче | Steam для Windows занимает до 3 ГБ сверху |
| Одиночные игры | **лучший выбор** | работает |
| CS2, TF2 и другие серверы с VAC | **не работает** | CS2 у нас работает, [но есть риск](#vac-прочитай-сначала) |
| Нужно | [NotProton](https://github.com/NotProtonNot/NotProton) + CrossOver Preview | CrossOver Preview |

Можно поставить оба.

### VAC: прочитай сначала

- **Вариант A на серверы с VAC не пускает никогда.** NotProton меняет библиотеку Steam в памяти, поэтому VAC отказывает. Никакая настройка это не исправит.
- **Вариант B — настоящий Steam для Windows.** CS2 на серверах с VAC у нас работала. Разработчик NotProton говорит, что изменённые графические библиотеки вроде DXVK и DXMT не дают риска бана VAC, и наш опыт с этим совпадает. Но это **не официальная гарантия Valve**. Если не хочешь никаких сомнений, играй в игры с VAC в обычной бутылке CrossOver без NeoGameRunner.
- Проект ничего не скрывает от VAC и не помогает его обходить.

## Установка

Нужно около 10 ГБ свободного места и полчаса, в основном на скачивание инструментов. Сама сборка у нас заняла 4 минуты.

**1. CrossOver Preview.** Скачай сборку ARM64 в Preview Center у CodeWeavers ([что это](https://www.codeweavers.com/blog/mjohnson/2026/7/31/crossover-preview-the-right-to-bear-arm64-on-mac)) и положи в «Программы». Лицензия нужна своя, CrossOver сюда не входит.

**2. Этот проект.** Нажми вверху **Code → Download ZIP** и распакуй, или:

```bash
git clone https://github.com/G1G221/NeoGameRunner.git
```

**3. Инструменты.** Поставь [Homebrew](https://brew.sh), потом в папке проекта:

```bash
./scripts/build.sh deps
```

Скрипт поставит только то, чего не хватает. Не удаляй это потом: драйверу во время игры нужен `spirv-tools`. Если мак перенесён со старого мака на Intel, проверь, что Homebrew для Apple Silicon, в `/opt/homebrew`; скрипт скажет, если это не так.

**4. Сборка.**

```bash
./scripts/build.sh
```

Если чего-то не хватает, скрипт скажет, чего именно, и остановится ещё до начала. В начале он печатает строку с чипом, памятью, ядрами и сборкой CrossOver: добавляй её в любой отчёт.

Дальше вариант A или B.

### A. NotProton

1. Поставь [NotProton](https://github.com/NotProtonNot/NotProton/releases), выбери в нём CrossOver Preview (FEX) и один раз запусти любую игру.
2. Закрой игры и выполни:

   ```bash
   ./scripts/install-notproton.sh
   ```
3. Перезапусти Steam. В игре открой **Свойства → Совместимость** и выбери **NeoGameRunner (Auto — FEX)**: графика подберётся сама. Для Metal 4 выбери **NeoGameRunner (DXMT Metal 4 — FEX)**.

Ещё команды: `./notproton/neogamectl list` покажет игры и их графику, `scan <appid>` — почему выбрана такая, `set <appid> dxvk` — выбрать вручную.

Запасной путь для DirectX 12 ставится по желанию: перед шагом 2 выполни `./scripts/build.sh vkd3d`, потом выбери **NeoGameRunner (vkd3d-proton — FEX)**.

### B. CrossOver

1. Выполни:

   ```bash
   ./scripts/install-crossover.sh
   ```

   Скрипт сделает отдельную копию CrossOver (места почти не займёт) и бутылку NeoGameRunner. CrossOver в «Программах» не меняется.
2. Скачай Steam **для Windows** (`SteamSetup.exe`) с [сайта Steam](https://store.steampowered.com/about/) и установи:

   ```bash
   ~/Library/Application\ Support/NeoGameRunner/bin/neogamerunner install-steam ~/Downloads/SteamSetup.exe
   ```
3. Открой Steam, войди и поставь игры:

   ```bash
   ~/Library/Application\ Support/NeoGameRunner/bin/neogamerunner steam
   ```
4. Дальше в этой же команде пиши `steam`, `cs2` или `tf2`.

Всегда запускай Steam этой командой. Из окна самого CrossOver его веб-часть падает по кругу.

## Проблемы и решения

| Проблема | Решение |
|---|---|
| TF2: 5 fps в меню или консоли | `neogamerunner tf2-fix` (ставит `engine_no_focus_sleep 0`) |
| TF2: в меню всё ещё медленно | `neogamerunner tf2-fix --friends` прячет список друзей в меню. **Пока не подтверждено.** Вернуть: `tf2-unfix` |
| CS2: чёрный или обрезанный полный экран | запускай `neogamerunner cs2`: окно без рамки по размеру экрана |
| CS2 тормозит на внешнем мониторе | `CS2_EXTERNAL_MODE=1920x1080 neogamerunner cs2` (любой режим, который есть у монитора; чем ниже, тем быстрее) |
| Странная мышь | установщик выключает в бутылке ускорение мыши Windows, а `steam`, `cs2` и `tf2` выключают оверлей Steam. Не включай его обратно |
| Игра не видит KosmicKrisp | закрой Vulkan Configurator: пока он открыт, действуют его настройки |
| Чёрные пятна на Metal 4 | `DXMT_METAL4_SAFE=1` (медленнее); `DXMT_METAL4=0` возвращает Metal 3 |

Не удаляй кэш шейдеров: без него игры будут дёргаться, пока всё не соберётся заново.

### Сообщения при установке

| Сообщение | Что делать |
|---|---|
| this needs a Mac with Apple Silicon | на маках с Intel это не работает, обойти нельзя |
| this Terminal runs under Rosetta | закрой Терминал. В Finder: Программы → Утилиты → Терминал → Свойства, сними **Открывать в Rosetta**. Запусти команду снова |
| this Homebrew is the Intel one | поставь Homebrew заново с [brew.sh](https://brew.sh) в Терминале без Rosetta, открой новое окно, выполни `./scripts/build.sh deps` |
| macOS 26 or newer is needed / tools are too old | обнови macOS, потом инструменты командной строки в Системных настройках → Основные → Обновление ПО |
| CrossOver … has not been tried yet | это только предупреждение. Если игры падают при запуске, [напиши нам](https://github.com/G1G221/NeoGameRunner/issues/new/choose) с номером сборки |
| the parts were built against another CrossOver | обновился CrossOver или NotProton: выполни `./scripts/build.sh dxmt`, потом снова скрипт установки своего варианта |
| NotProton's runner was not found | выбери в NotProton CrossOver Preview (FEX) и запусти любую игру один раз, потом попробуй снова |

Настройки для любого скрипта: `NEO_THREADS=6` (потоки сборки шейдеров), `NEO_CROSSOVER=<…>/SharedSupport/CrossOver` (CrossOver в другом месте), `NEO_RUNNER=<…>/runners/crossover-<сборка>-fex/CrossOver` (раннер NotProton вручную), `NEO_BOTTLE=MyBottle` (другое имя бутылки).

## Замеры на нашем маке

То, что мы видели в игре, это не бенчмарк.

| Игра | Путь | FPS |
|---|---|---|
| S.T.A.L.K.E.R.: Тень Чернобыля, минимальные настройки, родное разрешение | A, DXVK | около 300 |
| Call of Duty: Black Ops | A, DXVK | 65–113 в первую минуту |
| Call of Duty: Black Ops II | A, DXMT | 60 |
| Counter-Strike 2, онлайн, «Напарники» (Wingman) | B, DXMT Metal 4 | около 70, иногда подлагивает |
| Team Fortress 2 | B, DXVK | 80–90 |

## Нужна помощь: другие маки

Всё проверено на одном MacBook Neo. Если у тебя мак с M1–M5 (любой версии) или другой Neo, [пришли свой результат](https://github.com/G1G221/NeoGameRunner/issues/new/choose): модель, macOS, игра, fps, что сломалось. Полезно и «работает», и «даже не собралось».

## Удаление

```bash
./scripts/uninstall.sh notproton
```

```bash
./scripts/uninstall.sh crossover
```

Бутылка CrossOver со Steam и играми остаётся.

## Лицензия

Наши скрипты и код — [MIT](LICENSE). Патчи остаются под лицензиями тех проектов, которые они меняют, см. [THIRD_PARTY.md](THIRD_PARTY.md). Проект не связан с Apple, Valve, CodeWeavers, NotProton, Mesa, DXVK и DXMT.
