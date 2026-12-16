//! Prints a person's voxel character as JSON: `cargo run --example avatar_json -- <seed> [look] [kind]`.
fn main() {
    let a: Vec<String> = std::env::args().skip(1).collect();
    let g = |i: usize| a.get(i).map(String::as_str).unwrap_or("");
    println!("{}", gliph_core::avatar::model_json(g(0), g(1), g(2)));
}
