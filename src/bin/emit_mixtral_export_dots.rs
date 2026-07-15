//! Emit `graph_pre_downtile*.dot` and `graph_p1_post_passes*.dot` next to `graph.pb` in an export folder.
//!
//! ```text
//! cargo run --bin emit_mixtral_export_dots -- examples/moe_8_expert_resource_sharing
//! ```

use std::env;
use std::path::Path;
use std::process;

use hwsim::smallermixtral_export_parse::{emit_mixtral_dots_from_export_dir, parse_smallermixtral_export_directory, print_export_report};

fn main() {
    let dir = env::args()
        .nth(1)
        .unwrap_or_else(|| {
            eprintln!(
                "Usage: emit_mixtral_export_dots <export_dir>\n\
                 Writes graph_pre_downtile.dot, graph_pre_downtile_phases.dot,\n\
                 graph_p1_post_passes.dot, graph_p1_post_passes_phases.dot next to graph.pb"
            );
            process::exit(1);
        });
    let path = Path::new(&dir);
    if !path.is_dir() {
        eprintln!("Not a directory: {}", path.display());
        process::exit(1);
    }
    match emit_mixtral_dots_from_export_dir(path, true) {
        Ok(r) => {
            println!(
                "Wrote pre-downtile DOTs under {}:\n  {}\n  {}",
                path.display(),
                r.pre_downtile_dot.display(),
                r.pre_downtile_phases_dot.display(),
            );
            if let (Some(ref pd), Some(ref pph), Some(n)) = (
                &r.post_passes_dot,
                &r.post_passes_phases_dot,
                r.nodes_post_passes,
            ) {
                println!(
                    "Post-passes DOTs:\n  {}\n  {}",
                    pd.display(),
                    pph.display()
                );
                println!("Nodes: pre-downtile={}, post-passes={}", r.nodes_pre_downtile, n);
            } else {
                println!(
                    "Nodes: pre-downtile={} (post-passes DOTs not written)",
                    r.nodes_pre_downtile
                );
                if let Some(ref err) = r.post_passes_error {
                    println!("Post-passes error: {err}");
                }
            }
            match parse_smallermixtral_export_directory(path) {
                Ok(rep) => {
                    println!();
                    print_export_report(&rep);
                }
                Err(e) => eprintln!("(parse report skipped: {e})"),
            }
        }
        Err(e) => {
            eprintln!("{e}");
            process::exit(1);
        }
    }
}
