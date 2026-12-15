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
