//! A person's voxel character.
//!
//! Gliph has no profile pictures. A person is drawn from the same look room0
//! gives them (`web/src/room/three/avatar3d.js`): eight small numbers, either
//! chosen in room0's customizer or derived from a hash of the user id. This
//! module turns that look into a grid of coloured cubes, once, so every client
//! that wants a face (the Vision Pro app's 3D people, a 2D chip elsewhere)
//! draws the same one and nobody uploads anything.
//!
//! The catalogue and the hash are copies of avatar3d.js. They have to stay
//! equal: a person wears the same shirt in room0 and beside your chat window.

use serde::Serialize;

const SHIRTS: [u32; 10] = [0x2f6fd0, 0xd05a5a, 0x3fae6a, 0xb98a2f, 0x8a5ad0, 0xd0589a, 0x2fa8b8, 0xde7b32, 0x5a68d8, 0x4a8a3a];
const PANTS: [u32; 8] = [0x26344f, 0x3a3a44, 0x4a3a2e, 0x2e4a3a, 0x6b2e2e, 0x1f5a6b, 0x8b8fa0, 0xc9c2b2];
const SHOES: [u32; 5] = [0xe8e8e8, 0x1a1a1e, 0xb8352f, 0x2b5fc2, 0x5a4030];
const HAIR: [u32; 8] = [0x2a2018, 0x4a3018, 0x7a5a2a, 0x1a1a20, 0x8a8a92, 0xb84a2a, 0xd8b84a, 0x3a6ab8];
const SKIN: [u32; 7] = [0xf4dcc0, 0xe8c9a8, 0xd4a97c, 0xb08355, 0x8a5f3c, 0x6e482c, 0x54331e];
/// head, torso, shirtColor, pants, pantsColor, shoeColor, hairColor, skinColor.
const SIZES: [u32; 8] = [4, 4, 10, 2, 8, 5, 8, 7];

/// The grid every character fits in: x to the right, y up, z towards you.
pub const W: i32 = 12;
pub const H: i32 = 22;
pub const D: i32 = 8;
/// The lowest row of the head. A face-only drawing starts here.
pub const HEAD_Y: i32 = 11;

/// avatar3d.js `hashString`: FNV-1a over UTF-16 units, as `charCodeAt` reads them.
pub fn hash(s: &str) -> u32 {
    let mut h: u32 = 2166136261;
    for u in s.encode_utf16() {
        h ^= u as u32;
        h = h.wrapping_mul(16777619);
    }
    h
}

/// avatar3d.js `parseLook` over `defaultLook`: a field that is missing or out
/// of range keeps the value the hash gives.
pub fn look(seed: &str, look: &str) -> [u32; 8] {
    let h = hash(if seed.is_empty() { "anon" } else { seed });
    let mut cfg = [h % 4, 0, h % 10, 0, (h >> 4) % 8, (h >> 16) % 5, (h >> 12) % 8, 1 + (h >> 8) % 5];
    for (i, part) in look.split('.').take(8).enumerate() {
        if let Ok(v) = part.trim().parse::<u32>() {
            if v < SIZES[i] {
                cfg[i] = v;
            }
        }
    }
    cfg
}

#[derive(Serialize)]
pub struct Model {
    pub w: i32,
    pub h: i32,
    pub d: i32,
    pub head_y: i32,
    /// `[x, y, z, 0xRRGGBB]`, no two on one cell.
    pub voxels: Vec<[i32; 4]>,
}

struct Grid(std::collections::BTreeMap<(i32, i32, i32), u32>);

impl Grid {
    fn set(&mut self, x: i32, y: i32, z: i32, c: u32) {
        self.0.insert((x, y, z), c);
    }
    fn fill(&mut self, x: (i32, i32), y: (i32, i32), z: (i32, i32), c: u32) {
        for xx in x.0..=x.1 {
            for yy in y.0..=y.1 {
                for zz in z.0..=z.1 {
                    self.set(xx, yy, zz, c);
                }
            }
        }
    }
}

fn shade(c: u32, f: f32) -> u32 {
    let ch = |s: u32| (((c >> s) & 0xff) as f32 * f).clamp(0.0, 255.0) as u32;
    ch(16) << 16 | ch(8) << 8 | ch(0)
}

/// The character for one person. `kind` is the member kind on the wire:
/// "agent" gets the robot, anything else a person.
pub fn model(seed: &str, look_str: &str, kind: &str) -> Model {
    let h = hash(if seed.is_empty() { "anon" } else { seed });
    let cfg = look(seed, look_str);
    let mut g = Grid(Default::default());
    if kind == "agent" {
        robot(&mut g, h);
    } else {
        person(&mut g, h, cfg);
    }
    // A little grain, the same for the same person: flat colour reads as
    // plastic, and cubes are supposed to look hand-placed.
    let voxels = g
        .0
        .into_iter()
        .map(|((x, y, z), c)| {
            let n = hash(&format!("{h}:{x}:{y}:{z}")) % 9;
            [x, y, z, shade(c, 0.96 + n as f32 * 0.01) as i32]
        })
        .collect();
    Model { w: W, h: H, d: D, head_y: HEAD_Y, voxels }
}

