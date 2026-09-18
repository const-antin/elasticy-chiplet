use prost_build::Config;
use std::io::Result;

fn main() -> Result<()> {
    // Allows isolated worktrees to use an initialized protobuf checkout read-only.
    println!("cargo:rerun-if-env-changed=HWSIM_STEP_PERF_IR");
    let proto_root = std::env::var("HWSIM_STEP_PERF_IR")
        .unwrap_or_else(|_| "step_perf_ir".into());
    let proto_dir = std::path::Path::new(&proto_root).join("proto");
    // Without these, cargo reruns this script only when a file of the crate
    // itself changes. Updating the step_perf_ir submodule then leaves stale
    // generated Rust in OUT_DIR, and the parser fails to compile against
    // messages the .proto already defines (a new OpType variant, say).
    println!("cargo:rerun-if-changed={}", proto_dir.display());
    // Compile stepir protobuf files
    // Config::new()
    //     .out_dir(std::env::var("OUT_DIR").unwrap()) // Generated files go here
    //     .protoc_arg("--experimental_allow_proto3_optional")
    //     .compile_protos(
    //         &[
    //             "stepir/proto/datatype.proto",
    //             "stepir/proto/func.proto",
    //             "stepir/proto/ops.proto",
    //             "stepir/proto/graph.proto",
    //             "stepir/proto/stepir.proto",
    //         ],
    //         &["stepir/proto/"],
    //     )
    //     .expect("Failed to compile stepir Protobuf definitions");

    // Compile step_perf_ir protobuf files
    Config::new()
        .out_dir(std::env::var("OUT_DIR").unwrap()) // Generated files go here
        .protoc_arg("--experimental_allow_proto3_optional")
        .compile_protos(
            &[
                proto_dir.join("datatype.proto"),
                proto_dir.join("func.proto"),
                proto_dir.join("ops.proto"),
                proto_dir.join("graph.proto"),
            ],
            &[&proto_dir],
        )
        .expect("Failed to compile step_perf_ir Protobuf definitions");
    for proto in ["datatype", "func", "ops", "graph"] {
        println!(
            "cargo:rerun-if-changed={}",
            proto_dir.join(format!("{proto}.proto")).display()
        );
    }

    println!(
        "cargo:warning=OUT_DIR={}",
        std::env::var("OUT_DIR").unwrap()
    );

    Ok(())
}
