//! CLI: parse a MoE protobuf export directory (e.g. `examples/moe_8_expert_resource_sharing`).
//!
//! ```text
//! cargo run --bin parse_smallermixtral_export -- \
//!   "/path/to/smallermixtral_32"
//! ```

use std::env;
use std::path::Path;
use std::process;

use hwsim::smallermixtral_export_parse::{parse_smallermixtral_export_directory, print_export_report};

fn main() {
    let mut args = env::args().skip(1);
    let dir = args.next().unwrap_or_else(|| {
        eprintln!(
            "Usage: parse_smallermixtral_export <export_dir>\n\
             Example:\n  parse_smallermixtral_export \\\n\
    \"examples/moe_8_expert_resource_sharing\""
        );
        process::exit(1);
    });
    let path = Path::new(&dir);
    if !path.is_dir() {
        eprintln!("Not a directory: {}", path.display());
        process::exit(1);
    }
    match parse_smallermixtral_export_directory(path) {
        Ok(r) => print_export_report(&r),
        Err(e) => {
            eprintln!("{e}");
            process::exit(1);
        }
    }
}
