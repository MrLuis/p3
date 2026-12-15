// slotmapbench: port of bench/slotmapbench.pas, on the `slotmap` crate
// (SlotMap<DefaultKey, Item>; a DefaultKey is 8 bytes, as p3's TSlotKey).
// The same generator, the same steps, the same printed values.
use slotmap::{DefaultKey, SlotMap};

const N: usize = 500_000;
const CHURN: usize = 4_000_000;
const PASSES: usize = 40;

#[derive(Clone, Copy)]
struct Item {
    a: i64,
    b: i64,
}

struct Rng(i64);

impl Rng {
    fn next(&mut self) -> i64 {
        self.0 = (self.0 * 1103515245 + 12345) % 2147483648;
        self.0
    }
}

fn main() {
    let mut rng = Rng(42);
    let mut map: SlotMap<DefaultKey, Item> = SlotMap::new();
    let mut keys: Vec<DefaultKey> = Vec::with_capacity(N);
    for i in 0..N as i64 {
        keys.push(map.insert(Item { a: i, b: i * 3 % 1000 }));
    }
    println!("filled {}", map.len());

    // churn: the key of the removed value is kept in dead, to be asked for
    let mut dead: Vec<DefaultKey> = Vec::with_capacity(CHURN);
    let mut sum: i64 = 0;
    for i in 0..CHURN as i64 {
        let j = (rng.next() % N as i64) as usize;
        match map.remove(keys[j]) {
            Some(v) => sum += v.a,
            None => println!("lost a value"),
        }
        dead.push(keys[j]);
        keys[j] = map.insert(Item { a: i, b: rng.next() % 1000 });
    }
    println!("removed sum {} count {}", sum, map.len());

    // lookups by key
    let mut sum: i64 = 0;
    for _ in 0..PASSES {
        for k in &keys {
            sum += map[*k].b;
        }
    }
    println!("lookup sum {}", sum);

    // stale keys: all of them are dead, though their slots live again
    let hits = dead.iter().filter(|k| map.contains_key(**k)).count();
    println!("stale hits {}", hits);

    // the values in slot order
    let mut sum: i64 = 0;
    for _ in 0..PASSES {
        for v in map.values() {
            sum += v.a;
        }
    }
    println!("iterate sum {}", sum);
}
