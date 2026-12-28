# KTrakker

<img src="ktrakker_icon.svg" align="left" width="96" />

A time tracking app built with Odin and Raylib.

Tracks the active window and writes a timestamped log of your activity
(`~/.local/share/ktrakker/<date>.txt`). After 10 minutes without keyboard or
mouse input it logs an `AFK` entry.

**Requirements:** Linux with a Wayland session. Active-window tracking uses
KDE's `plasma-window-management` protocol, so it currently works only on KDE
Plasma (Wayland). Idle detection uses the standard `ext-idle-notify` protocol.

## Build

1. Install the [Odin compiler](https://odin-lang.org/docs/install/) — use a
   recent build. KTrakker uses Odin's `#load` to embed the font
   and GUI style into the binary, which older releases do not support
   (verified with `dev-2026-12-nightly`).

2. Clone and build:

```sh
git clone https://github.com/mikekoder/ktrakker.git
cd ktrakker
odin build . -extra-linker-flags:"-L./libs"
./ktrakker
```

Or run straight from the repo:

```sh
./run_project.sh
```

### Notes

- `raylib` is bundled with Odin itself (`vendor:raylib`), so no separate
  installation is needed.
- `raygui` is included prebuilt as `libs/libraygui.a` (x86_64).
- The font and GUI style are embedded in the executable: the build produces a
  single self-contained binary you can run from anywhere.

## License

- Code: [GPL-3.0](LICENSE)
- [Nordwand Mono](https://github.com/tywr/Nordwand-Mono) font: SIL Open Font
  License 1.1 (see [fonts/LICENSE-FONT.txt](fonts/LICENSE-FONT.txt))
- [raylib](https://github.com/raysan5/raylib) and
  [raygui](https://github.com/raysan5/raygui): zlib license


