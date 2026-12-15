# entities

Game entities that refer to each other by `TSlotMap` key (objfpc), with the
`slotmap` unit of p3's library. Build and run from this directory:

```
../p3 && bin/entities
```

```
-- launch (4)
  0:1 hero hp 20
  1:1 scout hp 5
  2:1 missile -> scout
  3:1 missile -> scout
  scout is hit: hp 0
  scout is destroyed
  a missile finds no target
-- after the hits (1)
  0:1 hero hp 20
  wave1 has key 3:3
  wave2 has key 2:3
  wave3 has key 1:3
  the old scout had key 1:1
  a missile finds no target
-- the wave is safe from the stale key (4)
  0:1 hero hp 20
  1:3 wave3 hp 40
  2:3 wave2 hp 40
  3:3 wave1 hp 40
hero alive: TRUE, old scout alive: FALSE
```

A key is printed as `index:generation`. `World.Insert` gives an entity's key;
a missile keeps the key of its target, not a pointer or an index into an array.

Two missiles are aimed at the scout. The first destroys it and the scout is
removed; the second finds `World.Ref(Target)` is `nil`, and is spent. Then a
wave of three ships is added: they take the free slots, the last one freed
first, so `wave3` gets slot 1, the scout's. A missile aimed at the scout's old
key `1:1` still finds nothing, because the slot's generation is now 3: the key
does not reach `wave3`. With a plain array index, or a pointer, it would hit it.

What the example uses:

- `Insert`, `Remove` and `Contains` on keys; `World[Key]` to read an entity.
- `Ref(Key)`, a pointer to the entity inside the map (`specialize
  TSlotPtr<TEntity>`, here named `PEntity`), to change it where it is; `nil`
  when the key has no value.
- `Keys`, a copy of the live keys, to go through the map while removing from it
  (`for V in World` gives the values, but the map should not change in it).
- `SlotKeyNone` for a key that refers to nothing (a ship has no target), and
  `SlotKeyStr` to print a key.

A key is only valid in the map that made it, and `TSlotMap` is not safe to share
between threads without a lock.
