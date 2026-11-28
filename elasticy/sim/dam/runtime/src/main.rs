mod composition;
mod fabric;
mod fabric_bandwidth;
mod fabric_mesh;
mod node_worker;

use anyhow::{bail, Result};
use std::path::Path;

fn main() -> Result<()> {
    let args: Vec<String> = std::env::args().skip(1).collect();
    match args.as_slice() {
        [command, config] if command == "fabric" => fabric::run(Path::new(config)),
        _ => bail!("usage: elasticy-dam fabric CONFIG.json"),
    }
}