fn person(g: &mut Grid, h: u32, cfg: [u32; 8]) {
    let [head, torso, shirt, pants, pants_c, shoe, hair, skin] = cfg;
    let (shirt, pants_c, shoe, hair, skin) =
        (SHIRTS[shirt as usize], PANTS[pants_c as usize], SHOES[shoe as usize], HAIR[hair as usize], SKIN[skin as usize]);

    // Legs and shoes. Shorts stop above the knee.
    for x in [(3, 4), (7, 8)] {
        g.fill(x, (0, 0), (2, 5), shoe);
        g.fill(x, (1, 4), (2, 4), pants_c);
        if pants == 1 {
            g.fill(x, (1, 2), (2, 4), skin);
        }
    }

    // Torso: 0 hoodie, 1 tee, 2 suit, 3 tank.
    let jacket = 0x2a2e3a;
    let body = if torso == 2 { jacket } else { shirt };
    g.fill((3, 8), (5, 10), (2, 4), body);
    match torso {
        0 => {
            g.fill((4, 7), (6, 7), (4, 4), shade(shirt, 0.82)); // the pocket
            g.set(5, 10, 4, 0xf0ece0); // drawstrings
            g.set(6, 10, 4, 0xf0ece0);
            g.fill((3, 8), (10, 10), (1, 1), shade(shirt, 0.9)); // the hood, folded back
        }
        2 => {
            g.fill((5, 6), (7, 9), (4, 4), shirt); // the tie
            g.fill((5, 6), (10, 10), (4, 4), 0xf0ece0); // the collar
        }
        _ => {}
    }
    // Arms: a sleeve as long as the top has one, then skin.
    let sleeve_from = match torso { 0 | 2 => 7, 1 => 9, _ => 11 };
    for x in [2, 9] {
        for y in 6..=10 {
            g.set(x, y, 3, if y >= sleeve_from { body } else { skin });
        }
    }

    // Head: 0 classic, 1 round, 2 tall, 3 broad.
    let (x0, x1, y1) = match head { 2 => (3, 8, 19), 3 => (1, 10, 17), _ => (2, 9, 18) };
    let (y0, z0, z1) = (HEAD_Y, 1, 6);
    let edge = |x: i32, y: i32, z: i32| {
        (x == x0 || x == x1) as u8 + (y == y0 || y == y1) as u8 + (z == z0 || z == z1) as u8
    };
    for x in x0..=x1 {
        for y in y0..=y1 {
            for z in z0..=z1 {
                if head == 1 && edge(x, y, z) >= 2 {
                    continue; // a round head has no hard edges
                }
                g.set(x, y, z, skin);
            }
        }
    }
    // The face, on the front.
    let eye_y = y0 + 3;
    g.set(x0 + 2, eye_y, z1, 0x1a1a20);
    g.set(x1 - 2, eye_y, z1, 0x1a1a20);
    let smile = (h >> 22) % 3;
    for x in x0 + 3..=x1 - 3 {
        g.set(x, y0 + 1, z1, shade(skin, 0.62));
    }
    if smile == 1 {
        g.set(x0 + 2, y0 + 2, z1, shade(skin, 0.62));
        g.set(x1 - 2, y0 + 2, z1, shade(skin, 0.62));
    }

    // Hair: a shell over the head, cut five ways.
    let style = (h >> 20) % 5;
    let top = y1 + 1;
    let on = |g: &mut Grid, x: i32, y: i32, z: i32| {
        if !(head == 1 && edge(x, y.min(y1), z) >= 2 && y <= y1) {
            g.set(x, y, z, hair);
        }
    };
    for x in x0..=x1 {
        for z in z0..=z1 {
            on(g, x, y1, z); // every cut covers the crown
            // Volume on top, except for the crop. A round head's sits inside
            // its edge, or the hair reads as a helmet.
            let inset = head == 1 && (x == x0 || x == x1 || z == z0 || z == z1);
            if style != 0 && !inset {
                g.set(x, top, z, hair);
            }
        }
        // The back of the head, down to the neck for long hair.
        let back_to = if style == 2 { y0 } else { y0 + 3 };
        for y in back_to..=y1 {
            on(g, x, y, z0);
        }
    }
    for z in z0..=z1 {
        // The sides: long hair frames the face, the rest stop at the temple.
        let side_to = if style == 2 { y0 } else { y1 - 2 };
        for y in side_to..=y1 {
            if z < z1 || y >= y1 - 1 {
                on(g, x0, y, z);
                on(g, x1, y, z);
            }
        }
    }
    match style {
        1 => {
            // A fringe swept to one side.
            for x in x0..=(x0 + x1) / 2 + 1 {
                on(g, x, y1 - 1, z1);
            }
        }
        3 => {
            // A crest down the middle, one cube higher.
            for z in z0..=z1 {
                g.set((x0 + x1) / 2, top + 1, z, hair);
                g.set((x0 + x1) / 2 + 1, top + 1, z, hair);
            }
        }
        4 => {
            // A beanie in the shirt's colour, pulled over the hair.
            for x in x0..=x1 {
                for z in z0..=z1 {
                    if g.0.contains_key(&(x, top, z)) {
                        g.set(x, top, z, shirt);
                    }
                    if g.0.contains_key(&(x, y1, z)) {
                        g.set(x, y1, z, shirt);
                    }
                }
            }
            for x in x0..=x1 {
                g.set(x, y1 - 1, z1, shade(shirt, 0.82));
            }
        }
        _ => {}
    }
}

