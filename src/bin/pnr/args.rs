use std::env;
use std::path::PathBuf;
use std::process;

pub struct Args {
    pub pb_file: String,
    pub out_dir: String,
    pub par_factor: Option<usize>,
    pub dfsim: bool,
    pub dfsim_only: bool,
    pub throughput_isles_dot: bool,
    pub check_fabric_only: bool,
    pub skip_fabric_capacity_check: bool,
    pub auto_size_fabric: bool,
}

pub fn parse_args(args: &[String]) -> Args {
    let mut pb_file: Option<String> = None;
    let mut out_dir: Option<String> = None;
    let mut par_factor: Option<usize> = None;
    let mut dfsim = false;
    let mut dfsim_only = false;
    let mut throughput_isles_dot = false;
    let mut check_fabric_only = false;
    let mut skip_fabric_capacity_check = false;
    let mut auto_size_fabric = false;
    let mut fabric_path: Option<String> = None;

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
            "--par-factor" => {
                i += 1;
                par_factor = Some(args
                    .get(i)
                    .and_then(|s| s.parse().ok())
                    .unwrap_or_else(|| {
                        eprintln!("--par-factor requires an integer");
                        process::exit(1);
                    }));
            }
            "--dfsim" => {
                dfsim = true;
            }
            "--dfsim-only" => {
                dfsim_only = true;
            }
            "--throughput-isles-dot" => {
                throughput_isles_dot = true;
            }
            "--check-fabric-only" => {
                check_fabric_only = true;
            }
            "--skip-fabric-capacity-check" => {
                skip_fabric_capacity_check = true;
            }
            "--auto-size-fabric" => {
                auto_size_fabric = true;
            }
            "--fabric" => {
                i += 1;
                fabric_path = Some(args.get(i).cloned().unwrap_or_else(|| {
                    eprintln!("--fabric requires a path to a fabric JSON file");
                    process::exit(1);
                }));
            }
            "--help" | "-h" => {
                println!(
                    "Usage: pnr --pb <input.pb> --out-dir <dir> [--par-factor N] [--dfsim] \n\
                     [--throughput-isles-dot] [--check-fabric-only] [--skip-fabric-capacity-check]\n\
                     [--auto-size-fabric] [--fabric <path.json>]\n\n\
                     Place-and-route a STeP protobuf through the hwsim pipeline.\n\
                     Outputs PackedConfigs.bsv + placement artifacts to --out-dir.\n\
                     --throughput-isles-dot: also emit graph_throughput_isles_pre_downtile.dot.\n\
                     --check-fabric-only: run downtile + cleanup + fabric-capacity check, then exit.\n\
                     --skip-fabric-capacity-check: skip pre-pack fabric capacity validation.\n\
                     --auto-size-fabric: if post-pack tile demand exceeds the real fabric's capacity,\n\
                       fall back to a from-scratch synthetic fabric sized to fit demand instead of\n\
                       failing. That fallback fabric ignores real hardware entirely and is NOT\n\
                       guaranteed to be usable (elasticy's build-time validator may reject the\n\
                       resulting placement); use only for exploration. Without this flag, pnr exits\n\
                       with an error listing the tile-type shortage(s) instead of placing.\n\
                     --fabric <path.json>: use a custom CGRA fabric instead of the bundled default.\n\
                       (Equivalent to setting the HWSIM_FABRIC env var; child processes inherit it.)"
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

    if let Some(ref p) = fabric_path {
        let abs = PathBuf::from(p)
            .canonicalize()
            .unwrap_or_else(|e| panic!("--fabric path {p}: {e}"));
        env::set_var("HWSIM_FABRIC", abs);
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
        par_factor,
        dfsim,
        dfsim_only,
        throughput_isles_dot,
        check_fabric_only,
        skip_fabric_capacity_check,
        auto_size_fabric,
    }
}
