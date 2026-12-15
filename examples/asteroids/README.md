# asteroids

Asteroids with p3's [`raylib`](../../README.md#raylib) unit, and `TSlotMap`
([`slotmap`](../entities/README.md)) for the bullets, the asteroids and the
sparks. The vector drawing is raylib's `DrawLineEx` and `DrawCircleV`, the
vectors are its `TVector2` (passed to C by value), and `vecmath` is the few
routines of raymath that the game needs.

```sh
brew install raylib            # or a raylib release; Linux: its X11 or Wayland libraries
cd examples/asteroids
../p3                          # bin/asteroids; libraryPaths of p3.json finds raylib
bin/asteroids
```

Left and right turn, up thrusts, space fires, ENTER plays again after the game
is over. Large asteroids split in two when they are hit, a wave has one more
than the last, and the ship is safe for two seconds after it comes back.

Why slot maps: a frame removes things while it loops over them. A bullet that
hits removes itself and the asteroid, the asteroid adds two halves, and an
earlier hit in the same loop may have removed the asteroid a later bullet was
about to test. The loops go over `Keys` (a copy), and a key whose value went
finds nothing (`Contains`, `TryGet`, `TryRemove`) instead of another
asteroid.

## Without a display

```sh
bin/asteroids --demo                       # an autopilot plays and restarts
bin/asteroids --demo --frames 600 --seed 3 --shot frame.png
```

`--frames N` closes after `N` frames, and with `--demo` the steps are fixed
(1/60 s), so a seed gives the same game on every machine. `--shot` saves the
last frame. A machine without a display runs it under `xvfb-run` with Mesa's
software OpenGL.

## How it uses the raylib binding

- **Records by value.** `TVector2`, `TColor` and the rest are plain records
  that go to C and come back by value, so the game's own vector routines
  (`src/lib/vecmath.pas`) work on raylib's `TVector2` and their results go
  straight into `DrawLineEx(A, B, 2, RAYWHITE)` or `DrawCircleV(Pos, 2, YELLOW)`.
  raylib's raymath is inline C and is not in the binding, which is why
  `vecmath` exists.
- **Constants.** Keys (`KEY_SPACE`), config flags (`FLAG_VSYNC_HINT`) and
  colors (`RAYWHITE`, `ORANGE`) are constants; a color is a `TColor`, so
  `Fade(S.Tint, S.Life / S.MaxLife)` gives the sparks their fade-out.
- **Text.** `DrawText(TextFormat('SCORE %06d', Score), ...)` uses raylib's
  own printf (`TextFormat` is a `varargs` routine; a `LongInt` goes to `%d`).
  A string variable goes to a `PChar` parameter as `PChar(S)`, as the
  screenshot name does.
- **Collisions.** `CheckCollisionCircles` takes two `TVector2` centers by value.
- **Drawing order.** raylib batches the drawing and sends it in `EndDrawing`,
  so `TakeScreenshot` (used by `--shot`) comes after it.

The binding itself is `rtl/raylib.pas`, generated from `raylib.h` by
`utils/gen-raylib.py`; its header comment has the whole mapping of C types and
the list of what is left out.

## Files

| File | What it holds |
| --- | --- |
| `p3.json` | the project: `libraries: ["raylib"]` and the `libraryPaths` where Homebrew and `/usr/local` put it |
| `src/asteroids.pas` | the game: world, autopilot, step, drawing, command line |
| `src/lib/vecmath.pas` | 2D vector routines on `TVector2` |