/// An agent is not a person and should not pass for one: a square head in
/// Gliph's agent terracotta, a visor, an antenna, and the diamond on its chest
/// that marks an agent's nick in the stream.
fn robot(g: &mut Grid, h: u32) {
    let shell = [0xc76a3e, 0xeba98a, 0xb85c34, 0xd98858][(h % 4) as usize];
    let steel = 0x8b8fa0;
    for x in [(3, 4), (7, 8)] {
        g.fill(x, (0, 0), (2, 5), 0x1a1a1e);
        g.fill(x, (1, 4), (2, 4), 0x3a3f52);
    }
    g.fill((3, 8), (5, 10), (2, 4), steel);
    for (x, y) in [(5, 9), (6, 9), (4, 8), (5, 8), (6, 8), (7, 8), (5, 7), (6, 7)] {
        g.set(x, y, 4, 0xe8517c);
    }
    for x in [2, 9] {
        g.fill((x, x), (6, 10), (3, 3), shade(steel, 0.8));
    }
    g.fill((2, 9), (HEAD_Y, 18), (1, 6), shell);
    g.fill((3, 8), (HEAD_Y + 3, HEAD_Y + 4), (6, 6), 0x12172a);
    let eye = if (h >> 8) % 2 == 0 { 0xf2c14e } else { 0x7fe0e0 };
    g.set(4, HEAD_Y + 4, 6, eye);
    g.set(7, HEAD_Y + 4, 6, eye);
    g.fill((5, 6), (HEAD_Y + 1, HEAD_Y + 1), (6, 6), shade(shell, 0.6));
    g.set(5, 19, 3, steel);
    g.set(5, 20, 3, 0xf2c14e);
}

pub fn model_json(seed: &str, look: &str, kind: &str) -> String {
    serde_json::to_string(&model(seed, look, kind)).unwrap_or_else(|_| "{}".into())
}

#[cfg(test)]
mod tests {
    use super::*;

    /// The numbers avatar3d.js gives for the same ids (`hashString`,
    /// `defaultLook`). If these drift, a person changes clothes between room0
    /// and everywhere else.
    #[test]
    fn the_look_is_the_one_room0_derives() {
        assert_eq!(hash("u_orchard01"), 1889789527);
        assert_eq!(look("u_orchard01", ""), [3, 0, 7, 0, 5, 0, 6, 1]);
        // Past the BMP: JavaScript hashes the two surrogates, and so do we.
        assert_eq!(look("žofie😀", ""), [3, 0, 5, 0, 4, 1, 0, 4]);
    }

    #[test]
    fn a_chosen_look_wins_field_by_field() {
        let l = look("dana", "1.3.7.1");
        assert_eq!(&l[..4], &[1, 3, 7, 1]);
        assert_eq!(&l[4..], &look("dana", "")[4..]);
        // Out of range or not a number keeps the hash's value.
        assert_eq!(look("dana", "9.x.99"), look("dana", ""));
    }

    #[test]
    fn a_character_is_the_same_every_time_and_fits_the_grid() {
        let a = model("dana", "", "user");
        assert_eq!(a.voxels, model("dana", "", "user").voxels);
        assert_ne!(a.voxels, model("robin", "", "user").voxels);
        assert_ne!(a.voxels, model("dana", "", "agent").voxels);
        for seed in ["dana", "robin", "omar", "lena", "x"] {
            for look in ["", "0.0", "1.1", "2.2", "3.3.0.1"] {
                for kind in ["user", "agent"] {
                    let m = model(seed, look, kind);
                    assert!(m.voxels.len() > 200);
                    for v in &m.voxels {
                        assert!(v[0] >= 0 && v[0] < W && v[1] >= 0 && v[1] < H && v[2] >= 0 && v[2] < D, "{v:?}");
                    }
                }
            }
        }
    }
}
