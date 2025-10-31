use prost_build::Config;
use std::io::Result;

fn main() -> Result<()> {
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
                "step_perf_ir/proto/datatype.proto",
                "step_perf_ir/proto/func.proto",
                "step_perf_ir/proto/ops.proto",
                "step_perf_ir/proto/graph.proto",
            ],
            &["step_perf_ir/proto/"],
        )
        .expect("Failed to compile step_perf_ir Protobuf definitions");

    println!(
        "cargo:warning=OUT_DIR={}",
        std::env::var("OUT_DIR").unwrap()
    );

    Ok(())
}
