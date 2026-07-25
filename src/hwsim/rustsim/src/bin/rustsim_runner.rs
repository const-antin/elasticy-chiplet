//! rustsim_runner — Command-line runner for rustsim fabric instantiator
//!
//! Usage:
//!     rustsim_runner <protobuf_path> [max_cycles]
//!
//! Loads a protobuf fabric configuration and runs the simulation for the specified
//! number of cycles (default: 1000).
//!
//! Example:
//!     cargo run --release --bin rustsim_runner -- config.pb 500

use elasticy::{load_and_build_simulation, simulate_fabric};
use std::env;

fn main() {
    let args: Vec<String> = env::args().collect();

    // Parse arguments
    if args.len() < 2 {
        eprintln!("Usage: {} <protobuf_path> [max_cycles]", args[0]);
        eprintln!();
        eprintln!("Examples:");
        eprintln!(
            "  {} config.pb                # Run with default 1000 cycles",
            args[0]
        );
        eprintln!(
            "  {} config.pb 500            # Run with 500 cycles",
            args[0]
        );
        std::process::exit(1);
    }

    let protobuf_path = &args[1];
    let max_cycles: u64 = if args.len() > 2 {
        args[2].parse().unwrap_or_else(|_| {
            eprintln!("Error: max_cycles must be a positive integer");
            std::process::exit(1);
        })
    } else {
        1000
    };

    println!("Loading fabric from: {}", protobuf_path);

    // Try to load and build the simulation
    let _sim = load_and_build_simulation(protobuf_path, 64);

    // Print fabric info
    println!("Loaded fabric successfully");
    println!("Running {} cycles...", max_cycles);

    // Run the simulation
    let cycles_run = simulate_fabric(protobuf_path, max_cycles);

    // Print completion info
    println!("Complete at cycle {}", cycles_run);
    println!();
    println!("Simulation Statistics:");
    println!("  Total cycles run: {}", cycles_run);
    println!("  Status: SUCCESS");
}
