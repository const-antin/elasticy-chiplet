use std::env;
use std::path::PathBuf;
use std::process;

pub struct Args {
    pub pb_file: String,
    pub out_dir: String,
    pub dfsim: bool,
    pub dfsim_only: bool
}

pub fn parse_args(args: &[String]) -> Args {
    let mut pb_file: Option<String> = None;
    let mut out_dir: Option<String> = None;
    let mut dfsim = false;
    let mut dfsim_only = false;
    
    let mut i = 1;
    while i < args.len() {
        match args[i].as_str() {
            "--pb" => {
                i += 1;
                pb_file = Some(args.get(i).cloned().unwrap_or_else(|| {
                    eprintln!("--pb requires a path");
                    process::exit(1);
                }));
            }
            "--out-dir" => {
                i += 1;
                out_dir = Some(args.get(i).cloned().unwrap_or_else(|| {
                    eprintln!("--out-dir requires a path");
                    process::exit(1);
                }));
            }
            "--dfsim" => {
                dfsim = true;
            }
            "--dfsim-only" => {
                dfsim_only = true;
            }
            "--help" | "-h" => {
                println!(
                    "Usage: pnr --pb <input.pb> --out-dir <dir> [--par-factor N] [--dfsim] \n\
                     Place-and-route a STeP protobuf through the hwsim pipeline.\n\
                     Outputs PackedConfigs.bsv + placement artifacts to --out-dir.\n"
                );
                process::exit(0);
            }
            other => {
                eprintln!("Unknown argument: {other}");
                process::exit(1);
            }
        }
        i += 1;
    }

    let pb_file = pb_file.unwrap_or_else(|| {
        eprintln!("error: --pb <input.pb> is required");
        process::exit(1);
    });
    let out_dir = out_dir.unwrap_or_else(|| {
        eprintln!("error: --out-dir <dir> is required");
        process::exit(1);
    });

    if !PathBuf::from(&pb_file).exists() {
        eprintln!("error: file not found: {pb_file}");
        process::exit(1);
    }

    Args {
        pb_file,
        out_dir,
        dfsim,
        dfsim_only
    }
}
